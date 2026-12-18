"""Наборы для сравнения версий из открытых телефонных фраз (data/bench-calls с эталоном):
длинная запись одной дорожкой и звонки в два канала с известным порядком реплик.
python make_sets.py <папка bench-calls> <куда>"""
import json
import random
import subprocess
import sys
from array import array
from pathlib import Path

RATE = 16000
src, out = Path(sys.argv[1]), Path(sys.argv[2])
refs = json.loads((src / "ref.json").read_text())
rnd = random.Random(7)


def load(name):
    raw = subprocess.run(["ffmpeg", "-v", "error", "-i", str(src / name), "-f", "s16le", "-ac", "1", "-ar", str(RATE), "-"],
                         capture_output=True, check=True).stdout
    return array("h", raw)


def noise(n, db):
    amp = 32768 * 10 ** (db / 20)
    return [rnd.gauss(0, amp) for _ in range(n)]


def put(track, at, pcm, gain_db):
    g = 10 ** (gain_db / 20)
    start = int(at * RATE)
    if len(track) < start + len(pcm):
        track.extend([0.0] * (start + len(pcm) - len(track)))
    for i, v in enumerate(pcm):
        track[start + i] += v * g


def save(path, channels):
    n = max(len(c) for c in channels)
    data = array("h")
    for i in range(n):
        for c in channels:
            v = c[i] if i < len(c) else 0.0
            data.append(max(-32768, min(32767, int(v))))
    subprocess.run(["ffmpeg", "-v", "error", "-y", "-f", "s16le", "-ac", str(len(channels)), "-ar", str(RATE), "-i", "-", str(path)],
                   input=data.tobytes(), check=True)


# Длинная запись: 120 фраз подряд с паузами 0.6-1.6 с, как монолог или диктофон.
(out / "long").mkdir(parents=True, exist_ok=True)
track, at, turns = [], 0.5, []
for r in refs[:120]:
    pcm = load(r["file"])
    put(track, at, pcm, 0)
    turns.append({"start": round(at, 2), "end": round(at + len(pcm) / RATE, 2), "text": r["ref"]})
    at += len(pcm) / RATE + rnd.uniform(0.6, 1.6)
track = [v + w for v, w in zip(track + [0.0] * (int(at * RATE) - len(track)), noise(int(at * RATE), -70))]
save(out / "long" / "long-monologue.wav", [track])
(out / "long" / "long-monologue.json").write_text(json.dumps({"turns": turns}, ensure_ascii=False, indent=1))

# Звонки в два канала: левый - я (тише на 8 дБ, полка -90 дБ), правый - собеседник (полка -78 дБ), как у записей
# Simple Record. Реплики чередуются, иногда налезают друг на друга.
(out / "calls").mkdir(parents=True, exist_ok=True)
pool = refs[120:200]
for d in range(10):
    left, right, turns = [], [], []
    at, who = 0.3, rnd.choice(["я", "собеседник"])
    for k in range(8):
        r = pool[d * 8 + k]
        pcm = load(r["file"])
        put(left if who == "я" else right, at, pcm, -8 if who == "я" else 0)
        turns.append({"speaker": who, "start": round(at, 2), "end": round(at + len(pcm) / RATE, 2), "text": r["ref"]})
        gap = -0.3 if rnd.random() < 0.25 else rnd.uniform(0.2, 0.8)
        at += len(pcm) / RATE + gap
        who = "собеседник" if who == "я" else "я"
    n = int((at + 0.5) * RATE)
    left = [v + w for v, w in zip(left + [0.0] * (n - len(left)), noise(n, -90))]
    right = [v + w for v, w in zip(right + [0.0] * (n - len(right)), noise(n, -78))]
    name = f"2026-01-{d + 10:02d}_10-00-00_out_+7000000{d:04d}"
    save(out / "calls" / f"{name}.wav", [left, right])
    (out / "calls" / f"{name}.json").write_text(json.dumps({"turns": turns}, ensure_ascii=False, indent=1))
# Быстрые звонки, как в жизни: одна сторона говорит две-три фразы подряд с паузами меньше секунды, другая вставляет
# реплику в одну из этих пауз. Так склеивались реплики в звонке Борису: кусок одной стороны вставал целиком раньше.
(out / "fast").mkdir(parents=True, exist_ok=True)
pool = refs[120:200]
k = 0
for d in range(10):
    left, right, turns = [], [], []
    at, who = 0.3, rnd.choice(["я", "собеседник"])
    for block in range(3):
        other = "собеседник" if who == "я" else "я"
        run = []
        for i in range(rnd.choice([2, 3])):
            r = pool[k % len(pool)]
            k += 1
            pcm = load(r["file"])
            put(left if who == "я" else right, at, pcm, -8 if who == "я" else 0)
            turns.append({"speaker": who, "start": round(at, 2), "end": round(at + len(pcm) / RATE, 2), "text": r["ref"]})
            run.append(at + len(pcm) / RATE)
            at += len(pcm) / RATE + rnd.uniform(0.35, 0.8)
        # Вставка другой стороны - в паузе после первой фразы серии, налезая на следующую.
        r = pool[k % len(pool)]
        k += 1
        pcm = load(r["file"])
        ins = run[0] + 0.1
        put(left if other == "я" else right, ins, pcm, -8 if other == "я" else 0)
        turns.append({"speaker": other, "start": round(ins, 2), "end": round(ins + len(pcm) / RATE, 2), "text": r["ref"]})
        at = max(at, ins + len(pcm) / RATE + 0.3)
        who = other
    turns.sort(key=lambda t: t["start"])
    n = int((at + 1.0) * RATE)
    left = [v + w for v, w in zip(left + [0.0] * (n - len(left)), noise(n, -90))]
    right = [v + w for v, w in zip(right + [0.0] * (n - len(right)), noise(n, -78))]
    name = f"2026-02-{d + 10:02d}_10-00-00_in_+7000001{d:04d}"
    save(out / "fast" / f"{name}.wav", [left, right])
    (out / "fast" / f"{name}.json").write_text(json.dumps({"turns": turns}, ensure_ascii=False, indent=1))
print("ok")
