#!/usr/bin/env python3
"""Shelf helper. Prints one JSON line per command.

  shelf.py add STORE [--copy] URI...   -> {"items":[...], "errors":[...]}
        file:// URIs are referenced in place (or copied into STORE with --copy),
        http(s) URIs are downloaded into STORE.
  shelf.py text STORE                  -> stdin text saved as a .txt in STORE
  shelf.py image STORE EXT            -> stdin hex bytes saved as an image in STORE
  shelf.py copy STORE PATH             -> copy PATH into STORE
  shelf.py watch STORE files,images,paths -> one JSON line per clipboard copy worth shelving
  shelf.py check PATH...               -> {"missing":[...]}
"""
import json, mimetypes, os, re, shutil, subprocess, sys, time, urllib.parse, urllib.request

def mime_of(path):
    if os.path.isdir(path):
        return "inode/directory"
    try:
        r = subprocess.run(["file", "--mime-type", "-b", path], capture_output=True, text=True, timeout=5)
        m = r.stdout.strip()
        if m and m != "application/octet-stream":
            return m
    except Exception:
        pass
    return mimetypes.guess_type(path)[0] or "application/octet-stream"

def size_of(path):
    if os.path.isdir(path):
        return -1
    try:
        return os.path.getsize(path)
    except OSError:
        return 0

def item(path, stored=False):
    return {"path": path, "name": os.path.basename(path.rstrip("/")) or path, "mime": mime_of(path),
            "isDir": os.path.isdir(path), "size": size_of(path), "stored": stored, "added": int(time.time() * 1000)}

def unique(store, name):
    name = re.sub(r"[/\x00]", "_", name).strip() or "file"
    base, ext = os.path.splitext(name)
    p, n = os.path.join(store, name), 1
    while os.path.exists(p):
        p = os.path.join(store, f"{base} ({n}){ext}"); n += 1
    return p

def copy_in(store, src):
    dst = unique(store, os.path.basename(src.rstrip("/")))
    if os.path.isdir(src):
        shutil.copytree(src, dst, symlinks=True)
    else:
        shutil.copy2(src, dst)
    return item(dst, stored=True)

def download(store, url):
    req = urllib.request.Request(url, headers={"User-Agent": "Mozilla/5.0"})
    with urllib.request.urlopen(req, timeout=30) as r:
        ctype = (r.headers.get_content_type() or "").lower()
        if ctype in ("text/html", "application/xhtml+xml"):
            # A web page link, not a file: keep the link itself as a small text file
            host = urllib.parse.urlparse(url).netloc or "link"
            dst = unique(store, f"{host} link.txt")
            with open(dst, "w") as f:
                f.write(url + "\n")
            return item(dst, stored=True)
        name = None
        cd = r.headers.get("Content-Disposition") or ""
        m = re.search(r'filename\*?=(?:UTF-8\'\')?"?([^";]+)', cd)
        if m:
            name = urllib.parse.unquote(m.group(1))
        if not name:
            name = urllib.parse.unquote(os.path.basename(urllib.parse.urlparse(url).path)) or "download"
        if "." not in name:
            ext = mimetypes.guess_extension((r.headers.get_content_type() or "").split(";")[0]) or ""
            name += ext
        dst = unique(store, name)
        with open(dst, "wb") as f:
            shutil.copyfileobj(r, f)
    return item(dst, stored=True)

def wl_paste(mime=None, limit=None):
    args = ["wl-paste", "--no-newline"] + (["--type", mime] if mime else [])
    r = subprocess.run(args, capture_output=True, timeout=10)
    return r.stdout if r.returncode == 0 else b""

def clip_event(store, state):
    """Called on every clipboard change. Returns items to put on the shelf."""
    r = subprocess.run(["wl-paste", "--list-types"], capture_output=True, text=True, timeout=5)
    types = r.stdout.split()
    if not types or "x-kde-passwordManagerHint" in types:
        return []
    # 1. Files copied in a file manager (Dolphin, Nautilus, Thunar... all use text/uri-list)
    if state["files"] and ("text/uri-list" in types or "x-special/gnome-copied-files" in types):
        raw = wl_paste("text/uri-list" if "text/uri-list" in types else "x-special/gnome-copied-files").decode(errors="replace")
        paths = []
        for line in raw.splitlines():
            line = line.strip()
            if line.startswith("file://"):
                p = urllib.parse.unquote(urllib.parse.urlparse(line).path)
                if os.path.exists(p):
                    paths.append(p)
        if paths:
            return [item(p) for p in paths]
    # 2. Copied image (screenshots, "Copy image" in browsers...)
    imgs = [t for t in types if t.startswith("image/")]
    if state["images"] and imgs:
        mime = "image/png" if "image/png" in imgs else imgs[0]
        data = wl_paste(mime)
        if data:
            h = hash(data)
            if h == state.get("lastImage"):
                return []
            state["lastImage"] = h
            ext = (mimetypes.guess_extension(mime) or ".png").lstrip(".")
            dst = unique(store, time.strftime("Clipboard %Y-%m-%d %H.%M.%S.") + ext)
            with open(dst, "wb") as f:
                f.write(data)
            it = item(dst, stored=True)
            it["clip"] = True
            return [it]
        return []
    # 3. Text that is one or more existing paths
    if state["paths"] and any(t.startswith("text/plain") or t in ("TEXT", "STRING", "UTF8_STRING") for t in types):
        raw = wl_paste("text/plain")[:65536].decode(errors="replace")
        lines = [l.strip().strip("'\"") for l in raw.splitlines() if l.strip()]
        if 0 < len(lines) <= 100:
            paths = []
            for l in lines:
                if l.startswith("file://"):
                    l = urllib.parse.unquote(urllib.parse.urlparse(l).path)
                l = os.path.expanduser(l)
                if not l.startswith("/") or not os.path.exists(l) or l in ("/",):
                    return []
                paths.append(os.path.normpath(l))
            return [item(p) for p in paths]
    return []

def watch(store, opts):
    state = {"files": "files" in opts, "images": "images" in opts, "paths": "paths" in opts}
    def die_with_parent():
        import ctypes, signal
        ctypes.CDLL("libc.so.6").prctl(1, signal.SIGTERM)  # PR_SET_PDEATHSIG
    proc = subprocess.Popen(["wl-paste", "--watch", "echo", "tick"], stdout=subprocess.PIPE, text=True, preexec_fn=die_with_parent)
    first = True
    for _ in proc.stdout:
        if first:  # the current clipboard on startup isn't a new copy
            first = False
            continue
        try:
            items = clip_event(store, state)
        except Exception as e:
            print(json.dumps({"items": [], "errors": [f"clipboard: {e}"]}), flush=True)
            continue
        if items:
            print(json.dumps({"items": items, "errors": [], "clipboard": True}), flush=True)

def main():
    cmd = sys.argv[1]
    if cmd == "watch":
        os.makedirs(sys.argv[2], exist_ok=True)
        watch(sys.argv[2], sys.argv[3].split(",") if len(sys.argv) > 3 else ["files", "images", "paths"])
        return
    if cmd == "check":
        print(json.dumps({"missing": [p for p in sys.argv[2:] if not os.path.exists(p)]}))
        return
    store = sys.argv[2]
    os.makedirs(store, exist_ok=True)
    items, errors = [], []
    if cmd == "add":
        args = sys.argv[3:]
        copy = "--copy" in args
        for uri in (a for a in args if a != "--copy"):
            try:
                u = urllib.parse.urlparse(uri)
                if u.scheme in ("", "file"):
                    path = urllib.parse.unquote(u.path if u.scheme else uri)
                    if not os.path.exists(path):
                        errors.append(f"Not found: {path}"); continue
                    items.append(copy_in(store, path) if copy else item(path))
                elif u.scheme in ("http", "https"):
                    items.append(download(store, uri))
                else:
                    errors.append(f"Unsupported: {uri}")
            except Exception as e:
                errors.append(f"{uri}: {e}")
    elif cmd == "text":
        text = sys.stdin.read()
        first = re.sub(r"\s+", " ", text.strip().splitlines()[0] if text.strip() else "text")[:40]
        dst = unique(store, f"{first}.txt")
        with open(dst, "w") as f:
            f.write(text)
        items.append(item(dst, stored=True))
    elif cmd == "image":
        # stdin: hex-encoded image bytes, argv[3]: extension
        data = bytes.fromhex(sys.stdin.read().strip())
        dst = unique(store, time.strftime("Image %Y-%m-%d %H.%M.%S.") + sys.argv[3])
        with open(dst, "wb") as f:
            f.write(data)
        items.append(item(dst, stored=True))
    elif cmd == "copy":
        try:
            items.append(copy_in(store, sys.argv[3]))
        except Exception as e:
            errors.append(str(e))
    print(json.dumps({"items": items, "errors": errors}))

main()
