#!/usr/bin/env python3
"""Freebox Player QML dev tool for macOS (stands in for Free's QtCreator plugin,
which only ships for Windows/Linux). Protocol taken from
github.com/fbx/freebox-qtcreator-plugin (remote/, ssdp/, http/).

  fbx.py setup                                    fetch Free's SDK (git submodules) + desktop overlay
  fbx.py local    APP_DIR [--entry E] [-- ARGS]   run the app on this Mac (Qt 5 qmlscene)
  fbx.py discover                                 list Players with developer mode on
  fbx.py run      APP_DIR [--host IP] [--entry E] [--wait] [--url BASE]
                                                  run the app on the Player, stream its logs
  fbx.py package  APP_DIR [-o OUT]                build the FreeStore archive (.tar.gz)
"""
import argparse
import functools
import http.server
import json
import os
import re
import shutil
import socket
import subprocess
import sys
import tarfile
import threading
import time
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
QT5 = Path(os.environ.get("QT5_DIR", "/opt/homebrew/opt/qt@5"))
LIBFBXQML = ROOT / "sdk" / "libfbxqml"
DESKTOP = ROOT / "sdk" / "desktop"  # windowed override of fbx.application
PLAYER_PORT = 80
SSDP = ("239.255.255.250", 1900)
DEVICE_NT = "fbx:devel"
# The box's Application is fullscreen and transparent (video plane behind). On the Mac: a 1227x685 window laid out
# at scale 1, the logical size the box gives the app (architecture.md v1.2), opaque, and Escape quits.
DESKTOP_PATCHES = [
    ('color: "transparent"', 'color: "black"\n    width: 1227\n    height: 685\n    visible: true'),
    ("id: scaler", "id: scaler\n        uiHeight: 685"),
    ("case Qt.Key_Escape:\n", "case Qt.Key_Escape:\n                    Qt.quit();\n                    break;\n"),
    ("self.visibility = Window.FullScreen", "// windowed on the desktop"),
]


def make_desktop_overlay(dst=DESKTOP):
    """Desktop copy of fbx.application. libfbxqml has no license, so this is generated, not committed."""
    app_dir = dst / "fbx" / "application"
    shutil.rmtree(app_dir, ignore_errors=True)
    shutil.copytree(LIBFBXQML / "fbx" / "application", app_dir, ignore=shutil.ignore_patterns("*.pro"))
    qml = app_dir / "application.qml"
    s = qml.read_text()
    for old, new in DESKTOP_PATCHES:
        if old not in s:
            sys.exit(f"setup: libfbxqml changed, cannot patch {qml} ({old!r} not found)")
        s = s.replace(old, new, 1)
    qml.write_text(s)


def cmd_setup(a):
    if (ROOT / ".gitmodules").exists():
        subprocess.run(["git", "-C", str(ROOT), "submodule", "update", "--init", "--depth", "1"], check=True)
    make_desktop_overlay()
    print("OK. Next: python3 tools/fbx.py local app")


def load_manifest(app):
    m = json.loads((app / "manifest.json").read_text())
    for key in ("name", "identifier", "entryPoints"):
        if not m.get(key):
            sys.exit(f"manifest.json: '{key}' missing")
    return m


def entry_point(m, entry=None):
    eps = m["entryPoints"]
    name = entry or next((k for k, v in eps.items() if v.get("default")), next(iter(eps)))
    if name not in eps:
        sys.exit(f"manifest.json: no entry point '{name}' (have: {', '.join(eps)})")
    return name, eps[name]["file"]


def cmd_local(a):
    app = Path(a.app).resolve()
    _, qml = entry_point(load_manifest(app), a.entry)
    qmlscene = QT5 / "bin" / "qmlscene"
    # qmlscene prepends each -I, so the last one wins: DESKTOP overrides fbx.application only.
    proc = subprocess.Popen([str(qmlscene), "-I", str(LIBFBXQML), "-I", str(DESKTOP), str(app / qml),
                             "--", *a.args])  # app reads these via Qt.application.arguments
    # A bare binary started from a shell opens behind the other windows on macOS: bring it forward.
    time.sleep(1.5)
    subprocess.run(["osascript", "-e", 'tell application "System Events" to set frontmost of '
                    f"(first process whose unix id is {proc.pid}) to true"], capture_output=True)
    sys.exit(proc.wait())


def discover(timeout=2.0):
    msg = ("M-SEARCH * HTTP/1.1\r\n"
           f"HOST: {SSDP[0]}:{SSDP[1]}\r\n"
           'MAN: "ssdp:discover"\r\nMX: 1\r\n'
           f"ST: {DEVICE_NT}\r\n\r\n").encode()
    found = []
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
        s.setsockopt(socket.IPPROTO_IP, socket.IP_MULTICAST_TTL, 2)
        s.settimeout(timeout)
        s.sendto(msg, SSDP)
        try:
            while True:
                data, (ip, _) = s.recvfrom(4096)
                headers = dict(l.split(":", 1) for l in data.decode(errors="replace").splitlines() if ":" in l)
                st = {k.strip().upper(): v.strip() for k, v in headers.items()}.get("ST")
                if st == DEVICE_NT and ip not in found:
                    found.append(ip)
        except socket.timeout:
            pass
    return found


def cmd_discover(a):
    players = discover()
    if not players:
        sys.exit("No Player found. Turn on Réglages > Système > Mode développeur on the Player, "
                 "same network as this Mac.")
    print("\n".join(players))


class NoCacheHandler(http.server.SimpleHTTPRequestHandler):
    def end_headers(self):
        self.send_header("Cache-Control", "no-cache")
        super().end_headers()


def pipe(host, port, out):
    # Whole lines: a UTF-8 char or a token split across recv() chunks stays intact. Qt logs failed image URLs with the token.
    with socket.create_connection((host, port)) as s, s.makefile(encoding="utf-8", errors="replace") as f:
        for line in f:
            out.write(re.sub(r"(X-Plex-Token=)[^&\s]+", r"\1…", line))
            out.flush()


def start_on_player(host, app, entry, wait, base_url=None):
    """Ask the Player to load the app from BASE_URL, or else serve APP over HTTP from this Mac.
    Returns (server or None, result)."""
    httpd = None
    if base_url:  # e.g. raw GitHub: no incoming connection to this Mac (firewalls that block them)
        manifest_url = base_url.rstrip("/") + "/manifest.json"
    else:
        with socket.create_connection((host, PLAYER_PORT), timeout=3) as s:
            me = s.getsockname()[0]  # our address as the Player sees it
        httpd = http.server.ThreadingHTTPServer(
            (me, 0), functools.partial(NoCacheHandler, directory=str(app)))
        threading.Thread(target=httpd.serve_forever, daemon=True).start()
        manifest_url = f"http://{me}:{httpd.server_address[1]}/manifest.json"
    params = {"manifest_url": manifest_url, "entry_point": entry, "wait": wait}
    body = json.dumps({"jsonrpc": "2.0", "method": "debug_qml_app", "params": params, "id": "0"})
    req = urllib.request.Request(f"http://{host}:{PLAYER_PORT}/pub/devel", body.encode(),
                                 {"Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=10) as resp:
        rep = json.load(resp)
    if "error" in rep:
        if httpd:
            httpd.shutdown(); httpd.server_close()
        sys.exit(f"Player refused: {rep['error']}")
    return httpd, rep["result"]


def cmd_run(a):
    app = Path(a.app).resolve()
    entry, _ = entry_point(load_manifest(app), a.entry)
    host = a.host or next(iter(discover()), None)
    if not host:
        sys.exit("No Player found (developer mode on?). Pass --host IP to skip discovery.")
    httpd, r = start_on_player(host, app, entry, a.wait, a.url)
    print(f"Running on {host} (QML debugger port {r['qml_port']}). Ctrl+C to stop.", file=sys.stderr)
    err = threading.Thread(target=pipe, args=(host, r["stderr_port"], sys.stderr), daemon=True)
    err.start()
    try:
        pipe(host, r["stdout_port"], sys.stdout)  # returns when the app exits
    except KeyboardInterrupt:
        pass
    if httpd:
        httpd.shutdown(); httpd.server_close()


def cmd_package(a):
    app = Path(a.app).resolve()
    m = load_manifest(app)
    needed = [ep["file"] for ep in m["entryPoints"].values()] + ([m["icon"]] if m.get("icon") else [])
    missing = [f for f in needed if not (app / f).is_file()]
    if missing:
        sys.exit(f"manifest.json references missing files: {', '.join(missing)}")
    out = Path(a.out or f"{m['identifier']}.tar.gz")
    with tarfile.open(out, "w:gz") as t:
        for p in sorted(app.rglob("*")):
            rel = p.relative_to(app)
            if p.is_file() and p.suffix != ".fbxproject" and not any(x.startswith(".") for x in rel.parts):
                t.add(p, arcname=str(rel))
    print(out)


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)
    p = sub.add_parser("setup"); p.set_defaults(f=cmd_setup)
    p = sub.add_parser("local"); p.add_argument("app"); p.add_argument("--entry")
    p.add_argument("args", nargs="*", help="passed to the app after --, e.g. -- --plex-tv=http://127.0.0.1:32400")
    p.set_defaults(f=cmd_local)
    p = sub.add_parser("discover"); p.set_defaults(f=cmd_discover)
    p = sub.add_parser("run"); p.add_argument("app"); p.add_argument("--host"); p.add_argument("--entry")
    p.add_argument("--wait", action="store_true", help="wait for the QML debugger before starting")
    p.add_argument("--url", help="base URL the Player loads the app from (e.g. raw GitHub) instead of this Mac")
    p.set_defaults(f=cmd_run)
    p = sub.add_parser("package"); p.add_argument("app"); p.add_argument("-o", "--out"); p.set_defaults(f=cmd_package)
    a = ap.parse_args(argv)
    a.f(a)


if __name__ == "__main__":
    main()
