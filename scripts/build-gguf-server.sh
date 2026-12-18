#!/bin/zsh
# Сервер GGUF для Windows из готовых сборок ggml-org (релиз b11669, архивы win-x64: cpu, vulkan, cuda-12.4 и cudart
# к нему), сложенных руками в SRC. Вид архива узнаётся по содержимому. Из каждого берутся сервер (под именем
# gguf-server.exe), его библиотеки и лицензии; на выходе в OUT три архива и строки для Models.ggufServers.
set -eu
SRC=${SRC:-build/tools/gguf-src}
OUT=${OUT:-build/tools/gguf}
W=$(mktemp -d)
mkdir -p "$OUT"

kind_of() {
    local list
    list=$(unzip -l "$1")
    if echo "$list" | grep -q "ggml-cuda.dll"; then echo cuda
    elif echo "$list" | grep -q "ggml-vulkan.dll"; then echo vulkan
    elif echo "$list" | grep -q "cudart64"; then echo cudart
    else echo cpu
    fi
}

for z in "$SRC"/*.zip; do
    k=$(kind_of "$z")
    mkdir -p "$W/$k"
    unzip -q -o "$z" -d "$W/$k"
done
[ -d "$W/cudart" ] && [ -d "$W/cuda" ] && cp "$W/cudart"/*.dll "$W/cuda/"

for k in cpu vulkan cuda; do
    [ -d "$W/$k" ] || continue
    D=$W/pack-$k
    mkdir -p "$D"
    # Библиотеки других программ набора (квантование, тесты) серверу не нужны: из *-impl.dll остаётся только серверная.
    for f in "$W/$k"/*.dll; do
        case $(basename "$f") in
            *server-impl.dll) cp "$f" "$D/" ;;
            *-impl.dll) ;;
            *) cp "$f" "$D/" ;;
        esac
    done
    cp "$W/$k"/LICENSE* "$D/" 2>/dev/null || true
    for f in "$W/$k"/*-server.exe; do
        case $(basename "$f") in
            ggml-*) ;;
            *) cp "$f" "$D/gguf-server.exe" ;;
        esac
    done
    [ -f "$D/gguf-server.exe" ] || { echo "в архиве $k нет сервера" >&2; exit 1; }
    Z=$OUT/gguf-server-win-$k-x64.zip
    rm -f "$Z"
    (cd "$D" && zip -q -r -X "$Z" .)
    printf '        "%s": [ModelFile.tool("gguf/%s", %s, "%s")],\n' "$k" "$(basename "$Z")" "$(stat -f %z "$Z")" "$(shasum -a 256 "$Z" | cut -d' ' -f1)"
done
rm -rf "$W"
