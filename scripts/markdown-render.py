#!/usr/bin/env python3
"""Render a Markdown file into page slices for the in-editor preview.

    markdown-render.py SOURCE.md OUTDIR WIDTH_PX SLICE_PX

Writes OUTDIR/NNN.png files, each at most SLICE_PX device pixels tall and
WIDTH_PX device pixels wide, plus OUTDIR/meta.json:

    {"slices": [{"file": "000.png", "height": 900}, ...], "width": 1400}

The page is laid out like GitHub (scripts/markdown-preview.css) and captured
with headless Chrome at 2x, so text stays sharp on HiDPI screens. Documents
taller than one capture are rendered again with a negative top margin.

Needs: pandoc, Google Chrome or Chromium, ImageMagick (magick).
"""
import base64
import json
import os
import re
import shutil
import subprocess
import sys

CHROME_CANDIDATES = (
    "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
    "/Applications/Chromium.app/Contents/MacOS/Chromium",
    "/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge",
    "/usr/bin/google-chrome", "/usr/bin/google-chrome-stable", "/usr/bin/chromium", "/usr/bin/chromium-browser",
)
SCALE = 2
# Chrome's largest screenshot is 16384 px on a side.
CAPTURE_CSS_HEIGHT = 16384 // SCALE
HERE = os.path.dirname(os.path.realpath(__file__))
STYLESHEET = os.path.join(HERE, "markdown-preview.css")


def find_chrome():
    for candidate in CHROME_CANDIDATES:
        if os.access(candidate, os.X_OK):
            return candidate
    return shutil.which("chrome") or shutil.which("chromium") or shutil.which("chromium-browser")


def run(argv):
    result = subprocess.run(argv, capture_output=True, text=True)
    if result.returncode != 0:
        raise SystemExit("markdown-render: {} failed: {}".format(argv[0], (result.stderr or result.stdout)[-400:]))
    return result.stdout


def markdown_source(source, out):
    """The file with local `<img src=…>` pictures embedded as data URLs.

    READMEs open with `<div align="center"><img src="docs/logo.svg" width="88">`:
    the block is raw HTML to pandoc, which leaves the tag alone and does not
    embed the picture. Embedding here keeps the markup (so alignment and width
    still apply) and makes the capture self-contained.
    """
    base = os.path.dirname(os.path.abspath(source))
    text = open(source, encoding="utf-8").read()

    def embed(match):
        src = match.group(2)
        if re.match(r"^[a-z]+:", src) or src.startswith("//"):
            return match.group(0)
        path = src if os.path.isabs(src) else os.path.join(base, src)
        mime = {".png": "image/png", ".jpg": "image/jpeg", ".jpeg": "image/jpeg", ".gif": "image/gif", ".webp": "image/webp", ".svg": "image/svg+xml"}.get(os.path.splitext(path)[1].lower())
        if not mime or not os.path.isfile(path):
            return match.group(0)
        with open(path, "rb") as handle:
            return '{}="data:{};base64,{}"'.format(match.group(1), mime, base64.b64encode(handle.read()).decode())

    text = re.sub(r'(src)\s*=\s*["\']([^"\']+)["\']', embed, text)
    copy = os.path.join(out, "source.md")
    with open(copy, "w", encoding="utf-8") as handle:
        handle.write(text)
    return copy


def html_for(source, out, css_width):
    path = os.path.join(out, "page.html")
    run(["pandoc", "-f", "gfm", "-t", "html5", "--standalone", "--embed-resources",
         "--metadata", "pagetitle=" + os.path.basename(source), "-c", STYLESHEET,
         "--variable", "max-width:{}px".format(css_width), source, "-o", path])
    return open(path, encoding="utf-8").read()


def capture(chrome, html, out, index, css_width, css_offset):
    """Screenshot the page shifted up by `css_offset` CSS pixels."""
    page = os.path.join(out, "capture-{}.html".format(index))
    with open(page, "w", encoding="utf-8") as handle:
        shifted = html.replace("</head>", "<style>body{{margin-top:-{}px}}</style></head>".format(css_offset), 1)
        handle.write(shifted)
    png = os.path.join(out, "capture-{}.png".format(index))
    run([chrome, "--headless=new", "--disable-gpu", "--hide-scrollbars",
         "--force-device-scale-factor={}".format(SCALE),
         "--default-background-color=0d1117ff",
         "--window-size={},{}".format(css_width, CAPTURE_CSS_HEIGHT),
         "--screenshot={}".format(png), "file://" + page])
    return png


def content_height(png):
    """Device pixels of page content in a capture: where the uniform bottom margin starts."""
    geometry = run(["magick", png, "-fuzz", "8%", "-trim", "-format", "%Y %h", "info:"]).split()
    return int(geometry[0]) + int(geometry[1]) if len(geometry) == 2 else 0


def main(argv):
    if len(argv) != 5:
        raise SystemExit(__doc__)
    source, out, width_px, slice_px = argv[1], argv[2], int(argv[3]), int(argv[4])
    chrome = find_chrome()
    for tool, name in ((chrome, "Chrome/Chromium"), (shutil.which("pandoc"), "pandoc"), (shutil.which("magick"), "ImageMagick (magick)")):
        if not tool:
            raise SystemExit("markdown-render: {} not found".format(name))
    shutil.rmtree(out, ignore_errors=True)
    os.makedirs(out)

    css_width = max(320, width_px // SCALE)
    html = html_for(markdown_source(source, out), out, css_width)
    offset, index, captures, full_height = 0, 0, [], 0
    while True:
        png = capture(chrome, html, out, index, css_width, offset)
        height = content_height(png)
        if height == 0 and index > 0:
            break  # nothing left after the previous capture
        captures.append((png, min(height, CAPTURE_CSS_HEIGHT * SCALE)))
        full_height += min(height, CAPTURE_CSS_HEIGHT * SCALE)
        offset += CAPTURE_CSS_HEIGHT
        index += 1
        if height < CAPTURE_CSS_HEIGHT * SCALE or index >= 40:
            break

    # Split the captures into slices no taller than the window and stitch the
    # metadata; a capture boundary may fall inside a slice, so slices are cut
    # from one long strip.
    strip = os.path.join(out, "strip-%04d.png")
    strip_files = []
    for number, (png, height) in enumerate(captures):
        part = strip % number
        run(["magick", png, "-crop", "{}x{}+0+0".format(width_px, height), "+repage", part])
        strip_files.append(part)
    slices = []
    if strip_files:
        run(["magick"] + strip_files + ["-append", "-crop", "{}x{}+0+0".format(width_px, full_height), "+repage", os.path.join(out, "page.png")])
        total = 0
        for number in range(0, full_height, slice_px):
            height = min(slice_px, full_height - number)
            name = "{:03d}.png".format(len(slices))
            run(["magick", os.path.join(out, "page.png"), "-crop", "{}x{}+0+{}".format(width_px, height, 0, number), "+repage", os.path.join(out, name)])
            slices.append({"file": name, "height": height})

    for path in os.listdir(out):
        if path.startswith(("capture-", "strip-")) or path == "page.png":
            os.remove(os.path.join(out, path))
    with open(os.path.join(out, "meta.json"), "w") as handle:
        json.dump({"slices": slices, "width": width_px, "height": full_height}, handle)
    print(json.dumps({"slices": len(slices), "height": full_height}))


if __name__ == "__main__":
    main(sys.argv)
