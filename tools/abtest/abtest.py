"""Сравнение версий Simple Talk на одних и тех же записях: качество текста, порядок реплик в звонках,
разбивка по голосам, время и память. Только стандартная библиотека Python, работает на Маке и Windows.

  python abtest.py run <папка данных версии> <наборы> <папка результатов> [--pid PID] [--append] [--models a,b]
  python abtest.py score <папка результатов>
  python abtest.py compare <результаты А> <результаты Б>

Версия должна быть запущена и отвечать по API: на Маке - talk.sock в папке данных, на Windows - api.json
(порт и токен). Наборы - make_sets.py, фразы - data/bench-calls (ref.json), AMI - *.wav с *.rttm рядом.
"""
import http.client
import json
import os
import re
import socket
import subprocess
import sys
import threading
import time
from itertools import permutations
from pathlib import Path


# --- API версии ---------------------------------------------------------------------------------------------

class UnixHTTP(http.client.HTTPConnection):
    def __init__(self, path):
        super().__init__("localhost", timeout=60)
        self.path = path

    def connect(self):
        self.sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.sock.settimeout(60)
        self.sock.connect(self.path)


class API:
    def __init__(self, data):
        data = Path(data)
        addr = data / "api.json"
        if addr.exists():
            a = json.loads(addr.read_text())
            self.port, self.token, self.pid = a["port"], a["token"], a.get("pid")
            self.unix = None
        else:
            self.unix, self.token, self.pid = str(data / "talk.sock"), None, None

    def call(self, method, path, body=None):
        conn = UnixHTTP(self.unix) if self.unix else http.client.HTTPConnection("127.0.0.1", self.port, timeout=60)
        headers = {"Content-Type": "application/json"}
        if self.token:
            headers["Authorization"] = "Bearer " + self.token
        conn.request(method, path, body=json.dumps(body).encode() if body is not None else None, headers=headers)
        r = conn.getresponse()
        data = r.read()
        conn.close()
        if r.status >= 300:
            raise RuntimeError(f"{method} {path}: {r.status} {data[:300]!r}")
        return json.loads(data) if data else None


# --- память: пик суммы по процессу версии и его потомкам (воркер моделей) ----------------------------------------

def tree_rss_mb(root):
    if sys.platform == "win32":
        out = subprocess.run(["powershell", "-NoProfile", "-Command",
                              "Get-CimInstance Win32_Process | ForEach-Object { \"$($_.ProcessId) $($_.ParentProcessId) $($_.WorkingSetSize)\" }"],
                             capture_output=True, text=True).stdout
        rows = [l.split() for l in out.splitlines() if l.strip()]
        procs = {int(p): (int(pp), int(ws) / 2**20) for p, pp, ws in rows}
    else:
        out = subprocess.run(["ps", "-axo", "pid=,ppid=,rss="], capture_output=True, text=True).stdout
        procs = {}
        for l in out.splitlines():
            p, pp, rss = l.split()
            procs[int(p)] = (int(pp), int(rss) / 1024)
    keep, grew = {root}, True
    while grew:
        grew = False
        for p, (pp, _) in procs.items():
            if pp in keep and p not in keep:
                keep.add(p)
                grew = True
    return sum(procs[p][1] for p in keep if p in procs)


class Peak(threading.Thread):
    def __init__(self, pid):
        super().__init__(daemon=True)
        self.pid, self.peak, self.stop = pid, 0.0, False

    def run(self):
        while not self.stop and self.pid:
            try:
                self.peak = max(self.peak, tree_rss_mb(self.pid))
            except Exception:
                pass
            time.sleep(1.0)


# --- наборы -------------------------------------------------------------------------------------------------

def items(sets):
    """(набор, файл, эталон) по всем наборам из папки."""
    sets = Path(sets)
    phrases = sets / "phrases"
    if (phrases / "ref.json").exists():
        for r in json.loads((phrases / "ref.json").read_text()):
            yield "phrases", phrases / r["file"], {"text": r["ref"]}
    for name in ("long", "calls", "fast", "echo"):
        for f in sorted((sets / name).glob("*.wav")):
            yield name, f, json.loads(f.with_suffix(".json").read_text())
    for f in sorted((sets / "ami").glob("*.wav")):
        yield "ami", f, {"rttm": f.with_suffix(".rttm").read_text()}


def run(data, sets, out, pid=None, append=False, models=None):
    api = API(data)
    out = Path(out)
    out.mkdir(parents=True, exist_ok=True)
    status = api.call("GET", "/status")
    (out / "version.json").write_text(json.dumps(status, ensure_ascii=False))
    peak = Peak(pid or api.pid)
    peak.start()
    t_all = time.time()
    done = {}
    for kind, f, ref in items(sets):
        key = f"{kind}/{f.name}"
        t0 = time.time()
        # Звонки с эхом - запись созвона с компьютера: левый канал - микрофон, правый - звук собеседника.
        settings = {"stereo": True} if kind == "echo" else {}
        if models:
            settings["models"] = models
        body = {"paths": [str(f)], "settings": settings} if settings else {"paths": [str(f)]}
        rec = api.call("POST", "/records", body)[0]
        while True:
            d = api.call("GET", f"/records/{rec['id']}")
            if d["record"]["status"] in ("done", "failed", "canceled"):
                break
            time.sleep(0.5)
        done[key] = {"kind": kind, "file": str(f), "wall": round(time.time() - t0, 1), "status": d["record"]["status"],
                     "error": d["record"].get("error"), "replies": d["replies"],
                     "duration": d["view"].get("duration"), "ref": ref}
        print(f"{key}: {d['record']['status']} {done[key]['wall']} с", flush=True)
    peak.stop = True
    total, top = round(time.time() - t_all, 1), round(peak.peak)
    prev = out / "results.json"
    if append and prev.exists():
        # Дозапись нового набора к прежнему прогону той же версии.
        old = json.loads(prev.read_text())
        done = {**old["items"], **done}
        total, top = old["total_s"] + total, max(old["peak_mb"], top)
    prev.write_text(json.dumps({"total_s": total, "peak_mb": top, "items": done}, ensure_ascii=False))
    print(f"всего {time.time() - t_all:.0f} с, пик памяти {peak.peak:.0f} МБ")


# --- метрики ------------------------------------------------------------------------------------------------

def words(t):
    return re.sub(r"[^\w\s]", " ", t.lower().replace("ё", "е")).split()


def edits(a, b):
    d = list(range(len(b) + 1))
    for i in range(1, len(a) + 1):
        p, d[0] = d[0], i
        for j in range(1, len(b) + 1):
            p, d[j] = d[j], min(d[j] + 1, d[j - 1] + 1, p + (a[i - 1] != b[j - 1]))
    return d[len(b)]


def align(ref, hyp):
    """Для каждого слова гипотезы - номер слова эталона, с которым оно совпало (или None)."""
    n, m = len(ref), len(hyp)
    d = [[0] * (m + 1) for _ in range(n + 1)]
    for i in range(n + 1):
        d[i][0] = i
    for j in range(m + 1):
        d[0][j] = j
    for i in range(1, n + 1):
        for j in range(1, m + 1):
            d[i][j] = min(d[i - 1][j] + 1, d[i][j - 1] + 1, d[i - 1][j - 1] + (ref[i - 1] != hyp[j - 1]))
    out, i, j = [None] * m, n, m
    while i > 0 and j > 0:
        if d[i][j] == d[i - 1][j - 1] + (ref[i - 1] != hyp[j - 1]):
            if ref[i - 1] == hyp[j - 1]:
                out[j - 1] = i - 1
            i, j = i - 1, j - 1
        elif d[i][j] == d[i - 1][j] + 1:
            i -= 1
        else:
            j -= 1
    return out


def call_scores(item):
    """Звонок в два канала: доля слов эталона, найденных в тексте в правильном порядке, и доля слов у верной стороны."""
    turns = item["ref"]["turns"]
    ref, ref_who = [], []
    for t in turns:
        w = words(t["text"])
        ref += w
        ref_who += [t["speaker"]] * len(w)
    hyp, hyp_who = [], []
    for r in item["replies"]:
        w = words(r["text"])
        hyp += w
        hyp_who += [r["speaker"]] * len(w)
    # Порядок: слова в той последовательности, как их выдала версия, против эталона.
    matched = align(ref, hyp)
    in_order = sum(1 for m in matched if m is not None)
    # Сторона: у совпавших слов "я" - левый канал, остальные имена - собеседник.
    side = lambda s: "я" if s == "я" else "собеседник"
    right_side = sum(1 for j, m in enumerate(matched) if m is not None and side(hyp_who[j]) == ref_who[m])
    # Последовательность реплик: смены говорящего в эталоне против смен в тексте.
    ref_turns = [side(t["speaker"]) for t in turns]
    hyp_turns = []
    for r in item["replies"]:
        s = side(r["speaker"])
        if not hyp_turns or hyp_turns[-1] != s:
            hyp_turns.append(s)
    return {"words": len(ref), "in_order": in_order, "right_side": right_side,
            "ref_turns": len(ref_turns), "hyp_turns": len(hyp_turns), "wer_edits": edits(ref, hyp)}


def rttm_turns(text):
    out = []
    for l in text.splitlines():
        p = l.split()
        if len(p) >= 8 and p[0] == "SPEAKER":
            out.append((float(p[3]), float(p[3]) + float(p[4]), p[7]))
    return out


def der(ref, hyp, step=0.01, collar=0.25):
    """Ошибка разбивки по голосам: пропуск речи, лишняя речь и путаница говорящих при лучшем сопоставлении имён;
    вокруг границ эталона по collar с каждой стороны не считается."""
    end = max([e for _, e, _ in ref] + [e for _, e, _ in hyp] + [0])
    n = int(end / step) + 1
    skip = [False] * n
    for s, e, _ in ref:
        for b in (s, e):
            for k in range(max(0, int((b - collar) / step)), min(n, int((b + collar) / step) + 1)):
                skip[k] = True
    rs = [set() for _ in range(n)]
    hs = [set() for _ in range(n)]
    for s, e, who in ref:
        for k in range(int(s / step), min(n, int(e / step))):
            rs[k].add(who)
    for s, e, who in hyp:
        for k in range(int(s / step), min(n, int(e / step))):
            hs[k].add(who)
    rnames = sorted({w for _, _, w in ref})
    hnames = sorted({w for _, _, w in hyp})
    best = None
    pad = hnames + [None] * max(0, len(rnames) - len(hnames))
    for perm in permutations(pad, len(rnames)) if len(pad) <= 8 else [tuple(pad[:len(rnames)])]:
        m = {h: r for r, h in zip(rnames, perm) if h is not None}
        miss = fa = conf = total = 0
        for k in range(n):
            if skip[k]:
                continue
            R, H = rs[k], {m.get(h, "?" + h) for h in hs[k]}
            total += len(R)
            miss += max(0, len(R) - len(H))
            fa += max(0, len(H) - len(R))
            conf += min(len(R), len(H)) - len(R & H)
        score = (miss + fa + conf) / max(1, total)
        if best is None or score < best[0]:
            best = (score, miss / max(1, total), fa / max(1, total), conf / max(1, total))
    return {"der": best[0], "miss": best[1], "fa": best[2], "conf": best[3], "ref_speakers": len(rnames), "hyp_speakers": len(hnames)}


def score(out):
    out = Path(out)
    res = json.loads((out / "results.json").read_text())
    by = {}
    for key, it in res["items"].items():
        by.setdefault(it["kind"], []).append(it)
    s = {"total_s": res["total_s"], "peak_mb": res["peak_mb"], "failed": sum(it["status"] != "done" for it in res["items"].values())}
    if "phrases" in by:
        e = w = 0
        for it in by["phrases"]:
            ref, hyp = words(it["ref"]["text"]), words(" ".join(r["text"] for r in it["replies"]))
            e += edits(ref, hyp)
            w += len(ref)
        s["phrases_wer"] = round(100 * e / w, 2)
        s["phrases_s"] = round(sum(it["wall"] for it in by["phrases"]), 1)
    if "long" in by:
        e = w = 0
        for it in by["long"]:
            ref = words(" ".join(t["text"] for t in it["ref"]["turns"]))
            hyp = words(" ".join(r["text"] for r in it["replies"]))
            e += edits(ref, hyp)
            w += len(ref)
        s["long_wer"] = round(100 * e / w, 2)
        s["long_s"] = round(sum(it["wall"] for it in by["long"]), 1)
    for kind in ("calls", "fast", "echo"):
        if kind not in by:
            continue
        acc = {"words": 0, "in_order": 0, "right_side": 0, "wer_edits": 0, "turn_diff": 0, "ref_turns": 0}
        for it in by[kind]:
            c = call_scores(it)
            for k in ("words", "in_order", "right_side", "wer_edits", "ref_turns"):
                acc[k] += c[k]
            acc["turn_diff"] += abs(c["ref_turns"] - c["hyp_turns"])
        s[f"{kind}_wer"] = round(100 * acc["wer_edits"] / acc["words"], 2)
        s[f"{kind}_words_in_order"] = round(100 * acc["in_order"] / acc["words"], 1)
        s[f"{kind}_words_right_side"] = round(100 * acc["right_side"] / acc["words"], 1)
        s[f"{kind}_turns_missed"] = acc["turn_diff"]
        s[f"{kind}_turns"] = acc["ref_turns"]
        s[f"{kind}_s"] = round(sum(it["wall"] for it in by[kind]), 1)
    if "ami" in by:
        ders = []
        for it in by["ami"]:
            hyp = [(r["start"], r["end"], r["speaker"]) for r in it["replies"]]
            ders.append((Path(it["file"]).stem, der(rttm_turns(it["ref"]["rttm"]), hyp)))
        s["ami"] = {name: {k: round(v * 100, 1) if isinstance(v, float) else v for k, v in d.items()} for name, d in ders}
        s["ami_s"] = round(sum(it["wall"] for it in by["ami"]), 1)
    (out / "score.json").write_text(json.dumps(s, ensure_ascii=False, indent=1))
    return s


def compare(a, b):
    sa, sb = score(a), score(b)
    va = json.loads((Path(a) / "version.json").read_text()).get("version")
    vb = json.loads((Path(b) / "version.json").read_text()).get("version")
    rows = [("ошибки слов, фразы, %", "phrases_wer", -1), ("ошибки слов, длинная запись, %", "long_wer", -1),
            ("ошибки слов, звонки, %", "calls_wer", -1), ("звонки: слова в верном порядке, %", "calls_words_in_order", 1),
            ("звонки: слова у верной стороны, %", "calls_words_right_side", 1), ("звонки: потеряно смен реплик", "calls_turns_missed", -1),
            ("ошибки слов, быстрые звонки, %", "fast_wer", -1), ("быстрые: слова в верном порядке, %", "fast_words_in_order", 1),
            ("быстрые: слова у верной стороны, %", "fast_words_right_side", 1), ("быстрые: потеряно смен реплик", "fast_turns_missed", -1),
            ("ошибки слов, звонки с эхом, %", "echo_wer", -1), ("с эхом: слова в верном порядке, %", "echo_words_in_order", 1),
            ("с эхом: слова у верной стороны, %", "echo_words_right_side", 1), ("с эхом: потеряно смен реплик", "echo_turns_missed", -1),
            ("время, фразы, с", "phrases_s", -1), ("время, длинная, с", "long_s", -1), ("время, звонки, с", "calls_s", -1), ("время, быстрые звонки, с", "fast_s", -1), ("время, звонки с эхом, с", "echo_s", -1),
            ("время, совещания, с", "ami_s", -1), ("пик памяти, МБ", "peak_mb", -1), ("не расшифровано", "failed", -1)]
    print(f"{'':38} {'А ' + str(va):>12} {'Б ' + str(vb):>12}")
    for title, key, better in rows:
        x, y = sa.get(key), sb.get(key)
        mark = ""
        if isinstance(x, (int, float)) and isinstance(y, (int, float)) and x != y:
            mark = "  лучше" if (y - x) * better > 0 else "  хуже"
        print(f"{title:38} {str(x):>12} {str(y):>12}{mark}")
    for name in sorted(set(sa.get("ami", {})) | set(sb.get("ami", {}))):
        x, y = sa.get("ami", {}).get(name, {}), sb.get("ami", {}).get(name, {})
        print(f"{'совещание ' + name + ', DER %':38} {str(x.get('der')):>12} {str(y.get('der')):>12}")
        print(f"{'  голосов (эталон ' + str(x.get('ref_speakers')) + ')':38} {str(x.get('hyp_speakers')):>12} {str(y.get('hyp_speakers')):>12}")


if __name__ == "__main__":
    cmd = sys.argv[1]
    if cmd == "run":
        pid = int(sys.argv[sys.argv.index("--pid") + 1]) if "--pid" in sys.argv else None
        models = sys.argv[sys.argv.index("--models") + 1].split(",") if "--models" in sys.argv else None
        run(sys.argv[2], sys.argv[3], sys.argv[4], pid, "--append" in sys.argv, models)
    elif cmd == "score":
        print(json.dumps(score(sys.argv[2]), ensure_ascii=False, indent=1))
    elif cmd == "compare":
        compare(sys.argv[2], sys.argv[3])
