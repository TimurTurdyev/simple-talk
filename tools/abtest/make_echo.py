"""Звонки с эхом: в канал микрофона подмешан собеседник из колонок (задержка устройства, отражения комнаты,
маленькие колонки без низов), как созвон без наушников. Делается из набора calls, эталон тот же.
uv run --with numpy python make_echo.py <наборы с calls> <куда>"""
import json
import subprocess
import sys
from pathlib import Path

import numpy as np

RATE = 16000
src, out = Path(sys.argv[1]) / "calls", Path(sys.argv[2]) / "echo"
out.mkdir(parents=True, exist_ok=True)
rng = np.random.default_rng(11)


def load(path):
    raw = subprocess.run(["ffmpeg", "-v", "error", "-i", str(path), "-f", "s16le", "-ac", "2", "-ar", str(RATE), "-"],
                         capture_output=True, check=True).stdout
    return np.frombuffer(raw, dtype=np.int16).reshape(-1, 2).T.astype(np.float64) / 32768


def save(path, left, right):
    pcm = np.clip(np.round(np.stack([left, right], axis=1) * 32768), -32768, 32767).astype(np.int16)
    subprocess.run(["ffmpeg", "-v", "error", "-y", "-f", "s16le", "-ac", "2", "-ar", str(RATE), "-i", "-", str(path)],
                   input=pcm.tobytes(), check=True)


def room(rt60, delay):
    """Импульсная характеристика: прямой звук после задержки, ранние отражения, хвост с затуханием 60 дБ за rt60."""
    n = int(RATE * (delay + rt60))
    d = int(RATE * delay)
    h = np.zeros(n)
    h[d] = 1.0
    for _ in range(6):
        h[d + int(RATE * rng.uniform(0.002, 0.025))] += rng.uniform(-0.5, 0.5)
    t = np.arange(n - d) / RATE
    h[d:] += rng.normal(0, 0.05, n - d) * np.exp(-6.9 * t / rt60)
    return h / np.sqrt(np.sum(h ** 2))


def speaker_room(x, h):
    """Колонка ноутбука (низы ниже 250 Гц срезаны, громкое чуть ограничено) и комната - свёрткой в частотах."""
    n = 1 << int(np.ceil(np.log2(len(x) + len(h))))
    f = np.fft.rfftfreq(n, 1 / RATE)
    hp = f / np.sqrt(f ** 2 + 250.0 ** 2)
    y = np.fft.irfft(np.fft.rfft(x, n) * np.fft.rfft(h, n) * hp, n)[:len(x)]
    return np.tanh(3 * y) / 3


def rms(x):
    return np.sqrt(np.mean(x ** 2)) + 1e-12


for f in sorted(src.glob("*.wav")):
    near, far = load(f)
    delay, rt60, level = rng.uniform(0.01, 0.06), rng.uniform(0.2, 0.5), rng.uniform(-20, -8)
    echo = speaker_room(far, room(rt60, delay))
    echo *= 10 ** (level / 20) * rms(far) / rms(echo)
    save(out / f.name, near + echo, far)
    ref = json.loads(f.with_suffix(".json").read_text())
    ref["echo"] = {"delay_s": round(delay, 3), "rt60_s": round(rt60, 2), "level_db": round(level, 1)}
    (out / f.with_suffix(".json").name).write_text(json.dumps(ref, ensure_ascii=False, indent=1))
    print(f.name, ref["echo"])
