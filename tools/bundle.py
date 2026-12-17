"""Create a single offline viewer, with no server or network dependencies."""
from base64 import b64encode
from pathlib import Path
import sys

wasm, template, view, art, style, notice, out = map(Path, sys.argv[1:])
page = template.read_text(encoding="utf-8")
for key, data in {
    "WASM": b64encode(wasm.read_bytes()).decode("ascii"),
    "VIEW": art.read_text(encoding="utf-8") + "\n" + view.read_text(encoding="utf-8"),
    "CSS": style.read_text(encoding="utf-8"),
    "NOTICE": notice.read_text(encoding="utf-8"),
}.items():
    token = "{{" + key + "}}"
    if page.count(token) != 1:
        raise ValueError(token)
    page = page.replace(token, data)
out.write_text(page, encoding="utf-8")
