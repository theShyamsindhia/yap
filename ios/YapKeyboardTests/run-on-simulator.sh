#!/bin/zsh
# Runs YapKeyboardHostedLayoutTests: Yap Keyboard's real controller, laid out the way
# the keyboard's host lays it out, on an iOS Simulator.
#
#   ios/YapKeyboardTests/run-on-simulator.sh <derived-data> [<simulator-udid>]
#
# <derived-data> is the -derivedDataPath of a Debug build of the Yap scheme for the
# simulator, which is where YapCore comes from:
#
#   xcodebuild -project ios/Yap.xcodeproj -scheme Yap -configuration Debug \
#     -destination 'generic/platform=iOS Simulator' -derivedDataPath <derived-data> \
#     CODE_SIGNING_ALLOWED=NO build
#
# The simulator must be booted. Without a udid, the booted one is used.
#
# The keyboard's own sources are compiled here, next to the tests, into one test bundle.
# They are in no Xcode test target: `YapCoreTests` imports YapCore, and the keyboard's
# sources name some of their types as YapCore names its own.
set -euo pipefail

if (( $# < 1 )); then
  sed -n '2,13p' "$0" | sed 's/^# \{0,1\}//'
  exit 64
fi

ios="${0:A:h:h}"
products="${1:A}/Build/Products/Debug-iphonesimulator"
udid="${2:-booted}"

# The sources of the YapKeyboard target, as `project.pbxproj` lists them.
sources=(
  Shared/YapTheme.swift
  Shared/YapKeyboardView.swift
  Shared/Keyboard/YapKeyboardFeedback.swift
  Shared/Keyboard/YapKeyboardSurfacePalette.swift
  Shared/Keyboard/YapKeycapRenderer.swift
  Shared/Keyboard/YapKeyDeckSurfaceView.swift
  Shared/Keyboard/YapCalloutOverlayView.swift
  Shared/Keyboard/YapUITextCheckerAdapter.swift
  Shared/Keyboard/YapKeyboardTypingSession.swift
  Shared/Keyboard/YapKeyboardSurfaceController.swift
  YapKeyboard/KeyboardViewController.swift
)

if [[ ! -f "$products/YapCore.o" || ! -d "$products/YapCore.swiftmodule" ]]; then
  print -u2 "No YapCore in $products. Build the Yap scheme for the simulator first:"
  sed -n '8,10p' "$0" | sed 's/^# \{0,1\}//' >&2
  exit 66
fi

sdk="$(xcrun --sdk iphonesimulator --show-sdk-path)"
platform="$(xcrun --sdk iphonesimulator --show-sdk-platform-path)"
work="$(mktemp -d "${TMPDIR:-/tmp}/yap-keyboard-hosted-XXXXXX")"
trap 'rm -rf "$work"' EXIT

bundle="$work/YapKeyboardTests.xctest"
mkdir -p "$bundle" "$work/home"
cat > "$bundle/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>YapKeyboardTests</string>
<key>CFBundleIdentifier</key><string>com.yap-dictate.ios.keyboard-tests</string>
<key>CFBundleName</key><string>YapKeyboardTests</string>
<key>CFBundlePackageType</key><string>BNDL</string>
<key>CFBundleVersion</key><string>1</string>
</dict></plist>
PLIST

xcrun --sdk iphonesimulator swiftc \
  -swift-version 5 -target "$(uname -m)-apple-ios17.0-simulator" -sdk "$sdk" \
  -parse-as-library -module-name YapKeyboardTests -Onone \
  -I "$products" \
  -F "$platform/Developer/Library/Frameworks" -I "$platform/Developer/usr/lib" \
  -L "$platform/Developer/usr/lib" \
  -Xlinker -rpath -Xlinker "$platform/Developer/Library/Frameworks" \
  -Xlinker -rpath -Xlinker "$platform/Developer/usr/lib" \
  -emit-library -o "$bundle/YapKeyboardTests" \
  "$ios/YapKeyboardTests/YapKeyboardHostedLayoutTests.swift" \
  "${sources[@]/#/$ios/}" \
  "$products/YapCore.o"
codesign --force --sign - "$bundle" 2>/dev/null

# The shared store falls back to the home folder's Application Support where there is no
# App Group. Its home is a folder of this run's own, so nothing is left on the simulator.
SIMCTL_CHILD_CFFIXED_USER_HOME="$work/home" \
  xcrun simctl spawn "$udid" "$platform/Developer/Library/Xcode/Agents/xctest" "$bundle"
