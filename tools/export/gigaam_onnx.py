"""Выгрузка модели распознавания GigaAM в ONNX для движка: encoder, decoder, joint, словарь и настройки признаков.
python gigaam_onnx.py <папка ckpt GigaAM> <модель> <куда> [--int8]
Результат: <куда>/<модель>/{encoder,decoder,joint}.onnx, vocab.json (кусок слова по номеру), config.json.

Модель с двумя головами (v4_rnnt: e2e со знаками и raw без них) выгружается в три папки: <куда>/v4/ с общим
encoder и по папке на голову, <куда>/v4_e2e_rnnt/ и <куда>/v4_rnnt/, с decoder, joint, словарём и config.json,
где encoder_dir - имя папки encoder. Нужен пакет gigaam с коммита 323ca69 (2026-12-07) или новее: в 0.2.0 из tools/bench v4 нет."""
import copy
import json
import sys
from pathlib import Path

import gigaam
from omegaconf import OmegaConf

src, name, root = sys.argv[1], sys.argv[2], Path(sys.argv[3])
model = gigaam.load_model(name, download_root=src, device="cpu", fp16_encoder=False)
dual = hasattr(model, "heads")


def features(pre):
    return {"sample_rate": int(pre.sample_rate), "features": int(pre.features), "n_fft": int(pre.n_fft),
            "win_length": int(pre.win_length), "hop_length": int(pre.hop_length), "center": bool(pre.center)}


def head_files(out, tok, cfg, max_symbols, extra=None):
    vocab = [tok.id_to_str(i) for i in range(len(tok))]
    (out / "vocab.json").write_text(json.dumps(vocab, ensure_ascii=False))
    (out / "config.json").write_text(json.dumps({
        **features(model.cfg.preprocessor), "blank": len(vocab), "pred_hidden": int(cfg.decoder.pred_hidden),
        "pred_rnn_layers": int(cfg.decoder.get("pred_rnn_layers", 1)), "max_symbols": max_symbols,
        "sentencepiece": not tok.charwise, **(extra or {}),
    }, indent=1))


def int8(out):
    from onnxruntime.quantization import QuantType, quantize_dynamic
    # Свёртки в 8 бит процессорный ORT не исполняет (ConvInteger): сжимаются только матрицы.
    quantize_dynamic(str(out / "encoder.onnx"), str(out / "encoder.int8.onnx"), weight_type=QuantType.QInt8,
                     op_types_to_quantize=["MatMul", "Gemm"])


if not dual:
    out = root / name
    out.mkdir(parents=True, exist_ok=True)
    model.to_onnx(str(out))
    for part in ("encoder", "decoder", "joint"):
        (out / f"{name}_{part}.onnx").rename(out / f"{part}.onnx")
    cfg = OmegaConf.load(out / f"{name}.yaml")
    (out / f"{name}.yaml").unlink()
    head_files(out, model.decoding.tokenizer, cfg.head, 3)
    if "--int8" in sys.argv:
        int8(out)
    print("ok", sorted(p.name for p in out.iterdir()))
    sys.exit()

# Свой путь вместо to_onnx: у двухголовых моделей он сплавляет decoder и joint в один граф без номеров кадров,
# а движку нужно время каждого слова. Encoder - полный контекст, как transcribe().
from gigaam.utils import onnx_converter  # noqa: E402

base = name.split("_")[0]
model = copy.deepcopy(model).float().eval()
enc = model.encoder
enc._onnx_context = None
enc.export_language_dim = 0
assert model.language_embedding is None, "выгрузка с подсказкой языка не поддержана"
shared = root / base
shared.mkdir(parents=True, exist_ok=True)
saved = model.forward
model.forward = model.forward_for_export
try:
    with enc.onnx_export_mode():
        onnx_converter("encoder", model, str(shared), inputs=enc.input_example(batch_size=2, seqlen=96),
                       input_names=enc.input_names(), output_names=enc.output_names(),
                       dynamic_axes=enc.dynamic_axes(), export_dtype=None)
finally:
    model.forward = saved
for head, label in (("e2e", f"{base}_e2e_rnnt"), ("raw", f"{base}_rnnt")):
    out = root / label
    out.mkdir(parents=True, exist_ok=True)
    module = model.heads[head]
    for part in ("decoder", "joint"):
        m = getattr(module, part)
        onnx_converter(part, m, str(out), dynamic_axes=m.dynamic_axes())
    decoding = model.decodings[head]
    head_files(out, decoding.tokenizer, model.cfg.heads[head], int(decoding.max_symbols), {"encoder_dir": base})
if "--int8" in sys.argv:
    int8(shared)
for d in (shared, root / f"{base}_e2e_rnnt", root / f"{base}_rnnt"):
    print("ok", d.name, sorted(p.name for p in d.iterdir()))
