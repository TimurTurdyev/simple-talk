#!/bin/zsh
# Программы для звука и установщик компонентов, которые приложение качает само при первом запуске:
# урезанные ffmpeg и ffprobe (LGPL: без GPL-частей и сети, только звук) с LAME для MP3 и официальный uv.
# Собирает под arm64 и x86_64 в OUT (по умолчанию build/tools) вместе с лицензиями
# и печатает строки для Models.tools. Исходники - в build/tools-src, суммы архивов сверяются.
set -eu
cd "$(dirname "$0")/.."

FFMPEG=9.0.2
FFMPEG_SHA=8c3850283eb25fa026482078a04051e0be17347b09ef81a0849bec15a96e002e
LAME=3.100
LAME_SHA=ddfe36cab873794038ae2c1210557ad34857a4b6bdc515785d1da9e175b1da1e
UV=0.9.17
OUT=${OUT:-build/tools}
SRC=$PWD/build/tools-src
mkdir -p "$SRC" "$OUT/licenses"

fetch() {  # fetch <url> <file> <sha256>
    [ -f "$SRC/$2" ] || curl -fsSL -o "$SRC/$2" "$1"
    echo "$3  $SRC/$2" | shasum -a 256 -c --status || { echo "сумма не сошлась: $2" >&2; exit 1; }
}
fetch "https://ffmpeg.org/releases/ffmpeg-$FFMPEG.tar.xz" "ffmpeg-$FFMPEG.tar.xz" $FFMPEG_SHA
fetch "https://downloads.sourceforge.net/project/lame/lame/$LAME/lame-$LAME.tar.gz" "lame-$LAME.tar.gz" $LAME_SHA

for ARCH in arm64 x86_64; do
    W=$PWD/build/tools-$ARCH
    P=$W/prefix
    rm -rf "$W" && mkdir -p "$W" "$P" "$OUT/$ARCH"
    CF="-arch $ARCH -mmacosx-version-min=15.0 -O2"
    HOST=$([ $ARCH = arm64 ] && echo aarch64-apple-darwin || echo x86_64-apple-darwin)

    (cd "$W" && tar xzf "$SRC/lame-$LAME.tar.gz")
    (cd "$W/lame-$LAME"
        # В LAME 3.100 лишний символ в списке экспорта ломает сборку на macOS.
        sed -i '' '/lame_init_old/d' include/libmp3lame.sym
        ./configure --host=$HOST --prefix="$P" --disable-shared --enable-static --disable-frontend --disable-decoder \
            --disable-dependency-tracking CFLAGS="$CF" LDFLAGS="-arch $ARCH" > "$W/lame.log" 2>&1 \
            && make -j8 >> "$W/lame.log" 2>&1 && make install >> "$W/lame.log" 2>&1) || { tail -20 "$W/lame.log"; exit 1; }

    (cd "$W" && tar xJf "$SRC/ffmpeg-$FFMPEG.tar.xz")
    CROSS=()
    [ $ARCH = x86_64 ] && CROSS=(--enable-cross-compile --target-os=darwin --arch=x86_64 --disable-x86asm)
    (cd "$W/ffmpeg-$FFMPEG"
        ./configure "${CROSS[@]}" --prefix="$P" --cc="clang -arch $ARCH" --extra-cflags="$CF -I$P/include" \
            --extra-ldflags="-arch $ARCH -mmacosx-version-min=15.0 -L$P/lib" \
            --disable-everything --disable-autodetect --disable-network --disable-doc --disable-debug --disable-ffplay --enable-small \
            --enable-ffmpeg --enable-ffprobe --enable-libmp3lame \
            --enable-protocol=file,pipe \
            --enable-demuxer=mov,matroska,ogg,wav,w64,mp3,flac,aac,amr,caf,aiff,avi,pcm_f32le,pcm_s16le \
            '--enable-decoder=aac,aac_latm,alac,mp3,mp3float,*pus,vorbis,flac,amrnb,amrwb,wmav1,wmav2,adpcm_ms,adpcm_ima_wav,adpcm_ima_qt,pcm_s16le,pcm_s16be,pcm_s24le,pcm_s24be,pcm_s32le,pcm_f32le,pcm_f64le,pcm_u8,pcm_alaw,pcm_mulaw' \
            --enable-encoder=alac,aac,libmp3lame,pcm_s16le,pcm_f32le \
            --enable-muxer=ipod,mp4,mov,mp3,wav,pcm_s16le,pcm_f32le,adts,null \
            '--enable-parser=aac,aac_latm,mpegaudio,*pus,vorbis,flac' \
            --enable-bsf=aac_adtstoasc \
            --enable-filter=aresample,aformat,anull,amerge,apad,pan,concat,atrim,asetpts,volume,channelsplit,amix,highpass,lowpass,anullsrc \
            > "$W/ffmpeg.log" 2>&1 \
            && make -j8 >> "$W/ffmpeg.log" 2>&1) || { tail -30 "$W/ffmpeg.log"; exit 1; }
    for T in ffmpeg ffprobe; do
        cp "$W/ffmpeg-$FFMPEG/$T" "$OUT/$ARCH/$T"
        strip "$OUT/$ARCH/$T"
        # После strip подпись слетает, а без неё Apple Silicon программу не запустит.
        codesign --force --sign - "$OUT/$ARCH/$T"
    done

    UVT=uv-$([ $ARCH = arm64 ] && echo aarch64 || echo x86_64)-apple-darwin
    UVURL="https://github.com/astral-sh/uv/releases/download/$UV/$UVT.tar.gz"
    [ -f "$SRC/$UVT.tar.gz" ] || curl -fsSL -o "$SRC/$UVT.tar.gz" "$UVURL"
    [ -f "$SRC/$UVT.tar.gz.sha256" ] || curl -fsSL -o "$SRC/$UVT.tar.gz.sha256" "$UVURL.sha256"
    (cd "$SRC" && shasum -a 256 -c "$UVT.tar.gz.sha256" --status) || { echo "сумма не сошлась: $UVT" >&2; exit 1; }
    (cd "$W" && tar xzf "$SRC/$UVT.tar.gz" && cp "$UVT/uv" "$OUT/$ARCH/uv")
done

cp "$W/ffmpeg-$FFMPEG/COPYING.LGPLv2.1" "$OUT/licenses/FFmpeg-LGPL-2.1.txt"
cp "$W/lame-$LAME/COPYING" "$OUT/licenses/LAME-LGPL.txt"
curl -fsSL -o "$OUT/licenses/uv-LICENSE-MIT.txt" "https://raw.githubusercontent.com/astral-sh/uv/$UV/LICENSE-MIT"
cat > "$OUT/licenses/README.txt" <<NOTE
Программы для звука: FFmpeg $FFMPEG (LGPL 2.1) с LAME $LAME (LGPL), собраны из исходников без изменений кода,
без GPL-частей. Исходники: https://ffmpeg.org/releases/ffmpeg-$FFMPEG.tar.xz и
https://downloads.sourceforge.net/project/lame/lame/$LAME/lame-$LAME.tar.gz, рецепт сборки - scripts/build-tools.sh.
Установщик компонентов: uv $UV (MIT или Apache-2.0), https://github.com/astral-sh/uv.
NOTE

echo "Строки для Models.tools:"
for ARCH in arm64 x86_64; do
    for T in ffmpeg ffprobe uv; do
        F="$OUT/$ARCH/$T"
        echo "        ModelFile.tool(\"$ARCH/$T\", $(stat -f %z "$F"), \"$(shasum -a 256 "$F" | cut -d' ' -f1)\"),"
    done
done
