#!/bin/sh
# Качает исходник SQLite для сборки на Linux: как scripts/sqlite.ps1 для Windows, нужен FTS5 той же версии.
set -e
VERSION=3500400
SHA=1d3049dd0f830a025a53105fc79fd2ab9431aea99e137809d064d8ee8356b032
DST="$(cd "$(dirname "$0")/.." && pwd)/Sources/CSQLite"
[ -f "$DST/sqlite3.c" ] && { echo "SQLite уже на месте"; exit 0; }
TMP=$(mktemp -d)
curl -sSfLo "$TMP/sqlite.zip" "https://www.sqlite.org/2025/sqlite-amalgamation-$VERSION.zip"
echo "$SHA  $TMP/sqlite.zip" | sha256sum -c - >/dev/null
unzip -q "$TMP/sqlite.zip" -d "$TMP"
cp "$TMP/sqlite-amalgamation-$VERSION/sqlite3.c" "$DST/"
cp "$TMP/sqlite-amalgamation-$VERSION/sqlite3.h" "$DST/include/"
rm -rf "$TMP"
echo "SQLite $VERSION на месте"
