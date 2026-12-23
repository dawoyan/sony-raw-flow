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
# pgrep may continue reporting a zombie. It has exited and cannot be killed;
# ignore it rather than treating it as a second running application.
live_rawflow_pids() {
    local ids status pid state
    if ids="$(/usr/bin/pgrep -x RawFlow 2>/dev/null)"; then :
    else
        status=$?
        [[ "$status" -eq 1 ]] && return 0
        return "$status"
    fi
    for pid in $ids; do
        if state="$(/bin/ps -o stat= -p "$pid" 2>/dev/null)"; then
            state="$(printf '%s' "$state" | tr -d '[:space:]')"
            [[ -z "$state" || "$state" == Z* ]] && continue
            printf '%s\n' "$pid"
        elif kill -0 "$pid" 2>/dev/null; then
            return 3
        fi
    done
}
if [[ "$mode" != "--build-only" ]]; then
    if ! pids="$(live_rawflow_pids)"; then
        printf 'Could not inspect running RawFlow processes. Try the launcher from your own Terminal.\n' >&2
        exit 1
    fi
    if [[ -n "$pids" ]]; then
        printf 'Closing the existing RawFlow process(es): %s\n' "$(echo "$pids" | tr '\n' ' ')"
        for pid in $pids; do kill -TERM "$pid" 2>/dev/null || true; done
        for _ in {1..30}; do
            pids="$(live_rawflow_pids)" || { printf 'Cannot inspect RawFlow processes.\n' >&2; exit 1; }
            [[ -z "$pids" ]] && break
            sleep 0.1
        done
        if [[ -n "$pids" ]]; then
            printf 'RawFlow did not exit; force-closing process(es): %s\n' "$(echo "$pids" | tr '\n' ' ')"
            for pid in $pids; do kill -KILL "$pid" 2>/dev/null || true; done
            for _ in {1..20}; do
                pids="$(live_rawflow_pids)" || { printf 'Cannot inspect RawFlow processes.\n' >&2; exit 1; }
                [[ -z "$pids" ]] && break
                sleep 0.1
            done
        fi
        if [[ -n "$pids" ]]; then
            printf 'Could not close RawFlow. Remaining process IDs: %s\n' "$(echo "$pids" | tr '\n' ' ')" >&2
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
