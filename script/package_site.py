#!/usr/bin/env python3
"""Bundle only reviewed public-facing demo files. No hosting or uploads."""
from hashlib import sha256
from pathlib import Path
from zipfile import ZipFile, ZIP_DEFLATED, ZIP_STORED
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root / "launch"))
from check_launch import CAMPAIGN, CheckError, check_campaign, check_links
sys.path.pop(0)

dist = root / "dist"
name = "Glidecut-0.2-site"
source = "Glidecut-0.2-source.zip"
video = "Glidecut Launch.mp4"
# Reviewed Glidecut export of Assets/Example.mov and its bundled click data.
# Never accept a desktop take just because it has the same name.
hero_sha256 = "1097c88ebbfe600174ef584030353984ce73565d094e9f774add07dbc189a1f2"


def bundle():
    files = {}
    def add(path, output=None):
        item = root / path
        if not item.is_file() or item.resolve() != item or item.stat().st_size == 0:
            raise ValueError(f"Missing or unsafe file {path}")
        key = output or item.name
        data = item.read_bytes()
        if item.suffix in {".js", ".css", ".html", ".svg"}:
            text = data.decode().replace("../Assets/", "media/").replace("../dist/", "media/")
            if "/Users/" in text or "file:///" in text:
                raise ValueError(f"Local path in {path}")
            data = text.encode()
        files[key] = data

    for file in ["index.html", "preview.html", "preview.css", "preview.js", "site.css", "site.js",
                 "packs.png", "auto-zoom.mp4", "auto-zoom.jpg", "fjord.webp"]:
        add("Website/" + file)
    if sha256(files["auto-zoom.mp4"]).hexdigest() != hero_sha256:
        raise ValueError("Unrecognized auto-zoom.mp4. Use the reviewed bundled-example export.")
    for file in ["Coast.png", "GlidecutMark.png"]:
        add("Assets/" + file, "media/" + file)
    for file in [source, source + ".sha256", video]:
        add("dist/" + file, "media/" + file)
    for file in CAMPAIGN:
        add("dist/campaign/" + file, "media/campaign/" + file)

    digest = sha256(files["media/" + source]).hexdigest()
    if files["media/" + source + ".sha256"].decode().split() != [digest, source]:
        raise ValueError("Stale source checksum")
    try:
        check_campaign(files)
        check_links(files)
    except CheckError as error:
        raise ValueError(str(error)) from error
    # Stage a fresh tree for local review. Never serve the working directory.
    with tempfile.TemporaryDirectory(dir=dist) as work:
        path = Path(work) / (name + ".zip")
        with ZipFile(path, "w") as archive:
            for key, data in sorted(files.items()):
                compression = ZIP_STORED if key.endswith((".zip", ".mp4")) else ZIP_DEFLATED
                archive.writestr(name + "/" + key, data, compress_type=compression)
        with ZipFile(path) as archive:
            if archive.testzip() is not None:
                raise ValueError("ZIP verification failed")
        path.replace(dist / path.name)
    print(f"Checked {len(files)} files, approved campaign media and page links in dist/{name}.zip")

if __name__ == "__main__":
    bundle()
