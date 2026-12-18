#!/bin/sh
# Сборка для Linux: build/simple-talk - окно bin/simple-talk с Qt рядом и движок в bin/engine;
# рядом build/simple-talk-<версия>-linux-x64.tar.gz. Нужны Swift, Qt 6.8+ (QT_DIR=<Qt>/gcc_64), cmake, ninja, g++,
# patchelf. ffmpeg программа берёт из системы.
set -eu
QT=${QT_DIR:?"укажите QT_DIR=<папка Qt>/gcc_64"}
cd "$(dirname "$0")/.."
ROOT=$(pwd)
sh scripts/sqlite.sh
sh scripts/onnxruntime.sh
VERSION=$(sed -n 's/^public let version = "\(.*\)"/\1/p' Sources/TalkAPI/Protocol.swift)

# Swift вшит в движок: в системе его нет.
swift build -c release --product talk-win --static-swift-stdlib
BIN=$(swift build -c release --show-bin-path)

OUT="$ROOT/build/simple-talk"
rm -rf "$OUT"
mkdir -p "$OUT/bin/engine" "$OUT/licenses"

# Окно: cmake --install кладёт рядом библиотеки, плагины и QML из Qt (условие LGPL - отдельными файлами).
cmake -S qt -B build/qt-linux -G Ninja -DCMAKE_BUILD_TYPE=Release -DCMAKE_PREFIX_PATH="$QT" -DCMAKE_INSTALL_PREFIX="$OUT" >/dev/null
cmake --build build/qt-linux
cmake --install build/qt-linux >/dev/null
mv "$OUT/bin/SimpleTalkWindow" "$OUT/bin/simple-talk"

cp "$BIN/talk-win" "$OUT/bin/engine/simple-talk-engine"
cp -P vendor/onnxruntime/lib/libonnxruntime.so* "$OUT/bin/engine/"
patchelf --set-rpath '$ORIGIN' "$OUT/bin/engine/simple-talk-engine"
cp -R web "$OUT/bin/engine/web"

cp LICENSE "$OUT/LICENSE.txt"
cp NOTICE "$OUT/NOTICE.txt"
cp packaging/licenses/* "$OUT/licenses/"
cp vendor/onnxruntime/LICENSE "$OUT/licenses/onnxruntime-LICENSE.txt"
cp vendor/onnxruntime/ThirdPartyNotices.txt "$OUT/licenses/onnxruntime-ThirdPartyNotices.txt"
cp .build/checkouts/swift-crypto/LICENSE.txt "$OUT/licenses/swift-crypto-LICENSE.txt"
cp .build/checkouts/swift-crypto/NOTICE.txt "$OUT/licenses/swift-crypto-NOTICE.txt"
cp packaging/Fonts/OFL.txt "$OUT/licenses/PT-Serif-OFL.txt"
cp packaging/linux/fluentui-system-icons-LICENSE.txt "$OUT/licenses/"
cp qt/res/simple-talk.png "$OUT/simple-talk.png"
cp packaging/linux/install.sh "$OUT/install.sh"
chmod +x "$OUT/install.sh"

tar -czf "build/simple-talk-$VERSION-linux-x64.tar.gz" -C build simple-talk
echo "built build/simple-talk-$VERSION-linux-x64.tar.gz ($(du -m "build/simple-talk-$VERSION-linux-x64.tar.gz" | cut -f1) MB)"
