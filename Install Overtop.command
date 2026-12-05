#!/bin/bash
# Overtop setup wizard: double-click to build and install Overtop.
cd "$(dirname "$0")" || exit 1
export PATH="/usr/bin:/bin:/usr/sbin:/sbin"
export TMPDIR="$(getconf DARWIN_USER_TEMP_DIR)"

LOG="$HOME/Library/Logs/Overtop-install.log"
mkdir -p "$HOME/Library/Logs"
TITLE="Overtop Setup"

dialog() {  # $1 message, $2 buttons, $3 default button
  osascript -e "display dialog \"$1\" with title \"$TITLE\" buttons {$2} default button \"$3\" with icon note" >/dev/null 2>&1
}

dialog "This will build Overtop on this Mac and install it in your Applications folder.\n\nIt takes 1 to 5 minutes the first time." '"Cancel","Install"' "Install" || exit 0

# 1. Command Line Tools
if ! xcode-select -p >/dev/null 2>&1 || ! xcrun --find swiftc >/dev/null 2>&1; then
  xcode-select --install >/dev/null 2>&1
  dialog "Apple's Command Line Tools are needed to build Overtop.\n\nA separate installer window has opened. Finish it, then double-click Install Overtop again." '"OK"' "OK"
  exit 1
fi

# 2. Build, with a progress indicator in this window
chmod +x build.sh
echo "Building Overtop. Full log: $LOG"
./build.sh >"$LOG" 2>&1 &
PID=$!
SECS=0
while kill -0 "$PID" 2>/dev/null; do
  printf "\r  working... %ds " "$SECS"
  sleep 1; SECS=$((SECS + 1))
  if [ "$SECS" -ge 900 ]; then
    kill "$PID" 2>/dev/null
    echo "Timed out after 15 minutes" >>"$LOG"
    break
  fi
done
wait "$PID"; STATUS=$?
echo

if [ "$STATUS" -ne 0 ] || [ ! -d build/Overtop.app ]; then
  open -e "$LOG"
  dialog "The build did not finish. The log has opened in TextEdit.\n\nCopy its contents to Claude to get a fix." '"OK"' "OK"
  exit 1
fi

# 3. Install
pkill -x Overtop 2>/dev/null; sleep 1
rm -rf /Applications/Overtop.app
if ! cp -R build/Overtop.app /Applications/ 2>>"$LOG"; then
  mkdir -p "$HOME/Applications"
  rm -rf "$HOME/Applications/Overtop.app"
  cp -R build/Overtop.app "$HOME/Applications/"
  DEST="$HOME/Applications/Overtop.app"
else
  DEST="/Applications/Overtop.app"
fi
xattr -dr com.apple.quarantine "$DEST" 2>/dev/null
echo "Installed to $DEST"

# 4. Permissions
open "$DEST"
sleep 2
dialog "Overtop is installed. Look for the pin icon in your menu bar.\n\nNext: turn on Overtop under Screen & System Audio Recording (System Settings will open), then quit Overtop from its menu and open it again.\n\nShortcut: Control + Option + P pins the front window." '"Open Settings"' "Open Settings"
open "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
echo "Done. You can close this window."
