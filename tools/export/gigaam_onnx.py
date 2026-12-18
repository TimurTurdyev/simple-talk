"""Выгрузка модели распознавания GigaAM в ONNX для движка: encoder, decoder, joint, словарь и настройки признаков.
python gigaam_onnx.py <папка ckpt GigaAM> <модель> <куда> [--int8]
Результат: <куда>/<модель>/{encoder,decoder,joint}.onnx, vocab.json (кусок слова по номеру), config.json."""
import json
import sys
from pathlib import Path

import gigaam
from omegaconf import OmegaConf

src, name, out = sys.argv[1], sys.argv[2], Path(sys.argv[3]) / sys.argv[2]
out.mkdir(parents=True, exist_ok=True)
model = gigaam.load_model(name, download_root=src)
model.to_onnx(str(out))
for part in ("encoder", "decoder", "joint"):
    (out / f"{name}_{part}.onnx").rename(out / f"{part}.onnx")
cfg = OmegaConf.load(out / f"{name}.yaml")
(out / f"{name}.yaml").unlink()

tok = model.decoding.tokenizer
vocab = [tok.id_to_str(i) for i in range(len(tok))]
pre = cfg.preprocessor
(out / "vocab.json").write_text(json.dumps(vocab, ensure_ascii=False))
(out / "config.json").write_text(json.dumps({
    "sample_rate": int(pre.sample_rate), "features": int(pre.features), "n_fft": int(pre.n_fft),
    "win_length": int(pre.win_length), "hop_length": int(pre.hop_length), "center": bool(pre.center),
    "blank": len(vocab), "pred_hidden": int(cfg.head.decoder.pred_hidden),
    "pred_rnn_layers": int(cfg.head.decoder.get("pred_rnn_layers", 1)), "max_symbols": 3,
    "sentencepiece": not tok.charwise,
}, indent=1))
if "--int8" in sys.argv:
    from onnxruntime.quantization import QuantType, quantize_dynamic
    # Свёртки в 8 бит процессорный ORT не исполняет (ConvInteger): сжимаются только матрицы.
    quantize_dynamic(str(out / "encoder.onnx"), str(out / "encoder.int8.onnx"), weight_type=QuantType.QInt8,
                     op_types_to_quantize=["MatMul", "Gemm"])
print("ok", sorted(p.name for p in out.iterdir()))
