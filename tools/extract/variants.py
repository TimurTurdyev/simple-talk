"""Варианты выписки задач на одном наборе, чтобы сравнить их score, не трогая приложение.

Каждый вариант пишет runs/<вариант>/<запись>.json в том же виде, что extract.py run, так что score общий.
Запуск питоном окружения воркера: python variants.py <набор> <вариант>...

  app          конвейер приложения один в один: подсказка из Swift, окна, стоп-лист, склейка повторов
  no-vague     app без стоп-листа расплывчатых глаголов
  no-dedup     app без склейки повторов
  no-rules     app без того и другого
  open-prompt  те же правила, подсказка без запретов "только явное, не пожелания"
  two-step     сначала моменты с цитатой, потом по каждому моменту отдельный вопрос с окрестностью
  per-speaker  один вопрос на каждого говорящего: что обещал он и что ему поручили
  from-summary сначала выжимка куска, из неё задачи, время - по ближайшей реплике
  episodes     open-prompt, но куски по смене темы, а не окна по 6000 знаков
  episodes-roles  то же с заголовком куска: роли из начала встречи и о чём был прошлый кусок
  clean-line   open-prompt по чистой линии: модель называет лишние реплики, их выкидываем, остальное как есть
  topic-gold   open-prompt с контекстом темы (выжимки и открытые задачи прошлых встреч темы, задачи из разметки)
  topic-own    то же, но задачи прошлых встреч из своих же ответов, как будет в приложении
  summary      выжимка приложения; summary-person и summary-topic - с контекстом прошлых разговоров
  summary-episodes  выжимка из заметок по кускам темы (тема, решения, цифры, открытое), заметки тоже в ответе
  summary-strict    из тех же заметок, но строже: до 7 строк в разделе, сверка отказов, число только с предметом
  all          всё подряд (без topic и summary)
  <вариант>2   тот же вариант ещё раз, чтобы увидеть разброс между прогонами

Голосование готовых прогонов: python variants.py <набор> vote <сколько минимум> <прогон>...
Задача остаётся, если её нашли хотя бы столько прогонов; исполнитель - кого назвали чаще.

Проверка готового прогона: python variants.py <набор> verify <прогон> [think] [screen]
По каждой задаче отдельный вопрос с окрестностью: взялся ли кто-то за это дело и кто; screen - ещё и не показ ли это
на экране прямо сейчас. Пишет runs/verify[-think][-screen]-<прогон>.

Склейка повторов по всей встрече: python variants.py <набор> dedup <прогон>. Пишет runs/dedup-<прогон>.

Темы: python variants.py <набор> repeats <прогон> - повторы дел прошлых встреч темы среди новых, по паре строгий
вопрос; python variants.py <набор> closed - дела прошлых встреч, названные в новой встрече сделанными. Дела прошлых
встреч берутся из разметки, пишут runs/repeats-<прогон>.json и runs/closed.json со всеми парами и ответами.

Итоговый проход: python variants.py <набор> final <прогон>
По концу длинной встречи склеить повторы, убрать отменённое, добавить пропущенное. Пишет runs/final-<прогон>.
"""

import json
import math
import re
from collections import Counter
import sys
import textwrap
from pathlib import Path

import extract

VAGUE = {"сделать", "поправить", "исправить", "доработать", "реализовать", "показать",
         "продемонстрировать", "попробовать", "посмотреть", "подумать", "проверить"}
APP_WINDOW = 6000


def swift_prompt(name):
    src = (extract.SOURCES / "PromptTexts.swift").read_text()
    m = re.search(rf'"{name}": """\n(.*?)\n\s*"""', src, re.S)
    return textwrap.dedent(m.group(1))


def norm(w):
    s = w.lower().replace("ё", "е")
    s = re.sub(r"^[^\w]+|[^\w]+$", "", s)
    return s


def stems(text):
    return {norm(w)[:5] for w in re.findall(r"[\w-]+", text) if len(norm(w)) > 2}


def parse(answer):
    a, b = answer.find("["), answer.rfind("]")
    try:
        items = json.loads(answer[a:b + 1]) if a >= 0 and b > a else []
    except ValueError:
        return []
    out = []
    for x in items:
        if not isinstance(x, dict):
            continue
        t = {k: (x.get(k) or "").strip() if isinstance(x.get(k), str) else "" for k in ("who", "what", "when", "about", "time")}
        t["items"] = [i.strip() for i in (x.get("items") or []) if isinstance(i, str) and i.strip()]
        if t["what"]:
            out.append(t)
    return out


def same_app(a, b):
    """Склейка повторов как в приложении: тот же исполнитель и почти те же слова рядом по времени или везде."""
    if norm(a["who"]) != norm(b["who"]):
        return False
    wa = {norm(w) for w in a["what"].lower().split()}
    wb = {norm(w) for w in b["what"].lower().split()}
    overlap = len(wa & wb) / max(1, min(len(wa), len(wb)))
    return overlap >= 1 or (abs(extract.seconds(a["time"]) - extract.seconds(b["time"])) <= 30 and overlap >= 0.5)


def rules(tasks, speakers, vague=True, dedup=True):
    out = []
    for t in tasks:
        if vague and norm(t["what"]) in VAGUE:
            continue
        if dedup and any(same_app(t, x) for x in out):
            continue
        if t["about"] and (norm(t["about"]) in {norm(s) for s in speakers} or norm(t["about"]) == "я"):
            t["about"] = ""
        out.append(t)
    return out


def context(item, at, span=45):
    return "\n".join(f"[{extract.clock(s)}] {who}: {t}" for s, who, t in extract.replies(item) if abs(s - at) <= span)


def nearest(item, text, lo, hi):
    """Реплика в окне, больше всего похожая на текст задачи: время для задачи без таймкода."""
    want = stems(text)
    best = max(((len(want & stems(t)), s) for s, _, t in extract.replies(item) if lo <= s <= hi), default=(0, lo))
    return extract.clock(best[1])


SUMMARY = swift_prompt("summarySystem")

OPEN = """Ты выписываешь из расшифровки разговора дела: что кто-то взял на себя или поручил другому, включая
сказанное вскользь и бытовое (купить, забрать, отвезти). Не дела: то, что уже сделано, и то, что делают прямо
сейчас по ходу разговора.
Ответ - только JSON-массив без пояснений: [{"who": "кто делает", "what": "что сделать", "when": "срок как прозвучал или пусто", "about": "кого ещё касается или пусто", "items": ["пункт списка"], "time": "мм:сс где прозвучало"}].
"who" - кто взял дело на себя: если говорящий сам обещает сделать - он; если он просит собеседника - собеседник.
Говорящих называй, как они подписаны в тексте ("голос 2"); по обращениям в речи не угадывай.
"what" - глагол и предмет словами из разговора. Пользователь в разговоре - "я". Если дел нет, ответ: []."""

# Подсказка, с которой приложение выписывало задачи, пока умело это.
PROMPT = OPEN

FIND = """В расшифровке разговора найди моменты, где кто-то берёт на себя дело или поручает его другому, включая
сказанное вскользь и бытовое. Ответ - только JSON-массив: [{"time": "мм:сс", "quote": "фраза из текста дословно"}].
Если таких моментов нет, ответ: []."""

DETAIL = """Вот кусок разговора и момент в нём. Опиши дело из этого момента одним JSON-объектом без пояснений:
{"who": "кто делает", "what": "что сделать", "when": "срок как прозвучал или пусто", "about": "третий человек, которого касается, или пусто", "items": ["пункты, если это список"], "time": "мм:сс"}.
"who" - кто взял дело на себя: если говорящий сам обещает - он; если просит собеседника - собеседник. Говорящих
называй, как они подписаны в тексте; пользователь - "я". "what" - глагол и предмет словами из разговора.
Если это не дело (уже сделано, пожелание без исполнителя, делают прямо сейчас), ответ: null."""

FROM_SUMMARY = """Вот выжимка части разговора. Выпиши из неё дела: кто что будет делать.
Ответ - только JSON-массив: [{"who": "кто делает, как назван в выжимке", "what": "что сделать", "when": "срок или пусто", "about": "кого ещё касается или пусто", "items": ["пункт списка"]}].
Если дел нет, ответ: []."""


def app(item, prompt=PROMPT, vague=True, dedup=True, ctx="", cut=None, head=None):
    speakers = {s["speaker"] for s in item["segments"]}
    found = []
    parts = cut(item) if cut else extract.windows(item, APP_WINDOW)
    for n, w in enumerate(parts):
        top = "\n\n".join(x for x in (ctx, head(item, parts, n) if head else "") if x)
        tasks = rules(parse(extract.llm(prompt, (top + "\n\n" if top else "") + w, 1200)), speakers, vague, dedup)
        found += [t for t in tasks if not dedup or not any(same_app(t, x) for x in found)]
    return found


BOUNDARY = re.compile(r"^(так[,.]|дальше[.,]|ладно[,.]|теперь\b|следующ|всё[,.] это мы закрыли|по поводу|так, ладно|"
                      r"ну, в общем|в общем, подытож|давай дальше|вот теперь|давайте так|ну всё|кстати)", re.I)


def episodes(item, short=600, least=180, most=9000, span=120):
    """Нарезка по смене темы: связность соседних двух минут по общим основам слов (как TextTiling)
    и фразы-переходы; короткая запись - один кусок. Куски не короче least секунд и не длиннее most знаков."""
    rs = extract.replies(item)
    lines = [f"[{extract.clock(s)}] {who}: {t}" for s, who, t in rs]
    if not rs or rs[-1][0] < short:
        return ["\n".join(lines)]
    st = [stems(t) for _, _, t in rs]
    starts = [s for s, _, _ in rs]

    def around(i):
        left = set().union(*[st[k] for k in range(i) if starts[i] - starts[k] <= span] or [set()])
        right = set().union(*[st[k] for k in range(i, len(rs)) if starts[k] - starts[i] < span] or [set()])
        return len(left & right) / max(1, len(left | right))

    gap = [around(i) if i else 1.0 for i in range(len(rs))]
    depth = []
    for i, g in enumerate(gap):
        lo = [gap[k] for k in range(len(rs)) if 0 < starts[i] - starts[k] <= 2 * span]
        hi = [gap[k] for k in range(len(rs)) if 0 < starts[k] - starts[i] <= 2 * span]
        d = (max(lo, default=g) - g) + (max(hi, default=g) - g)
        depth.append(d + (0.1 if BOUNDARY.match(rs[i][2].strip()) and len(rs[i][2].split()) >= 6 else 0))
    real = sorted(d for d in depth[1:] if d > 0)
    bar = real[len(real) * 3 // 4] if real else 1.0
    cuts = []
    for i in sorted(range(1, len(rs)), key=lambda i: -depth[i]):
        if depth[i] < bar:
            break
        if all(abs(starts[i] - starts[c]) >= least for c in cuts) and starts[i] >= least and starts[-1] - starts[i] >= least:
            cuts.append(i)

    def size(a, b):
        return sum(len(x) + 1 for x in lines[a:b])

    bounds = [0] + sorted(cuts) + [len(rs)]
    changed = True
    while changed:
        changed = False
        for a, b in zip(bounds, bounds[1:]):
            if size(a, b) > most and b - a > 1:
                bounds.append(max(range(a + 1, b), key=lambda i: depth[i]))
                bounds.sort()
                changed = True
                break
    out = []
    for a, b in zip(bounds, bounds[1:]):
        if out and size(a, b) < 800:
            out[-1] += "\n" + "\n".join(lines[a:b])
        else:
            out.append("\n".join(lines[a:b]))
    return out


def two_step(item):
    speakers = {s["speaker"] for s in item["segments"]}
    found = []
    for w in extract.windows(item, APP_WINDOW):
        a = extract.llm(FIND, w, 1500)
        for c in parse_any(a):
            at = extract.seconds(c.get("time", ""))
            near = context(item, at, 90)
            if len(stems(c.get("quote", "")) & stems(near)) < max(1, len(stems(c.get("quote", ""))) / 2):
                continue
            d = extract.llm(DETAIL, context(item, at) + f"\n\nМомент [{extract.clock(at)}]: {c.get('quote', '')}", 300)
            tasks = parse("[" + d[d.find("{"):d.rfind("}") + 1] + "]") if "{" in d else []
            for t in tasks:
                t["time"] = t["time"] or extract.clock(at)
            found += [t for t in rules(tasks, speakers) if not any(same_app(t, x) for x in found)]
    return found


def parse_any(answer):
    a, b = answer.find("["), answer.rfind("]")
    try:
        items = json.loads(answer[a:b + 1]) if a >= 0 and b > a else []
    except ValueError:
        return []
    return [x for x in items if isinstance(x, dict)]


def per_speaker(item):
    speakers = sorted({s["speaker"] for s in item["segments"]})
    found = []
    for w in extract.windows(item, APP_WINDOW):
        for s in speakers:
            if f"] {s}: " not in w:
                continue
            ask = PROMPT + f'\nСейчас выпиши только дела, где исполнитель - "{s}": что {s} пообещал сам или что ему поручили.'
            tasks = parse(extract.llm(ask, w, 1200))
            for t in tasks:
                t["who"] = s
            found += [t for t in rules(tasks, speakers) if not any(same_app(t, x) for x in found)]
    return found


def from_summary(item):
    speakers = {s["speaker"] for s in item["segments"]}
    system = SUMMARY.replace("Задачи не выписывай - их выписывают отдельно.\n",
                             'В "Договорились" пиши и то, кто что будет делать.\n')
    found = []
    for w in extract.windows(item, APP_WINDOW):
        lo, hi = extract.seconds(w[1:w.find("]")]), extract.seconds(w[w.rfind("\n[") + 2:].split("]")[0])
        summary = extract.llm(system, w, 2048)
        tasks = parse(extract.llm(FROM_SUMMARY, summary, 1200))
        for t in tasks:
            t["time"] = nearest(item, t["what"] + " " + " ".join(t["items"]), lo, hi)
        found += [t for t in rules(tasks, speakers) if not any(same_app(t, x) for x in found)]
    return found


def past(root, stem, kind, tasks_from):
    """Контекст прошлых записей: выжимки из прогона приложения и открытые задачи; подписи голосов прошлых встреч
    переводятся так, как сделала бы голосовая книга: голос пользователя - "я", остальные помечены встречей."""
    prev, me = extract.previous(root, stem, kind)
    out = []
    for s in prev:
        my = me.get(s, "")
        label = lambda who: "я" if who == "я" or (my and who.lower() == my) else f"{who} (прошлая встреча {s[:7].strip('., ')})"
        run = root / "runs" / "qwen3-14b" / f"{s}.json"
        summary = json.loads(run.read_text()).get("summary", "") if run.exists() else ""
        if my:
            summary = re.sub(my, "я", summary, flags=re.I)
        src = root / ("gold" if tasks_from == "gold" else f"runs/{tasks_from}") / f"{s}.json"
        tasks = json.loads(src.read_text())["tasks"] if src.exists() else []
        lines = [f"- {label(t['who'])}: {t['what']}" for t in tasks if not t.get("done")]
        out.append(f"### Прошлый разговор {s[:7].strip('., ')}\n{summary.strip()}\n\nОткрытые дела с него:\n" + ("\n".join(lines) or "нет"))
    return "" if not out else ("Для справки, что было раньше по этой же теме (не выписывай оттуда, только учитывай, кто что уже делает):\n\n"
                               + "\n\n".join(out) + "\n\nТеперь текущий разговор:")


def summary(item, ctx=""):
    text = "\n".join(f"{who}: {t}" for _, who, t in extract.replies(item))
    head = f"Для справки, прошлые разговоры (не пересказывай их, только учитывай):\n{ctx}\n\nРасшифровка:\n" if ctx else ""
    return extract.llm(SUMMARY, head + text, 2048)


ROLES = """Вот начало разговора. Кто в нём ведёт показ (экран, документ) и диктует замечания, и кто будет делать доработки,
о которых говорят? Говорящих называй, как они подписаны в тексте. Если такого нет, пусто.
Ответ - только JSON-объект: {"screen": "кто показывает", "doer": "кто делает доработки", "why": "короткая цитата-довод"}."""
FILLER = {"сейчас", "просто", "вообще", "значит", "короче", "потому", "получается", "который", "которые", "смотри",
          "давайте", "давай", "нормально", "понятно", "хорошо", "сделать", "можно", "нужно", "будет", "чтобы"}


def roles(item, parts, n, cache={}):
    """Заголовок куска: роли из начала встречи (подсказка, не замена) и о чём был прошлый кусок."""
    if len(parts) == 1:
        return ""
    key = item["segments"][0]["start"], item["segments"][-1]["end"], len(item["segments"])
    if key not in cache:
        a = extract.llm(ROLES, parts[0][:6000], 200)
        try:
            cache[key] = json.loads(a[a.find("{"):a.rfind("}") + 1])
        except ValueError:
            cache[key] = {}
    r = cache[key]
    out = []
    if r.get("screen") or r.get("doer"):
        bits = [f"{r['screen']} ведёт показ и диктует замечания" if r.get("screen") else "",
                f"доработки делает {r['doer']}" if r.get("doer") else ""]
        why = f' ("{r["why"]}")' if r.get("why") else ""
        out.append("Для справки о ролях: " + "; ".join(b for b in bits if b) + why
                   + ". Это подсказка: исполнителя каждого дела всё равно определяй по тексту.")
    if n:
        words = Counter(w.lower() for w in re.findall(r"[А-Яа-яЁё]{6,}", parts[n - 1]))
        top = [w for w, c in words.most_common(15) if c >= 2 and w not in FILLER][:3]
        if top:
            out.append("Предыдущий кусок разговора был про: " + ", ".join(top) + ".")
    return "\n".join(out)


CLEAN = """Вот кусок расшифровки, реплики пронумерованы. Перечисли номера реплик, которые не нужны, чтобы понять, о чём
говорили и договорились: проверка связи и звука, пустые поддакивания ("угу", "да-да"), болтовня не по делу (погода,
ремонт, животные), отступления, не связанные с темой разговора. Реплики по делу, даже скучные, оставь.
Ответ - только JSON-массив номеров, например [3, 7]. Если выкидывать нечего, ответ: []."""


def clean(item):
    """Чистая линия: модель только называет лишние реплики, остальной текст не меняется."""
    rs = extract.replies(item)
    drop, part = set(), []
    for i, r in enumerate(rs + [None]):
        line = f"{i}. [{extract.clock(r[0])}] {r[1]}: {r[2]}" if r else ""
        if part and (not r or sum(len(x) for x in part) + len(line) > APP_WINDOW):
            a = extract.llm(CLEAN, "\n".join(part), 400)
            try:
                drop |= {int(x) for x in json.loads(a[a.find("["):a.rfind("]") + 1]) if str(x).isdigit()}
            except ValueError:
                pass
            part = []
        part.append(line)
    out, cur = [], ""
    for i, (s, who, t) in enumerate(rs):
        if i in drop:
            continue
        line = f"[{extract.clock(s)}] {who}: {t}"
        if cur and len(cur) + len(line) > APP_WINDOW:
            out.append(cur)
            cur = ""
        cur += ("\n" if cur else "") + line
    print("  чистая линия: выкинуто", len(drop), "из", len(rs), "реплик", flush=True)
    return out + [cur] if cur else out


FINAL = """Вот конец разговора, где подводят итог, и пронумерованный список дел, выписанных из всего разговора.
Сверь список с итогом и ответь только JSON-объектом:
{"same": [[номера дел, которые записаны несколько раз и означают одно дело]], "drop": [номера дел, от которых в итоге отказались],
"add": [{"who": "кто делает", "what": "что сделать", "when": "срок или пусто", "time": "мм:сс"}]}
В "add" - дела, названные в итоге, которых нет в списке. Говорящих называй, как они подписаны в тексте.
Если менять нечего: {"same": [], "drop": [], "add": []}."""

SUM = re.compile(r"подыто|в общем|итак|давайте так|резюмир|по итогу|итого", re.I)


def final(root, base):
    """Проход по итоговому куску встречи поверх готового прогона: склеить повторы, убрать отменённое, добавить пропущенное."""
    out = root / "runs" / f"final-{base}"
    out.mkdir(parents=True, exist_ok=True)
    for p in sorted((root / "items").glob("*.json")):
        if (out / p.name).exists():
            continue
        item = json.loads(p.read_text())
        tasks = json.loads((root / "runs" / base / p.name).read_text())["tasks"]
        rs = extract.replies(item)
        end = rs[-1][0] if rs else 0
        if end >= 600 and tasks:
            marks = [s for s, _, t in rs if s >= end * 2 / 3 and SUM.search(t)]
            start = min(marks[-1] if marks else end, end * 0.85)
            tail = "\n".join(f"[{extract.clock(s)}] {who}: {t}" for s, who, t in rs if s >= start)[-9000:]
            listed = "\n".join(f"{i + 1}. [{t['time']}] {t['who']}: {extract.full(t)}" for i, t in enumerate(tasks))
            a = extract.llm(FINAL, f"Конец разговора:\n{tail}\n\nДела:\n{listed}", 1500)
            try:
                d = json.loads(a[a.find("{"):a.rfind("}") + 1])
            except ValueError:
                d = {}
            gone = {int(x) - 1 for x in d.get("drop") or [] if str(x).isdigit()}
            for group in d.get("same") or []:
                ids = sorted(int(x) - 1 for x in group if str(x).isdigit() and 0 < int(x) <= len(tasks))
                gone |= set(ids[1:])
            tasks = [t for i, t in enumerate(tasks) if i not in gone]
            for t in parse(json.dumps(d.get("add") or [], ensure_ascii=False)):
                t["time"] = t["time"] or extract.clock(start)
                tasks.append(t)
        (out / p.name).write_text(json.dumps({"tasks": tasks}, ensure_ascii=False, indent=1))
        print(out.name, p.stem, len(tasks), "задач", flush=True)


NOTES = """Вот кусок разговора. Запиши заметки по нему, только то, что есть в тексте, у каждой строки таймкод [мм:сс]:
Тема: одна строка, о чём этот кусок.
Решения: что решили или от чего прямо отказались.
Цифры: числа ровно как прозвучали и к чему относятся.
Открыто: что осталось нерешённым или надо уточнить.
Раздел без содержания пропусти. Говорящих называй, как они подписаны в тексте."""


def summary_episodes(item):
    """Выжимка в два шага: заметки по каждому куску темы, потом выжимка из заметок."""
    parts = episodes(item)
    if len(parts) == 1:
        return {"summary": summary(item)}
    notes = [extract.llm(NOTES, w, 700) for w in parts]
    text = "\n\n".join(f"### Кусок {i + 1} (с {w[1:6]})\n{n.strip()}" for i, (w, n) in enumerate(zip(parts, notes)))
    head = "Это не расшифровка, а заметки по кускам разговора по порядку. Составь выжимку всего разговора по ним.\n\n"
    return {"summary": extract.llm(SUMMARY, head + text, 2048), "notes": text}


STRICT = """
Это заметки длинной встречи, в них много повторов: сливай одно и то же из разных кусков в одну строку.
В "Договорились" и "Не решили" не больше 7 строк, самое важное для участника. Каждую строку "Договорились" сверь
с заметками: если там от этого отказались, пиши "решили не ...", а не наоборот. В "Не решили" только то, что
в заметках прямо названо открытым. Число пиши вместе с тем, к чему оно относится; без пары не пиши."""


def summary_strict(root, stem, item):
    """Второй шаг S1 строже: те же заметки из runs/summary-episodes, выжимка с ограничением и сверкой отказов."""
    src = json.loads((root / "runs" / "summary-episodes" / f"{stem}.json").read_text())
    if "notes" not in src:
        return {"summary": src["summary"]}
    head = "Это не расшифровка, а заметки по кускам разговора по порядку. Составь выжимку всего разговора по ним.\n\n"
    return {"summary": extract.llm(SUMMARY + STRICT, head + src["notes"], 2048)}


WITH_ROOT = {
    "topic-gold": lambda root, stem, item: app(item, prompt=OPEN, ctx=past(root, stem, "topic", "gold")),
    "topic-own": lambda root, stem, item: app(item, prompt=OPEN, ctx=past(root, stem, "topic", "topic-own")),
    "summary": lambda root, stem, item: {"summary": summary(item)},
    "summary-person": lambda root, stem, item: {"summary": summary(item, past(root, stem, "person", "gold"))},
    "summary-topic": lambda root, stem, item: {"summary": summary(item, past(root, stem, "topic", "gold"))},
    "summary-episodes": lambda root, stem, item: summary_episodes(item),
    "summary-strict": summary_strict,
}

VARIANTS = {
    "app": app,
    "no-vague": lambda item: app(item, vague=False),
    "no-dedup": lambda item: app(item, dedup=False),
    "no-rules": lambda item: app(item, vague=False, dedup=False),
    "open-prompt": lambda item: app(item, prompt=OPEN),
    "two-step": two_step,
    "per-speaker": per_speaker,
    "from-summary": from_summary,
    "episodes": lambda item: app(item, prompt=OPEN, cut=episodes),
    "episodes-roles": lambda item: app(item, prompt=OPEN, cut=episodes, head=roles),
    "clean-line": lambda item: app(item, prompt=OPEN, cut=clean),
}


VERIFY = """Вот кусок разговора и дело, которое из него выписали. Реши, настоящее ли это дело: кто-то взял его на себя
или поручил другому, и это ещё предстоит сделать после разговора. Не дело: обсуждение того, как что-то устроено
или могло бы быть; то, что делают или показывают прямо сейчас по ходу разговора; уже сделанное; пожелание без
исполнителя; то, от чего отказались или не договорились.
Ответ - только JSON-объект: {"commitment": "да или нет", "who": "кто взялся, как подписан в тексте, или пусто"}."""


SCREEN = """
Отдельно: если это действие, которое показывают на экране или делают прямо по ходу показа ("создаём компонент",
"передаём в ремонт", "нажимаем подменный фонд", "вернём статус"), это не дело, даже если звучит как обещание."""


def verify(root, base, think, screen=False):
    out = root / "runs" / f"verify{'-think' if think else ''}{'-screen' if screen else ''}-{base}"
    out.mkdir(parents=True, exist_ok=True)
    for p in sorted((root / "items").glob("*.json")):
        if (out / p.name).exists() or not (root / "runs" / base / p.name).exists():
            continue
        item = json.loads(p.read_text())
        kept = []
        for t in json.loads((root / "runs" / base / p.name).read_text())["tasks"]:
            at = extract.seconds(t["time"])
            ask = context(item, at) + f"\n\nДело [{t['time']}]: {t['who']}: {t['what']}" + (": " + ", ".join(t["items"]) if t["items"] else "")
            a = extract.llm(VERIFY + (SCREEN if screen else ""), ask, 1500 if think else 60, think=think)
            try:
                d = json.loads(a[a.find("{"):a.rfind("}") + 1])
            except ValueError:
                continue
            if str(d.get("commitment", "")).strip().lower().startswith("да"):
                kept.append(dict(t, who=(d.get("who") or t["who"]).strip() or t["who"]))
        (out / p.name).write_text(json.dumps({"tasks": kept}, ensure_ascii=False, indent=1))
        print(out.name, p.stem, len(kept), "задач", flush=True)


DUP = """Тебе дают два дела, выписанных из одной встречи в разное время. Это одно и то же дело, сказанное ещё раз
(например, в итоге встречи), или два разных? Одно и то же - то же действие с тем же предметом. Разные - другое действие,
другой предмет или часть другого дела. Ответ одним словом: да или нет."""


def dedup(root, base):
    """Склейка повторов по всей встрече без окна по времени: остаётся первое упоминание."""
    out = root / "runs" / f"dedup-{base}"
    out.mkdir(parents=True, exist_ok=True)
    for p in sorted((root / "items").glob("*.json")):
        if (out / p.name).exists():
            continue
        tasks = sorted(json.loads((root / "runs" / base / p.name).read_text())["tasks"], key=lambda t: extract.seconds(t["time"]))
        head = list(range(len(tasks)))

        def top(i):
            while head[i] != i:
                i = head[i]
            return i

        for i in range(len(tasks)):
            for j in range(i + 1, len(tasks)):
                if top(i) == top(j) or not extract.roots(tasks[i]["what"]) & extract.roots(tasks[j]["what"]):
                    continue
                a = extract.llm(DUP, f"1. [{tasks[i]['time']}] {tasks[i]['who']}: {extract.full(tasks[i])}\n"
                                     f"2. [{tasks[j]['time']}] {tasks[j]['who']}: {extract.full(tasks[j])}", 8)
                if a.strip().lower().startswith("да"):
                    head[top(j)] = top(i)
        kept = [t for i, t in enumerate(tasks) if top(i) == i]
        (out / p.name).write_text(json.dumps({"tasks": kept}, ensure_ascii=False, indent=1))
        print(out.name, p.stem, len(tasks), "->", len(kept), "задач", flush=True)


REPEAT = """Тебе дают дело с прошлой встречи по теме и дело, выписанное из новой встречи той же темы. Вопрос: новое дело -
это то же самое прошлое дело, о котором заговорили снова? Да - то же действие с тем же предметом, пусть другими словами.
Нет - другое действие, другой предмет, следующий шаг или только часть прошлого дела. Ответ одним словом: да или нет."""

DONE = """Тебе дают дело с прошлой встречи и кусок новой встречи той же темы. Сказано ли в куске, что именно это дело
уже сделано (готово, сделали, уже работает, уже есть)? Не считается: обещание сделать, обсуждение, как делать, готово
что-то другое, похожее. Ответ - только JSON-объект: {"done": "да или нет", "quote": "фраза из куска, где это сказано, или пусто"}."""


def topic_tasks(root, stem):
    """Дела прошлых встреч темы из разметки без закрытых до этой встречи; пользователь - "я", как в приложении."""
    prev, me = extract.previous(root, stem, "topic")
    out, closed = [], set()
    for s in prev:
        g = json.loads((root / "gold" / f"{s}.json").read_text())
        closed |= {c["what"] for c in g.get("closed", [])}
        out += [dict(t, who="я" if t["who"].lower() == me.get(s) else t["who"], meet=s) for t in g["tasks"]]
    return [t for t in out if t["what"] not in closed]


def informative(texts):
    """Основы слов без тех, что есть в трети дел темы и больше: "гарантия" в теме про гарантию ничего не говорит."""
    df = Counter(r for t in texts for r in extract.roots(t))
    return lambda t: {r for r in extract.roots(t) if df[r] * 3 < len(texts)}


def repeats(root, base):
    """Повторы прошлых дел темы в новой встрече: пары с двумя общими редкими основами, по каждой строгий вопрос.
    Исполнитель у кандидатов часто не тот, по нему не отбираем. Пишет runs/repeats-<прогон>.json со всеми парами."""
    out = []
    for topic in extract.topics(root).values():
        for stem in topic["items"][1:]:
            me = topic.get("me", {}).get(stem)
            old = list({t["what"]: t for t in topic_tasks(root, stem)}.values())
            new = [dict(t, who="я" if t["who"].lower() == me else t["who"])
                   for t in json.loads((root / "runs" / base / f"{stem}.json").read_text())["tasks"]]
            words = informative([extract.full(t) for t in old + new])
            for i, c in enumerate(new):
                for j, p in enumerate(old):
                    shared = words(extract.full(c)) & words(extract.full(p))
                    if len(shared) < 2:
                        continue
                    a = extract.llm(REPEAT, f"Прошлое дело: {p['who']}: {extract.full(p)}\nНовое дело: {c['who']}: {extract.full(c)}", 8)
                    out.append({"meet": stem, "new": i, "old": j, "new_what": c["what"], "old_what": p["what"],
                                "who": c["who"], "shared": sorted(shared), "answer": a.strip(), "same": a.strip().lower().startswith("да")})
                    print(stem[:7], i, j, out[-1]["same"], "|", c["what"][:50], "|", p["what"][:50], flush=True)
    (root / "runs" / f"repeats-{base}.json").write_text(json.dumps(out, ensure_ascii=False, indent=1))


def closed(root, top=3):
    """Прошлые дела темы, названные сделанными в новой встрече: по каждому делу до трёх мест с самыми редкими общими
    основами, по каждому месту вопрос. Пишет runs/closed.json: дело, места, ответы."""
    out = []
    for topic in extract.topics(root).values():
        for stem in topic["items"][1:]:
            item = json.loads((root / "items" / f"{stem}.json").read_text())
            lines = extract.replies(item)
            df = Counter(r for _, _, t in lines for r in extract.roots(t))
            seen = set()
            for p in topic_tasks(root, stem):
                if p["what"] in seen:
                    continue
                seen.add(p["what"])
                want = extract.roots(extract.full(p))
                score = sorted(((sum(math.log(len(lines) / df[r]) for r in want & extract.roots(t)), s) for s, _, t in lines), reverse=True)
                spots = []
                for v, s in score:
                    if len(spots) == top or v <= 0:
                        break
                    if all(abs(s - x) > 45 for x in spots):
                        spots.append(s)
                answers = []
                for s in spots:
                    a = extract.llm(DONE, f"Дело с прошлой встречи: {p['who']}: {extract.full(p)}\n\nКусок новой встречи:\n{context(item, s)}", 120)
                    try:
                        d = json.loads(a[a.find("{"):a.rfind("}") + 1])
                    except ValueError:
                        d = {}
                    answers.append({"time": extract.clock(s), "done": str(d.get("done", "")).strip().lower().startswith("да"),
                                    "quote": str(d.get("quote") or "")})
                out.append({"meet": stem, "what": p["what"], "from": p["meet"], "answers": answers})
                print(stem[:7], any(x["done"] for x in answers), "|", p["what"][:60], [x["time"] for x in answers if x["done"]], flush=True)
    (root / "runs" / "closed.json").write_text(json.dumps(out, ensure_ascii=False, indent=1))


def repeats_think(root, base):
    """Второй вопрос с размышлением по парам, где первый ответил "то же дело"; поле sure в runs/repeats-<прогон>.json."""
    path = root / "runs" / f"repeats-{base}.json"
    rows = json.loads(path.read_text())
    for r in rows:
        if not r["same"] or "sure" in r:
            continue
        me = next(t.get("me", {}).get(r["meet"]) for t in extract.topics(root).values() if r["meet"] in t["items"])
        p = list({t["what"]: t for t in topic_tasks(root, r["meet"])}.values())[r["old"]]
        c = json.loads((root / "runs" / base / f"{r['meet']}.json").read_text())["tasks"][r["new"]]
        c = dict(c, who="я" if c["who"].lower() == me else c["who"])
        t = extract.llm(REPEAT, f"Прошлое дело: {p['who']}: {extract.full(p)}\nНовое дело: {c['who']}: {extract.full(c)}", 1500, think=True)
        r["sure"] = t.strip().lower().startswith("да")
        print(r["meet"][:7], r["sure"], "|", r["new_what"][:50], "|", r["old_what"][:50], flush=True)
    path.write_text(json.dumps(rows, ensure_ascii=False, indent=1))


def closed_think(root):
    """Второй вопрос с размышлением по местам, где первый ответил "сделано": общая фраза ("можно считать, что
    готово") цепляется к нескольким делам сразу. Дописывает в runs/closed.json поле sure у таких ответов."""
    path = root / "runs" / "closed.json"
    rows = json.loads(path.read_text())
    for r in rows:
        item = json.loads((root / "items" / f"{r['meet']}.json").read_text())
        for a in r["answers"]:
            if not a["done"] or "sure" in a:
                continue
            ask = f"Дело с прошлой встречи: {r['what']}\n\nКусок новой встречи:\n{context(item, extract.seconds(a['time']))}"
            t = extract.llm(DONE, ask, 1500, think=True)
            try:
                d = json.loads(t[t.find("{"):t.rfind("}") + 1])
            except ValueError:
                d = {}
            a["sure"] = str(d.get("done", "")).strip().lower().startswith("да")
            print(r["meet"][:7], a["time"], a["sure"], "|", r["what"][:60], flush=True)
    path.write_text(json.dumps(rows, ensure_ascii=False, indent=1))


def vote(root, names, least):
    out = root / "runs" / (f"vote{least}-" + "+".join(names))
    out.mkdir(parents=True, exist_ok=True)
    for p in sorted((root / "items").glob("*.json")):
        groups = []
        for name in names:
            path = root / "runs" / name / p.name
            for t in json.loads(path.read_text())["tasks"] if path.exists() else []:
                g = next((g for g in groups if name not in g["runs"]
                          and extract.same(dict(t, who=g["task"]["who"]), g["task"], root)), None)
                if g:
                    g["runs"].add(name)
                    g["whos"].append(t["who"])
                else:
                    groups.append({"task": t, "runs": {name}, "whos": [t["who"]]})
        tasks = [dict(g["task"], who=Counter(g["whos"]).most_common(1)[0][0]) for g in groups if len(g["runs"]) >= least]
        (out / p.name).write_text(json.dumps({"tasks": tasks}, ensure_ascii=False, indent=1))
        print(out.name, p.stem, len(tasks), "задач", flush=True)


def main():
    root = Path(sys.argv[1]).expanduser()
    if sys.argv[2] == "vote":
        return vote(root, sys.argv[4:], int(sys.argv[3]))
    if sys.argv[2] == "final":
        return final(root, sys.argv[3])
    if sys.argv[2] == "verify":
        return verify(root, sys.argv[3], "think" in sys.argv[4:], "screen" in sys.argv[4:])
    if sys.argv[2] == "dedup":
        return dedup(root, sys.argv[3])
    if sys.argv[2] == "repeats":
        return repeats_think(root, sys.argv[3]) if "think" in sys.argv[4:] else repeats(root, sys.argv[3])
    if sys.argv[2] == "closed":
        return closed_think(root) if "think" in sys.argv[3:] else closed(root)
    names = list(VARIANTS) if sys.argv[2:] == ["all"] else sys.argv[2:]
    # Записи темы идут в порядке дат: контекст "из своих ответов" требует, чтобы прошлые уже были готовы.
    order = {s: i for t in extract.topics(root).values() for i, s in enumerate(t["items"])}
    items = sorted((root / "items").glob("*.json"), key=lambda p: (order.get(p.stem, 10 ** 6), p.name))
    for name in names:
        out = root / "runs" / name
        out.mkdir(parents=True, exist_ok=True)
        for p in items:
            if (out / p.name).exists():
                continue
            item = json.loads(p.read_text())
            if name in WITH_ROOT:
                res = WITH_ROOT[name](root, p.stem, item)
                res = res if isinstance(res, dict) else {"tasks": res}
            else:
                res = {"tasks": VARIANTS[name.rstrip("0123456789")](item)}
            res.setdefault("tasks", [])
            (out / p.name).write_text(json.dumps(res, ensure_ascii=False, indent=1))
            print(name, p.stem, len(res["tasks"]), "задач" if "summary" not in res else f"задач, выжимка {len(res['summary'])} знаков", flush=True)


if __name__ == "__main__":
    main()
