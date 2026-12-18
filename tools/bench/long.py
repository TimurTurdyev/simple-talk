"""Сколько слов теряет нарезка на длинной записи: эталонные фразы склеиваются в один звонок с паузами.

uv run python long.py <путь к talk.py> [normal|tight] [модель] [diarize]
Нарезка и склейка берутся из указанного воркера, так что старую и новую версию можно сравнить на одних данных.
"""

import importlib.util
import json
import os
import re
import sys
import time
from pathlib import Path

import jiwer
import numpy as np
from num2words import num2words

DATA = Path(os.environ.get("BENCH_CALLS", Path(__file__).resolve().parents[3] / "data" / "bench-calls"))
RATE = 16000


def norm(text):
    text = text.lower().replace("ё", "е")
    text = re.sub(r"\d+", lambda m: " " + num2words(int(m.group()), lang="ru") + " ", text)
    # В эталоне слова через дефис слитно ("какойто"): дефис между буквами убираем, а не меняем на пробел.
    text = re.sub(r"(?<=\w)-(?=\w)", "", text)
    text = re.sub(r"[^\w\s]", " ", text)
    return text.split()


def build(talk, refs, layout):
    """Фразы подряд с паузами 0.3-2 с (normal) или 0.05-0.4 с (tight), половина пауз - тихий шум -50 дБ."""
    rng = np.random.default_rng(7)
    lo, hi = (0.3, 2.0) if layout == "normal" else (0.05, 0.4)
    parts = [np.zeros(RATE, dtype=np.float32)]
    for r in refs:
        parts.append(talk.decode(str(DATA / r["file"]))[0])
        n = int(rng.uniform(lo, hi) * RATE)
        quiet = rng.random() < 0.5
        parts.append(np.zeros(n, dtype=np.float32) if quiet else (rng.standard_normal(n) * 10 ** (-50 / 20)).astype(np.float32))
    return np.concatenate(parts)


def main():
    spec = importlib.util.spec_from_file_location("talk", sys.argv[1])
    talk = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(talk)
    layout = sys.argv[2] if len(sys.argv) > 2 else "normal"
    model_name = sys.argv[3] if len(sys.argv) > 3 else "v3_e2e_rnnt"
    refs = json.loads((DATA / "ref.json").read_text())
    wav = build(talk, refs, layout)

    t = time.time()
    if len(sys.argv) > 4 and sys.argv[4] == "diarize":
        import soundfile
        import tempfile

        with tempfile.NamedTemporaryFile(suffix=".wav") as f:
            soundfile.write(f.name, wav, RATE)
            res = talk.asr({"files": [f.name], "split": "mono", "diarize": True, "models": [model_name]})
        texts = [c["hyps"][model_name] for c in sorted(res["chunks"], key=lambda c: c["start"])]
        report(sys.argv[1], layout + "+голоса", refs, texts, len(texts), time.time() - t)
        return
    pieces = [tuple(p) + (None, None) if len(p) == 2 else tuple(p) for p in talk.chunks(wav)]
    model = talk.load(model_name, "ru")
    texts = []
    for start, end, lo, hi in pieces:
        part = wav[int(start * RATE):int(end * RATE)]
        if lo is None and hi is None:
            texts.append(model(part, ""))
        else:
            texts.append(model(part, "", ((lo or start) - start, (hi or end + 1) - start)))
    took = time.time() - t

    report(sys.argv[1], layout, refs, texts, len(pieces), took)


def report(worker, layout, refs, texts, pieces, took):
    ref = [w for r in refs for w in norm(r["ref"])]
    hyp = [w for x in texts for w in norm(x)]
    o = jiwer.process_words(" ".join(ref), " ".join(hyp))
    print(json.dumps({"worker": worker, "layout": layout, "WER": round(o.wer * 100, 2), "S": o.substitutions,
                      "D": o.deletions, "I": o.insertions, "N": len(ref), "pieces": pieces,
                      "took": round(took, 1)}, ensure_ascii=False))


if __name__ == "__main__":
    main()
