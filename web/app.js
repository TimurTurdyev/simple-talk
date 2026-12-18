"use strict";

const $ = (id) => document.getElementById(id);

// Элемент со свойствами и детьми; текст только через textContent, разметку из данных не вставляем.
function h(tag, props, ...kids) {
  const el = document.createElement(tag);
  for (const [k, v] of Object.entries(props || {})) {
    if (v == null || v === false) continue;
    if (k.startsWith("on")) el.addEventListener(k.slice(2), v);
    else if (k === "class") el.className = v;
    else if (k in el && typeof v !== "string") el[k] = v;
    else el.setAttribute(k, v === true ? "" : v);
  }
  for (const kid of kids.flat()) {
    if (kid == null || kid === false) continue;
    el.append(kid instanceof Node ? kid : document.createTextNode(String(kid)));
  }
  return el;
}

async function api(method, path, body) {
  const opts = { method, headers: {} };
  if (body !== undefined) {
    opts.headers["Content-Type"] = "application/json";
    opts.body = JSON.stringify(body);
  }
  const resp = await fetch(path, opts);
  if (resp.status === 204) return null;
  const type = resp.headers.get("Content-Type") || "";
  const data = type.includes("json") ? await resp.json() : await resp.text();
  if (!resp.ok) throw new Error((data && data.error) || `ошибка ${resp.status}`);
  return data;
}

let toastTimer;
function toast(text, ms = 4000) {
  const t = $("toast");
  t.textContent = text;
  t.hidden = false;
  clearTimeout(toastTimer);
  if (ms) toastTimer = setTimeout(() => { t.hidden = true; }, ms);
}

function fail(e) { toast(e.message || String(e), 7000); }

const state = {
  status: null,
  records: [],
  selected: null,
  detail: null,
  answer: null,
  setup: null,
  seek: null,
  editing: false,
};

// --- форматы ---

function clock(sec) {
  sec = Math.max(0, Math.floor(sec || 0));
  const hh = Math.floor(sec / 3600), mm = Math.floor(sec / 60) % 60, ss = sec % 60;
  const two = (n) => String(n).padStart(2, "0");
  return hh ? `${hh}:${two(mm)}:${two(ss)}` : `${mm}:${two(ss)}`;
}

function length(sec) {
  const m = Math.round((sec || 0) / 60);
  if (m < 1) return "меньше минуты";
  if (m < 60) return `${m} мин`;
  return `${Math.floor(m / 60)} ч ${m % 60} мин`;
}

function when(iso) {
  const d = new Date(iso);
  const today = new Date();
  const opts = { day: "numeric", month: "long", hour: "2-digit", minute: "2-digit" };
  if (d.getFullYear() !== today.getFullYear()) opts.year = "numeric";
  return d.toLocaleString("ru-RU", opts);
}

function plural(n, one, few, many) {
  const a = n % 10, b = n % 100;
  if (a === 1 && b !== 11) return one;
  if (a >= 2 && a <= 4 && (b < 12 || b > 14)) return few;
  return many;
}

function statusBadge(r) {
  switch (r.status) {
    case "queued": return h("span", { class: "badge wait" }, "в очереди");
    case "running": {
      const p = r.progress;
      const pct = p && p.total > 0 ? ` ${Math.round((100 * p.done) / p.total)}%` : "";
      return h("span", { class: "badge" }, (p ? p.stage : "расшифровка") + pct);
    }
    case "failed": return h("span", { class: "badge bad" }, "ошибка");
    case "canceled": return h("span", { class: "badge wait" }, "отменена");
    default: return r.missing ? h("span", { class: "badge bad", title: "Звук записи переехал или удалён" }, "нет звука") : null;
  }
}

// --- состояние программы: компоненты ---

async function loadStatus() {
  state.status = await api("GET", "/status");
  if (!state.status.ready) state.setup = await api("GET", "/setup");
  renderBanners();
  $("version").textContent = state.status.version ? `версия ${state.status.version}` : "";
}

function renderBanners() {
  const box = $("banners");
  box.replaceChildren();
  const s = state.status;
  if (!s) return;
  if (!s.ready) box.append(setupBanner());
}

function setupBanner() {
  const st = state.setup || {};
  const missing = (st.missingTools || state.status.missingTools || []);
  if (missing.length) {
    return h("div", { class: "banner" },
      h("p", {}, `Не хватает программ: ${missing.join(", ")}. Поставьте программу заново из установщика.`));
  }
  const lines = (st.lines || []).slice(-3).join("\n");
  return h("div", { class: "banner" },
    h("p", {}, st.running ? "Скачиваю модели, около 1.6 ГБ: при обычном домашнем интернете 5-15 минут, окно можно не трогать."
      : "Для расшифровки нужны модели, около 1.6 ГБ. Они скачиваются один раз."),
    st.running ? h("div", { class: "log" }, lines || "начинаю") : null,
    st.error ? h("p", { class: "err" }, st.error) : null,
    st.running ? null : h("div", { class: "row" },
      h("button", { class: "primary", onclick: startSetup }, st.error ? "Попробовать снова" : "Скачать и поставить")));
}

let setupPoll;
async function startSetup() {
  try {
    state.setup = await api("POST", "/setup");
    renderBanners();
    clearInterval(setupPoll);
    setupPoll = setInterval(async () => {
      try {
        state.setup = await api("GET", "/setup");
        if (!state.setup.running) {
          clearInterval(setupPoll);
          await loadStatus();
          if (state.setup.ready) toast("Компоненты поставлены, можно расшифровывать");
          return;
        }
        renderBanners();
      } catch (e) { fail(e); }
    }, 1000);
  } catch (e) { fail(e); }
}

// --- список записей ---

async function loadRecords() {
  const q = $("q").value.trim();
  try {
    const resp = await fetch("/records" + (q ? `?search=${encodeURIComponent(q)}` : ""));
    if (!resp.ok) throw new Error((await resp.json()).error || `ошибка ${resp.status}`);
    const fixed = resp.headers.get("X-Search-Fixed");
    state.fixed = fixed ? decodeURIComponent(fixed) : null;
    state.records = await resp.json();
    renderList();
  } catch (e) { fail(e); }
}

function renderList() {
  const list = $("list");
  list.replaceChildren();
  const q = $("q").value.trim();
  if (!state.records.length) {
    // По словам пусто: тот же запрос по смыслу находит разговор, где сказали иначе.
    list.append(h("li", { class: "empty" }, q ? "По словам ничего не нашлось" : "Записей пока нет",
      q ? h("p", {}, h("button", { onclick: ask }, "Найти по смыслу")) : null));
    return;
  }
  if (q && state.fixed) list.append(h("li", { class: "empty fixed" }, `Нашлось по «${state.fixed}»`));
  for (const r of state.records) {
    const dur = r.duration ? " · " + length(r.duration) : "";
    list.append(h("li", {
      "aria-selected": String(r.id === state.selected),
      tabindex: "0",
      onclick: () => select(r.id),
      onkeydown: (e) => { if (e.key === "Enter") select(r.id); },
    }, h("span", { class: "t", title: r.title }, r.title), h("span", { class: "d" }, when(r.recorded) + dur),
       h("span", { class: "s" }, statusBadge(r))));
  }
}

function select(id, seek) {
  state.answer = null;
  state.seek = seek ?? null;
  if (location.hash !== `#r/${id}`) location.hash = `r/${id}`;
  else openRecord(id);
}

async function openRecord(id) {
  state.selected = id;
  state.editing = false;
  renderList();
  try {
    state.detail = await api("GET", `/records/${encodeURIComponent(id)}`);
    renderDetail();
  } catch (e) {
    state.detail = null;
    fail(e);
    renderHome();
  }
}

// --- запись ---

function renderHome() {
  const any = state.records.length > 0;
  $("main").replaceChildren(h("div", { class: "home" },
    h("h2", {}, any ? "Выберите запись слева" : "Перетащите сюда записи разговоров"),
    h("p", {}, "Звонки, совещания, диктофон: m4a, mp3, wav, ogg и другие. Всё расшифровывается на этом компьютере и никуда не уходит."),
    h("p", {}, h("button", { class: "primary", onclick: () => $("files").click() }, "Добавить файлы"))));
}

function labels(rec) {
  const seen = [];
  for (const s of (rec.result && rec.result.segments) || []) if (!seen.includes(s.speaker)) seen.push(s.speaker);
  return seen;
}

function renderDetail() {
  const d = state.detail;
  if (!d) return renderHome();
  const r = d.record;
  const id = r.id;
  const title = h("input", { type: "text", value: r.title, "aria-label": "Название записи" });
  const saveTitle = async () => {
    const t = title.value.trim();
    if (!t || t === r.title) return;
    try {
      state.detail = await api("PATCH", `/records/${id}`, { title: t });
      loadRecords();
    } catch (e) { fail(e); }
  };
  title.addEventListener("change", saveTitle);
  title.addEventListener("keydown", (e) => { if (e.key === "Enter") title.blur(); });

  const voices = labels(r);
  const meta = h("div", { class: "meta" },
    h("span", {}, when(r.recorded)),
    d.view.duration ? h("span", {}, length(d.view.duration)) : null,
    voices.length > 1 ? h("span", {}, `${voices.length} ${plural(voices.length, "голос", "голоса", "голосов")}`) : null);

  const audio = r.files.length ? h("audio", { controls: true, preload: "metadata", src: `/records/${id}/audio` }) : null;
  const page = h("div", { class: "page" }, h("h2", {}, title), meta, audio, actions(r));

  if (r.status === "queued" || r.status === "running") page.append(progressBox(r));
  if (r.status === "failed") page.append(h("div", { class: "state bad" }, h("b", {}, "Не получилось расшифровать"), r.error || ""));
  if (r.status === "canceled") page.append(h("div", { class: "state" }, "Расшифровку отменили. Её можно начать заново."));

  if (r.result) {
    page.append(voiceChips(r, voices));
    if (d.view.summary) page.append(summary(d.view.summary));
    page.append(d.replies.length ? replies(d) : h("div", { class: "state" }, "Речи в записи не нашлось."));
  }
  $("main").replaceChildren(page);
  if (audio) wirePlayer(audio, page);
}

// Выжимка приходит разметкой: заголовки "## ", пункты "- ", остальное - абзацы.
function summary(text) {
  const box = h("div", { class: "state summary" });
  let list = null;
  for (const raw of text.split("\n")) {
    const line = raw.trim();
    if (!line) { list = null; continue; }
    if (line.startsWith("#")) {
      list = null;
      box.append(h("h3", {}, line.replace(/^#+\s*/, "")));
    } else if (/^[-*] /.test(line)) {
      if (!list) box.append(list = h("ul"));
      list.append(h("li", {}, line.slice(2)));
    } else {
      list = null;
      box.append(h("p", {}, line));
    }
  }
  return box;
}

function progressBox(r) {
  const current = state.records.find((x) => x.id === r.id);
  const p = current && current.progress;
  const pct = p && p.total > 0 ? (100 * p.done) / p.total : 0;
  // Ширина через CSSOM: атрибут style запрещён политикой страницы.
  const fill = h("i");
  fill.style.width = `${pct}%`;
  return h("div", { class: "state", id: "progress" },
    h("b", {}, r.status !== "queued" ? (p ? p.stage : "Расшифровываю")
      : "Ждёт очереди"),
    h("div", { class: "bar" }, fill));
}

function actions(r) {
  const id = r.id;
  const box = h("div", { class: "actions" });
  if (r.result) box.append(exportMenu(r));
  if (r.status === "queued" || r.status === "running") {
    box.append(h("button", { onclick: () => act("POST", `/records/${id}/cancel`) }, "Отменить"));
  } else {
    box.append(h("button", { onclick: () => act("POST", `/records/${id}/retry`, {}), title: "Правки текста сбросятся" }, "Расшифровать заново"));
  }
  box.append(h("span", { class: "gap" }));
  const del = h("button", { class: "danger" }, "Удалить");
  del.addEventListener("click", () => {
    const ask = h("span", { class: "confirm" }, "Удалить запись?",
      h("button", { class: "danger", onclick: async () => { await act("DELETE", `/records/${id}`); location.hash = ""; } }, "Удалить"),
      h("button", { onclick: () => ask.replaceWith(del) }, "Оставить"));
    del.replaceWith(ask);
  });
  box.append(del);
  return box;
}

async function act(method, path, body) {
  try {
    await api(method, path, body);
    await loadRecords();
    if (state.selected) await openRecord(state.selected);
  } catch (e) { fail(e); }
}

function exportMenu(r) {
  const formats = [["docx", "Word (docx)"], ["md", "Текст с разметкой (md)"], ["txt", "Простой текст (txt)"],
    ["srt", "Субтитры (srt)"], ["vtt", "Субтитры (vtt)"]];
  const list = h("div", { class: "menu-list", hidden: true },
    formats.map(([f, name]) => h("a", { href: `/records/${r.id}/export?format=${f}`, download: `${r.title}.${f}` }, name)));
  const btn = h("button", { "aria-haspopup": "true", onclick: (e) => { e.stopPropagation(); list.hidden = !list.hidden; } }, "Скачать");
  return h("span", { class: "menu" }, btn, list);
}

function voiceChips(r, voices) {
  const box = h("div", { class: "voices", "aria-label": "Голоса" });
  for (const label of voices) {
    const name = r.names[label] || label;
    const guess = !r.names[label] && r.guesses && r.guesses[label];
    const chip = h("span", { class: "voice" });
    const rename = () => {
      const input = h("input", { type: "text", value: r.names[label] || "", placeholder: label, "aria-label": `Имя для ${label}` });
      const done = async (save) => {
        if (save) await setName(label, input.value.trim());
        else renderDetail();
      };
      input.addEventListener("keydown", (e) => { if (e.key === "Enter") done(true); if (e.key === "Escape") done(false); });
      input.addEventListener("blur", () => done(input.value.trim() !== (r.names[label] || "")));
      chip.replaceChildren(input);
      input.focus();
    };
    chip.append(h("b", {}, name));
    if (guess) {
      chip.append(h("span", { class: "guess" }, `похоже, ${guess.name}`),
        h("button", { onclick: () => setName(label, guess.name) }, "Да"));
    }
    chip.append(h("button", { class: "quiet", onclick: rename, title: "Подписать голос" }, "Имя"));
    box.append(chip);
  }
  return box;
}

async function setName(label, name) {
  try {
    state.detail = await api("PATCH", `/records/${state.selected}`, { names: { [label]: name } });
    renderDetail();
  } catch (e) { fail(e); }
}

// Слова запроса подсвечиваются по началу: "договор" найдёт и "договора".
function stems() {
  return (state.fixed || $("q").value).toLowerCase().split(/[^\p{L}\p{N}]+/u).filter((w) => w.length >= 3)
    .map((w) => w.slice(0, Math.max(3, w.length - 2)));
}

function marked(text, unsure, words) {
  const out = [];
  for (const part of text.split(/(\s+)/)) {
    const low = part.toLowerCase().replace(/[^\p{L}\p{N}]/gu, "");
    if (words.length && words.some((w) => low.startsWith(w))) out.push(h("mark", {}, part));
    else if (unsure.includes(low)) out.push(h("span", { class: "unsure", title: "Слово могло послышаться" }, part));
    else out.push(part);
  }
  return out;
}

function replies(d) {
  const words = stems();
  const box = h("div", { class: "replies" });
  for (const rep of d.replies) {
    const unsure = (rep.unsure || []).map((w) => w.toLowerCase());
    const text = h("div", { class: "text", title: "Двойной щелчок - поправить" }, marked(rep.text, unsure, words));
    text.addEventListener("dblclick", () => editReply(rep, text));
    box.append(h("div", { class: "reply", "data-start": rep.start, "data-end": rep.end },
      h("div", { class: "who" }, h("b", { title: rep.speaker }, rep.speaker),
        h("button", { onclick: () => play(rep.start), title: "Слушать отсюда" }, clock(rep.start))),
      text));
  }
  return box;
}

function editReply(rep, text) {
  if (state.editing) return;
  state.editing = true;
  const area = h("textarea", { "aria-label": "Текст реплики" });
  area.value = rep.text;
  const done = async (save) => {
    state.editing = false;
    if (save && area.value.trim() !== rep.text) {
      try {
        state.detail = await api("POST", `/records/${state.selected}/edit`, { from: rep.first, to: rep.last, text: area.value });
      } catch (e) { fail(e); }
    }
    renderDetail();
  };
  area.addEventListener("keydown", (e) => {
    if (e.key === "Escape") done(false);
    if (e.key === "Enter" && (e.ctrlKey || e.metaKey)) done(true);
  });
  area.addEventListener("blur", () => { if (state.editing) done(true); });
  text.replaceWith(area);
  area.focus();
}

function play(at) {
  const audio = document.querySelector("audio");
  if (!audio) return;
  audio.currentTime = at;
  audio.play().catch(() => {});
}

function wirePlayer(audio, page) {
  const rows = [...page.querySelectorAll(".reply")];
  let now = null;
  audio.addEventListener("timeupdate", () => {
    const t = audio.currentTime;
    const row = rows.find((r) => t >= Number(r.dataset.start) && t < Number(r.dataset.end) + 0.3);
    if (row === now) return;
    if (now) now.classList.remove("now");
    now = row || null;
    if (now) now.classList.add("now");
  });
  if (state.seek != null) {
    const at = state.seek;
    state.seek = null;
    audio.addEventListener("loadedmetadata", () => play(at), { once: true });
  }
}

// --- вопрос по записям ---

async function ask() {
  const q = $("q").value.trim();
  if (!q) return $("q").focus();
  state.selected = null;
  renderList();
  $("main").replaceChildren(h("div", { class: "page" }, h("h2", {}, q), h("p", { class: "meta" }, "Ищу по смыслу...")));
  try {
    state.answer = await api("POST", "/ask", { question: q });
    renderAnswer();
  } catch (e) {
    fail(e);
    renderHome();
  }
}

function renderAnswer() {
  const a = state.answer;
  const page = h("div", { class: "page answer" }, h("h2", {}, a.question), h("p", {}, a.text));
  for (const s of a.sources) {
    page.append(h("div", { class: "src", tabindex: "0", onclick: () => select(s.record, s.passage.start) },
      h("small", {}, `${s.title} · ${when(s.date)} · ${clock(s.passage.start)}`), s.passage.text));
  }
  $("main").replaceChildren(page);
}

// --- телефон ---

function ago(iso) {
  const min = Math.round((Date.now() - new Date(iso).getTime()) / 60000);
  if (min < 2) return "только что";
  if (min < 60) return `${min} мин назад`;
  if (min < 24 * 60) return `${Math.round(min / 60)} ч назад`;
  return when(iso);
}

async function openPhone(code) {
  state.selected = null;
  state.answer = null;
  renderList();
  try {
    const p = code ? await api("POST", "/phones/code") : await api("GET", "/phones");
    renderPhone(p);
  } catch (e) {
    fail(e);
    renderHome();
  }
}

function renderPhone(p) {
  const page = h("div", { class: "page", id: "phone-page" }, h("h2", {}, "Телефон"),
    h("p", { class: "note" }, "Simple Record на телефоне сам присылает сюда записи звонков и диктофона по домашней сети. "
      + "Компьютер принимает файлы только от подключённого телефона, в интернет ничего не уходит."));
  // Без подключённых телефонов приём выключен до запроса кода: так брандмауэр спрашивает о сети только при подключении.
  if (!p.running && p.devices.length) page.append(h("div", { class: "state bad" }, "Приём с телефона не запустился. Перезапустите программу."));

  page.append(h("h3", {}, "Подключённые"));
  if (!p.devices.length) page.append(h("p", { class: "note" }, "Пока ни одного."));
  else {
    const list = h("ul", { class: "devices" });
    for (const d of p.devices) {
      const seen = d.seen ? `на связи ${ago(d.seen)}` + (d.cable ? ", по кабелю" : "") : "ещё не присылал";
      const unpair = h("button", {}, "Отвязать");
      unpair.addEventListener("click", () => {
        const ask = h("span", { class: "confirm" }, "Перестанет присылать записи, пока не подключат заново.",
          h("button", { class: "danger", onclick: async () => {
            try { await api("DELETE", `/phones/${encodeURIComponent(d.tokenHash)}`); openPhone(); } catch (e) { fail(e); }
          } }, "Отвязать"),
          h("button", { onclick: () => ask.replaceWith(unpair) }, "Оставить"));
        unpair.replaceWith(ask);
      });
      list.append(h("li", {}, h("div", {}, h("b", {}, d.name), h("small", {}, `${seen}, подключён ${when(d.paired)}`)), unpair));
    }
    page.append(list);
  }

  page.append(h("h3", {}, "Подключить телефон"));
  if (p.code) {
    page.append(h("div", { class: "state" }, h("span", {}, "Код для телефона, действует 10 минут:"), h("span", { class: "code" }, p.code),
      h("span", { class: "note" }, "Введите его в Simple Record на телефоне: Настройки, \"Отправка на компьютер\".")));
  } else {
    page.append(h("p", {}, h("button", { class: "primary", onclick: () => openPhone(true) }, "Получить код")));
  }
  page.append(h("p", { class: "note" }, "Если Windows спросит про доступ к сети, разрешите его для частных сетей, иначе телефон не достучится. "
    + "Не находит по сети (роутер разделяет устройства) - подключите телефон кабелем с включённой отладкой по USB."
    + (p.port ? ` Порт ${p.port}.` : "")));
  $("main").replaceChildren(page);
}

// --- настройки ---

async function openSettings() {
  state.selected = null;
  state.answer = null;
  renderList();
  try {
    renderSettings(await api("GET", "/settings"));
  } catch (e) {
    fail(e);
    renderHome();
  }
}

function renderSettings(s) {
  const name = h("input", { id: "self-name", type: "text", value: s.selfName || "", placeholder: "Например, Олег" });
  const diarize = h("input", { id: "diarize", type: "checkbox" });
  diarize.checked = !!s.diarize;
  const save = async () => {
    try {
      await api("PATCH", "/settings", { selfName: name.value.trim(), diarize: diarize.checked });
      toast("Сохранено");
    } catch (e) { fail(e); }
  };
  name.addEventListener("change", save);
  diarize.addEventListener("change", save);
  $("main").replaceChildren(h("div", { class: "page", id: "settings-page" }, h("h2", {}, "Настройки"),
    h("h3", {}, "Как вас зовут"),
    h("p", {}, name),
    h("p", { class: "note" }, "Так будет подписана ваша сторона звонка и ваш голос в записях."),
    h("h3", {}, "Голоса"),
    h("p", {}, h("label", { for: "diarize" }, diarize, " Делить записи диктофона и созвонов по голосам")),
    h("p", { class: "note" }, "Новые записи расшифруются с этими настройками; готовые - после \"Расшифровать заново\".")));
}

// --- добавление файлов ---

function upload(file) {
  return new Promise((resolve, reject) => {
    const x = new XMLHttpRequest();
    x.open("POST", `/records/upload?name=${encodeURIComponent(file.name)}`);
    x.setRequestHeader("Content-Type", "application/octet-stream");
    x.upload.onprogress = (e) => {
      if (e.lengthComputable) toast(`Загружаю ${file.name}: ${Math.round((100 * e.loaded) / e.total)}%`, 0);
    };
    x.onload = () => {
      let data = null;
      try { data = JSON.parse(x.responseText); } catch { /* не JSON */ }
      if (x.status >= 200 && x.status < 300) resolve(data);
      else reject(new Error((data && data.error) || `ошибка ${x.status}`));
    };
    x.onerror = () => reject(new Error(`не загрузился ${file.name}`));
    x.send(file);
  });
}

async function addFiles(files) {
  let first = null;
  for (const f of files) {
    try {
      const recs = await upload(f);
      if (!first && recs && recs[0]) first = recs[0].id;
    } catch (e) { fail(e); }
  }
  toast(files.length > 1 ? `Добавлено файлов: ${files.length}` : "Файл добавлен, расшифровка в очереди");
  await loadRecords();
  if (first) select(first);
}

function wireDrop() {
  let depth = 0;
  const show = (on) => { $("drop").hidden = !on; };
  window.addEventListener("dragenter", (e) => { if (e.dataTransfer.types.includes("Files")) { depth++; show(true); e.preventDefault(); } });
  window.addEventListener("dragover", (e) => { if (e.dataTransfer.types.includes("Files")) e.preventDefault(); });
  window.addEventListener("dragleave", () => { if (--depth <= 0) { depth = 0; show(false); } });
  window.addEventListener("drop", (e) => {
    e.preventDefault();
    depth = 0;
    show(false);
    if (e.dataTransfer.files.length) addFiles([...e.dataTransfer.files]);
  });
}

// --- события движка ---

let reloadTimer;
function reloadSoon() {
  clearTimeout(reloadTimer);
  reloadTimer = setTimeout(async () => {
    await Promise.all([loadRecords(), loadStatus().catch(() => {})]);
    if (state.selected && !state.editing && !state.answer) {
      const fresh = await api("GET", `/records/${state.selected}`).catch(() => null);
      if (fresh && !state.editing) {
        const same = JSON.stringify(fresh.record) === JSON.stringify(state.detail && state.detail.record);
        state.detail = fresh;
        if (!same) renderDetail();
      }
    }
  }, 150);
}

function listen() {
  const es = new EventSource("/events");
  es.addEventListener("record", reloadSoon);
  es.addEventListener("phone", () => {
    // Код на экране не сбрасываем: обновляем только список, когда кода нет.
    if (location.hash === "#phone" && !document.querySelector("#phone-page .code")) openPhone();
  });
  es.addEventListener("deleted", (e) => {
    const ev = JSON.parse(e.data);
    if (ev.id === state.selected) location.hash = "";
    reloadSoon();
  });
  es.addEventListener("progress", (e) => {
    const ev = JSON.parse(e.data);
    const r = state.records.find((x) => x.id === ev.id);
    if (!r) return;
    r.status = "running";
    r.progress = ev.progress;
    renderList();
    if (ev.id === state.selected && document.getElementById("progress") && state.detail) {
      document.getElementById("progress").replaceWith(progressBox({ ...state.detail.record, status: "running" }));
    }
  });
  es.onerror = () => {
    // Программу закрыли или перезапустили: EventSource переподключится сам, статус покажет, что изменилось.
    setTimeout(() => loadStatus().catch(() => {}), 2000);
  };
}

// --- начало ---

function route() {
  const m = /^#r\/(.+)$/.exec(location.hash);
  if (location.hash === "#phone") openPhone();
  else if (location.hash === "#settings") openSettings();
  else if (m) openRecord(decodeURIComponent(m[1]));
  else {
    state.selected = null;
    state.detail = null;
    renderList();
    if (!state.answer) renderHome();
  }
}

async function start() {
  $("add").addEventListener("click", () => $("files").click());
  $("files").addEventListener("change", (e) => {
    const files = [...e.target.files];
    e.target.value = "";
    if (files.length) addFiles(files);
  });
  let typing;
  $("q").addEventListener("input", () => { clearTimeout(typing); typing = setTimeout(loadRecords, 250); });
  $("find").addEventListener("submit", (e) => { e.preventDefault(); loadRecords(); });
  $("ask").addEventListener("click", ask);
  window.addEventListener("hashchange", route);
  document.addEventListener("click", () => document.querySelectorAll(".menu-list").forEach((l) => { l.hidden = true; }));
  wireDrop();
  try {
    await loadStatus();
  } catch (e) { fail(e); }
  await loadRecords();
  route();
  listen();
}

start();
