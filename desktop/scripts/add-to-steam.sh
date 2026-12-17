#!/usr/bin/env bash
set -euo pipefail

# PrismPlay Steam Deck Gaming Mode Setup Helper
# Registers hardware VA-API + controller flags when adding PrismPlay as a Non-Steam Game.

FLATPAK_ID="com.spencershulem.PrismPlay"
APPIMAGE_PATH="${1:-$HOME/Applications/PrismPlay.AppImage}"

if command -v flatpak >/dev/null 2>&1 && flatpak info "$FLATPAK_ID" >/dev/null 2>&1; then
  echo "Detected Flatpak installation ($FLATPAK_ID)."
  TARGET="flatpak"
  ARGS="run $FLATPAK_ID --fullscreen --steam-deck"
else
  echo "Using AppImage path: $APPIMAGE_PATH"
  TARGET="$APPIMAGE_PATH"
  ARGS="--fullscreen --steam-deck --enable-features=VaapiVideoDecodeLinuxGL,VaapiVideoDecoder,Vulkan,UseOzonePlatform --ozone-platform-hint=auto"
fi

cat <<EOF

To add PrismPlay to Steam Deck Gaming Mode:
1. Switch to Desktop Mode -> open Steam -> "Add a Game" -> "Add a Non-Steam Game".
2. Target: $TARGET
3. Launch Options:
   $ARGS
4. Set Controller Layout to "Gamepad with Mouse Trackpad" so both SteamOS chords and native XInput work seamlessly.

EOF
