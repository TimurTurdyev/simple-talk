"""Страница для правки разметки: открывается из файла в браузере, ничего не отправляет в сеть.
Правки копятся в браузере, кнопка "Скачать разметку" отдаёт файл для extract.py accept."""

import json
from pathlib import Path

PAGE = """<!doctype html>
<html lang="ru"><head><meta charset="utf-8"><title>Разметка задач</title>
<style>
:root { --bg: #f6f7f9; --card: #fff; --ink: #1d232b; --muted: #66707c; --line: #dfe3e8; --accent: #2f6fdb;
  --warn: #b7791f; --warn-bg: #fdf3e1; --ok: #2f855a; --font: -apple-system, "SF Pro Text", "Helvetica Neue", sans-serif; }
@media (prefers-color-scheme: dark) { :root { --bg: #15181c; --card: #1e2227; --ink: #e6e9ed; --muted: #9aa3ad;
  --line: #313740; --accent: #6ea0ff; --warn: #f0b456; --warn-bg: #3a2f1c; --ok: #68d391; } }
* { box-sizing: border-box; }
body { margin: 0; background: var(--bg); color: var(--ink); font: 14px/1.45 var(--font); }
.wrap { display: grid; grid-template-columns: 260px 1fr; min-height: 100vh; }
nav { border-right: 1px solid var(--line); padding: 16px; position: sticky; top: 0; height: 100vh; overflow: auto; }
nav button { display: block; width: 100%; text-align: left; border: 0; background: none; color: var(--ink);
  padding: 7px 8px; border-radius: 6px; cursor: pointer; font: inherit; }
nav button.on { background: var(--card); box-shadow: 0 0 0 1px var(--line); }
nav small { color: var(--muted); display: block; }
main { padding: 20px 28px 60px; max-width: 980px; }
h1 { font-size: 20px; margin: 0 0 4px; } h2 { font-size: 15px; margin: 24px 0 8px; }
.bar { display: flex; gap: 10px; align-items: center; flex-wrap: wrap; margin: 10px 0 16px; }
.task { background: var(--card); border: 1px solid var(--line); border-radius: 10px; padding: 10px 12px; margin: 8px 0; }
.task.unsure { border-color: var(--warn); background: linear-gradient(var(--warn-bg), var(--warn-bg)) top/100% 3px no-repeat, var(--card); }
.task.gone { opacity: .45; }
.row { display: grid; grid-template-columns: 70px 150px 1fr 150px; gap: 8px; align-items: center; }
.row2 { display: grid; grid-template-columns: 1fr 1fr auto; gap: 8px; margin-top: 6px; }
input, textarea { width: 100%; font: inherit; color: var(--ink); background: var(--bg); border: 1px solid var(--line);
  border-radius: 6px; padding: 5px 7px; }
textarea { min-height: 70px; }
button.act { font: inherit; border: 1px solid var(--line); background: var(--card); color: var(--ink); border-radius: 6px;
  padding: 5px 10px; cursor: pointer; }
button.primary { background: var(--accent); color: #fff; border-color: var(--accent); }
.tag { font-size: 12px; color: var(--warn); } .tag.ok { color: var(--ok); }
.ctx { margin-top: 6px; color: var(--muted); font-size: 13px; }
.ctx b { color: var(--ink); font-weight: 600; }
audio { width: 100%; max-width: 520px; }
:focus-visible { outline: 2px solid var(--accent); outline-offset: 1px; }
</style></head><body>
<div class="wrap"><nav id="nav"></nav><main id="main"></main></div>
<script>
const DATA = __DATA__;
const KEY = "extract-review";
let gold = DATA.gold;
try { const saved = JSON.parse(localStorage.getItem(KEY) || "null"); if (saved) gold = Object.assign(gold, saved); } catch (e) {}
let cur = Object.keys(DATA.items)[0];
const save = () => { try { localStorage.setItem(KEY, JSON.stringify(gold)); } catch (e) {} nav(); };
const sec = c => (c || "").split(":").map(Number).reduce((a, b) => a * 60 + (b || 0), 0);
const clock = t => String(Math.floor(t / 60)).padStart(2, "0") + ":" + String(Math.floor(t % 60)).padStart(2, "0");
const esc = s => String(s ?? "").replace(/[&<>"]/g, c => ({"&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;"}[c]));

function nav() {
  document.getElementById("nav").innerHTML = "<h1>Разметка</h1><small>" + Object.values(gold).filter(g => g.checked).length +
    " из " + Object.keys(gold).length + " проверено</small><br>" + Object.keys(DATA.items).map(n =>
    `<button class="${n === cur ? "on" : ""}" onclick="cur='${esc(n)}';show()">${esc(DATA.items[n].title || n)}
     <small>${gold[n].checked ? "проверено" : gold[n].tasks.filter(t => !t._gone).length + " задач"}</small></button>`).join("") +
    `<br><button class="act primary" onclick="download()">Скачать разметку</button>`;
}

function context(item, t) {
  const at = sec(t.time);
  return item.segments.filter(s => s.start > at - 25 && s.start < at + 25)
    .map(s => `<div>[${clock(s.start)}] <b>${esc(s.speaker)}:</b> ${esc(s.text)}</div>`).join("");
}

function show() {
  const item = DATA.items[cur], g = gold[cur];
  const speakers = [...new Set(item.segments.map(s => s.speaker))];
  let h = `<h1>${esc(item.title || cur)}</h1><div class="bar">`;
  if (item.audio) h += `<audio id="au" controls preload="none" src="file://${encodeURI(item.audio)}"></audio>`;
  h += `<label><input type="checkbox" style="width:auto" ${g.checked ? "checked" : ""}
        onchange="gold[cur].checked=this.checked;save()"> Проверено</label></div>
        <p class="ctx">Жёлтая полоса - задачу нашёл только один из двух прогонов черновика или только приложение: проверьте её внимательнее.
        Исполнитель - как подписан голос: ${speakers.map(esc).join(", ")}.</p><h2>Задачи</h2>`;
  g.tasks.forEach((t, i) => {
    h += `<div class="task ${t._sure ? "" : "unsure"} ${t._gone ? "gone" : ""}"><div class="row">
      <input value="${esc(t.time)}" onchange="set(${i},'time',this.value)" aria-label="время">
      <input value="${esc(t.who)}" list="sp" onchange="set(${i},'who',this.value)" aria-label="кто">
      <input value="${esc(t.what)}" onchange="set(${i},'what',this.value)" aria-label="что">
      <input value="${esc(t.when)}" placeholder="срок" onchange="set(${i},'when',this.value)" aria-label="срок"></div>
      <div class="row2"><input value="${esc((t.items || []).join(", "))}" placeholder="пункты списка через запятую"
        onchange="set(${i},'items',this.value.split(',').map(s=>s.trim()).filter(Boolean))">
      <input value="${esc(t.about)}" placeholder="кого ещё касается" onchange="set(${i},'about',this.value)">
      <span><button class="act" onclick="play(${i})">Послушать</button>
      <button class="act" onclick="set(${i},'_gone',!gold[cur].tasks[${i}]._gone);show()">${t._gone ? "Вернуть" : "Не задача"}</button></span></div>
      ${t._from ? `<div class="tag">нашло приложение, в черновике нет</div>` : ""}
      <div class="ctx">${context(item, t)}</div></div>`;
  });
  h += `<datalist id="sp">${speakers.map(s => `<option value="${esc(s)}">`).join("")}</datalist>
    <button class="act" onclick="add()">Добавить задачу</button>`;
  for (const [k, title] of [["decisions", "Решили"], ["rejected", "Решили не делать"], ["open", "Не решили"]]) {
    h += `<h2>${title}</h2><textarea onchange="gold[cur]['${k}']=this.value.split('\\n').map(s=>s.trim()).filter(Boolean);save()">${esc((g[k] || []).join("\\n"))}</textarea>`;
  }
  document.getElementById("main").innerHTML = h;
  nav();
}

function set(i, k, v) { gold[cur].tasks[i][k] = v; if (k !== "_gone") gold[cur].tasks[i]._sure = true; save(); }
function add() { gold[cur].tasks.push({who: "", what: "", when: "", about: "", items: [], time: "00:00", _sure: true}); save(); show(); }
function play(i) { const a = document.getElementById("au"); if (!a) return;
  a.currentTime = Math.max(0, sec(gold[cur].tasks[i].time) - 3); a.play(); }
function download() {
  const out = {};
  for (const [n, g] of Object.entries(gold)) out[n] = Object.assign({}, g, {tasks: g.tasks.filter(t => !t._gone)
    .map(({_gone, _sure, _from, ...t}) => t)});
  const a = document.createElement("a");
  a.href = URL.createObjectURL(new Blob([JSON.stringify(out, null, 1)], {type: "application/json"}));
  a.download = "gold-reviewed.json"; a.click();
}
show();
</script></body></html>
"""


def page(root: Path, extra: dict | None = None) -> str:
    items, gold = {}, {}
    for p in sorted((root / "gold").glob("*.json")):
        item = json.loads((root / "items" / p.name).read_text())
        items[p.name] = {"title": item.get("title") or p.stem, "audio": item.get("audio"),
                         "segments": [{"start": s["start"], "speaker": s["speaker"], "text": s["text"]} for s in item["segments"]]}
        gold[p.name] = json.loads(p.read_text())
        gold[p.name]["tasks"] += [dict(t, _sure=False) for t in (extra or {}).get(p.name, [])]
    data = json.dumps({"items": items, "gold": gold}, ensure_ascii=False).replace("</", "<\\/")
    return PAGE.replace("__DATA__", data)
