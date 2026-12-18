#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:-/tmp}/mpf-app-check.XXXXXX")
trap 'rm -rf "$work"' EXIT
target="$(uname -m)-apple-macosx13.0"
xcrun swiftc -target "$target" -swift-version 6 -strict-concurrency=complete -default-isolation MainActor -parse-as-library \
  PowerFlow/{ApplicationActivity,SystemInsights}.swift Tests/ApplicationActivityTests/main.swift -o "$work/check"
if [[ "${1:-}" == "--quit-fixture" ]]; then
  bundle="$work/QuitTest.app"
  identifier="local.mpf.QuitTest.$(uuidgen)"
  mkdir -p "$bundle/Contents/MacOS"
  cat > "$bundle/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$identifier</string>
<key>CFBundleExecutable</key><string>QuitTest</string>
<key>CFBundleName</key><string>QuitTest</string>
<key>CFBundlePackageType</key><string>APPL</string>
</dict></plist>
PLIST
  cat > "$work/fixture.swift" <<'SWIFT'
import AppKit
let app = NSApplication.shared
app.setActivationPolicy(.regular)
DispatchQueue.main.asyncAfter(deadline: .now() + 15) { NSApplication.shared.terminate(nil) }
app.run()
SWIFT
  xcrun swiftc -target "$target" "$work/fixture.swift" -o "$bundle/Contents/MacOS/QuitTest"
  codesign -s - --force "$bundle"
  "$work/check" "$bundle" "$identifier"
else
  "$work/check"
fi
