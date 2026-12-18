"""Выгрузка разбивки по голосам (Nemotron 3 Diarization, transformers) в ONNX для движка.
python diarization_onnx.py <папка модели transformers> <куда>
Цикл по кускам с кэшем голосов остаётся в движке, в ONNX - только неизменные части:
embed.onnx - склейка восьми кадров признаков в кадр encoder; core.onnx - encoder, голова и логиты по кадрам 10 мс.
silence.json - выученный кадр тишины кэша, config.json - размеры кусков и правила кэша."""
import json
import sys
from pathlib import Path

import torch
from transformers import AutoModelForAudioFrameClassification, AutoProcessor

src, out = sys.argv[1], Path(sys.argv[2])
out.mkdir(parents=True, exist_ok=True)
proc = AutoProcessor.from_pretrained(src)
model = AutoModelForAudioFrameClassification.from_pretrained(src, dtype=torch.float32).eval()
cfg, fe = model.config, proc.feature_extractor


class Embed(torch.nn.Module):
    def __init__(self, m):
        super().__init__()
        self.m = m

    def forward(self, features):
        return self.m.model.audio_tower.embedder(features)


class Core(torch.nn.Module):
    def __init__(self, m):
        super().__init__()
        self.m = m

    def forward(self, embeds):
        positions = torch.arange(embeds.shape[1], device=embeds.device)[None, :]
        hidden = self.m.model(inputs_embeds=embeds, position_ids=positions).last_hidden_state
        return self.m.classifier(hidden)


frames = torch.export.Dim("frames", min=16, max=200000)
steps = torch.export.Dim("steps", min=2, max=4000)
with torch.inference_mode():
    torch.onnx.export(Embed(model), (torch.randn(1, 64 * 8, fe.feature_size),), str(out / "embed.onnx"),
                      input_names=["features"], output_names=["embeds"], dynamo=True,
                      dynamic_shapes={"features": {1: frames}}, optimize=True, external_data=False)
    torch.onnx.export(Core(model), (torch.randn(1, 300, cfg.audio_config.hidden_size),), str(out / "core.onnx"),
                      input_names=["embeds"], output_names=["logits"], dynamo=True,
                      dynamic_shapes={"embeds": {1: steps}}, optimize=True, external_data=False)

s = cfg.streaming_config
(out / "silence.json").write_text(json.dumps([round(float(v), 8) for v in model.silence_embeds.detach()]))
(out / "config.json").write_text(json.dumps({
    "sample_rate": fe.sampling_rate, "n_fft": fe.n_fft, "win_length": fe.win_length, "hop_length": fe.hop_length,
    "features": fe.feature_size, "preemphasis": fe.preemphasis,
    "subsampling": cfg.audio_config.subsampling_factor, "speakers": cfg.head_config.num_speakers,
    "chunk": cfg.chunk_length, "right_context": cfg.chunk_right_context,
    "fifo": cfg.fifo_length, "update_period": cfg.speaker_cache_update_period,
    "cache": s.speaker_cache_length, "silence_frames": s.speaker_cache_silence_frames_per_speaker,
    "score_threshold": s.prediction_score_threshold, "latest_boost": s.latest_frames_score_boost,
    "min_positive_rate": s.min_positive_scores_rate, "strong_boost_rate": s.strong_boost_rate,
    "weak_boost_rate": s.weak_boost_rate,
}, indent=1))
print("готово:", sorted(p.name for p in out.iterdir()))
