#!/bin/bash
# Compiles Overtop.app into ./build with the Xcode Command Line Tools.
# Most people should double-click "Install Overtop.command" instead.
set -euo pipefail
cd "$(dirname "$0")"

# Use Apple's tools only, and a local temp folder, whatever the shell profile sets.
export PATH="/usr/bin:/bin:/usr/sbin:/sbin"
unset SDKROOT CONDA_PREFIX CC CXX LD LDFLAGS CFLAGS 2>/dev/null || true

APP="build/Overtop.app"
rm -rf build
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" build/tmp
export TMPDIR="$PWD/build/tmp"

SDK="$(xcrun --sdk macosx --show-sdk-path)"
# UNIVERSAL=1 builds for both Apple silicon and Intel Macs.
if [ "${UNIVERSAL:-0}" = "1" ]; then ARCHS="arm64 x86_64"; else ARCHS="$(uname -m)"; fi

BINS=()
for ARCH in $ARCHS; do
  echo "Compiling for $ARCH (first build can take a few minutes)..."
  xcrun swiftc \
    -O -swift-version 5 -parse-as-library \
    -sdk "$SDK" -target "$ARCH-apple-macos13.0" \
    -module-cache-path "$PWD/build/ModuleCache" \
    -framework AppKit -framework ScreenCaptureKit -framework CoreMedia \
    -framework CoreVideo -framework ApplicationServices -framework Carbon \
    -framework ServiceManagement \
    Sources/*.swift \
    -o "build/Overtop-$ARCH"
  BINS+=("build/Overtop-$ARCH")
done
lipo -create "${BINS[@]}" -output "$APP/Contents/MacOS/Overtop"

cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
codesign --force --sign - --identifier com.calkang.overtop "$APP"
echo "Built $APP"
