#!/usr/bin/env bash
set -euo pipefail
MODE="${1:-run}"
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"
source "$ROOT_DIR/script/build_environment.sh"
APP_NAME="LumaRoute"
BUNDLE_ID="app.lumaroute.desktop"
APP_BUNDLE="$ROOT_DIR/dist/LumaRoute.app"
ARCH="${LUMAROUTE_ARCH:-$(uname -m)}"
case "$ARCH" in arm64|x86_64) ;; *) echo "不支持的构建架构：$ARCH" >&2; exit 1;; esac
if [ -n "${LUMAROUTE_ARCH:-}" ]; then APP_BUNDLE="$ROOT_DIR/dist/$ARCH/LumaRoute.app"; fi
if [ "$MODE" != "--build-only" ]; then
  if pgrep -x "$APP_NAME" >/dev/null; then
    pkill -TERM -u "$(id -u)" -x "$APP_NAME" >/dev/null 2>&1 || true
    for i in $(seq 1 40); do
      if ! pgrep -x "$APP_NAME" >/dev/null; then break; fi
      sleep 0.1
    done
    if pgrep -x "$APP_NAME" >/dev/null; then
      echo "LumaRoute has not finished restoring networking; build cancelled." >&2
      exit 1
    fi
  fi
fi
python3 script/fetch_core.py
python3 script/fetch_geodata.py
BUILD_CONFIGURATION="${LUMAROUTE_BUILD_CONFIGURATION:-release}"
if [ "$MODE" = "--debug" ]; then BUILD_CONFIGURATION=debug; fi
BUILD_ARGS=(--build-system native --configuration "$BUILD_CONFIGURATION" --sdk "$SDK_PATH" --triple "$ARCH-apple-macosx14.0")
SCRATCH_DIR="$ROOT_DIR/.build"
if [ -n "${LUMAROUTE_ARCH:-}" ]; then
  SCRATCH_DIR="$ROOT_DIR/.build/$ARCH"
  BUILD_ARGS+=(--scratch-path "$SCRATCH_DIR")
fi
if [ "${LUMAROUTE_LOCAL_DIAGNOSTICS:-0}" = 1 ]; then
  BUILD_ARGS+=(-Xswiftc -DLUMAROUTE_LOCAL_DIAGNOSTICS)
fi
swift build "${BUILD_ARGS[@]}"
BUILD_DIR="$(swift build "${BUILD_ARGS[@]}" --show-bin-path)"
python3 script/verify_macos_sdk.py "$BUILD_DIR/LumaRoute" "$BUILD_DIR/LumaRouteHelper" "$BUILD_DIR/LumaRouteCLI"
for product in LumaRoute LumaRouteHelper; do
  [ "$(/usr/bin/lipo -archs "$BUILD_DIR/$product")" = "$ARCH" ] || { echo "构建产物架构不匹配：$product" >&2; exit 1; }
done
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources/Licenses" "$APP_BUNDLE/Contents/Library/LaunchServices" "$APP_BUNDLE/Contents/Library/LaunchDaemons"
SPARKLE_ROOT="$SCRATCH_DIR/artifacts/sparkle/Sparkle"
SPARKLE_FRAMEWORK="$SPARKLE_ROOT/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework"
mkdir -p "$APP_BUNDLE/Contents/Frameworks"
rm -rf "$APP_BUNDLE/Contents/Frameworks/Sparkle.framework"
/usr/bin/ditto "$SPARKLE_FRAMEWORK" "$APP_BUNDLE/Contents/Frameworks/Sparkle.framework"
install -m 644 "$SPARKLE_ROOT/LICENSE" "$APP_BUNDLE/Contents/Resources/Licenses/Sparkle-LICENSE"
/bin/bash "$ROOT_DIR/script/build_app_icon.sh" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
cp "$BUILD_DIR/LumaRoute" "$APP_BUNDLE/Contents/MacOS/LumaRoute"
GO_ARCH=arm64
if [ "$ARCH" = x86_64 ]; then GO_ARCH=amd64; fi
(
  cd tools/node-source
  CGO_ENABLED=0 GOOS=darwin GOARCH="$GO_ARCH" go build -mod=readonly -trimpath -ldflags="-s -w" \
    -o "$APP_BUNDLE/Contents/MacOS/LumaRouteNodeSource" .
)
[ "$(/usr/bin/lipo -archs "$APP_BUNDLE/Contents/MacOS/LumaRouteNodeSource")" = "$ARCH" ] || { echo "节点源解码器架构不匹配" >&2; exit 1; }
cp "$BUILD_DIR/LumaRouteHelper" "$APP_BUNDLE/Contents/Library/LaunchServices/LumaRouteHelper"
cp "Resources/Core/mihomo-$ARCH" "$APP_BUNDLE/Contents/Resources/mihomo"
install -m 644 Resources/Licenses/* "$APP_BUNDLE/Contents/Resources/Licenses/"
cp Resources/MenuBar/LumaRoute-menu-icon*.png "$APP_BUNDLE/Contents/Resources/"
# Existing output bundles may still contain historical menu bar icons.
rm -f "$APP_BUNDLE/Contents/Resources/ClashX-menu-icon@2x.png" "$APP_BUNDLE/Contents/Resources/LumaRoute-menu-cat.png" "$APP_BUNDLE/Contents/Resources/LumaRoute-menu-cat@2x.png"
cp LICENSE THIRD_PARTY_NOTICES.md "$APP_BUNDLE/Contents/Resources/Licenses/"
cp script/install_local_service.sh script/install-local-service.command script/install-local-network-service.command script/uninstall-local-service.command "$APP_BUNDLE/Contents/Resources/"
chmod +x "$APP_BUNDLE/Contents/Resources/"*.command
install -m 644 "$SCRATCH_DIR/checkouts/Yams/LICENSE" "$APP_BUNDLE/Contents/Resources/Licenses/Yams-LICENSE"
mkdir -p "$APP_BUNDLE/Contents/Resources/GeoData"
cp Resources/GeoData/geoip.metadb Resources/GeoData/GeoIP.dat Resources/GeoData/GeoSite.dat Resources/GeoData/GeoSite-policy.json Resources/GeoData/release.json "$APP_BUNDLE/Contents/Resources/GeoData/"
rm -rf "$APP_BUNDLE/Contents/Resources/LumaRoute_LumaRouteCore.bundle" "$APP_BUNDLE/Contents/Resources/en.lproj" "$APP_BUNDLE/Contents/Resources/zh-Hans.lproj" "$APP_BUNDLE/Contents/Resources/zh-Hant.lproj"
/usr/bin/ditto "$BUILD_DIR/LumaRoute_LumaRouteCore.bundle" "$APP_BUNDLE/Contents/Resources/LumaRoute_LumaRouteCore.bundle"
/usr/bin/ditto "$ROOT_DIR/Sources/LumaRouteCore/Resources/en.lproj" "$APP_BUNDLE/Contents/Resources/en.lproj"
/usr/bin/ditto "$ROOT_DIR/Sources/LumaRouteCore/Resources/zh-Hans.lproj" "$APP_BUNDLE/Contents/Resources/zh-Hans.lproj"
/usr/bin/ditto "$ROOT_DIR/Sources/LumaRouteCore/Resources/zh-Hant.lproj" "$APP_BUNDLE/Contents/Resources/zh-Hant.lproj"
cat > "$APP_BUNDLE/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>LumaRoute</string>
<key>CFBundleIdentifier</key><string>app.lumaroute.desktop</string>
<key>CFBundleName</key><string>LumaRoute</string>
<key>CFBundleDisplayName</key><string>LumaRoute</string>
<key>CFBundleDevelopmentRegion</key><string>en</string>
<key>CFBundleLocalizations</key><array><string>en</string><string>zh-Hans</string><string>zh-Hant</string></array>
<key>CFBundleIconFile</key><string>AppIcon.icns</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.2.3</string>
<key>CFBundleVersion</key><string>74</string>
<key>NSHumanReadableCopyright</key><string>Copyright © 2026 onlyone1019</string>
<key>LSUIElement</key><false/>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSPrincipalClass</key><string>NSApplication</string>
<key>NSHighResolutionCapable</key><true/>
<key>UTExportedTypeDeclarations</key>
<array>
  <dict>
    <key>UTTypeIdentifier</key><string>app.lumaroute.custom-rule-id</string>
    <key>UTTypeDescription</key><string>LumaRoute Custom Rule</string>
    <key>UTTypeConformsTo</key><array><string>public.data</string></array>
  </dict>
</array>
</dict></plist>
PLIST
python3 - "$APP_BUNDLE/Contents/Info.plist" "$ROOT_DIR/Resources/Core/release.json" "$ROOT_DIR/Resources/Sparkle/public-key.txt" "$ARCH" <<'PY'
import json, os, plistlib, re, sys
from pathlib import Path
path = Path(sys.argv[1])
version = json.loads(Path(sys.argv[2]).read_text())["version"]
if not isinstance(version, str) or not re.fullmatch(r"v[0-9]+\.[0-9]+\.[0-9]+", version):
    raise SystemExit("Invalid bundled core version")
info = plistlib.loads(path.read_bytes())
info["LumaRouteCoreVersion"] = version
if os.environ.get("LUMAROUTE_LOCAL_DIAGNOSTICS") == "1":
    info["LumaRouteLocalDiagnostics"] = True
import base64
key = Path(sys.argv[3]).read_text().strip()
if len(base64.b64decode(key, validate=True)) != 32:
    raise SystemExit("Invalid Sparkle public key")
info["SUPublicEDKey"] = key
info["SUFeedURL"] = "https://github.com/onlyone1019/LumaRoute/releases/latest/download/appcast-" + sys.argv[4] + ".xml"
info["SUEnableAutomaticChecks"] = False
info["SUAllowsAutomaticUpdates"] = False
info["SUAutomaticallyUpdate"] = False
info["SUEnableSystemProfiling"] = False
info["SURequireSignedFeed"] = True
info["SUVerifyUpdateBeforeExtraction"] = True
path.write_bytes(plistlib.dumps(info))
PY
cat > "$APP_BUNDLE/Contents/Library/LaunchDaemons/app.lumaroute.helper.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>Label</key><string>app.lumaroute.helper</string>
<key>UserName</key><string>root</string>
<key>BundleProgram</key><string>Contents/Library/LaunchServices/LumaRouteHelper</string>
<key>MachServices</key><dict><key>app.lumaroute.helper</key><true/></dict>
<key>AssociatedBundleIdentifiers</key><array><string>app.lumaroute.desktop</string></array>
<key>RunAtLoad</key><true/>
<key>KeepAlive</key><true/>
</dict></plist>
PLIST
chmod +x "$APP_BUNDLE/Contents/MacOS/LumaRoute" "$APP_BUNDLE/Contents/Library/LaunchServices/LumaRouteHelper" "$APP_BUNDLE/Contents/Resources/mihomo"
IDENTITY="${LUMAROUTE_SIGNING_IDENTITY:--}"
if [ "$IDENTITY" != '-' ]; then
  # Re-sign nested Sparkle executables from the inside out for distribution.
  SPARKLE_VERSION="$APP_BUNDLE/Contents/Frameworks/Sparkle.framework/Versions/B"
  for nested in XPCServices/Downloader.xpc XPCServices/Installer.xpc Updater.app Autoupdate; do
    /usr/bin/codesign --force --options runtime --sign "$IDENTITY" "$SPARKLE_VERSION/$nested"
  done
  /usr/bin/codesign --force --options runtime --sign "$IDENTITY" "$APP_BUNDLE/Contents/Frameworks/Sparkle.framework"
fi
/usr/bin/codesign --force --sign "$IDENTITY" --identifier app.lumaroute.core "$APP_BUNDLE/Contents/Resources/mihomo"
/usr/bin/codesign --force --options runtime --sign "$IDENTITY" --identifier app.lumaroute.node-source "$APP_BUNDLE/Contents/MacOS/LumaRouteNodeSource"
/usr/bin/codesign --force --sign "$IDENTITY" --identifier app.lumaroute.helper "$APP_BUNDLE/Contents/Library/LaunchServices/LumaRouteHelper"
/usr/bin/codesign --force --sign "$IDENTITY" --identifier "$BUNDLE_ID" "$APP_BUNDLE"
/usr/bin/codesign --verify --deep --strict "$APP_BUNDLE"
python3 script/verify_linked_libraries.py \
  "$APP_BUNDLE/Contents/MacOS/LumaRoute" \
  "$APP_BUNDLE/Contents/MacOS/LumaRouteNodeSource" \
  "$APP_BUNDLE/Contents/Resources/mihomo" \
  "$APP_BUNDLE/Contents/Library/LaunchServices/LumaRouteHelper"
# Reusing the output directory leaves its old modification date intact.
# Launch Services uses the bundle date to decide whether to refresh metadata.
touch "$APP_BUNDLE"
case "$MODE" in
  --build-only) echo "$APP_BUNDLE";;
  run) /usr/bin/open -n "$APP_BUNDLE";;
  --verify) /usr/bin/open -n "$APP_BUNDLE"; sleep 2; pgrep -x "$APP_NAME" >/dev/null;;
  --debug) lldb -- "$APP_BUNDLE/Contents/MacOS/LumaRoute";;
  --logs) /usr/bin/open -n "$APP_BUNDLE"; /usr/bin/log stream --info --style compact --predicate 'process == "LumaRoute"';;
  --telemetry) /usr/bin/open -n "$APP_BUNDLE"; /usr/bin/log stream --info --style compact --predicate 'subsystem == "app.lumaroute.desktop"';;
  *) echo "usage: $0 [run|--build-only|--verify|--debug|--logs|--telemetry]" >&2; exit 2;;
esac

