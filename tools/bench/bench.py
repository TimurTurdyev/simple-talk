"""Замер моделей распознавания на наборе с эталоном.

uv run python bench.py <папка с ref.json> [модель...]
Гипотезы пишутся в <папка>/hyp/<модель>.json, итог печатается таблицей.
"""

import json
import re
import sys
import time
from pathlib import Path

import jiwer
from num2words import num2words

GIGAAM = ["v3_ctc", "v3_rnnt", "v3_e2e_ctc", "v3_e2e_rnnt", "multilingual_large_ctc"]
WHISPER = {
    "whisper-turbo": "mlx-community/whisper-large-v3-turbo",
    "whisper-large": "mlx-community/whisper-large-v3-mlx",
}


def norm(text: str) -> str:
    text = text.lower().replace("ё", "е")
    text = re.sub(r"\d+", lambda m: " " + num2words(int(m.group()), lang="ru") + " ", text)
    text = re.sub(r"[^\w\s]", " ", text)
    return " ".join(text.split())


def run_gigaam(name, files):
    import gigaam

    model = gigaam.load_model(name)
    return {f.name: model.transcribe(str(f)) for f in files}


def run_whisper(repo, files):
    import mlx_whisper

    out = {}
    for f in files:
        r = mlx_whisper.transcribe(str(f), path_or_hf_repo=repo, language="ru", condition_on_previous_text=False)
        out[f.name] = r["text"].strip()
    return out


def text_of(h):
    return h if isinstance(h, str) else getattr(h, "text", str(h))


def main():
    root = Path(sys.argv[1])
    models = sys.argv[2:] or GIGAAM + list(WHISPER)
    refs = json.loads((root / "ref.json").read_text())
    files = [root / r["file"] for r in refs]
    audio_min = sum(r["dur"] for r in refs) / 60
    (root / "hyp").mkdir(exist_ok=True)

    for m in models:
        path = root / "hyp" / f"{m}.json"
        if path.exists():
            continue
        t = time.time()
        hyp = run_whisper(WHISPER[m], files) if m in WHISPER else run_gigaam(m, files)
        took = time.time() - t
        path.write_text(json.dumps({"took": took, "hyp": {k: text_of(v) for k, v in hyp.items()}}, ensure_ascii=False))

    print(f"{len(refs)} записей, {audio_min:.1f} мин")
    print(f"{'модель':24} {'WER':>6} {'время, с':>9}")
    ref_texts = [norm(r["ref"]) for r in refs]
    for m in models:
        d = json.loads((root / "hyp" / f"{m}.json").read_text())
        hyp_texts = [norm(d["hyp"][r["file"]]) for r in refs]
        print(f"{m:24} {jiwer.wer(ref_texts, hyp_texts) * 100:6.1f} {d['took']:9.1f}")


if __name__ == "__main__":
    main()
