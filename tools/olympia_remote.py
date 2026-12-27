#!/usr/bin/env python3
"""Pilot the Olympia app on the iPad (or the Mac) over the network, with no
screen mirror: the app's debug remote (ios/App/DebugRemote.swift).

Why: Device MCP sees the iPad through a screen mirror, and while the screen
is mirrored iOS gives the app silence instead of the microphone. This goes
through the app itself, so the microphone stays alive.

The app must be a Debug build launched with OLYMPIA_TEST_REMOTE=1:

    xcrun devicectl device process launch --device "iPad Mini" --terminate-existing \\
      --environment-variables '{"OLYMPIA_TEST_REMOTE":"1"}' com.merlin.olympia

Then, from this folder's parent:

    tools/olympia_remote.py state                 # orb, session, mic, levels, settings
    tools/olympia_remote.py screenshot /tmp/o.png # the app's own picture (--scale 2 for full size)
    tools/olympia_remote.py levels 5              # mic and voice over 5 s; micSilent = digital silence
    tools/olympia_remote.py thread 10             # last entries of the conversation
    tools/olympia_remote.py tap                   # a finger on the orb
    tools/olympia_remote.py say "Quelle heure est-il ?"
    tools/olympia_remote.py post /sheet?name=settings
    tools/olympia_remote.py post /settings '{"orbStyle":"fluid"}'
    tools/olympia_remote.py get /                 # everything it answers

Where the app is: --host, else $OLYMPIA_REMOTE_HOST, else iPad-Mini.local (the
iPad's name on the network). The app also writes its addresses in the device
log when it starts listening ("OLYMPIA remote listening port=… addresses=…").
The token is the server's: data/auth-token. It is never printed.

Exit code: 0 when the app answered 200, 1 otherwise, 2 when it was not reached.
"""

import argparse
import json
import os
import subprocess
import sys
import tempfile
import urllib.parse
from pathlib import Path

DEFAULT_HOST = "iPad-Mini.local"
DEFAULT_PORT = 7861
CURL = "/usr/bin/curl"
TOKEN_FILE = Path(__file__).resolve().parent.parent / "data" / "auth-token"


def call(base, token, method, path, body=None, timeout=40):
    """One request. Returns (status, content type, bytes).

    Goes through /usr/bin/curl, not Python's own sockets: macOS lets its own
    tools reach the local network, while a Python started from an app that
    was not given "Local Network" access gets "No route to host" (seen
    2026-12-26 from Claude's desktop app, with curl answering at the same time).
    The token goes in on standard input, so it never shows in the process list.
    """
    escaped = token.replace("\\", "\\\\").replace('"', '\\"')
    config = f'header = "Authorization: Bearer {escaped}"\n'
    with tempfile.NamedTemporaryFile() as out:
        arguments = [CURL, "-sS", "--noproxy", "*", "-m", str(timeout), "-X", method, "-K", "-",
                     "-o", out.name, "-w", "%{http_code}\n%{content_type}"]
        if method == "POST":
            arguments += ["--data-raw", body or ""]
        result = subprocess.run(arguments + [base + path], input=config.encode("utf-8"), capture_output=True)
        if result.returncode != 0:
            raise OSError(result.stderr.decode("utf-8", "replace").strip() or f"curl a échoué ({result.returncode})")
        status, _, kind = result.stdout.decode("utf-8", "replace").partition("\n")
        return int(status), kind, Path(out.name).read_bytes()


def main():
    parser = argparse.ArgumentParser(description="Pilot the Olympia app through its debug remote (no screen mirror).")
    parser.add_argument("--host", default=os.environ.get("OLYMPIA_REMOTE_HOST", DEFAULT_HOST))
    parser.add_argument("--port", type=int, default=int(os.environ.get("OLYMPIA_REMOTE_PORT", DEFAULT_PORT)))
    parser.add_argument("--token-file", default=str(TOKEN_FILE))
    parser.add_argument("--scale", type=float, default=1, help="screenshot: 1 (points) to 3")
    parser.add_argument("command", help="state, thread, screenshot, levels, tap, say, stop, hush, wake, connect, disconnect, get, post")
    parser.add_argument("arguments", nargs="*")
    options = parser.parse_args()

    try:
        token = Path(options.token_file).read_text().strip()
    except OSError as error:
        print(f"token illisible : {error}", file=sys.stderr)
        return 2
    base = f"http://{options.host}:{options.port}"
    arguments = options.arguments
    first = arguments[0] if arguments else None
    output = None

    shortcuts = {"tap": "/orb/tap", "stop": "/stop", "hush": "/hush", "wake": "/wake",
                 "connect": "/connect", "disconnect": "/disconnect"}
    if options.command == "state":
        method, path, body = "GET", "/state", None
    elif options.command == "thread":
        method, path, body = "GET", f"/thread?last={int(first or 20)}", None
    elif options.command == "levels":
        method, path, body = "GET", f"/levels?seconds={float(first or 3)}", None
    elif options.command == "screenshot":
        if not first:
            parser.error("screenshot <fichier.png>")
        output = first
        query = {"scale": options.scale}
        if len(arguments) > 1:
            query["window"] = arguments[1]
        method, path, body = "GET", "/screenshot?" + urllib.parse.urlencode(query), None
    elif options.command == "say":
        if not first:
            parser.error("say <texte>")
        method, path, body = "POST", "/say", " ".join(arguments)
    elif options.command in shortcuts:
        method, path, body = "POST", shortcuts[options.command], None
    elif options.command in ("get", "post"):
        if not first or not first.startswith("/"):
            parser.error(f"{options.command} /chemin")
        method, path, body = options.command.upper(), first, arguments[1] if len(arguments) > 1 else None
    else:
        parser.error(f"commande inconnue : {options.command}")

    try:
        status, kind, payload = call(base, token, method, path, body)
    except OSError as error:
        print(f"pas de réponse de {base} : {error}\n"
              "L'app tourne-t-elle, lancée avec OLYMPIA_TEST_REMOTE=1, iPad déverrouillé ?", file=sys.stderr)
        return 2

    if status == 200 and output:
        Path(output).write_bytes(payload)
        print(f"{output} ({len(payload)} octets)")
    elif kind.startswith("application/json"):
        try:
            print(json.dumps(json.loads(payload), ensure_ascii=False, indent=2, sort_keys=True))
        except ValueError:
            sys.stdout.write(payload.decode("utf-8", "replace"))
    else:
        # A picture asked with `get`: as it is, for a redirection to a file.
        sys.stdout.buffer.write(payload)
    return 0 if status == 200 else 1


if __name__ == "__main__":
    sys.exit(main())
