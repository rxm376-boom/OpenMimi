#!/usr/bin/env python
"""Build the web app for release – the ONE command for a web deploy.

    python tool/build_web.py [extra flutter build args…]

EVENT-PAGE-PLAN §1b: a guest opening an event link in a group chat waits on
everything this build ships before they see anything. This runs
`flutter build web --release` and then does three things Flutter does not:

1. BRAND FONTS, LATIN ONLY. The four Montserrat faces (the wordmark and the
   platform's titles) are declared in pubspec.yaml, and Flutter web downloads
   every declared font before its first frame. Full, they were 1.37 MB. Cut to
   the Latin alphabets and the punctuation product copy uses, they are a small
   fraction of that; any other letter falls back to another face, drawn
   correctly. Devices keep the full files (they ship inside the install).

2. ONE FOLDER PER BUILD, CACHED FOR A YEAR. Flutter's file names never
   change between builds (`main.dart.js`), so nothing could be cached for
   long without serving a stale app after a deploy. Everything the app loads
   moves to `/v/<build>/` (named by the build's content) and the loader is
   told where it is; nginx-common.inc marks `/v/` immutable. The page and the
   loader stay at the root and are revalidated every visit, so a deploy lands
   at once and a returning guest downloads nothing else. The previous build's
   folder is kept, so a tab opened before a deploy can still fetch what it
   has not loaded yet.

3. PRECOMPRESSED. Every large file gets a `.gz` beside it (nginx
   `gzip_static`), compressed once at the best level instead of per request.
   index.html is never precompressed: the edge edits it (SSI).

4. NOTHING FROM GOOGLE (UX-AUDIT-12 M5, Sep 26 2026). The loader took
   CanvasKit from Google's CDN and the engine took its fallback faces (other
   scripts, emoji) from fonts.gstatic.com – a call to Google from every
   guest's browser. CanvasKit now comes from this build, in a folder named by
   its own content (`/v/ck-<hash>/`), so a deploy on the same engine keeps
   it cached; the fallback faces come from our font server
   (`<api>/fonts/g/`, Autogenesis.FontMirror).

Needs `fonttools` (`python -m pip install fonttools`). Stops on any surprise
rather than shipping a half-processed build.
"""

import gzip
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, "build", "web")

# Stay at the root: the page, the loader, what browsers and stores fetch by
# fixed name, and the service workers (a worker's scope is its own folder).
ROOT_KEEP = {
    "index.html",
    "flutter_bootstrap.js",
    "flutter.js",
    "flutter_service_worker.js",
    "firebase-messaging-sw.js",
    "firebase-public-config.js",
    "manifest.json",
    "version.json",
    "favicon.png",
    "icons",
    "privacy",
    "support",
    "legal.css",
    ".last_build_id",
    "v",
    # The engine's own copy – moved on its own into /v/ck-<hash>/ below
    # (`place_canvaskit`), not with the build's other files.
    "canvaskit",
}

BRAND_FONT_DIR = os.path.join("assets", "assets", "fonts")

# Basic Latin, Latin-1, Latin Extended-A (most European names), and the
# punctuation and symbols product copy uses (en dash, curly quotes, bullet,
# ellipsis, currency, arrows).
LATIN = ",".join([
    "U+0000-00FF",
    "U+0100-017F",
    "U+0131",
    "U+0152-0153",
    "U+02BB-02BC",
    "U+02C6",
    "U+02DA",
    "U+02DC",
    "U+2000-206F",
    "U+20A0-20C0",
    "U+2122",
    "U+2190-2193",
    "U+2212",
    "U+2215",
    "U+FEFF",
    "U+FFFD",
])

GZIP_EXT = {".js", ".json", ".wasm", ".ttf", ".otf", ".css", ".svg", ".bin", ".mjs", ".map"}
GZIP_MIN = 1024


def die(msg):
    print(f"build_web: {msg}", file=sys.stderr)
    sys.exit(1)


def kept_versions():
    """The live build's /v/<id>/ folder – the one the current loader names –
    copied aside to carry across the rebuild."""
    boot = os.path.join(OUT, "flutter_bootstrap.js")
    if not os.path.isfile(boot):
        return None
    with open(boot, encoding="utf-8") as f:
        s = f.read()
    m = re.search(r'entrypointBaseUrl: "/v/([0-9a-f]+)/"', s)
    if not m or not os.path.isdir(os.path.join(OUT, "v", m.group(1))):
        return None
    live = m.group(1)
    tmp = tempfile.mkdtemp(prefix="mimi-web-prev-")
    shutil.copytree(os.path.join(OUT, "v", live), os.path.join(tmp, live))
    # …and the CanvasKit it loads, so a tab opened before the deploy still can.
    ck = re.search(r'canvasKitBaseUrl: "/v/(ck-[0-9a-f]+)/"', s)
    if ck and os.path.isdir(os.path.join(OUT, "v", ck.group(1))):
        shutil.copytree(os.path.join(OUT, "v", ck.group(1)), os.path.join(tmp, ck.group(1)))
    return tmp


def flutter_build(extra):
    exe = shutil.which("flutter") or shutil.which("flutter.bat")
    if not exe:
        die("flutter is not on PATH")
    # Release unless the caller asked for another mode (a local --profile
    # trial talks to a local server, which a release build never does).
    mode = [] if any(a in ("--release", "--profile", "--debug") for a in extra) else ["--release"]
    cmd = [exe, "build", "web", *mode, *extra]
    print("build_web:", " ".join(cmd))
    subprocess.run(cmd, cwd=ROOT, check=True)


def subset_brand_fonts():
    try:
        from fontTools import subset  # noqa: F401
    except ImportError:
        die("fonttools is missing – python -m pip install fonttools")

    font_dir = os.path.join(OUT, BRAND_FONT_DIR)
    names = [n for n in os.listdir(font_dir) if n.startswith("Montserrat-") and n.endswith(".ttf")]
    if not names:
        die(f"no Montserrat faces in {font_dir} – did pubspec.yaml change?")

    before = after = 0
    for name in names:
        path = os.path.join(font_dir, name)
        before += os.path.getsize(path)
        tmp = path + ".subset"
        subprocess.run(
            [
                sys.executable, "-m", "fontTools.subset", path,
                f"--unicodes={LATIN}",
                "--layout-features=*",
                "--name-IDs=*",
                "--notdef-outline",
                "--output-file=" + tmp,
            ],
            check=True,
        )
        os.replace(tmp, path)
        after += os.path.getsize(path)
    print(f"build_web: brand fonts {before:,} -> {after:,} bytes")


def validate_fallback_font():
    assets = Path(OUT, "assets")
    manifest = json.loads((assets / "FontManifest.json").read_text(encoding="utf-8"))
    roboto = next((font for font in manifest if font.get("family") == "Roboto"), {})
    faces = {face.get("weight", 400): assets / face["asset"] for face in roboto.get("fonts", [])}
    if any(weight not in faces or not faces[weight].is_file() for weight in (400, 700)):
        die("the release needs bundled Roboto regular and bold for offline text rendering")


def version_of():
    # The /v/<id>/ directory is immutable. A font, manifest, photo, or deferred
    # route can change without changing main.dart.js.
    root = Path(OUT)
    digest = hashlib.sha256()
    for entry in sorted(root.iterdir()):
        if entry.name in ROOT_KEEP or entry.name.endswith(".gz"):
            continue
        paths = sorted(entry.rglob("*")) if entry.is_dir() else [entry]
        for path in paths:
            if path.is_file():
                digest.update(path.relative_to(root).as_posix().encode() + b"\0")
                digest.update(hashlib.sha256(path.read_bytes()).digest())
    return digest.hexdigest()[:12]


def move_into_version(vid):
    vroot = os.path.join(OUT, "v", vid)
    os.makedirs(vroot, exist_ok=True)
    moved = []
    for name in os.listdir(OUT):
        if name in ROOT_KEEP:
            continue
        shutil.move(os.path.join(OUT, name), os.path.join(vroot, name))
        moved.append(name)
    if "main.dart.js" not in moved or "assets" not in moved:
        die(f"unexpected build layout, moved: {sorted(moved)}")
    return vroot


def api_base(extra):
    """The base for the browser's font mirror, matching Config.backend."""
    defines = [a.split("=", 2)[2] for a in extra if a.startswith("--dart-define=MIMI_BACKEND_ORIGIN=")]
    if defines and defines[-1]:
        return json.dumps(defines[-1].rstrip("/") + "/fonts/g/")
    if any(a in ("--profile", "--debug") for a in extra):
        return '"http://localhost:4000/fonts/g/"'
    return 'location.origin + "/fonts/g/"'


def place_canvaskit():
    """The engine's CanvasKit into /v/ck-<hash>/, named by its content so an
    unchanged engine keeps its cached copy across deploys."""
    src = os.path.join(OUT, "canvaskit")
    wasm = os.path.join(src, "canvaskit.wasm")
    if not os.path.isfile(wasm):
        die("the build has no canvaskit/canvaskit.wasm – check the Flutter upgrade")
    with open(wasm, "rb") as f:
        name = "ck-" + hashlib.sha256(f.read()).hexdigest()[:12]
    dest = os.path.join(OUT, "v", name)
    if os.path.isdir(dest):
        shutil.rmtree(src)
    else:
        os.makedirs(os.path.dirname(dest), exist_ok=True)
        shutil.move(src, dest)
    return name


def point_loader_at(vid, ck, api):
    path = os.path.join(OUT, "flutter_bootstrap.js")
    with open(path, encoding="utf-8") as f:
        s = f.read()
    anchor = "_flutter.loader.load({"
    if s.count(anchor) != 1:
        die("flutter_bootstrap.js no longer has exactly one _flutter.loader.load({ – check the Flutter upgrade")
    if "entrypointBaseUrl" in s.split(anchor, 1)[1]:
        die("flutter_bootstrap.js already configures a base – run on a fresh build")
    base = f"/v/{vid}/"
    s = s.replace(
        anchor,
        anchor + "\n  // tool/build_web.py: this build's files live in one immutable folder,\n"
        "  // CanvasKit in its own, and the fallback faces come from our font server.\n"
        f'  config: {{ entrypointBaseUrl: "{base}", assetBase: "{base}", '
        f'canvasKitBaseUrl: "/v/{ck}/", fontFallbackBaseUrl: {api} }},',
    )
    with open(path, "w", encoding="utf-8", newline="") as f:
        f.write(s)


def restore_previous(prev, vid, ck):
    """Bring the last build's folder back and drop any older ones: this build
    plus the one before it, never a growing pile in the deploy."""
    keep = {vid, ck}
    if prev:
        for name in os.listdir(prev):
            keep.add(name)
            dest = os.path.join(OUT, "v", name)
            if not os.path.exists(dest):
                shutil.copytree(os.path.join(prev, name), dest)
        shutil.rmtree(prev, ignore_errors=True)
    vdir = os.path.join(OUT, "v")
    for name in os.listdir(vdir):
        if name not in keep:
            shutil.rmtree(os.path.join(vdir, name), ignore_errors=True)


def precompress():
    count = saved = 0
    for dirpath, _dirs, files in os.walk(OUT):
        for name in files:
            if name == "index.html" or name.endswith(".gz"):
                continue
            if os.path.splitext(name)[1].lower() not in GZIP_EXT:
                continue
            path = os.path.join(dirpath, name)
            size = os.path.getsize(path)
            if size < GZIP_MIN:
                continue
            gz = path + ".gz"
            if os.path.exists(gz) and os.path.getmtime(gz) >= os.path.getmtime(path):
                continue
            with open(path, "rb") as f:
                data = gzip.compress(f.read(), compresslevel=9, mtime=0)
            if len(data) >= size:
                continue
            with open(gz, "wb") as f:
                f.write(data)
            count += 1
            saved += size - len(data)
    print(f"build_web: precompressed {count} files, {saved:,} bytes saved on the wire")


PUBLIC_KEYS = {
    "MIMI_WEB_ORIGIN", "MIMI_BACKEND_ORIGIN", "MIMI_OPTIMIZE_IMAGES", "GOOGLE_WEB_CLIENT_ID",
    "APPLE_SERVICES_ID", "APPLE_REDIRECT_URI", "FIREBASE_WEB_VAPID_KEY", "FIREBASE_API_KEY",
    "FIREBASE_APP_ID", "FIREBASE_MESSAGING_SENDER_ID", "FIREBASE_PROJECT_ID", "FIREBASE_AUTH_DOMAIN",
    "FIREBASE_STORAGE_BUCKET",
}


def configure_push(extra):
    values = dict(a[len("--dart-define="):].split("=", 1) for a in extra if a.startswith("--dart-define="))
    fields = {"apiKey": "API_KEY", "appId": "APP_ID", "messagingSenderId": "MESSAGING_SENDER_ID",
              "projectId": "PROJECT_ID", "authDomain": "AUTH_DOMAIN", "storageBucket": "STORAGE_BUCKET"}
    public = {field: values["FIREBASE_" + name] for field, name in fields.items() if values.get("FIREBASE_" + name)}
    if public and any(key not in public for key in ("apiKey", "appId", "messagingSenderId", "projectId")):
        die("Incomplete public Firebase configuration")
    with open(os.path.join(OUT, "firebase-public-config.js"), "w") as config:
        config.write("self.mimiFirebaseConfig = " + json.dumps(public or None) + ";\n")


def main():
    global OUT
    extra = ["--dart-define=" + key + "=" + os.environ[key] for key in sorted(PUBLIC_KEYS) if os.environ.get(key)] + sys.argv[1:]
    # `--output <dir>` / `--output=<dir>` is Flutter's own flag; honour it here
    # too so a trial build never touches the committed build/web.
    for i, a in enumerate(extra):
        if a.startswith("--output="):
            OUT = os.path.abspath(a.split("=", 1)[1])
        elif a == "--output" and i + 1 < len(extra):
            OUT = os.path.abspath(extra[i + 1])
    prev = kept_versions()
    flutter_build(extra)
    configure_push(extra)
    subset_brand_fonts()
    validate_fallback_font()
    vid = version_of()
    move_into_version(vid)
    ck = place_canvaskit()
    point_loader_at(vid, ck, api_base(extra))
    restore_previous(prev, vid, ck)
    precompress()
    print(f"build_web: done – this build is /v/{vid}/")


if __name__ == "__main__":
    main()
