"""Выгрузка модели поиска по смыслу (multilingual-e5-small) в ONNX для движка.
python e5_onnx.py <папка модели transformers> <куда>
Результат: <куда>/model.onnx (input_ids, attention_mask -> last_hidden_state) и tokenizer.json рядом."""
import shutil
import sys
from pathlib import Path

import torch
from transformers import AutoModel

src, out = Path(sys.argv[1]), Path(sys.argv[2])
out.mkdir(parents=True, exist_ok=True)
model = AutoModel.from_pretrained(src).eval()


class Encoder(torch.nn.Module):
    def __init__(self, m):
        super().__init__()
        self.m = m

    def forward(self, input_ids, attention_mask):
        return self.m(input_ids=input_ids, attention_mask=attention_mask).last_hidden_state


batch, seq = torch.export.Dim("batch", min=1, max=64), torch.export.Dim("seq", min=2, max=512)
ids = torch.randint(5, 1000, (2, 16))
with torch.inference_mode():
    torch.onnx.export(Encoder(model), (ids, torch.ones_like(ids)), str(out / "model.onnx"),
                      input_names=["input_ids", "attention_mask"], output_names=["last_hidden_state"], dynamo=True,
                      dynamic_shapes={"input_ids": {0: batch, 1: seq}, "attention_mask": {0: batch, 1: seq}},
                      optimize=True, external_data=False)
shutil.copy(src / "tokenizer.json", out / "tokenizer.json")
print("готово:", sorted(p.name for p in out.iterdir()))
