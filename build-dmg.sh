#!/bin/bash
# Builds a universal Overtop.app and packages it as dist/Overtop.dmg.
set -euo pipefail
cd "$(dirname "$0")"
UNIVERSAL=1 ./build.sh

rm -rf dist
mkdir -p dist/dmg
cp -R build/Overtop.app dist/dmg/
ln -s /Applications dist/dmg/Applications
hdiutil create -volname "Overtop" -srcfolder dist/dmg -ov -format UDZO dist/Overtop.dmg
echo "Created dist/Overtop.dmg"
