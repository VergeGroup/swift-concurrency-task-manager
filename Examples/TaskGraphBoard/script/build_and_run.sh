#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."
name=TaskGraphBoard
identifier=org.vergegroup.TaskGraphBoard
bundle="$PWD/dist/$name.app"
binary="$bundle/Contents/MacOS/$name"

# Only relaunch an instance from this example's bundle.
pkill -f "^$binary( |$)" >/dev/null 2>&1 || true
swift build --product "$name"
mkdir -p "$bundle/Contents/MacOS"
install -m 755 "$(swift build --show-bin-path)/$name" "$binary"
cat > "$bundle/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>$name</string>
  <key>CFBundleIdentifier</key><string>$identifier</string>
  <key>CFBundleName</key><string>$name</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSPrincipalClass</key><string>NSApplication</string>
</dict>
</plist>
PLIST

case "${1:-run}" in
  run) /usr/bin/open -n "$bundle" ;;
  --verify)
    /usr/bin/open -n "$bundle"
    sleep 1
    pgrep -x "$name" >/dev/null ;;
  --debug) lldb -- "$binary" ;;
  --logs)
    /usr/bin/open -n "$bundle"
    /usr/bin/log stream --info --style compact --predicate "process == '$name'" ;;
  --telemetry)
    /usr/bin/open -n "$bundle"
    /usr/bin/log stream --info --style compact --predicate "subsystem == '$identifier'" ;;
  *)
    echo "usage: $0 [run|--verify|--debug|--logs|--telemetry]" >&2
    exit 2 ;;
esac
