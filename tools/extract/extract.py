"""Замер выписки задач на наборе с разметкой: одни и те же расшифровки для модели Мака, моделей телефона и правил.

Набор лежит вне репозитория (записи личные): <набор>/items - расшифровки, <набор>/gold - разметка,
<набор>/runs/<имя> - ответы того, что меряем. Запуск питоном окружения воркера (там mlx-lm):

  python extract.py items <набор> <расшифровка.json | записи приложения/*.json>...   расшифровки в набор
  python extract.py draft <набор>                       черновик разметки: 14B с размышлениями, два прогона
  python extract.py review <набор> [<имя>...]           страница для правки разметки (открывается локально),
                                                        задачи прогонов <имя>, которых нет в черновике, - подсказками
  python extract.py accept <набор> <скачанный.json>     правленая разметка со страницы - в набор
  python extract.py run <набор> <имя> [--llm модель]    ответы приложения через simple-talk extract
  python extract.py score <набор> <имя>... [--items=a,b]  полнота и точность против разметки (только записи с a, b в имени)
  python extract.py score-summary <набор> <имя>...      выжимки: доля пунктов разметки в выжимке, числа, утечки из прошлых записей
  python extract.py audit <набор> <имя>...              пары прогонов для разметки людьми (judge-audit.json); где метки
                                                        людей сошлись (judge-audit-<кто>.json), они решают вместо судьи

Задача совпала, если время в пределах 90 с и смысл тот же: решают метки людей, где они есть, иначе модель-судья
(ответы кэшируются в <набор>/judge-strict.json). Пары считаются наибольшим паросочетанием.
"""

import hashlib
import json
import re
import subprocess
import sys
import time
from pathlib import Path

WORKER = Path(__file__).resolve().parents[2] / "worker"
SOURCES = Path(__file__).resolve().parents[2] / "Sources/TalkCore"
JUDGE = "mlx-community/Qwen3-14B-4bit"
WINDOW = 90
# Замер идёт рядом с работой пользователя: память модели не больше 12 ГБ из 24 и пауза, чтобы GPU не был занят сплошь.
MEMORY_LIMIT = 12 << 30
PAUSE = 1.0


def llm(system, prompt, max_tokens, think=False):
    sys.path.insert(0, str(WORKER))
    import mlx.core as mx
    import talk

    mx.set_memory_limit(MEMORY_LIMIT)
    mx.set_cache_limit(512 << 20)
    time.sleep(PAUSE)
    if not think:
        return talk.llm({"model": JUDGE, "system": system, "prompt": prompt, "max_tokens": max_tokens})["text"]
    from mlx_lm import generate
    from mlx_lm import load as load_lm
    from mlx_lm.sample_utils import make_sampler

    model, tok = talk.cached(("llm", JUDGE), lambda: load_lm(JUDGE))
    messages = [{"role": "system", "content": system}, {"role": "user", "content": prompt}]
    text = tok.apply_chat_template(messages, add_generation_prompt=True, enable_thinking=True)
    return generate(model, tok, prompt=text, max_tokens=max_tokens, sampler=make_sampler(temp=0.6)).split("</think>")[-1]


def clock(t):
    return f"{int(t) // 60:02d}:{int(t) % 60:02d}"


def seconds(c):
    parts = [int(p) for p in re.findall(r"\d+", c or "")]
    return sum(p * 60 ** i for i, p in enumerate(reversed(parts))) if parts else 0


def replies(item):
    out = []
    for s in item["segments"]:
        if out and out[-1][1] == s["speaker"]:
            out[-1][2] += " " + s["text"]
        else:
            out.append([s["start"], s["speaker"], s["text"]])
    return out


def items(root, paths):
    """Расшифровка CLI или запись приложения -> расшифровка набора с подставленными именами голосов."""
    (root / "items").mkdir(parents=True, exist_ok=True)
    for p in map(Path, paths):
        d = json.loads(p.read_text())
        if "result" in d:
            if not d["result"] or not d["result"].get("segments"):
                continue
            names = d.get("names") or {}
            t = dict(d["result"], title=d.get("title", ""))
            t["segments"] = [dict(s, speaker=names.get(s["speaker"], s["speaker"])) for s in t["segments"]]
            t["said"], t["kind"] = d.get("recorded"), "call" if (d.get("meta") or {}).get("direction") in ("in", "out") else "meeting"
            t["audio"] = d["files"][0]
            name = Path(d["files"][0]).stem
        else:
            t, name = d, p.stem
            t.setdefault("kind", "meeting")
            audio = next((a for a in (root.parent / "audio").glob(p.stem + ".*")), None)
            if audio and "audio" not in t:
                t["audio"] = str(audio)
        (root / "items" / f"{name}.json").write_text(json.dumps(t, ensure_ascii=False, indent=1))
        print(name, len(t["segments"]), "реплик")


DRAFT = """Ты размечаешь расшифровку разговора для проверки выписки задач. Нужно найти всё, что человек в разговоре
взял на себя или ему поручили сделать, включая сказанное вскользь (встречное "ты сделаешь это, я тогда то" - две
задачи), и бытовое (купить, забрать). Не задачи: то, что делают прямо сейчас в разговоре, пожелания без исполнителя,
уже сделанное. Ответ - только JSON-объект:
{"tasks": [{"who": "кто делает, как подписан в тексте", "what": "глагол и предмет", "when": "срок как прозвучал или пусто",
"about": "третий человек, которого касается, или пусто", "items": ["пункты, если это список"], "time": "мм:сс"}],
"decisions": ["что решили"], "rejected": ["что решили не делать"], "open": ["что осталось нерешённым"],
"numbers": [{"text": "число как прозвучало и к чему", "time": "мм:сс"}]}"""


def draft(root):
    """Два прогона 14B с размышлениями: задачи из обоих - уверенные, из одного - помечены для проверки."""
    (root / "gold").mkdir(exist_ok=True)
    for p in sorted((root / "items").glob("*.json")):
        out = root / "gold" / p.name
        if out.exists():
            continue
        item = json.loads(p.read_text())
        runs = []
        for _ in range(2):
            run_ = {}
            for w in windows(item):
                a = llm(DRAFT, w, 6000, think=True)
                try:
                    part = json.loads(a[a.find("{"):a.rfind("}") + 1])
                except ValueError:
                    continue
                for k, v in part.items():
                    run_.setdefault(k, []).extend(v if isinstance(v, list) else [])
            runs.append(run_)
        tasks = []
        for i, run in enumerate(runs):
            for t in run.get("tasks", []):
                twin = next((x for x in tasks if x["_run"] != i and same(x, t, root)), None)
                if twin:
                    twin["_sure"] = True
                elif not any(same(x, t, root) for x in tasks if x["_run"] == i):
                    tasks.append(dict(t, _run=i, _sure=False))
        gold = {k: runs[0].get(k, []) for k in ("decisions", "rejected", "open", "numbers")}
        gold["tasks"] = [{k: v for k, v in t.items() if k != "_run"} for t in tasks]
        gold["checked"] = False
        out.write_text(json.dumps(gold, ensure_ascii=False, indent=1))
        print(p.stem, len(gold["tasks"]), "задач,", sum(t["_sure"] for t in gold["tasks"]), "в обоих прогонах")


def windows(item, size=8000):
    """Окна по границам реплик: длинная встреча целиком не помещается в память вместе с размышлениями."""
    out, cur = [], ""
    for s, who, t in replies(item):
        line = f"[{clock(s)}] {who}: {t}"
        if cur and len(cur) + len(line) > size:
            out.append(cur)
            cur = ""
        cur += ("\n" if cur else "") + line
    return out + [cur] if cur else out


# Проверен на 305 парах, где сошлись два человека: согласие 91%.
JUDGE_SYS = """Тебе дают задачу из разметки разговора и кандидата, которого выписала программа из того же места разговора.
Засчитать кандидата можно, только если это то же самое дело: то же действие с тем же предметом, пусть короче или
другими словами. Не то же самое: другое действие на ту же тему; часть или соседний шаг другой задачи; общая фраза
без предмета ("доделать", "сделать сейчас", "посмотреть страницы"), по которой задачу не узнать; то, что показывают
или делают прямо в разговоре.
Ответ одним словом: да или нет."""


def same(a, b, root, cache={}):
    if norm(a.get("who")) != norm(b.get("who")) or abs(seconds(a.get("time")) - seconds(b.get("time"))) > WINDOW:
        return False
    x, y = full(a), full(b)
    if x.lower() == y.lower():
        return True
    path = root / "judge-strict.json"
    if not cache:
        cache.update(json.loads(path.read_text()) if path.exists() else {"_": 0})
    key = " || ".join(sorted([x, y]))
    if key in labels(root):
        return labels(root)[key]
    if key not in cache:
        cache[key] = llm(JUDGE_SYS, f"Задача из разметки: {y}\nКандидат: {x}", 8).strip().lower().startswith("да")
        path.write_text(json.dumps(cache, ensure_ascii=False, indent=1))
    return cache[key]


def labels(root, cache={}):
    """Пары, которые разметили люди: judge-audit.json и метки к нему judge-audit-<кто>.json ({номер: 0 или 1}).
    Где метки всех сошлись, решают они, а не судья."""
    if not cache:
        cache["_"] = None
        audit = root / "judge-audit.json"
        votes = [json.loads(f.read_text()) for f in sorted(root.glob("judge-audit-*.json"))
                 if f.stem != "judge-audit-judge" and not f.stem.startswith("judge-audit-summary")]
        votes = [v.get("labels", v) for v in votes]
        for p in json.loads(audit.read_text()) if audit.exists() and votes else []:
            got = {int(v[str(p["id"])]) for v in votes if str(p["id"]) in v}
            if len(got) == 1 and all(str(p["id"]) in v for v in votes):
                cache[" || ".join(sorted([p["gold"], p["cand"]]))] = bool(got.pop())
    return cache


def norm(who):
    return (who or "").strip().lower().replace("ё", "е")


def full(t):
    items = [i for i in (t.get("items") or []) if i]
    return (t.get("what") or "") + (": " + ", ".join(items) if items else "")


def run(root, name, llm_name):
    out = root / "runs" / name
    out.mkdir(parents=True, exist_ok=True)
    cli = Path(__file__).resolve().parents[2] / ".build/debug/simple-talk"
    for p in sorted((root / "items").glob("*.json")):
        if (out / p.name).exists():
            continue
        res = subprocess.run([str(cli), "extract", "--llm", llm_name, str(p)], capture_output=True, text=True)
        if res.returncode != 0:
            print(p.stem, "ошибка:", res.stderr.strip().splitlines()[-1:] or res.returncode)
            continue
        d = json.loads(res.stdout.strip().splitlines()[-1])
        tasks = [{"who": x["who"], "what": x["what"], "when": x.get("due", ""), "about": x.get("about") or "",
                  "items": x.get("items") or [], "time": clock(x.get("at", 0))} for x in d.get("promises", [])]
        (out / p.name).write_text(json.dumps({"tasks": tasks, "summary": d.get("summary")}, ensure_ascii=False, indent=1))
        print(p.stem, len(tasks), "задач")


def suggest(root, names):
    """Задачи прогонов, которых нет в черновике: без них разметка знала бы только то, что нашёл черновик."""
    out = {}
    for p in sorted((root / "gold").glob("*.json")):
        gold = json.loads(p.read_text())
        extra = []
        for name in names:
            path = root / "runs" / name / p.name
            for r in json.loads(path.read_text())["tasks"] if path.exists() else []:
                known = gold["tasks"] + extra
                if not any(same(dict(r, who=w["who"]), w, root) for w in known):
                    extra.append(dict(r, _from=name))
        out[p.name] = extra
    return out


def topics(root):
    """<набор>/topics.json, файл местный: {"<тема>": {"items": ["<запись>", ...] по порядку дат,
    "me": {"<запись>": "голос 1"}}} - какая подпись в каждой записи у пользователя."""
    p = root / "topics.json"
    return json.loads(p.read_text()) if p.exists() else {}


def number(stem):
    m = re.search(r"_(\+\d+)", stem)
    return m.group(1) if m else None


def previous(root, stem, kind):
    """Прошлые записи для контекста, по порядку: по теме из topics.json или по номеру телефона собеседника."""
    if kind == "topic":
        for t in topics(root).values():
            if stem in t["items"]:
                return t["items"][:t["items"].index(stem)], t.get("me", {})
        return [], {}
    n = number(stem)
    if not n:
        return [], {}
    stems = sorted(p.stem for p in (root / "items").glob("*.json") if number(p.stem) == n)
    return stems[:stems.index(stem)], {}


SUMMARY_JUDGE = """Тебе дают выжимку разговора и один пункт. Есть ли этот пункт в выжимке по смыслу, пусть другими словами?
Ответ одним словом: да или нет."""


def in_summary(point, summary, root, cache={}):
    path = root / "judge.json"
    if not cache:
        cache.update(json.loads(path.read_text()) if path.exists() else {"_": 0})
    key = "сводка || " + point + " || " + hashlib.sha1(summary.encode()).hexdigest()[:12]
    if key not in cache:
        cache[key] = llm(SUMMARY_JUDGE, f"Выжимка:\n{summary}\n\nПункт: {point}", 8).strip().lower().startswith("да")
        path.write_text(json.dumps(cache, ensure_ascii=False, indent=1))
    return cache[key]


def points(gold):
    return [x for k in ("decisions", "rejected", "open") for x in gold.get(k, []) if isinstance(x, str) and x.strip()]


def score_summary(root, names):
    """Пункты - decisions, rejected и open из разметки; утечки - пункты прошлых записей темы или собеседника,
    которых нет в разметке этой записи, но судья нашёл их в выжимке."""
    golds = {p.name: json.loads(p.read_text()) for p in sorted((root / "gold").glob("*.json"))}
    print(f"{'что меряем':24} {'пункты':>8} {'цифры':>8} {'утечки':>8}  пунктов/нашлось, чисел/верно, утечек/проверено")
    for name in names:
        pts = hit = nums = numhit = leaks = checked = 0
        for file, gold in golds.items():
            path = root / "runs" / name / file
            summary = (json.loads(path.read_text()).get("summary") or "") if path.exists() else ""
            for p in points(gold):
                pts += 1
                hit += bool(summary) and in_summary(p, summary, root)
            for n in gold.get("numbers", []):
                digits = re.findall(r"\d+", n.get("text", "") if isinstance(n, dict) else str(n))
                if digits:
                    nums += 1
                    numhit += bool(summary) and all(d in summary for d in digits)
            if not summary:
                continue
            mine = points(gold)
            for kind in ("topic", "person"):
                for prev in previous(root, Path(file).stem, kind)[0]:
                    g = golds.get(prev + ".json", {})
                    for p in points(g):
                        if any(same_text(p, m) for m in mine):
                            continue
                        checked += 1
                        leaks += in_summary(p, summary, root)
        print(f"{name:24} {hit / max(pts, 1):8.0%} {numhit / max(nums, 1):8.0%} {leaks:8}  {pts}/{hit}, {nums}/{numhit}, {leaks}/{checked}")


def same_text(a, b):
    wa, wb = {norm(w)[:5] for w in a.split()}, {norm(w)[:5] for w in b.split()}
    return len(wa & wb) / max(1, min(len(wa), len(wb))) >= 0.6


def roots(text):
    return {norm(w)[:5] for w in re.findall(r"[\w-]+", text) if len(w) > 2}


def audit(root, names):
    """Пары для людей из прогонов: задача разметки x кандидат в пределах окна, ещё не размеченные, с общей основой
    слова. Без общей основы на первых 317 парах совпали 2 из 57, такие пары считаем несовпавшими.
    Дописывает judge-audit.json, номера продолжаются."""
    path = root / "judge-audit.json"
    have = json.loads(path.read_text()) if path.exists() else []
    known = {(p["record"], p["gold"], p["cand"]) for p in have}
    n = max((p["id"] for p in have), default=-1) + 1
    added = 0
    for gp in sorted((root / "gold").glob("*.json")):
        want = json.loads(gp.read_text())["tasks"]
        for name in names:
            run = root / "runs" / name / gp.name
            for r in json.loads(run.read_text())["tasks"] if run.exists() else []:
                for w in want:
                    x, y = full(w), full(r)
                    if abs(seconds(w["time"]) - seconds(r["time"])) > WINDOW or (gp.stem, x, y) in known or x.lower() == y.lower():
                        continue
                    known.add((gp.stem, x, y))
                    if roots(x) & roots(y):
                        have.append({"id": n, "record": gp.stem, "gold_time": w["time"], "gold": x, "cand_time": r["time"], "cand": y})
                        n += 1
                        added += 1
    path.write_text(json.dumps(have, ensure_ascii=False, indent=1))
    print("новых пар для людей:", added, "всего в файле:", len(have))


def pairs(want, got, root):
    """Наибольшее паросочетание задач разметки и ответа: первый подошедший по порядку кандидат может занять
    чужую задачу, и верный кандидат тогда уходит в лишние. Возвращает {номер в ответе: номер в разметке}."""
    edges = [[j for j, r in enumerate(got) if (roots(full(r)) & roots(full(w)) or " || ".join(sorted([full(w), full(r)])) in labels(root))
              and same(dict(r, who=w["who"]), w, root)] for w in want]
    match = {}

    def take(i, seen):
        for j in edges[i]:
            if j not in seen:
                seen.add(j)
                if j not in match or take(match[j], seen):
                    match[j] = i
                    return True
        return False

    for i in range(len(want)):
        take(i, set())
    return match


def score(root, names, only=None):
    golds = {p.name: json.loads(p.read_text()) for p in sorted((root / "gold").glob("*.json"))
             if not only or any(o in p.name for o in only)}
    unchecked = [n for n, g in golds.items() if not g.get("checked")]
    if unchecked:
        print("разметка не проверена человеком:", ", ".join(unchecked))
    print(f"{'что меряем':24} {'полнота':>8} {'точность':>9} {'кто':>6} {'срок есть':>10}  задач (разметка/ответ/совпало), "
          "из совпавших решил судья без людей")
    for name in names:
        g_all = r_all = hit = who_ok = due_ok = due_n = alone = 0
        for file, gold in golds.items():
            path = root / "runs" / name / file
            got = json.loads(path.read_text())["tasks"] if path.exists() else []
            want = gold["tasks"]
            for j, i in pairs(want, got, root).items():
                w = want[i]
                hit += 1
                alone += " || ".join(sorted([full(w), full(got[j])])) not in labels(root) and full(w).lower() != full(got[j]).lower()
                who_ok += norm(got[j].get("who")) == norm(w.get("who"))
                if w.get("when"):
                    due_n += 1
                    due_ok += bool(got[j].get("when"))
            g_all += len(want)
            r_all += len(got)
        rec, prec = hit / max(g_all, 1), hit / max(r_all, 1)
        print(f"{name:24} {rec:8.0%} {prec:9.0%} {who_ok / max(hit, 1):6.0%} {due_ok / max(due_n, 1):10.0%}  "
              f"{g_all}/{r_all}/{hit}, {alone}")


def main():
    cmd, root = sys.argv[1], Path(sys.argv[2]).expanduser()
    if cmd == "items":
        items(root, sys.argv[3:])
    elif cmd == "draft":
        draft(root)
    elif cmd == "run":
        llm_name = sys.argv[sys.argv.index("--llm") + 1] if "--llm" in sys.argv else JUDGE
        run(root, sys.argv[3], llm_name)
    elif cmd == "score":
        only = next((a[len("--items="):].split(",") for a in sys.argv if a.startswith("--items=")), None)
        score(root, [a for a in sys.argv[3:] if not a.startswith("--items=")], only)
    elif cmd == "audit":
        audit(root, sys.argv[3:])
    elif cmd == "score-summary":
        score_summary(root, sys.argv[3:])
    elif cmd == "accept":
        for name, gold in json.loads(Path(sys.argv[3]).expanduser().read_text()).items():
            (root / "gold" / name).write_text(json.dumps(gold, ensure_ascii=False, indent=1))
            print(name, len(gold["tasks"]), "задач", "проверено" if gold.get("checked") else "")
    elif cmd == "review":
        from review import page

        out = root / "review.html"
        out.write_text(page(root, suggest(root, sys.argv[3:])))
        print("откройте в браузере:", out)


if __name__ == "__main__":
    main()
