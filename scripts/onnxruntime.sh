#!/bin/sh
# Качает ONNX Runtime для сборки движка (Мак, Linux): заголовки в Sources/COnnxRuntime/include,
# библиотека в vendor/onnxruntime/lib. Версия и суммы закреплены.
set -eu
cd "$(dirname "$0")/.."
V=1.23.2
case "$(uname -s)-$(uname -m)" in
    Darwin-arm64) NAME=onnxruntime-osx-arm64-$V; SHA=b4d513ab2b26f088c66891dbbc1408166708773d7cc4163de7bdca0e9bbb7856 ;;
    Linux-x86_64) NAME=onnxruntime-linux-x64-$V; SHA=1fa4dcaef22f6f7d5cd81b28c2800414350c10116f5fdd46a2160082551c5f9b ;;
    *) echo "нет сборки ONNX Runtime для $(uname -s)-$(uname -m)" >&2; exit 1 ;;
esac
[ -f vendor/onnxruntime/VERSION ] && [ "$(cat vendor/onnxruntime/VERSION)" = "$NAME" ] && [ -f vendor/onnxruntime/ThirdPartyNotices.txt ] && { echo "ONNX Runtime $V на месте"; exit 0; }
TMP=$(mktemp -d)
curl -sfL -o "$TMP/ort.tgz" "https://github.com/microsoft/onnxruntime/releases/download/v$V/$NAME.tgz"
echo "$SHA  $TMP/ort.tgz" | shasum -a 256 -c - >/dev/null
tar -xzf "$TMP/ort.tgz" -C "$TMP"
rm -rf vendor/onnxruntime && mkdir -p vendor/onnxruntime Sources/COnnxRuntime/include
cp -R "$TMP/$NAME/lib" vendor/onnxruntime/
cp "$TMP/$NAME/include/"*.h Sources/COnnxRuntime/include/
cp "$TMP/$NAME/LICENSE" "$TMP/$NAME/ThirdPartyNotices.txt" vendor/onnxruntime/
echo "$NAME" > vendor/onnxruntime/VERSION
rm -rf "$TMP"
echo "ONNX Runtime $V на месте"
