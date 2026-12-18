#!/bin/sh
# Прогон одной версии движка на Linux: run-linux.sh <talk-win> <папка данных> <наборы> <результаты>
# Модели в папке данных уже должны лежать: скачивания нет, Python не нужен.
set -eu
BIN=$1; DATA=$2; SETS=$3; OUT=$4
PORT=${PORT:-47901}
HERE=$(cd "$(dirname "$0")" && pwd)
for d in "$DATA"/*; do
    case "$(basename "$d")" in models) ;; *) rm -rf "$d" ;; esac
done
# Движок сам разбирает выгрузки Telegram из Загрузок: в замере чужие переписки не нужны.
echo '{"enabled":false,"seen":{}}' > "$DATA/chat-watch.json"
SIMPLE_TALK_DATA="$DATA" SIMPLE_TALK_PORT=$PORT "$BIN" serve > "$DATA/serve.log" 2>&1 &
PID=$!
trap 'kill $PID 2>/dev/null' EXIT
# Движок не поднялся (порт ещё занят прошлым прогоном) - сразу сказать, а не ждать вечно.
until [ -f "$DATA/api.json" ]; do
    kill -0 $PID 2>/dev/null || { echo "движок не запустился:"; tail -3 "$DATA/serve.log"; exit 1; }
    sleep 1
done
python3 "$HERE/abtest.py" run "$DATA" "$SETS" "$OUT" --pid $PID ${APPEND:+--append} ${MODELS:+--models "$MODELS"}
