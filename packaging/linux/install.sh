#!/bin/sh
# Simple Talk в меню программ этого пользователя. Папку программы после этого не переносить: значок ведёт сюда.
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
SHARE=${XDG_DATA_HOME:-$HOME/.local/share}
mkdir -p "$SHARE/applications" "$SHARE/icons/hicolor/256x256/apps"
cp "$HERE/simple-talk.png" "$SHARE/icons/hicolor/256x256/apps/simple-talk.png"
cat > "$SHARE/applications/simple-talk.desktop" <<EOF
[Desktop Entry]
Type=Application
Name=Simple Talk
Comment=Расшифровка разговоров на этом компьютере
Exec="$HERE/bin/simple-talk"
Icon=simple-talk
Terminal=false
Categories=Office;AudioVideo;
EOF
command -v update-desktop-database >/dev/null && update-desktop-database "$SHARE/applications" 2>/dev/null || true
echo "Simple Talk добавлен в меню программ"
