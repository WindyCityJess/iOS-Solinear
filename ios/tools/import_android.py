#!/usr/bin/env python3
"""Brings the Android client's look over to iOS: python ios/tools/import_android.py <moonlight-android checkout>

The checkout is moonlight-android v12.2 with android-patches applied (android-patches/README.md). From its
app/src/main/res this writes, under ios/Solinear:
  SolRes/fonts/*.ttf + the font notices     the same Geist, JetBrains Mono and DotGothic16 files
  SolRes/<lang>.lproj/Sol.strings           every sol_* string (English and Traditional Chinese)
  SolAssets.xcassets/<name>.imageset        the vector icons, as SVG template images
and ios/AppIcon.appiconset from app/src-tauri/icons/icon.png. Needs Pillow for the app icon only.
Run it again after the Android strings, icons or fonts change; the results are checked in.
"""
import json
import re
import shutil
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

A = "{http://schemas.android.com/apk/res/android}"
here = Path(__file__).resolve().parent.parent          # ios/
repo = here.parent
if len(sys.argv) != 2:
    sys.exit(__doc__)
res = Path(sys.argv[1]) / "app" / "src" / "main" / "res"
assets = Path(sys.argv[1]) / "app" / "src" / "main" / "assets"
out_res = here / "Solinear" / "SolRes"
out_assets = here / "Solinear" / "SolAssets.xcassets"


def fonts():
    d = out_res / "fonts"
    d.mkdir(parents=True, exist_ok=True)
    for f in sorted((res / "font").glob("*.ttf")):
        shutil.copy(f, d / f.name)
    for f in sorted(assets.glob("*-NOTICE.txt")):
        shutil.copy(f, d / f.name)


def unescape(s):
    """An Android string resource's text as plain text."""
    s = s.strip()
    if len(s) >= 2 and s[0] == '"' and s[-1] == '"':
        s = s[1:-1]
    out, i = [], 0
    while i < len(s):
        c = s[i]
        if c == "\\" and i + 1 < len(s):
            n = s[i + 1]
            if n == "n":
                out.append("\n")
            elif n == "t":
                out.append("\t")
            elif n == "u" and i + 5 < len(s) + 1:
                out.append(chr(int(s[i + 2:i + 6], 16)))
                i += 4
            else:
                out.append(n)   # \' \" \@ \? \\
            i += 2
        else:
            out.append(c)
            i += 1
    return "".join(out)


def strings(folder, lang):
    lines = ["/* Solinear's own words, from the Android client's sol_*.xml (ios/tools/import_android.py). */"]
    seen = set()
    for f in sorted((res / folder).glob("sol_*.xml")):
        for e in ET.parse(f).getroot().iter("string"):
            name = e.get("name")
            if name in seen:
                continue
            seen.add(name)
            text = unescape("".join(e.itertext()))
            # Android's %1$s is NSString's %1$@; numbers are the same
            text = re.sub(r"%(\d+\$)?s", lambda m: "%" + (m.group(1) or "") + "@", text)
            text = text.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n").replace("\t", "\\t")
            lines.append(f'"{name}" = "{text}";')
    d = out_res / f"{lang}.lproj"
    d.mkdir(parents=True, exist_ok=True)
    (d / "Sol.strings").write_text("\n".join(lines) + "\n", encoding="utf-8", newline="\n")
    return len(seen)


def svg(src):
    v = ET.parse(src).getroot()
    w, h = v.get(A + "viewportWidth"), v.get(A + "viewportHeight")
    parts = [f'<svg xmlns="http://www.w3.org/2000/svg" width="{w}" height="{h}" viewBox="0 0 {w} {h}">']

    def walk(node):
        for e in node:
            if e.tag == "group":
                g = lambda k, d: float(e.get(A + k, d))
                px, py, sx, sy, tx, ty = g("pivotX", 0), g("pivotY", 0), g("scaleX", 1), g("scaleY", 1), g("translateX", 0), g("translateY", 0)
                # Android: scale about the pivot, then translate
                parts.append(f'<g transform="translate({tx + px - sx * px:g} {ty + py - sy * py:g}) scale({sx:g} {sy:g})">')
                walk(e)
                parts.append("</g>")
            elif e.tag == "path":
                a = [f'd="{e.get(A + "pathData")}"', f'fill="{e.get(A + "fillColor", "none")}"']
                if e.get(A + "strokeColor"):
                    a += [f'stroke="{e.get(A + "strokeColor")}"', f'stroke-width="{e.get(A + "strokeWidth", "1")}"',
                          f'stroke-linecap="{e.get(A + "strokeLineCap", "butt")}"', f'stroke-linejoin="{e.get(A + "strokeLineJoin", "miter")}"']
                parts.append("<path " + " ".join(a) + "/>")

    walk(v)
    parts.append("</svg>")
    return "\n".join(parts) + "\n"


def icons():
    if out_assets.exists():
        shutil.rmtree(out_assets)
    out_assets.mkdir(parents=True)
    (out_assets / "Contents.json").write_text(json.dumps({"info": {"author": "xcode", "version": 1}}, indent=2) + "\n", newline="\n")
    names = []
    for f in sorted(res.glob("drawable/sol_*.xml")) + [res / "drawable" / "ic_solinear_foreground.xml"]:
        name = "sol_logo" if f.stem == "ic_solinear_foreground" else f.stem
        d = out_assets / f"{name}.imageset"
        d.mkdir()
        (d / f"{name}.svg").write_text(svg(f), encoding="utf-8", newline="\n")
        contents = {"images": [{"filename": f"{name}.svg", "idiom": "universal"}], "info": {"author": "xcode", "version": 1},
                    "properties": {"preserves-vector-representation": True}}
        if name != "sol_logo":   # one colour: tinted where it is used. The logo keeps its red square.
            contents["properties"]["template-rendering-intent"] = "template"
        (d / "Contents.json").write_text(json.dumps(contents, indent=2) + "\n", newline="\n")
        names.append(name)
    return names


def app_icon():
    from PIL import Image
    src = Image.open(repo / "app" / "src-tauri" / "icons" / "icon.png").convert("RGBA")
    # iOS wants one 1024 px square without transparency
    bg = Image.new("RGBA", (1024, 1024), (0x0B, 0x0B, 0x0D, 255))
    big = src.resize((1024, 1024), Image.LANCZOS)
    bg.alpha_composite(big)
    d = here / "AppIcon.appiconset"
    d.mkdir(exist_ok=True)
    bg.convert("RGB").save(d / "icon-1024.png")
    contents = {"images": [{"filename": "icon-1024.png", "idiom": "universal", "platform": "ios", "size": "1024x1024"}],
                "info": {"author": "xcode", "version": 1}}
    (d / "Contents.json").write_text(json.dumps(contents, indent=2) + "\n", newline="\n")


fonts()
print("strings:", strings("values", "en"), "en,", strings("values-zh-rTW", "zh-Hant"), "zh-Hant")
print("icons:", ", ".join(icons()))
app_icon()
print("app icon: ios/AppIcon.appiconset/icon-1024.png")
