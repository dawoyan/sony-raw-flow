#!/bin/bash
# Double-click this file in Finder to build and open the current local source.
set -euo pipefail
cd "$(dirname "$0")"
project_dir="$PWD"
build_root="$project_dir/.build/runner"
output_app="$build_root/RawFlow.app"
mode="${1:-}"
if [[ -n "$mode" && "$mode" != "--build-only" ]]; then
    printf 'Usage: %s [--build-only]\n' "$0" >&2
    exit 2
fi
if [[ "$mode" != "--build-only" ]]; then
    if pids="$(/usr/bin/pgrep -x RawFlow 2>/dev/null)"; then
        printf 'Closing the existing RawFlow process(es): %s\n' "$(echo "$pids" | tr '\n' ' ')"
        if ! /usr/bin/pkill -TERM -x RawFlow; then
            printf 'Could not close the existing RawFlow process. Open Activity Monitor, search for RawFlow, and quit it.\n' >&2
            exit 1
        fi
        for _ in {1..30}; do
            if ! /usr/bin/pgrep -x RawFlow >/dev/null 2>&1; then break; fi
            sleep 0.1
        done
        if /usr/bin/pgrep -x RawFlow >/dev/null 2>&1; then
            printf 'RawFlow is still shutting down. If it has unsaved edits, save them; otherwise force quit it in Activity Monitor and retry.\n' >&2
            printf 'Remaining process IDs: %s\n' "$(/usr/bin/pgrep -x RawFlow | tr '\n' ' ')" >&2
            exit 1
        fi
    else
        status=$?
        if [[ "$status" -ne 1 ]]; then
            printf 'Could not inspect running processes (pgrep exit %s). Open Activity Monitor and quit RawFlow, then retry.\n' "$status" >&2
            exit 1
        fi
    fi
fi
printf 'Building RawFlow from %s\n' "$project_dir"
swift build --disable-sandbox --product RawFlow
binary="$project_dir/.build/debug/RawFlow"
if [[ ! -x "$binary" ]]; then
    printf 'Build completed without the expected executable: %s\n' "$binary" >&2
    exit 1
fi
revision="unknown"
if command -v git >/dev/null 2>&1 && git rev-parse --verify HEAD >/dev/null 2>&1; then
    revision="$(git rev-parse --short=12 HEAD)"
    if [[ -n "$(git status --porcelain -- Package.swift Sources Packages Resources RawFlow.entitlements ':(exclude)**/.build' 2>/dev/null)" ]]; then
        revision="${revision}-modified"
    fi
fi
mkdir -p "$build_root"
stage="$(mktemp -d "$build_root/.stage.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
app="$stage/RawFlow.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$binary" "$app/Contents/MacOS/RawFlow"
cp "$project_dir/Resources/RawFlow.icns" "$app/Contents/Resources/RawFlow.icns"
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>RawFlow</string>
<key>CFBundleIdentifier</key><string>com.rawflow.app</string>
<key>CFBundleName</key><string>RawFlow</string>
<key>CFBundleDisplayName</key><string>RawFlow</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleIconFile</key><string>RawFlow</string>
<key>CFBundleShortVersionString</key><string>0.1.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>RawFlowBuildRevision</key><string>$revision</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
/usr/bin/codesign --force --sign - --entitlements "$project_dir/RawFlow.entitlements" "$app"
/usr/bin/codesign --verify --strict "$app"
# Only replace the launcher's own generated bundle, never the existing project app.
if [[ -e "$output_app" ]]; then
    /bin/rm -rf "$output_app"
fi
/bin/mv "$app" "$output_app"
printf '\nBuilt %s\nSource revision: %s\n' "$output_app" "$revision"
if [[ "$mode" != "--build-only" ]]; then
    /usr/bin/open "$output_app"
    printf 'Launch request sent to macOS. You can close this Terminal window.\n'
fi
