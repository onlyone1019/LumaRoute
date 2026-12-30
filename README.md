<div align="center">
  <img src="Resources/AppIcon/LumaRoute-icon.png" alt="LumaRoute Icon" width="112" />
  <h1>LumaRoute</h1>
  <p><strong>A native proxy manager built for macOS</strong></p>
  <p>Subscriptions, nodes, traffic routing, and system takeover in one lightweight native desktop app.</p>
  <p>
    <img alt="macOS 14 or later" src="https://img.shields.io/badge/macOS-14%2B-111827?logo=apple&amp;logoColor=white" />
    <img alt="Native SwiftUI Interface" src="https://img.shields.io/badge/UI-SwiftUI-F05138?logo=swift&amp;logoColor=white" />
    <img alt="Mihomo Core" src="https://img.shields.io/badge/Core-Mihomo-0A84FF" />
    <img alt="English and Simplified Chinese" src="https://img.shields.io/badge/Languages-EN%20%7C%20%E7%AE%80%E4%BD%93%E4%B8%AD%E6%96%87-5856D6" />
    <img alt="Stable Release" src="https://img.shields.io/badge/Status-Stable-34C759" />
  </p>
  <p>
    <strong>English</strong> ·
    <a href="README_ZH.md">简体中文</a> ·
    <a href="#video-walkthrough">Video</a> ·
    <a href="#features">Features</a> ·
    <a href="#screenshots">Screenshots</a> ·
    <a href="#download">Download</a> ·
    <a href="#build-from-source">Build from Source</a> ·
    <a href="#quick-start">Quick Start</a> ·
    <a href="#faq">FAQ</a>
  </p>
</div>

<br />

<img src="docs/images/en/overview.png" alt="LumaRoute Overview: connection status, active node, and traffic graph using demo data" width="100%" />

LumaRoute is built natively with **SwiftUI + AppKit**, powered by an isolated **[Mihomo](https://github.com/MetaCubeX/mihomo)** core for proxying and traffic routing. It preserves upstream proxy groups and rules from your subscriptions while adding local overrides, automatic selection strategies, multi-subscription composition, proxy chains, an offline **Chain Map**, and a native menu bar interface.

> Prebuilt packages are available for both Apple Silicon and Intel Macs, and you can also build from source locally.

## Video Walkthrough

A 100-second walkthrough covering LumaRoute's native macOS UI, menu bar residency, multi-subscription composition, proxy chains, custom rule folders, quick routing, and LAN QR sharing (recorded with demo data; English narration with subtitles):

https://github.com/user-attachments/assets/f9bd776f-babb-499d-baac-8aabd4fc7983

## Features

| Area | Capabilities |
| --- | --- |
| **Subscriptions** | Import via URL, file, or drag-and-drop; supports YAML, URI, and Base64 node lists; switch between multiple profiles with manual and scheduled updates |
| **Subscription Compatibility** | Per-subscription custom `User-Agent` and download route (Direct / System Proxy / LumaRoute); classifies network, HTTP, format, and core validation errors; retains the last working config on failure |
| **Multi-Subscription Composition** | Merge and deduplicate 2–16 subscriptions and node sources into a single visible proxy group `Main Proxy` (with built-in auto-fallback, lowest-latency auto-select, and LAN/China direct routing) |
| **Nodes & Proxy Groups** | Single-subscription mode preserves original group names, order, and nested references; node switching, per-group & batch latency testing, region filtering, and latency sorting |
| **Proxy Chains** | Combine auto-fallback upstream, subscription upstream, or manual upstream with a landing node (including pasted `socks5://` / `socks5h://` links) to create dedicated chained exits with end-to-end latency tests |
| **LAN Sharing** | Optionally share the mixed proxy port with private LAN devices with mandatory username/password authentication; off by default while keeping the controller API bound to localhost |
| **Auto-Selection** | Keep upstream strategy, lowest-latency auto-select, or fallback; per-subscription local overrides with one-click restore to automatic selection |
| **Rule Subscriptions** | Built-in support for 13 [Loyalsoldier/clash-rules](https://github.com/Loyalsoldier/clash-rules) rule sets; configurable target group, precedence, and refresh interval; preserves cached rules on failure |
| **Custom Rules** | Domain, domain suffix, keyword, IPv4/IPv6 CIDR, `GEOIP`, and `GEOSITE`; reordering, undo, and transactional apply |
| **Quick & App Routing** | Create rules directly from right-clicking live connections or selecting an app by process name / full path; connection details show matched rule, source subscription, and active node |
| **[Service Checks](docs/guides/service-checks.md)** | Run anonymous checks for 16 services over the current route or compare selected nodes and chains. Filter by service or status and retry individual checks. |
| **Network Diagnostics** | Inspect controller API, proxy port, system proxy, TUN status, DNS, and real outbound connectivity; cancellable and read-only |
| **Update Diffs** | Highlight added/removed nodes and groups, parameter changes, and warn when a previously selected node disappears |
| **System Proxy & TUN** | Independent toggles; configurable stack, routing, DNS, MTU, IPv6, and LAN bypass |
| **Connections & Logs** | Switch between live table and offline vector **Chain Map** (multi-hop relay/exit topology, corridor bundling, and privacy-safe origin modes); filter by process, destination, protocol, or policy; close individual or all connections; search, pause, and export redacted diagnostic logs |
| **Menu Bar Residency** | Native cascading menu, quick node switching, two-line real-time throughput display, latency testing, and System Proxy / TUN toggles |
| **Bilingual UI (EN / 简体中文)** | Native English and Simplified Chinese interfaces; follows macOS system language by default (with English fallback) and supports in-app language switching in Settings → General |
| **Maintenance & Recovery** | Core and GEO data updates with verification and rollback; local SQLite backup/restore; automatic service sync after privileged helper installation |
| **In-App Updates** | Powered by Sparkle; manual update check, download, EdDSA & code signature verification, install, and automatic relaunch while preserving settings and network state |

## Screenshots

Screenshots below are captured from the running app using demo data (both English and Simplified Chinese UIs are supported).

<p><strong>Connections · Chain Map (Offline Vector Topology)</strong></p>
<img src="docs/images/en/chain-map.png" alt="LumaRoute Chain Map: offline vector world map showing multi-hop proxy chains, relay and exit hops, and live connection filters" width="100%" />

<br /><br />

<table>
  <tr>
    <td width="50%"><strong>Subscriptions</strong><br /><img src="docs/images/en/subscriptions.png" alt="Subscriptions view with multiple profiles, quota, and refresh status" /></td>
    <td width="50%"><strong>Proxies &amp; Groups</strong><br /><img src="docs/images/en/proxies.png" alt="Proxies view with groups, node selection, and latency testing" /></td>
  </tr>
  <tr>
    <td><strong>Rule Subscriptions</strong><br /><img src="docs/images/en/rule-subscriptions.png" alt="Rule subscriptions view with rule sets, target mapping, and refresh intervals" /></td>
    <td><strong>System Proxy &amp; TUN</strong><br /><img src="docs/images/en/tun-settings.png" alt="Network settings view for System Proxy, TUN, stack, and DNS" /></td>
  </tr>
  <tr>
    <td><strong>Connections</strong><br /><img src="docs/images/en/connections.png" alt="Connections view showing process, destination, policy, traffic, and details" /></td>
    <td><strong>Logs</strong><br /><img src="docs/images/en/logs.png" alt="Logs view with level, source, search, and diagnostic export" /></td>
  </tr>
</table>

<details>
  <summary>View Custom Rules Screenshot</summary>
  <br />
  <img src="docs/images/en/custom-rules.png" alt="Custom rules view showing match type, payload, target policy, and evaluation order" width="100%" />
</details>

## Download

**Current Stable Release: [v0.3.2 · Build 77](https://github.com/onlyone1019/LumaRoute/releases/tag/v0.3.2)** · macOS 14+ · Apple Silicon / Intel

> **Free the mixed port before opening the app.** A cold launch can forcibly stop other services on that port even with Connect on Launch off. Unsaved work may be lost. New installations use port 19790 by default. Upgrades keep your configured port. Turn off System Proxy before changing DNS or IP settings to avoid blocking writes.

> **Upgrade note:** Upgrading from Build 21 or later preserves your existing SQLite database. Upgrading from Build 20 or earlier does not migrate legacy JSON, subscription files, or Keychain entries; re-add your subscriptions (old files remain untouched).

| Artifact | Installation |
| --- | --- |
| [Apple Silicon · DMG (Recommended)](https://github.com/onlyone1019/LumaRoute/releases/download/v0.3.2/LumaRoute-0.3.2-build.77-macos-arm64.dmg) | Apple Silicon Macs; open and drag to Applications |
| [Apple Silicon · ZIP](https://github.com/onlyone1019/LumaRoute/releases/download/v0.3.2/LumaRoute-0.3.2-build.77-macos-arm64.zip) | Apple Silicon Macs; unzip and move to Applications |
| [Intel · DMG (Recommended)](https://github.com/onlyone1019/LumaRoute/releases/download/v0.3.2/LumaRoute-0.3.2-build.77-macos-x86_64.dmg) | Intel Macs; open and drag to Applications |
| [Intel · ZIP](https://github.com/onlyone1019/LumaRoute/releases/download/v0.3.2/LumaRoute-0.3.2-build.77-macos-x86_64.zip) | Intel Macs; unzip and move to Applications |
| [SHA-256 Checksums](https://github.com/onlyone1019/LumaRoute/releases/download/v0.3.2/SHA256SUMS.txt) | Verify download integrity |

Or install via [Homebrew](https://github.com/onlyone1019/homebrew-tap):

```bash
brew tap onlyone1019/tap
brew trust onlyone1019/tap # Required on Homebrew 6+
brew install --cask onlyone1019/tap/lumaroute
```

Before replacing an older version manually, turn off System Proxy and TUN, quit LumaRoute, and replace the app in its original location. On relaunch, LumaRoute detects whether the background helper needs to sync—click **Complete Update** and confirm in the macOS authorization dialog. Packages bundle the Mihomo core, GEO data, and helper resources with no extra build tools required.

### Recent Highlights

- **0.3.2** automatically restores System Proxy after sleep or a network change. If the core is healthy, it keeps running along with any active TUN connection. Pausing cancels recovery.
- **0.3.1** updates Mihomo and the node decoder to v1.19.36, improves macOS process-path lookup after app self-updates, and fixes legacy Shadowsocks and Trojan link imports.
- **0.3.0** adds traffic history and daily usage alerts, node quality history and annotations, temporary routing rules, and a rule simulator. See the [Network Management Guide (zh-CN)](docs/guides/network-management.md).
- **0.2.3** adds on-demand checks for 16 services. Compare nodes and proxy chains without switching your active route.
- **0.2.1** updates Mihomo and the node decoder to v1.19.35 for more reliable UDP routing in TUN mode and better Hysteria2 link imports.
- **0.2.0** adds password-protected backups and improves recovery when a configuration change fails to save.
- **0.1.40**: Coordinates connection recovery after waking or switching networks, preserves settings when recovery is cancelled, and hardens background-service timeouts and log redaction.
- **0.1.39**: Optimized connection performance and long-running stability—defaults `tcp-concurrent`, `unified-delay`, lazy health checks (`max-failed-times: 2`), `default-nameserver`, `fake-ip-filter`, and non-rewriting `sniffer`; resets stale connections on sleep wake or real primary uplink/gateway switches; tunes `find-process-mode` (`strict` for System Proxy, `always` for TUN) with per-connection-ID caching & negative caching; hardens `MihomoAPI` with a dedicated proxy-free `URLSession` (`httpMaximumConnectionsPerHost = 32`), cancellable XPC timeouts, 64 KB log line cap, and 5 s SQLite `busy_timeout`.
- **0.1.38**: Stabilized Chain Map camera experience—persists pan/zoom state across List/Map and sidebar switches, stops automatic viewport jumps when live connections briefly drop to zero, keeps map scale steady when opening or closing the 300pt Connection Details inspector, and ensures responsive Canvas redraws while paused or idle.
- **0.1.37**: Added an offline **Chain Map** view to the Connections page (List / Chain Map toggle) powered by bundled Natural Earth 1:50m vector geography, zero-dependency offline `geoip.metadb` MMDB country lookup, global timezone-based origin detection with privacy-hiding & 24 preset cities, multi-hop relay/exit physical chain reconstruction, `O(N)` high-concurrency corridor bundling, and bidirectional Inspector sync; fully localized in English, Simplified Chinese, and Traditional Chinese.
- **0.1.36**: Replaced native blue-tinted segmented pickers across Proxies, Overview, Rules, Settings, and Subscriptions with a unified neutral tonal `LumaSegmentedControl`, reserving accent blue strictly for primary action buttons; includes jitter-free label sizing, smooth reduce-motion-aware transitions, keyboard arrow navigation, focus rings, inactive-window styling, and VoiceOver segmented semantics.
- **0.1.35**: Rebuilt the app icon as a crisp 1024×1024 macOS squircle vector icon with dimensional glass depth and replaced the menu bar bitmap cat with a pure CoreGraphics vector `L`-route template icon unified with the app brand; documented Homebrew Cask installation.
- **0.1.34**: Added full Traditional Chinese (`zh-Hant`) localization with automatic regional fallback (`zh-Hant-TW` / `zh-Hant-HK` / `zh-Hant-MO`) and in-app language picker support; wired localization parity checks (including `.stringsdict` plural format validation) into CI; fixed post-localization regression checks and refreshed bilingual intro videos.
- **0.1.33**: Added full bilingual macOS localization (English & Simplified Chinese) with in-app language switching in Settings → General, clean single-instance relaunch, proxy group expand/collapse flicker fix, responsive layout polish, and updated bilingual README & screenshots.
- **0.1.32**: Added single-level collapsible custom rule groups (folders) with tri-state toggles, group-level batch target updates, independent per-rule targets, private-`UTType` drag-and-drop organization, group search, and group integration in App Routing and Create Rule sheets.
- **0.1.31**: Identified LAN-shared client traffic as `局域网 (IP)` and skipped local PID scans; fixed Dark-to-System appearance sticking and optimized Settings dark-mode rendering; resolved core-switch rollback, atomic external backups, proxy filtering, and UI validation edge cases.
- **0.1.30**: Polished macOS HIG consistency across action pull-down menus (`LumaActionMenu`), masked LAN passwords, unified Rules header actions & destructive confirmations, inspector close buttons, sheet alignment, and added an automated UI HIG gate (`script/check_ui_hig.py`) wired into pre-commit.
- **0.1.29**: Decluttered the LAN sharing row and QR modal (removed raw Base64 text and merged controls) and tightened verbose UI copy across Settings, Rules, and Overview.
- **0.1.28**: Fixed LAN QR sheet segmented picker label wrapping and removed localized thousands separators from displayed proxy ports.
- **0.1.27**: Upgraded LAN sharing with `.local` Bonjour hostname toggle, one-click Shadowrocket / generic SOCKS5 (Karing, Stash, Loon, v2rayNG, NekoBox) / Surge / HTTP copy links, and native QR code import for iPhone and Android.
- **0.1.26**: Comprehensive UX polish across onboarding, single-click node switching, dynamic region filtering, searchable chain node pickers, streamlined Settings with immediate toggles and LAN IP copy, cleaner menu bar, quick rule presets with proxy fallback, connection pause, auto-summary diagnostics, auto-pause core updates, and custom backup export folder.
- **0.1.25**: Unified multi-subscription composition into a single visible group `主代理` with auto-fallback, auto-lowest-latency, and manual selection, plus streamlined proxy chain upstream options.
- **0.1.24**: Fixed DNS rule-set compatibility in single-group mode and ensured single-subscription refresh also refreshes HTTP node sources.
- **0.1.23**: Introduced simplified single-group multi-subscription composition.
- **0.1.22**: Added direct pasting of `socks5h://` and `socks5://` links as local nodes usable as chain landing exits.
- **0.1.8**: Integrated Sparkle in-app updates (manual check, signature verification, automatic install & restart). See [In-App Updates Guide (zh-CN)](docs/guides/app-updates.md).

> **Gatekeeper & Architecture Note:** Release builds are locally ad-hoc signed and **not notarized**. macOS may block first launch; after verifying the source, allow it in **System Settings → Privacy & Security**, or build from source below. The Intel build was cross-compiled and checked on Apple Silicon. It has yet to be tested on an Intel Mac. Full details in [v0.3.2 Release Notes](docs/releases/v0.3.2.md).

## Build from Source

### Prerequisites

- **Runtime**: macOS 14 or later (source build host must meet the required Xcode 27 OS requirement).
- **Full Xcode 27 toolchain** with **macOS 27.0, 27.2 or 27.3 SDK** (including SwiftUI macro plugins). All targets (`LumaRoute`, `LumaRouteCore`, `LumaRouteHelper`, `LumaRouteCLI`, and tests) compile in **Swift 6 language mode** while targeting macOS 14.0+.
- **Python 3** for fetching/verifying the pinned Mihomo core and orchestrating offline GEO data rebuilds.
- **Go 1.26.5 or later** for building the offline node-source decoder (`LumaRouteNodeSource`) and rebuilding GEO data. Prebuilt app users do not need Go.
- Internet access is needed on the first build to fetch Swift/Go dependencies, the pinned Mihomo core, and separately distributed GEO assets.

If Xcode is installed outside `/Applications/Xcode.app`, point `DEVELOPER_DIR` to it:

```sh
export DEVELOPER_DIR="/path/to/Xcode.app/Contents/Developer"
```

### Build Steps

```sh
git clone https://github.com/onlyone1019/LumaRoute.git
cd LumaRoute
./script/build_and_run.sh --build-only
```

The build script downloads and verifies pinned dependencies, prepares GEO data, builds the Release bundle, and applies local ad-hoc signing. (For private forks/mirrors, provide `GH_TOKEN` or local GEO assets; see [GEO Distribution Guide (zh-CN)](Resources/GeoData/README.md).) The resulting app bundle is at:

```text
dist/LumaRoute.app
```

Run `./script/build_and_run.sh` without `--build-only` to quit any running instance and launch the newly built app.

To build and package for Intel (`x86_64`) into an isolated build directory:

```sh
LUMAROUTE_ARCH=x86_64 ./script/build_and_run.sh --build-only
./script/package_release.sh dist/x86_64/LumaRoute.app
```

### Install & Background Service

1. Quit any running version of LumaRoute.
2. Move `dist/LumaRoute.app` to `/Applications/LumaRoute.app` and launch it from Applications.
3. To enable System Proxy or TUN, click **Enable Network Features** (or toggle System Proxy / TUN directly) and confirm in the **macOS administrator authorization dialog**. Your password is never given to the app, and LumaRoute automatically syncs and connects to the privileged helper without Terminal commands or app restarts.

**Choose the final installation path before installing the background service.** Do not edit files inside an installed `.app` bundle; replace the entire `.app` when updating.

<details>
  <summary>Advanced Build Options</summary>

Pin a specific supported macOS SDK (`27.0`, `27.2` or `27.3`):

```sh
LUMAROUTE_SDK="/path/to/MacOSX27.2.sdk" ./script/build_and_run.sh --build-only
```

Sign with your own Developer ID identity (selects signing identity only; does not perform notarization):

```sh
LUMAROUTE_SIGNING_IDENTITY='Developer ID Application: Your Identity' \
  ./script/build_and_run.sh --build-only
```

</details>

## Quick Start

1. **Import Subscriptions**: Open **Subscriptions → Add Subscription** to import a URL, paste a `socks5://` / `socks5h://` node link, import a local file, or drag-and-drop a config file. Each subscription can specify its own `User-Agent` and download route (Direct / System Proxy / LumaRoute). Click **Enable** to activate a single profile, or use **Compose** to combine 2–16 sources under `Main Proxy`.
2. **Select Nodes, Auto-Strategies, or Proxy Chains**: In **Proxies**, switch nodes, run latency tests, or change a group's strategy (Keep Subscription / Lowest Latency / Fallback). Create chained exits under **Proxies → Proxy Chains** (or inside the composition editor) and route to them via custom rules, app rules, rule subscriptions, or `Main Proxy`. See [Proxy Chains Guide (zh-CN)](docs/guides/proxy-chains.md).
3. **Enable Traffic Takeover**: Toggle **System Proxy** and/or **TUN Mode** from Overview, Network Settings, or the menu bar. Default ports are **19790** (mixed proxy) and **19791** (localhost-only controller API), configurable in **Settings → General**. Closing the main window keeps LumaRoute active in the menu bar; quitting stops its managed core and restores network settings owned by LumaRoute.
4. **Add Rule Subscriptions & Custom Rules**: In **Rules**, add optional [Loyalsoldier/clash-rules](https://github.com/Loyalsoldier/clash-rules) sets or custom rules. By default, rule subscriptions supplement your subscription's original rules without overwriting the upstream file:
   ```text
   Custom Rules → Priority Rule Subscriptions → Upstream Rules → Supplemental Rule Subscriptions → Upstream Fallback
   ```
   See [Rule Subscriptions Guide (zh-CN)](docs/guides/rule-subscriptions.md) and [Quick & App Routing Guide (zh-CN)](docs/guides/routing-tools.md).
5. **Inspect Connections, Logs & Backups**: Monitor or close live connections in **Connections**, filter/export redacted diagnostics in **Logs**, and manage backups, core/GEO updates, or app updates under **Settings → Updates & Backups**.

### Keyboard Shortcuts

| Shortcut | Action |
| --- | --- |
| `⌘N` | Add Subscription |
| `⌘⇧P` | Connect / Pause |
| `⌘D` | Open Dashboard from Menu Bar |
| `⌘T` | Run Latency Test from Menu Bar |
| `⌘Q` | Quit LumaRoute |

## FAQ

<details>
  <summary><strong>Do I need a paid Apple Developer certificate to build and use LumaRoute locally?</strong></summary>

No. Local builds use free ad-hoc signing for running the app and verifying the privileged helper identity. A Developer ID certificate and notarization are only needed for public Gatekeeper-trusted distribution.

</details>

<details>
  <summary><strong>Why does rebuilding require syncing the background service again?</strong></summary>

The background service keeps a root-owned snapshot of the app and verifies the exact build identity to prevent unauthorized processes from reusing root privileges. A new build produces a new identity, so you will be prompted to resync once via **Manage Service**. Moving an unmodified `.app` does not change its build identity.

</details>

<details>
  <summary><strong>Why did a subscription import succeed in another client but fail here?</strong></summary>

Check the error classification first, then configure the provider's expected `User-Agent` or download route in **More → Subscription Settings**. LumaRoute defaults to a Clash Meta-compatible `User-Agent` and always preserves your last working configuration on failure. See [Subscription Compatibility Guide (zh-CN)](docs/guides/subscription-client-compatibility.md).

</details>

<details>
  <summary><strong>Can LumaRoute coexist with Clash Verge or other proxy apps?</strong></summary>

Use different ports. **At every cold launch, even with Connect on Launch off, LumaRoute can forcibly terminate an eligible process holding the mixed port without asking.** This includes unrelated services running as your user. Unsaved work can be lost. System services, other users, and the controller port are excluded. The privileged helper only terminates elevated proxy cores with an explicitly verified identity. A replacement listener causes a startup error. If system proxies rely on that port, the helper saves a recovery record first. Without an authorized helper or a safe recovery path, LumaRoute leaves that listener running and reports the conflict.

While System Proxy is on, a helper child holds the macOS network preferences lock. Other apps may have to wait to change DNS, IP addresses or proxy settings. Turn System Proxy off before editing them. If the lock cannot be acquired, System Proxy stays off. Closing the window keeps the lease. Quitting releases it and restores settings still owned by LumaRoute. Other VPNs and TUN routes remain independent. After updating, sync the background service in Settings → Network.

Pending changes from other apps can take effect as soon as the lock is released. A running proxy guard can then take over again. To avoid queued changes, turn off the other client's system proxy and guard before switching. LumaRoute also checks for a specific stale local PAC write left by an exited Clash Verge process. See the [verification notes](docs/guides/proxy-exclusivity.md) for coverage and limits.

</details>

<details>
  <summary><strong>Where are configurations and credentials stored?</strong></summary>

In [0.2.0](docs/releases/v0.2.0.md), manual export defaults to a password-protected `.lumabackup` file. Keep the password safe. You can also export or restore an ordinary SQLite folder. Automatic backups stay local and retain the most recent ten snapshots. See the [storage guide](docs/guides/sqlite-storage.md) and [runtime recovery guide](docs/guides/runtime-recovery.md).

Application data lives in `~/Library/Application Support/LumaRoute/lumaroute.sqlite` (directory permissions `0700`, database `0600`). Note that file permissions do not encrypt the database contents. Regular SQLite backups include profiles, cached rules, strategies, and settings while excluding full subscription URLs and the controller secret; however, profile contents may still contain node credentials and should be treated as private data.

</details>

## Development & Verification

```sh
# Build Release bundle
./script/build_and_run.sh --build-only

# Run Swift unit tests with the pinned Xcode SDK
source script/build_environment.sh
swift test --build-system native --sdk "$SDKROOT"

# Run native CLI regression suite
BUILD_DIR="$(swift build --build-system native --configuration release --sdk "$SDKROOT" --triple "$(uname -m)-apple-macosx14.0" --show-bin-path)"
codesign --force --sign - "$BUILD_DIR/LumaRouteCLI"
"$BUILD_DIR/LumaRouteCLI" verify
```

Isolated native macOS GUI regressions (requires a logged-in macOS GUI session; no Accessibility permissions required; never touches real core, helper, or system network):

```sh
# Live connections table continuous refresh & page teardown regression
python3 script/check_connection_table.py
python3 script/check_connection_table.py --modes container --soak-seconds 180

# Logs page navigation, filtering, and AppKit table re-entrancy regression (2,000 synthetic logs)
python3 script/check_logs_page.py --output work/logs-page-gui
```

Additional documentation (Simplified Chinese):

| Document | Topic |
| --- | --- |
| [Service Authorization Guide](docs/guides/service-setup.md) | In-app administrator authorization and helper sync |
| [Rule Subscriptions Guide](docs/guides/rule-subscriptions.md) | Precedence, auto-updates, and isolated validation |
| [Subscription Options Guide](docs/guides/subscription-options.md) | Per-subscription `User-Agent` and error diagnostics |
| [Functional Verification](docs/archive/functional-verification.md) | Controlled core integration, takeover, and recovery |
| [Button & Crash Audit](docs/archive/button-audit-2026-10-14.md) | UI interactions, invalid inputs, and failure recovery |
| [Batch Latency Crash Fix](docs/archive/latency-crash-2026-10-14.md) | Reproduction and regression verification |
| [Requirements Status](docs/requirements.json) | Feature coverage and pending acceptance items |

<details>
  <summary>Project Layout</summary>

```text
Sources/
├── LumaRoute/         # SwiftUI views, AppKit menu bar, and app state
├── LumaRouteCore/     # Config composition, SQLite storage, core lifecycle, and APIs
├── LumaRouteHelper/   # Privileged background network service
└── LumaRouteCLI/      # Native regression and integration verification suites
Tests/                 # Swift XCTest & Python script test suites
docs/
├── guides/            # Feature and architecture guides
├── releases/          # Version release notes
├── images/            # App screenshots
└── archive/           # Historical audits, benchmarks, and verification logs
script/                # Build, packaging, resource pinning, and GUI/perf checks
tools/node-source/     # Standalone offline node-source decoder (Go, GPL-3.0-only)
Resources/             # Icons, third-party licenses, and pinned resource manifests
```

</details>

## License & Third-Party Notices

LumaRoute's own source code, documentation, and original assets are licensed under the [MIT License](LICENSE). Third-party components and data retain their respective licenses; see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) for complete notices and corresponding source obligations.

- **[Mihomo](https://github.com/MetaCubeX/mihomo)**: Proxy core (GPL-3.0), run as an isolated process; see [Mihomo-LICENSE](Resources/Licenses/Mihomo-LICENSE).
- **[Yams](https://github.com/jpsim/Yams)**: YAML parsing (MIT).
- **[Sparkle](https://github.com/sparkle-project/Sparkle)**: In-app updates.
- **[Loyalsoldier/clash-rules](https://github.com/Loyalsoldier/clash-rules)**: Optional online rule subscriptions.
- **[meta-rules-dat](https://github.com/MetaCubeX/meta-rules-dat)**: Bundled GEO databases; see [GeoData-NOTICE.md](Resources/Licenses/GeoData-NOTICE.md).

See [CONTRIBUTING.md](CONTRIBUTING.md) for contribution guidelines and [SECURITY.md](SECURITY.md) for security reporting.
