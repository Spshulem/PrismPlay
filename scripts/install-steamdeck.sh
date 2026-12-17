#!/usr/bin/env bash
set -euo pipefail

# One-Command Steam Deck & Linux Installer for PrismPlay
INSTALL_DIR="${PRISM_INSTALL_DIR:-$HOME/Applications}"
APPIMAGE_PATH="$INSTALL_DIR/PrismPlay.AppImage"
DESKTOP_DIR="$HOME/.local/share/applications"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

mkdir -p "$INSTALL_DIR" "$DESKTOP_DIR"

echo "Fetching latest PrismPlay Linux/Steam Deck AppImage from GitHub Releases..."
ASSET_URL="$(curl -fsSL https://api.github.com/repos/Spshulem/PrismPlay/releases/latest \
  | grep -Eo 'https://[^"]+PrismPlay-[^"]+x86_64\.AppImage' \
  | head -n 1 || true)"

if [ -z "$ASSET_URL" ]; then
  echo "Could not auto-detect .AppImage URL from latest release. Check https://github.com/Spshulem/PrismPlay/releases" >&2
  exit 1
fi

echo "Downloading: $ASSET_URL"
curl -fL "$ASSET_URL" -o "$APPIMAGE_PATH"
chmod +x "$APPIMAGE_PATH"

ICON_DIR="$HOME/.local/share/icons/hicolor/512x512/apps"
ICON_PATH="$ICON_DIR/prismplay.png"
mkdir -p "$ICON_DIR" "$DESKTOP_DIR"
if [ -f "$SCRIPT_DIR/../docs/assets/icon.png" ]; then
    cp -f "$SCRIPT_DIR/../docs/assets/icon.png" "$ICON_PATH"
else
    curl -fsSL "https://raw.githubusercontent.com/Spshulem/PrismPlay/main/docs/assets/icon.png" -o "$ICON_PATH" || true
fi

if [ -d "$HOME/.local/share/Steam/userdata" ] && [ -f "$ICON_PATH" ]; then
    for grid_dir in "$HOME"/.local/share/Steam/userdata/*/config/grid; do
        [ -d "$(dirname "$grid_dir")" ] || continue
        mkdir -p "$grid_dir"
        cp -f "$ICON_PATH" "$grid_dir/prismplay_icon.png"
    done
fi

cat > "$DESKTOP_DIR/prismplay.desktop" <<EOF
[Desktop Entry]
Name=PrismPlay
Comment=Unified Cloud & Remote Game Streaming Client (5K / 120Hz / HDR10)
Exec="$APPIMAGE_PATH" --fullscreen --steam-deck --enable-features=VaapiVideoDecodeLinuxGL,VaapiVideoDecoder,Vulkan,UseOzonePlatform --ozone-platform-hint=auto %U
Icon=prismplay
Terminal=false
Type=Application
Categories=Game;Network;
StartupNotify=true
EOF

echo "Installed AppImage to $APPIMAGE_PATH and desktop entry to $DESKTOP_DIR/prismplay.desktop"

if command -v steamos-add-to-steam >/dev/null 2>&1; then
  steamos-add-to-steam "$DESKTOP_DIR/prismplay.desktop" || true
  echo "Registered PrismPlay with SteamOS Gaming Mode!"
elif [ -x "$SCRIPT_DIR/../desktop/scripts/add-to-steam.sh" ]; then
  "$SCRIPT_DIR/../desktop/scripts/add-to-steam.sh" "$APPIMAGE_PATH"
fi
