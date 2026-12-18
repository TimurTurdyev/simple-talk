#!/bin/sh
# Выпуск: собирает .app и кладёт в build/release zip, его sha256 и latest.json для страницы скачивания.
# BASE_URL - где будут лежать файлы, NOTES - что нового, строки через "|".
# APP - куда собрать .app, если из build/SimpleTalk.app сейчас запущено приложение.
set -eu
cd "$(dirname "$0")/.."

export APP=${APP:-build/SimpleTalk.app}
scripts/build-app.sh
VERSION=$(sed -n 's/^public let version = "\(.*\)"/\1/p' Sources/TalkAPI/Protocol.swift)
BUILD=$(sh scripts/build-number.sh)
BASE_URL=${BASE_URL:-https://simple-talk.ru/dl/simple-talk}
OUT=build/release
ZIP="SimpleTalk-$VERSION.zip"

rm -rf "$OUT"
mkdir -p "$OUT"
# ditto сохраняет подпись, права и расширенные атрибуты внутри .app; обычный zip их ломает.
ditto -c -k --keepParent "$APP" "$OUT/$ZIP"
SHA=$(shasum -a 256 "$OUT/$ZIP" | cut -d' ' -f1)
SIZE=$(stat -f %z "$OUT/$ZIP")
echo "$SHA  $ZIP" > "$OUT/$ZIP.sha256"

NOTES=${NOTES:-}
python3 - "$OUT/latest.json" "$VERSION" "$BUILD" "$BASE_URL/$ZIP" "$SHA" "$SIZE" "$NOTES" <<'PY'
import json, sys
out, version, build, url, sha, size, notes = sys.argv[1:]
# Даты выпуска в манифесте нет: страница её не показывает, а приложению она не нужна.
json.dump({"version": version, "build": int(build), "url": url,
           "sha256": sha, "size": int(size), "min_macos": "15.0",
           "notes": [n.strip() for n in notes.split("|") if n.strip()]},
          open(out, "w"), ensure_ascii=False, indent=2)
PY
ls -la "$OUT"
