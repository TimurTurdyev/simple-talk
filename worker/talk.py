"""Модели для Simple Talk: распознавание кусков речи, отпечатки голосов, пересказ и сверка спорных мест.

Запросы приходят JSON в stdin, ответ - JSON в stdout, ход работы - строки "progress <сделано> <всего>" в stderr.
Решения (голосование, реплики, вывод, узнавание голосов) принимает приложение, здесь только модели.
"""

import json
import math
import os
import re
import subprocess
import sys

import numpy as np

RATE = 16000
# Папка моделей приложения: оно само качает их и сверяет суммы.
MODELS = os.environ.get("SIMPLE_TALK_MODELS", "")


def local(path, fallback):
    """Модель из папки приложения, если она там есть, иначе как раньше - по имени у первоисточника."""
    full = os.path.join(MODELS, path) if MODELS else ""
    return full if full and os.path.exists(full) else fallback

CHUNK_MAX = 22.0  # GigaAM берёт куски до 25 с, запас на поля VAD
# Нарезка по замеру simple-record (docs/asr-improve.md): на пороге 0.5 Silero не слышит тихие фразы (-30..-37 dBFS),
# а на резе посреди речи модель теряет до 2 с у края.
VAD_THRESHOLD = 0.35
PAD_BEFORE, PAD_AFTER = 0.4, 0.6
OVERLAP = 2.0
# Реплики по голосам слушаются с запасом за краем: слово на стыке говорящих не режется, а достаётся тому окну,
# где оно началось.
CONTEXT = 2.0
WHISPER = {
    "whisper": "mlx-community/whisper-large-v3-turbo",
    "whisper-large": "mlx-community/whisper-large-v3-mlx",
}


def log(*args):
    print(*args, file=sys.stderr, flush=True)


class BadAudio(Exception):
    """Звук файла не читается; приложение показывает текст как есть, а не как падение моделей."""


def decode(path):
    """Файл любого формата -> массив float32 [каналы, отсчёты] на 16 кГц, не больше двух каналов."""
    probe = subprocess.run(
        ["ffprobe", "-v", "error", "-select_streams", "a:0", "-show_entries", "stream=channels", "-of", "csv=p=0", path],
        capture_output=True, text=True,
    )
    if probe.returncode != 0 or not probe.stdout.strip():
        raise BadAudio(f"в файле нет звука: {os.path.basename(path)}")
    channels = min(int(probe.stdout.strip().split(",")[0] or 1), 2)
    run = subprocess.run(
        ["ffmpeg", "-nostdin", "-v", "error", "-i", path, "-map", "0:a:0", "-f", "s16le", "-acodec", "pcm_s16le",
         "-ac", str(channels), "-ar", str(RATE), "-"],
        capture_output=True,
    )
    if run.returncode != 0:
        raise BadAudio(f"звук не читается, файл повреждён: {os.path.basename(path)}")
    pcm = np.frombuffer(run.stdout, dtype=np.int16).astype(np.float32) / 32768.0
    return pcm.reshape(-1, channels).T


def tracks(files, split, speakers):
    """Склеивает части разговора и делит на дорожки: [(имя говорящего, звук)]."""
    parts = [decode(f) for f in files]
    width = max(p.shape[0] for p in parts)
    parts = [np.repeat(p, width, axis=0) if p.shape[0] < width else p for p in parts]
    audio = np.concatenate(parts, axis=1)
    # По каналам делим только по просьбе: у диктофона оба голоса в обоих каналах, и разница каналов ничего не значит.
    if split == "stereo" and audio.shape[0] == 2:
        return [(speakers[0], audio[0]), (speakers[1], audio[1])]
    if split == "auto" and audio.shape[0] == 2 and separated(audio):
        return [(speakers[0], audio[0]), (speakers[1], audio[1])]
    return [("", audio.mean(axis=0))]


def separated(audio):
    """Стороны звонка в разных каналах. Телефон пишет так не всегда: часто оба канала одинаковые, а у диктофона
    два микрофона слышат одно и то же. Разделённые каналы почти не связаны (корреляция ~0.01)."""
    left, right = audio[0][::4].astype(np.float64), audio[1][::4].astype(np.float64)
    el, er = float(left @ left), float(right @ right)
    if el == 0 or er == 0:
        return False
    return abs(float(left @ right)) / np.sqrt(el * er) < 0.15


DIARIZE = "mlx-community/Nemotron-3-Diarization-8bit"


NVIDIA_DIARIZE = "nvidia/Nemotron-3-Diarization"


def diarize_torch(wav):
    """Та же модель через Transformers там, где нет MLX; короткие куски и паузы как у MLX-версии."""
    import torch
    from transformers import AutoModelForAudioFrameClassification, AutoProcessor

    device = "cuda" if torch.cuda.is_available() else "cpu"
    path = local("huggingface/" + NVIDIA_DIARIZE, NVIDIA_DIARIZE)
    processor = AutoProcessor.from_pretrained(path)
    model = AutoModelForAudioFrameClassification.from_pretrained(path, dtype=torch.float32).to(device).eval()
    inputs = processor(wav, sampling_rate=RATE).to(device, dtype=model.dtype)
    with torch.inference_mode():
        logits = model(**inputs).logits
    merged = []
    for s in sorted(processor.extract_speaker_dict(logits, inputs.attention_mask)[0], key=lambda s: (s["Speaker"], s["Start"])):
        if merged and merged[-1][2] == s["Speaker"] and s["Start"] - merged[-1][1] < 0.5:
            merged[-1][1] = max(merged[-1][1], s["End"])
        else:
            merged.append([s["Start"], s["End"], s["Speaker"]])
    return [tuple(m) for m in merged if m[1] - m[0] >= 0.3]


def diarize(wav, speakers):
    """Кто когда говорит: [(начало, конец, номер говорящего)] без наложений, номера по первому появлению."""
    try:
        import mlx.core as mx
        from mlx_audio.vad import load as load_vad
    except ImportError:
        spans = sorted(diarize_torch(wav), key=lambda x: x[0])
    else:
        model = load_vad(local("huggingface/" + DIARIZE, DIARIZE))
        res = model.generate(mx.array(wav), sample_rate=RATE, min_duration=0.3, merge_gap=0.5)
        spans = sorted(((s.start, s.end, s.speaker) for s in res.segments), key=lambda x: x[0])
    out = []
    for start, end, who in spans:
        if out and start < out[-1][1]:
            if end <= out[-1][1]:
                continue
            mid = (start + out[-1][1]) / 2
            out[-1][1] = mid
            start = mid
        out.append([start, end, who])
    order = {}
    for span in out:
        span[2] = order.setdefault(span[2], len(order) + 1)
    if speakers and len(order) > speakers:
        log("warn", f"голосов {len(order)}, ожидалось {speakers}")
    return out


SPEAKER = "speaker/3dspeaker_speech_eres2net_base_sv_zh-cn_3dspeaker_16k.onnx"


class Voiceprint:
    """Отпечаток голоса 3D-Speaker ERes2Net (ONNX, 40 МБ): вектор 512, близкие голоса - близкие векторы."""

    def __init__(self):
        import onnxruntime as ort

        path = local(SPEAKER, None)
        if not path:
            raise RuntimeError(f"нет модели отпечатков {SPEAKER}: её качает приложение")
        self.session = ort.InferenceSession(path, providers=["CPUExecutionProvider"])

    def __call__(self, wav):
        import torch
        import torchaudio.compliance.kaldi as kaldi

        # Признаки как у sherpa-onnx, с которой модель экспортирована: иначе отпечатки расходятся (косинус 0.88).
        x = torch.from_numpy(np.ascontiguousarray(wav, dtype=np.float32)).unsqueeze(0)
        feats = kaldi.fbank(x, num_mel_bins=80, dither=0.0, sample_frequency=RATE, high_freq=-400, snip_edges=False)
        feats = feats - feats.mean(dim=0)
        emb = self.session.run(None, {"x": feats.unsqueeze(0).numpy()})[0][0]
        return emb / (np.linalg.norm(emb) + 1e-9)


def voiceprints(found):
    """Метка голоса -> отпечаток по самым длинным его кускам (до 90 с речи), взвешенный по длине."""
    by = {}
    for c in found:
        if c["speaker"]:
            by.setdefault(c["speaker"], []).append(c)
    model = Voiceprint()
    out = {}
    for who, cs in by.items():
        acc, total = 0, 0
        for c in sorted(cs, key=lambda c: len(c["own"]), reverse=True):
            n = len(c["own"])
            if n < 1.5 * RATE:
                break
            acc += model(c["own"]) * n
            total += n
            if total >= 90 * RATE:
                break
        if total:
            out[who] = [round(float(v), 5) for v in acc / np.linalg.norm(acc)]
    return out


def turn_windows(turns, vad, total):
    """Делит время между репликами без дыр: пауза пополам между соседями, так что фраза, которую разбивка
    по голосам не приписала никому, всё равно распознаётся. Длинное окно режется по паузам: [(с, до, кто)]."""
    out = []
    limit = CHUNK_MAX - 2 * CONTEXT
    pauses = [c[0] for c in vad if c[2] is None]
    for i, (start, end, who) in enumerate(turns):
        lo = 0.0 if i == 0 else (turns[i - 1][1] + start) / 2
        hi = total if i == len(turns) - 1 else (end + turns[i + 1][0]) / 2
        while hi - lo > limit:
            gaps = [a for a in pauses if lo + 5 < a < lo + limit]
            cut = gaps[-1] if gaps else lo + limit
            out.append((lo, cut, who))
            lo = cut
        out.append((lo, hi, who))
    return out


def louder(wav):
    """Громкость для поиска речи: тихая фраза собеседника должна дойти до VAD. Модели слушают исходный звук.
    Огибающая по кадрам 32 мс с медленным спадом, усиление до -20 dBFS, не больше +20 дБ."""
    n = 512
    frames = len(wav) // n
    if frames == 0:
        return wav
    rms = np.sqrt((wav[:frames * n].reshape(frames, n) ** 2).mean(axis=1)) + 1e-9
    decay = 10 ** (-1 / (3.0 * RATE / n))  # спад на 20 дБ за 3 с
    env = np.empty(frames, dtype=np.float32)
    level = 10 ** (-60 / 20)
    for i, r in enumerate(rms):
        level = max(r, level * decay)
        env[i] = level
    gain = np.clip(0.1 / env, 1.0, 10.0)
    # Цифровую тишину не поднимаем: в разделённом канале звонка она около -90 дБ, и усиление делало из шума речь.
    gain[rms < 10 ** (-60 / 20)] = 1.0
    full = np.concatenate([np.repeat(gain, n), np.full(len(wav) - frames * n, gain[-1])])
    return np.clip(wav * full, -1, 1).astype(np.float32)


def chunks(wav):
    """Куски речи до CHUNK_MAX: [(начало, конец, слова с, слова до)].
    Где речь режется без паузы, оба куска захватывают OVERLAP за разрез, но оставляют только слова со своей стороны."""
    import torch
    from silero_vad import get_speech_timestamps, load_silero_vad

    vad = load_silero_vad()
    total = len(wav) / RATE
    spans = get_speech_timestamps(torch.from_numpy(louder(wav)), vad, sampling_rate=RATE, return_seconds=True,
                                  threshold=VAD_THRESHOLD, max_speech_duration_s=CHUNK_MAX - 2 * OVERLAP,
                                  min_silence_duration_ms=300, speech_pad_ms=0)
    out = []
    raw_end = None
    for s in spans:
        start, end = max(0.0, s["start"] - PAD_BEFORE), min(total, s["end"] + PAD_AFTER)
        gap = s["start"] - raw_end if raw_end is not None else None
        raw_end = s["end"]
        if gap is not None and end - out[-1][0] <= CHUNK_MAX and gap < 1.0:
            # Соседние фразы склеиваются: модели лучше слышат с контекстом.
            out[-1][1] = end
        elif gap is not None and gap < 0.05:
            cut = s["start"]
            out[-1][1], out[-1][3] = min(total, cut + OVERLAP), cut
            out.append([max(0.0, cut - OVERLAP), end, cut, None])
        elif gap is not None and start < out[-1][1]:
            # Поля соседних кусков налезли друг на друга: делим паузу посередине.
            mid = s["start"] - gap / 2
            out[-1][1] = mid
            out.append([mid, end, None, None])
        else:
            out.append([start, end, None, None])
    return [tuple(c) for c in out]


# Подсказки слов: бонус за букву на пути по основе, недописанная основа бонус отдаёт обратно. У GigaAM токен - буква,
# поэтому бонус мал: при 1.5 имена вставляются куда попало.
BOOST = 0.35
BEAM = 4
MAX_SYMBOLS = 3


class Hotwords:
    def __init__(self, stems, vocab, boost=BOOST):
        self.boost = boost
        self.space = vocab.index(" ")
        ids = {ch: i for i, ch in enumerate(vocab)}
        self.trie = [{}]
        self.end = [False]
        for stem in stems:
            node = 0
            for ch in stem.lower().replace("ё", "е"):
                if ch not in ids:
                    break
                nxt = self.trie[node].get(ids[ch])
                if nxt is None:
                    nxt = len(self.trie)
                    self.trie[node][ids[ch]] = nxt
                    self.trie.append({})
                    self.end.append(False)
                node = nxt
            else:
                if node:
                    self.end[node] = True

    # Состояние: (узел, набранный бонус). Узел 0 - начало слова, -1 - основа дописана или не совпала, ждём пробела.
    START = (0, 0.0)

    def step(self, state, tok):
        """Новое состояние и прибавка к счёту за букву tok."""
        node, got = state
        if tok == self.space:
            return self.START, -got if node > 0 else 0.0
        if node < 0:
            return state, 0.0
        nxt = self.trie[node].get(tok)
        if nxt is None:
            return (-1, 0.0), -got
        if self.end[nxt]:
            return (-1, 0.0), self.boost
        return (nxt, got + self.boost), self.boost

    def final(self, state):
        node, got = state
        return -got if node > 0 else 0.0


def logadd(a, b):
    """Одни и те же буквы разными путями по кадрам: вероятности складываются, иначе луч теряет слова на хвосте."""
    hi = max(a, b)
    return hi + math.log1p(math.exp(min(a, b) - hi))


def beam_decode(model, encoded, encoded_len, hot):
    """Beam search RNNT: в кадре до MAX_SYMBOLS букв, гипотеза уходит на следующий кадр через пусто."""
    import torch

    head, decoding = model.head, model.decoding
    blank = decoding.blank_id
    x = encoded.transpose(1, 2)[0, : int(encoded_len[0])]
    g, state = head.decoder.predict(None, None, batch_size=1)
    # Гипотеза: буквы, кадры букв, счёт, выход предсказателя, его состояние, состояние подсказок.
    hyps = [((), (), 0.0, g, state, Hotwords.START)]
    with torch.inference_mode():
        for t in range(x.shape[0]):
            f = x[t : t + 1].unsqueeze(0)
            done = {}
            active = hyps
            for _ in range(MAX_SYMBOLS):
                gs = torch.cat([h[3] for h in active], dim=0)
                logp = head.joint.joint(f.expand(len(active), 1, -1), gs)[:, 0, 0, :]
                top = logp.topk(BEAM, dim=-1)
                grow = {}
                for i, h in enumerate(active):
                    score = h[2] + float(logp[i, blank])
                    old = done.get(h[0])
                    done[h[0]] = h[:2] + (score if old is None else logadd(old[2], score),) + h[3:]
                    for v, k in zip(top.values[i].tolist(), top.indices[i].tolist()):
                        if k == blank:
                            continue
                        ctx, bonus = hot.step(h[5], k) if hot else (h[5], 0.0)
                        key = h[0] + (k,)
                        score = h[2] + v + bonus
                        old = grow.get(key)
                        grow[key] = (key, h[1] + (t,), score, i, ctx) if old is None else old[:2] + (logadd(old[2], score),) + old[3:]
                # Продолжение со счётом ниже худшей из лучших законченных в луч уже не попадёт: пусто только убавит.
                floor = sorted((d[2] for d in done.values()), reverse=True)[: BEAM][-1] if len(done) >= BEAM else None
                grow = [c for c in sorted(grow.values(), key=lambda c: -c[2])[:BEAM] if floor is None or c[2] > floor]
                if not grow:
                    break
                labels = torch.tensor([[c[0][-1]] for c in grow], dtype=torch.long)
                h0 = torch.cat([active[c[3]][4][0] for c in grow], dim=1)
                c0 = torch.cat([active[c[3]][4][1] for c in grow], dim=1)
                g2, (h2, c2) = head.decoder.predict(labels, (h0, c0), batch_size=len(grow))
                active = [(c[0], c[1], c[2], g2[j : j + 1], (h2[:, j : j + 1], c2[:, j : j + 1]), c[4])
                          for j, c in enumerate(grow)]
            hyps = sorted(done.values(), key=lambda h: -h[2])[:BEAM]
    best = max(hyps, key=lambda h: h[2] + (hot.final(h[5]) if hot else 0.0))
    ids, frames = list(best[0]), list(best[1])
    return decoding.tokenizer.decode(ids), ids, frames


class Gigaam:
    def __init__(self, name, hotwords=()):
        import gigaam

        # Если файлы модели уже в папке приложения, GigaAM ничего не качает.
        root = local(f"gigaam/{name}.ckpt", None)
        self.model = gigaam.load_model(name, download_root=os.path.dirname(root)) if root else gigaam.load_model(name)
        tok = self.model.decoding.tokenizer
        # Подсказки только модели с буквами без знаков: у неё в склейке берутся слова.
        plain = hasattr(self.model.head, "joint") and tok.charwise and " " in tok.vocab and "а" in tok.vocab
        self.hot = Hotwords(hotwords, tok.vocab) if hotwords and plain else None

    def decode(self, encoded, encoded_len, length, timestamps):
        if self.hot is None:
            return self.model._decode(encoded, encoded_len, length, timestamps)[0]
        from gigaam.timestamps_utils import compute_frame_shift, frames_to_words

        text, ids, frames = beam_decode(self.model, encoded, encoded_len, self.hot)
        if not timestamps:
            return text, None
        shift = compute_frame_shift(int(length[0]), int(encoded_len[0]))
        return text, frames_to_words(self.model.decoding.tokenizer, ids, frames, shift)

    def timed(self, wav, prompt, keep=None):
        """Текст и слова со временем от начала куска [(с, до, слово)]. keep - (с, до): оставить только слова,
        начавшиеся в этом окне; тогда и текст собирается из них."""
        import torch

        x = torch.from_numpy(wav).to(self.model._device).to(self.model._dtype).unsqueeze(0)
        length = torch.full([1], x.shape[-1], device=self.model._device)
        with torch.no_grad():
            encoded, encoded_len = self.model.forward(x, length)
            text, found = self.decode(encoded, encoded_len, length, True)
        lo, hi = keep or (0.0, float("inf"))
        # Тире реплик модель ставит, услышав в запасе чужой голос; внутри одной реплики оно лишнее.
        words = [(w.start, w.end, w.text) for w in found or [] if lo <= w.start < hi and w.text not in ("—", "-")]
        return (text if keep is None else " ".join(t for _, _, t in words).strip()), words

    def __call__(self, wav, prompt, keep=None):
        return self.timed(wav, prompt, keep)[0]


class Whisper:
    def __init__(self, name, language):
        self.repo = local("huggingface/" + WHISPER[name], WHISPER[name])
        self.language = language

    def __call__(self, wav, prompt, keep=None):
        import mlx_whisper

        if keep is not None:
            # Слов со временем здесь нет: слушаем только своё окно, без запаса за разрезом.
            wav = wav[int(keep[0] * RATE):int(min(keep[1], len(wav) / RATE) * RATE)]

        r = mlx_whisper.transcribe(wav, path_or_hf_repo=self.repo, language=self.language or None,
                                   initial_prompt=prompt or None, condition_on_previous_text=False)
        return r["text"].strip()


def load(name, language, hotwords=()):
    return Whisper(name, language) if name in WHISPER else Gigaam(name, hotwords)


def asr(req):
    language = req.get("language", "ru")
    found = []
    duration = 0.0
    for speaker, wav in tracks(req["files"], req.get("split", "mono"), req.get("names", ["я", "собеседник"])):
        duration = max(duration, len(wav) / RATE)
        vad = chunks(wav)
        # Созвон или конференция: на стороне собеседника несколько людей, её тоже делим по голосам.
        crowd = speaker and req.get("diarize_other") and speaker == req.get("names", ["", ""])[-1]
        if (not speaker and req.get("diarize")) or crowd:
            log("stage", "кто говорит")
            total = len(wav) / RATE
            pieces = []
            for lo, hi, who in turn_windows(diarize(wav, req.get("speakers", 0)), vad, total):
                # Окно без речи по VAD не слушаем; время реплики - по речи внутри окна.
                speech = [(max(lo, c[0]), min(hi, c[1])) for c in vad if c[0] < hi and c[1] > lo]
                if not speech:
                    continue
                pieces.append((max(0.0, lo - CONTEXT), min(total, hi + CONTEXT), lo, hi, f"голос {who}",
                               speech[0][0], speech[-1][1]))
        else:
            pieces = [(a, b, lo, hi, speaker, lo or a, hi or b) for a, b, lo, hi in vad]
        for start, end, lo, hi, who, shown_from, shown_to in pieces:
            if end - start < 0.3:
                continue
            keep = None if lo is None and hi is None else ((lo or start) - start, (hi or end + 1) - start)
            own = wav[int((lo or start) * RATE):int((hi or end) * RATE)]
            found.append({"start": round(shown_from, 2), "end": round(shown_to, 2), "speaker": who, "keep": keep,
                          "wav": wav[int(start * RATE):int(end * RATE)], "own": own, "hyps": {}, "words": {}, "offset": start})
    found.sort(key=lambda c: c["start"])
    total = len(found) * len(req["models"])
    done = 0
    log("stage", "распознаю")
    for name in req["models"]:
        model = load(name, language, req.get("hotwords", []))
        for c in found:
            if isinstance(model, Gigaam):
                c["hyps"][name], c["words"][name] = model.timed(c["wav"], req.get("prompt", ""), c["keep"])
            else:
                c["hyps"][name] = model(c["wav"], req.get("prompt", ""), c["keep"])
            done += 1
            log("progress", done, total)
        del model
    voices = {}
    if req.get("voiceprints"):
        log("stage", "узнаю голоса")
        voices = voiceprints(found)
    found = phrases(found, req["models"])
    for c in found:
        for k in ("wav", "own", "keep", "words", "offset"):
            c.pop(k, None)
    return {"duration": round(duration, 2), "chunks": found, "voices": voices}


PHRASE_GAP = 0.6
SENTENCE_GAP = 0.15


def phrases(found, models):
    """Кусок слушается целиком ради контекста, а показывается по фразам: время реплики - по словам первой модели.
    Иначе в звонке реплики сторон встают не по порядку: кусок собеседника на 12 с целиком раньше ответа.
    Фраза кончается на паузе от PHRASE_GAP или на конце предложения с паузой от SENTENCE_GAP. Куски разбивки
    по голосам ("голос N") не режутся: их границы задаёт сама разбивка."""
    out = []
    for c in found:
        pivot = c["words"].get(models[0])
        if not pivot or any(m not in c["words"] for m in models) or c["speaker"].startswith("голос "):
            out.append(c)
            continue
        cuts = [(a[1] + b[0]) / 2 for a, b in zip(pivot, pivot[1:])
                if b[0] - a[1] >= PHRASE_GAP or (b[0] - a[1] >= SENTENCE_GAP and a[2].endswith((".", "?", "!", "…")))]
        if not cuts:
            out.append(c)
            continue
        bounds = [float("-inf")] + cuts + [float("inf")]
        for lo, hi in zip(bounds, bounds[1:]):
            mine = [w for w in pivot if lo <= w[0] < hi]
            if not mine:
                continue
            hyps = {m: " ".join(t for st, _, t in c["words"][m] if lo <= st < hi).strip() for m in models}
            out.append({"start": round(c["offset"] + mine[0][0], 2), "end": round(c["offset"] + mine[-1][1], 2),
                        "speaker": c["speaker"], "hyps": hyps})
    out.sort(key=lambda c: (c["start"], c["end"]))
    return out


_loaded = {}


def reprint(req):
    """Отпечатки голосов готовой записи заново, по её репликам: при смене модели отпечатков."""
    names = req.get("names", ["я", "собеседник"])
    tracks_ = tracks(req["files"], req.get("split", "mono"), names)
    found = []
    for s in req["segments"]:
        # При раздельных каналах "я" - левый, все остальные - правый.
        wav = tracks_[0][1] if len(tracks_) == 1 or s["speaker"] == names[0] else tracks_[1][1]
        found.append({"speaker": s["speaker"], "own": wav[int(s["start"] * RATE):int(s["end"] * RATE)]})
    return {"voices": voiceprints(found)}


def cached(key, make):
    """В режиме serve модели держатся загруженными между запросами."""
    if key not in _loaded:
        _loaded[key] = make()
    return _loaded[key]


def looped(text, times=8, longest=60):
    """Где начался повтор в конце текста ("Да, Да, Да, ..."): кусок с буквами до 60 знаков подряд 8 раз; -1 - повтора нет."""
    for u in range(2, longest + 1):
        n = u * times
        if len(text) < n:
            break
        tail = text[-n:]
        if tail == tail[:u] * times and any(c.isalpha() for c in tail[:u]):
            start = len(text) - n
            while start >= u and text[start - u:start] == text[start:start + u]:
                start -= u
            return start
    return -1


def repeated(text, times=5):
    """Где началась петля из целых строк: пункт списка встретился в разделе пятый раз (модель поменьше так срывается,
    а looped() ждёт кусок до 60 знаков с буквами). Начало его второго появления; -1 - петли нет."""
    seen = {}
    pos = 0
    for line in text.split("\n")[:-1]:
        key = line.strip().lstrip("-*. ").rstrip(" .").lower()
        if line.startswith("## "):
            seen = {}
        elif any(c.isalnum() for c in key):
            at = seen.setdefault(key, [])
            at.append(pos)
            if len(at) >= times:
                return at[1]
        pos += len(line) + 1
    return -1


def overflow(text, limit=20):
    """Где раздел разросся сверх меры: строка в разделе сверх limit (модель поменьше считает "номер: один, два, ..."
    разными строками, повтора нет; у 14B в разделе одного вызова больше 11 строк не бывает). Начало лишней строки; -1 - нет."""
    pos = n = 0
    for line in text.split("\n")[:-1]:
        if line.startswith("## "):
            n = 0
        elif line.strip():
            n += 1
            if n > limit:
                return pos
        pos += len(line) + 1
    return -1


def cycled(text, shortest=20):
    """Где началась петля из предложений внутри строки: предложение от 20 знаков встретилось в разделе третий раз, и между
    появлениями шла одна и та же цепочка предложений (модель поменьше крутит по кругу два-три предложения "Пересказа"
    одной строкой: looped() ждёт кусок до 60 знаков, repeated() смотрит целые строки; а "Голос 1 согласился, что это
    правильно." трижды в разных местах пересказа - не петля). Начало последнего полного круга; -1 - петли нет."""
    keys, starts, seen = [], [], {}
    pos = 0
    for line in text.split("\n"):
        if line.startswith("## "):
            keys, starts, seen = [], [], {}
        else:
            for m in re.finditer(r"[^.!?]+[.!?]+", line):
                key = " ".join(m.group().lower().split())
                if len(key) < shortest or not any(c.isalpha() for c in key):
                    continue
                at = seen.setdefault(key, [])
                at.append(len(keys))
                keys.append(key)
                starts.append(pos + m.start())
                if len(at) >= 3 and keys[at[-3]:at[-2]] == keys[at[-2]:at[-1]]:
                    return starts[at[-2]]
        pos += len(line) + 1
    return -1


def section_end(text, title):
    """Где кончился раздел "## title": начало следующего заголовка после него; -1 - раздел ещё пишется или его нет."""
    inside = False
    pos = 0
    for line in text.split("\n"):
        if line.startswith("## "):
            if inside:
                return pos
            inside = line[3:].strip().lower() == title.lower()
        pos += len(line) + 1
    return -1


def cut(text):
    """Текст до петли или разросшегося раздела и имя сработавшего правила; (text, None) - обрыва нет.
    Петля из предложений режется по предложению, остальное - по целой строке."""
    for rule in (looped, repeated, overflow, cycled):
        at = rule(text)
        if at >= 0:
            kept = text[:at].rstrip() + "\n" if rule is cycled else text[:text.rfind("\n", 0, at) + 1]
            return kept, rule.__name__
    return text, None


def llm(req):
    from mlx_lm import load as load_lm, stream_generate
    from mlx_lm.sample_utils import make_sampler

    model, tok = cached(("llm", req["model"]), lambda: load_lm(local("huggingface/" + req["model"], req["model"])))
    messages = [{"role": "system", "content": req.get("system", "")}, {"role": "user", "content": req["prompt"]}]
    think = bool(req.get("think"))
    prompt = tok.apply_chat_template(messages, add_generation_prompt=True, enable_thinking=think)
    sampler = make_sampler(temp=0.6 if think else 0.2)
    # Разделы подсказки по порядку: сорвавшись в одном, модель дописывает ответ со следующего, списки важнее пересказа.
    heads = [h.strip() for h in re.findall(r"^## .+$", req.get("system", ""), re.M)]
    text = ""
    budget = req.get("max_tokens", 2048)
    # Нужен один раздел ответа: как только начат следующий заголовок, дальше не пишем.
    stop = req.get("stop_after")
    done = False
    while True:
        # Продолжение - тот же разговор с уже написанным началом ответа.
        start = prompt if not text else (prompt + text if isinstance(prompt, str) else list(prompt) + tok.encode(text, add_special_tokens=False))
        steps = stream_generate(model, tok, prompt=start, max_tokens=budget, sampler=sampler)
        for i, step in enumerate(steps):
            text += step.text
            budget -= 1
            if stop and text[text.rfind("\n") + 1:].startswith("## ") and (end := section_end(text, stop)) >= 0:
                text, done = text[:end], True
                break
            # Сорвавшись, модель повторяет слово, предложение или пункт либо считает "один, два, три..." до конца лимита:
            # лишнее выбрасываем, остаток не ждём.
            if i % 16 == 15:
                kept, rule = cut(text)
                if rule:
                    log("ответ сорвался (" + rule + "), обрезан с", len(kept), "знака из", len(text))
                    text = kept
                    break
        else:
            break
        if done:
            break
        current = next((l.strip() for l in reversed(text.split("\n")) if l.startswith("## ")), None)
        after = heads if current is None else heads[heads.index(current) + 1:] if current in heads else []
        if not after or budget < 64:
            break
        text = text.rstrip() + "\n\n" + after[0] + "\n"
        log("дописываю с", after[0])
    # Размышления идут в <think> или в канале <|channel>thought ... <channel|>, ответ - после них.
    for mark in ("</think>", "<channel|>"):
        text = text.split(mark)[-1]
    return {"text": text.strip()}


EMBED = "intfloat/multilingual-e5-small"


def embed(req):
    """Векторы смысла для поиска: e5 ждёт приставку query: у вопроса и passage: у отрывка."""
    import torch
    from transformers import AutoModel, AutoTokenizer

    src = local("huggingface/" + EMBED, EMBED)
    tok, model = cached(("embed", EMBED), lambda: (AutoTokenizer.from_pretrained(src), AutoModel.from_pretrained(src).eval()))
    prefix = "query: " if req.get("kind") == "query" else "passage: "
    out = []
    texts = req["texts"]
    for i in range(0, len(texts), 16):
        batch = tok([prefix + t for t in texts[i:i + 16]], padding=True, truncation=True, max_length=512, return_tensors="pt")
        with torch.no_grad():
            hidden = model(**batch).last_hidden_state
        mask = batch["attention_mask"].unsqueeze(-1).float()
        vec = torch.nn.functional.normalize((hidden * mask).sum(1) / mask.sum(1), dim=-1)
        out += [[round(float(x), 5) for x in v] for v in vec]
        log("progress", min(i + 16, len(texts)), len(texts))
    return {"vectors": out}


def fetch(req):
    """Скачать модели заранее, чтобы первый разговор не ждал загрузки."""
    for name in req.get("models", []):
        log("загружаю", name)
        load(name, "ru")(np.zeros(RATE, dtype=np.float32), "")
    if req.get("llm"):
        log("загружаю", req["llm"])
        from mlx_lm import load as load_lm

        load_lm(local("huggingface/" + req["llm"], req["llm"]))
    if req.get("diarize"):
        from mlx_audio.vad import load as load_vad

        log("загружаю", DIARIZE)
        load_vad(local("huggingface/" + DIARIZE, DIARIZE))
    if req.get("voiceprints"):
        log("загружаю", SPEAKER)
        Voiceprint()
    if req.get("embed"):
        log("загружаю", EMBED)
        embed({"texts": ["проверка"]})
    from silero_vad import load_silero_vad

    load_silero_vad()
    return {"ok": True}


COMMANDS = {"asr": asr, "llm": llm, "embed": embed, "fetch": fetch, "reprint": reprint}


def serve():
    """Долгий режим: запрос - строка JSON {"id", "cmd", "req"}, ответ - строка {"id", "result"} или {"id", "error"}.
    Модели остаются в памяти между запросами; процесс закрывает приложение, когда он долго не нужен."""
    for line in sys.stdin:
        if not line.strip():
            continue
        msg = json.loads(line)
        try:
            out = {"id": msg["id"], "result": COMMANDS[msg["cmd"]](msg["req"])}
        except Exception as e:  # ошибка одного запроса не должна ронять сеанс
            out = {"id": msg["id"], "error": f"{type(e).__name__}: {e}"}
        sys.stdout.write(json.dumps(out, ensure_ascii=False) + "\n")
        sys.stdout.flush()


def main():
    if sys.argv[1] == "serve":
        return serve()
    req = json.load(sys.stdin)
    res = COMMANDS[sys.argv[1]](req)
    json.dump(res, sys.stdout, ensure_ascii=False)


if __name__ == "__main__":
    main()
