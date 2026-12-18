"""Раскладка для зеркала simple-talk.ru/dl/simple-talk/models/: пакеты Python под Мак и Windows простыми индексами (PEP 503)
и сборки Python для uv. Запуск: uv run --no-project --with packaging python scripts/build-mirror.py <папка>.
Пакеты без готового wheel собираются в wheel здесь же: у человека при установке ничего не компилируется."""
import hashlib
import html
import json
import shutil
import subprocess
import sys
import tarfile
import tempfile
import tomllib
import urllib.parse
import urllib.request
from pathlib import Path

from packaging.markers import Marker
from packaging.tags import compatible_tags, cpython_tags, mac_platforms
from packaging.utils import canonicalize_name, parse_wheel_filename

ROOT = Path(__file__).resolve().parent.parent
OUT = Path(sys.argv[1]).resolve()

# Выпуск python-build-standalone и версия, которые знает uv из сборки (0.9.17).
PYTHON = ("20251209", "3.12.12")
PYTHON_FILES = ["aarch64-apple-darwin", "x86_64-pc-windows-msvc"]

TARGETS = {
    "mac": dict(lock=ROOT / "worker/uv.lock", index="pypi-mac", platforms=list(mac_platforms((15, 0), "arm64")),
                env={"sys_platform": "darwin", "platform_machine": "arm64", "platform_system": "Darwin", "os_name": "posix"}),
    "win": dict(lock=ROOT / "worker/windows/uv.lock", index="pypi-win", platforms=["win_amd64"],
                env={"sys_platform": "win32", "platform_machine": "AMD64", "platform_system": "Windows", "os_name": "nt"}),
}


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def fetch(url, to, want=None):
    """curl с докачкой: большие файлы с PyPI и pytorch из России рвутся."""
    if to.exists() and (want is None or sha256(to) == want):
        return
    to.parent.mkdir(parents=True, exist_ok=True)
    tmp = to.with_suffix(to.suffix + ".part")
    for _ in range(5):
        if subprocess.run(["curl", "-sSfL", "--retry", "5", "-C", "-", "-o", str(tmp), url]).returncode == 0:
            break
    if want and sha256(tmp) != want:
        tmp.unlink()
        raise SystemExit(f"сумма не сошлась: {url}")
    tmp.rename(to)


def wheel_from(source, out):
    """Собирает wheel из sdist или архива исходников; годится только для чистого Python."""
    with tempfile.TemporaryDirectory() as tmp:
        subprocess.run(["uv", "build", "--wheel", "--out-dir", tmp, str(source)], check=True, capture_output=True)
        built = next(Path(tmp).glob("*.whl"))
        if not built.name.endswith("-py3-none-any.whl"):
            raise SystemExit(f"{built.name}: не чистый Python, собрать здесь нельзя")
        shutil.copy(built, out / built.name)
        return built.name


def pick(target):
    """Что поставит uv на этой платформе: лучший подходящий wheel, иначе исходники."""
    t = TARGETS[target]
    env = dict(t["env"], python_version="3.12", python_full_version=PYTHON[1], implementation_name="cpython",
               platform_python_implementation="CPython", extra="")
    tags = list(cpython_tags((3, 12), platforms=t["platforms"])) + list(compatible_tags((3, 12), "cp312", platforms=t["platforms"]))
    rank = {tag: i for i, tag in enumerate(tags)}
    lock = tomllib.load(open(t["lock"], "rb"))
    byname = {}
    for p in lock["package"]:
        byname.setdefault(p["name"], []).append(p)
    root = byname["simple-talk-worker"][0]
    todo, seen, out = [(root, set())], set(), []
    while todo:
        p, extras = todo.pop()
        key = (p["name"], p["version"])
        if key in seen:
            continue
        seen.add(key)
        deps = list(p.get("dependencies", []))
        for e in extras:
            deps += p.get("optional-dependencies", {}).get(e, [])
        for d in deps:
            if d.get("marker") and not Marker(d["marker"]).evaluate(env):
                continue
            cands = [c for c in byname[d["name"]] if d.get("version") in (None, c["version"])]
            todo.append((cands[0], set(d.get("extra", []))))
        if p is root:
            continue
        best = None
        for w in p.get("wheels", []):
            name = urllib.parse.unquote(w["url"].rsplit("/", 1)[1])
            r = min((rank[x] for x in parse_wheel_filename(name)[3] if x in rank), default=None)
            if r is not None and (best is None or r < best[0]):
                best = (r, w, name)
        if best:
            out.append(dict(name=p["name"], kind="wheel", url=best[1]["url"], file=best[2], sha=best[1]["hash"].split(":")[1]))
        else:
            # sdist с PyPI - ссылка в sdist; архив по прямой ссылке (gigaam с GitHub) - в source, сумма всё равно в sdist.
            url = p["sdist"].get("url") or p["source"]["url"]
            out.append(dict(name=p["name"], kind="sdist", url=url, sha=p["sdist"]["hash"].split(":")[1]))
    return out


def index(folder, files):
    """Простой индекс: simple/<имя>/index.html со ссылками на ../../files/<файл>#sha256=..."""
    simple = folder / "simple"
    names = {}
    for f in files:
        names.setdefault(canonicalize_name(f["name"]), []).append(f)
    for name, items in names.items():
        links = "\n".join(f'<a href="../../files/{urllib.parse.quote(i["file"])}#sha256={i["sha"]}">{html.escape(i["file"])}</a><br>'
                          for i in sorted(items, key=lambda x: x["file"]))
        (simple / name).mkdir(parents=True, exist_ok=True)
        (simple / name / "index.html").write_text(f"<!DOCTYPE html>\n<html><body>\n{links}\n</body></html>\n")
    root = "\n".join(f'<a href="{n}/">{n}</a><br>' for n in sorted(names))
    (simple / "index.html").write_text(f"<!DOCTYPE html>\n<html><body>\n{root}\n</body></html>\n")


def prefetch(downloads):
    """Всё нужное - заранее, по шесть файлов разом: по одному PyPI и pytorch отдают слишком медленно."""
    from concurrent.futures import ThreadPoolExecutor
    jobs = {}
    for target in TARGETS:
        for item in pick(target):
            name = item["file"] if item["kind"] == "wheel" else f"{item['name']}-{urllib.parse.unquote(item['url'].rsplit('/', 1)[1])}"
            jobs[name] = (item["url"], downloads / name, item["sha"])
    with ThreadPoolExecutor(6) as pool:
        for f in [pool.submit(fetch, *job) for job in jobs.values()]:
            f.result()


def main():
    downloads = OUT.parent / (OUT.name + "-downloads")
    prefetch(downloads)
    torch_index = []
    for target, t in TARGETS.items():
        files = []
        folder = OUT / t["index"]
        (folder / "files").mkdir(parents=True, exist_ok=True)
        for item in pick(target):
            if item["kind"] == "wheel":
                src = downloads / item["file"]
                fetch(item["url"], src, item["sha"])
                dest_folder = OUT / "pytorch-cu126" if "download.pytorch.org" in item["url"] or "download-r2.pytorch.org" in item["url"] else folder
                (dest_folder / "files").mkdir(parents=True, exist_ok=True)
                shutil.copy(src, dest_folder / "files" / item["file"])
                entry = dict(name=item["name"], file=item["file"], sha=item["sha"])
                (torch_index if dest_folder != folder else files).append(entry)
                continue
            # Нет готового wheel: исходники (sdist или архив с GitHub) -> wheel здесь.
            name = urllib.parse.unquote(item["url"].rsplit("/", 1)[1])
            src = downloads / f"{item['name']}-{name}"
            fetch(item["url"], src, item["sha"])
            built = wheel_from(src, folder / "files")
            files.append(dict(name=item["name"], file=built, sha=sha256(folder / "files" / built)))
        index(folder, files)
        print(f"{target}: {len(files)} пакетов, {sum((folder / 'files' / f['file']).stat().st_size for f in files) / 1e6:.0f} МБ")
    if torch_index:
        index(OUT / "pytorch-cu126", torch_index)

    for triple in PYTHON_FILES:
        name = f"cpython-{PYTHON[1]}+{PYTHON[0]}-{triple}-install_only_stripped.tar.gz"
        url = f"https://github.com/astral-sh/python-build-standalone/releases/download/{PYTHON[0]}/{urllib.parse.quote(name)}"
        fetch(url, OUT / "python" / PYTHON[0] / name)

    sums = []
    for f in sorted(OUT.rglob("*")):
        if f.is_file() and f.name != "SHA256SUMS":
            sums.append(f"{sha256(f)}  {f.relative_to(OUT)}")
    (OUT / "SHA256SUMS").write_text("\n".join(sums) + "\n")
    print(json.dumps({"files": len(sums), "MB": round(sum(f.stat().st_size for f in OUT.rglob('*') if f.is_file()) / 1e6)}))


main()
