#!/bin/bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
configuration="${1:-release}"
case "$configuration" in
    debug|release) ;;
    *) echo "Usage: $0 [debug|release]" >&2; exit 2 ;;
esac
export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-$root/.build/module-cache}"
mkdir -p "$CLANG_MODULE_CACHE_PATH" "$root/dist"
swift build --disable-sandbox --configuration "$configuration"
binaries="$(swift build --disable-sandbox --configuration "$configuration" --show-bin-path)"
staging="$(mktemp -d "$root/dist/.app-staging.XXXXXX")"
trap 'rm -rf "$staging"' EXIT
app="$staging/MCP Studio.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
install -m 755 "$binaries/MCPStudio" "$app/Contents/MacOS/MCPStudio"
install -m 755 "$binaries/MCPDemo" "$app/Contents/MacOS/MCPDemo"
install -m 755 "$binaries/MCPRecorder" "$app/Contents/MacOS/MCPRecorder"
install -m 644 "$root/scripts/Info.plist" "$app/Contents/Info.plist"
# SwiftPM also checks the executable directory when resolving its resource bundle.
ditto "$binaries/MCPStudio_MCPCore.bundle" "$app/Contents/Resources/MCPStudio_MCPCore.bundle"
swift "$root/scripts/app-icon.swift" "$staging/MCPStudio.iconset"
iconutil -c icns "$staging/MCPStudio.iconset" -o "$app/Contents/Resources/MCPStudio.icns"
identity="${MCP_STUDIO_SIGNING_IDENTITY:--}"
codesign --force --sign "$identity" "$app/Contents/MacOS/MCPDemo"
codesign --force --sign "$identity" "$app/Contents/MacOS/MCPRecorder"
codesign --force --sign "$identity" "$app"
codesign --verify --deep --strict "$app"
destination="$root/dist/MCP Studio.app"
if [[ -e "$destination" ]]; then mv "$destination" "$staging/previous.app"; fi
if ! mv "$app" "$destination"; then
    if [[ -e "$staging/previous.app" ]]; then mv "$staging/previous.app" "$destination"; fi
    exit 1
fi
echo "App: $destination"
