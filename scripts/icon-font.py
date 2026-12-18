"""Шрифт значков окна для систем без Segoe Fluent Icons (Linux): нужные знаки из Fluent UI System Icons (MIT)
под теми же кодами, что в Segoe, - QML не меняется.

  uv run --with fonttools python scripts/icon-font.py <FluentSystemIcons-Regular.ttf> <.json> qt/res/icons.ttf

Шрифт и json - из github.com/microsoft/fluentui-system-icons (fonts/), версия 1.1.345.
"""
import json
import sys

from fontTools import subset
from fontTools.ttLib import TTFont

# Код в Segoe Fluent Icons -> знак Fluent UI System Icons.
GLYPHS = {
    0xE80F: "ic_fluent_home_20_regular",
    0xE721: "ic_fluent_search_20_regular",
    0xE9D5: "ic_fluent_task_list_ltr_20_regular",
    0xE716: "ic_fluent_people_20_regular",
    0xE8B7: "ic_fluent_folder_20_regular",
    0xE8EA: "ic_fluent_phone_20_regular",
    0xE74D: "ic_fluent_delete_20_regular",
    0xE713: "ic_fluent_settings_20_regular",
}
NAME = "Simple Talk Icons"

src, names, out = sys.argv[1:4]
codes = json.load(open(names))
font = TTFont(src)
cmap = font.getBestCmap()
glyph = {segoe: cmap[codes[name]] for segoe, name in GLYPHS.items()}

opts = subset.Options()
opts.layout_features = []
opts.name_IDs = []
sub = subset.Subsetter(opts)
sub.populate(glyphs=list(glyph.values()))
sub.subset(font)

for table in font["cmap"].tables:
    table.cmap = dict(glyph) if table.isUnicode() else {}
font["name"].names = []
for nid, text in ((1, NAME), (2, "Regular"), (4, NAME), (6, NAME.replace(" ", ""))):
    font["name"].setName(text, nid, 3, 1, 0x409)
font.save(out)
