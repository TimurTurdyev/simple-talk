#!/bin/sh
# Прогон одной версии движка на Маке: run-mac.sh <talk-win> <папка воркера> <папка данных> <наборы> <результаты>
# Записи каждый раз с нуля; окружение моделей (env), модели и ключ в папке данных остаются. MODELS=a,b - свои модели.
set -eu
BIN=$1; WORKER=$2; DATA=$3; SETS=$4; OUT=$5
PORT=${PORT:-47900}
HERE=$(cd "$(dirname "$0")" && pwd)
for d in "$DATA"/*; do
    case "$(basename "$d")" in env|models) ;; *) rm -rf "$d" ;; esac
done
# Движок сам разбирает выгрузки Telegram из Загрузок: в замере чужие переписки не нужны.
echo '{"enabled":false,"seen":{}}' > "$DATA/chat-watch.json"
SIMPLE_TALK_DATA="$DATA" SIMPLE_TALK_WORKER="$WORKER" SIMPLE_TALK_PORT=$PORT \
    "$BIN" serve > "$DATA/serve.log" 2>&1 &
PID=$!
trap 'kill $PID 2>/dev/null' EXIT
# Движок не поднялся (порт ещё занят прошлым прогоном) - сразу сказать, а не ждать вечно.
until [ -f "$DATA/api.json" ]; do
    kill -0 $PID 2>/dev/null || { echo "движок не запустился:"; tail -3 "$DATA/serve.log"; exit 1; }
    sleep 1
done
python3 - "$DATA" <<'PY'
import json, sys, time, urllib.request
a = json.load(open(sys.argv[1] + "/api.json"))
def call(m, p):
    r = urllib.request.Request(f"http://127.0.0.1:{a['port']}{p}", method=m, headers={"Authorization": "Bearer " + a["token"]})
    return json.load(urllib.request.urlopen(r, timeout=60))
if not call("GET", "/status")["ready"]:
    call("POST", "/setup")
    while (s := call("GET", "/setup"))["running"]:
        time.sleep(5)
    print("установка:", s["ready"], s.get("error"))
PY
python3 "$HERE/abtest.py" run "$DATA" "$SETS" "$OUT" --pid $PID ${APPEND:+--append} ${MODELS:+--models "$MODELS"}
