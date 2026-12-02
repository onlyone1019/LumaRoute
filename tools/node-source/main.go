// SPDX-License-Identifier: GPL-3.0-only
// LumaRoute's offline decoder. Subscription credentials travel over stdin/stdout.
package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"strings"
	"time"

	"github.com/dlclark/regexp2"
	"github.com/metacubex/mihomo/adapter/provider"
	"github.com/metacubex/mihomo/common/convert"
	"github.com/metacubex/mihomo/common/yaml"
	"github.com/metacubex/mihomo/component/age"
)

const maxInputSize = 12 * 1024 * 1024

type request struct {
	Content       []byte
	Filter        string
	ExcludeFilter string
	ExcludeType   string
	DialerProxy   string
	AgeSecretKey  string
	Override      map[string]json.RawMessage
}

func patterns(input string) ([]*regexp2.Regexp, error) {
	var result []*regexp2.Regexp
	if input == "" {
		return nil, nil
	}
	for _, expression := range strings.Split(input, "`") {
		pattern, err := regexp2.Compile(expression, 0)
		if err != nil {
			return nil, err
		}
		pattern.MatchTimeout = time.Second
		result = append(result, pattern)
	}
	return result, nil
}

func matches(patterns []*regexp2.Regexp, label string) (bool, error) {
	for _, pattern := range patterns {
		matched, err := pattern.MatchString(label)
		if err != nil || matched {
			return matched, err
		}
	}
	return false, nil
}

type rename struct {
	Pattern string
	Target  string
}

func overrides(options map[string]json.RawMessage) (func(map[string]any) error, error) {
	var prefix, suffix string
	var renames []rename
	var expressions []provider.OverrideExpr
	values := make(map[string]any)
	for key, raw := range options {
		switch key {
		case "additional-prefix":
			if err := json.Unmarshal(raw, &prefix); err != nil {
				return nil, err
			}
		case "additional-suffix":
			if err := json.Unmarshal(raw, &suffix); err != nil {
				return nil, err
			}
		case "proxy-name":
			if err := json.Unmarshal(raw, &renames); err != nil {
				return nil, err
			}
		case "override-expr":
			if err := json.Unmarshal(raw, &expressions); err != nil {
				return nil, err
			}
		case "routing-mark":
			var value *int
			if err := json.Unmarshal(raw, &value); err != nil {
				return nil, err
			}
			if value != nil {
				values[key] = *value
			}
		case "tfo", "mptcp", "udp", "udp-over-tcp", "up", "down", "dialer-proxy", "skip-cert-verify",
			"name-cert-verify", "interface-name", "ip-version":
			var value any
			if err := json.Unmarshal(raw, &value); err != nil {
				return nil, err
			}
			if value != nil {
				values[key] = value
			}
		default:
			return nil, errors.New("unsupported provider override")
		}
	}
	var compiled []*regexp2.Regexp
	for _, renaming := range renames {
		pattern, err := regexp2.Compile(renaming.Pattern, 0)
		if err != nil {
			return nil, err
		}
		pattern.MatchTimeout = time.Second
		compiled = append(compiled, pattern)
	}
	return func(node map[string]any) error {
		for key, value := range values {
			node[key] = value
		}
		label := node["name"].(string)
		for i, pattern := range compiled {
			var err error
			label, err = pattern.Replace(label, renames[i].Target, 0, -1)
			if err != nil {
				return err
			}
		}
		node["name"] = prefix + label + suffix
		for _, expression := range expressions {
			if err := expression.Apply(node); err != nil {
				return err
			}
		}
		return nil
	}, nil
}

func decode(input request) ([]map[string]any, error) {
	content, err := age.DecryptBytes(input.Content, input.AgeSecretKey)
	if err != nil {
		return nil, err
	}
	var document struct {
		Proxies []map[string]any `yaml:"proxies"`
	}
	if err := yaml.Unmarshal(content, &document); err != nil || document.Proxies == nil {
		document.Proxies, err = convert.ConvertsV2Ray(content)
		if err != nil {
			return nil, err
		}
	}
	include, err := patterns(input.Filter)
	if err != nil {
		return nil, err
	}
	exclude, err := patterns(input.ExcludeFilter)
	if err != nil {
		return nil, err
	}
	apply, err := overrides(input.Override)
	if err != nil {
		return nil, err
	}
	excludedTypes := make(map[string]bool)
	for _, kind := range strings.Split(input.ExcludeType, "|") {
		excludedTypes[strings.ToLower(kind)] = true
	}
	result := make([]map[string]any, 0, len(document.Proxies))
	for _, node := range document.Proxies {
		label, named := node["name"].(string)
		kind, typed := node["type"].(string)
		if !named || !typed || label == "" || kind == "" {
			return nil, errors.New("a provider node is missing its name or type")
		}
		if excludedTypes[strings.ToLower(kind)] {
			continue
		}
		accepted, err := matches(include, label)
		if err != nil {
			return nil, err
		}
		rejected, err := matches(exclude, label)
		if err != nil {
			return nil, err
		}
		if (len(include) > 0 && !accepted) || rejected {
			continue
		}
		if input.DialerProxy != "" {
			node["dialer-proxy"] = input.DialerProxy
		}
		if err := apply(node); err != nil {
			return nil, err
		}
		if name, ok := node["name"].(string); !ok || name == "" {
			return nil, errors.New("a provider override removed the node name")
		}
		if proxyType, ok := node["type"].(string); !ok || proxyType == "" {
			return nil, errors.New("a provider override removed the node type")
		}
		result = append(result, node)
	}
	return result, nil
}

func main() {
	deadline := time.AfterFunc(15*time.Second, func() { os.Exit(1) })
	defer deadline.Stop()
	var input request
	data, err := io.ReadAll(io.LimitReader(os.Stdin, maxInputSize+1))
	if err == nil && len(data) <= maxInputSize {
		err = json.Unmarshal(data, &input)
		if err == nil {
			var result []map[string]any
			result, err = decode(input)
			if err == nil {
				output, err := yaml.Marshal(map[string]any{"proxies": result})
				if err == nil && len(output) <= 8*1024*1024 {
					_, err = os.Stdout.Write(output)
				}
				if err == nil && len(output) <= 8*1024*1024 {
					return
				}
			}
		}
	}
	// Decoder errors can contain credentials. Expose only a fixed message.
	_, _ = fmt.Fprintln(os.Stderr, "node source decoding failed")
	os.Exit(1)
}
