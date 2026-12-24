#!/bin/bash
# Development install: macOS 27 only treats a status item as the app's own when
# the app is in /Applications, so menu bar hiding cannot be tested from a build
# folder or `swift run`. Builds the app, signs it with the Developer ID (which
# keeps the existing Accessibility grant) and replaces /Applications/Portside.app.
# Keep a release copy elsewhere first. Usage: scripts/install-app.sh [--no-launch]
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
target=/Applications/Portside.app
launch=true
[ "${1:-}" = "--no-launch" ] && launch=false

identity="$(security find-identity -v -p codesigning | grep 'Developer ID Application:' | head -1 | sed -E 's/.*"([^"]+)".*/\1/')"
[ -n "$identity" ] || { echo "install-app: no Developer ID Application identity" >&2; exit 1; }

"$root/scripts/build-app.sh"
staged="$(mktemp -d)/Portside.app"
ditto "$root/build/Portside.app" "$staged"
codesign --force --options runtime --timestamp=none --sign "$identity" "$staged/Contents/Frameworks/"*.dylib
codesign --force --options runtime --timestamp=none --sign "$identity" --entitlements "$root/Portside.entitlements" "$staged"
codesign --verify --deep --strict "$staged"

pkill -x portside || true
for _ in 1 2 3 4 5 6 7 8 9 10; do pgrep -x portside >/dev/null || break; sleep 0.5; done
rm -rf "$target"
ditto "$staged" "$target"
rm -rf "$(dirname "$staged")"
stamp() { /usr/libexec/PlistBuddy -c "Print :$1" "$target/Contents/Info.plist" 2>/dev/null || echo "?"; }
echo "Installed $target $(shasum -a 256 "$target/Contents/MacOS/portside" | cut -c1-16)"
echo "Build: $(stamp CFBundleShortVersionString) dev, $(stamp PortsideBuildBranch) $(stamp PortsideBuildCommit) (dirty: $(stamp PortsideBuildDirty)), built $(stamp PortsideBuildDate)"
if $launch; then
    # A plain `open` hands the app this shell's environment. Run by a coding
    # agent, that marks Portside as the agent's own process, and the agent's
    # app kills it when the turn ends.
    env -i HOME="$HOME" USER="$USER" LOGNAME="${LOGNAME:-$USER}" SHELL="${SHELL:-/bin/zsh}" \
        PATH=/usr/bin:/bin:/usr/sbin:/sbin /usr/bin/open "$target"
    for _ in $(seq 1 20); do pgrep -x portside >/dev/null && break; sleep 0.5; done
    if pgrep -x portside >/dev/null; then
        echo "Running: pid $(pgrep -x portside | head -1)"
    else
        echo "install-app: Portside did not start" >&2
        exit 1
    fi
fi
