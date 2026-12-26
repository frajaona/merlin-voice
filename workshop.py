"""Skill workshop: turns pending feature requests into plugin candidates.

Reads data/feature-requests.jsonl, hands one pending request (the one named
on the command line by its `ts`, else the oldest) to a
headless coding CLI (worker chain: agy first, codex as fallback), gates the
result (AST safety scan + generated smoke test), and leaves an inert candidate
in candidates/ committed to git. Nothing is ever activated automatically:
promotion to plugins/ goes through tools/approve_skill.py.

Run manually, from cron, or spawned by the request_feature plugin.
"""
import ast
import datetime
import json
import os
import re
import subprocess
import sys
from pathlib import Path

import notify

REPO = Path(__file__).resolve().parent
REQUESTS_FILE = REPO / "data" / "feature-requests.jsonl"
READY_FILE = REPO / "data" / "skill-ready.jsonl"
LOG_FILE = REPO / "data" / "workshop.log"
CANDIDATES = REPO / "candidates"
VENV_PYTHON = REPO / "venv" / "bin" / "python"

WORKERS = os.getenv("WORKSHOP_WORKERS", "agy,codex").split(",")
# `gemini-3.1-pro-high` a disparu du catalogue agy (1.1.15, 22/10) → agy sortait
# en rc=1 en 5 s. Banc du 22/10 sur une vraie demande (docs/DECISIONS.md) :
# opus 92 s / sonnet 117 s corrects, flash 583 s, gpt-oss renvoie des données
# factices. Le soir même le catalogue a basculé (déploiement progressif,
# deux backends pendant ~1 h) : claude-4-6 disparu, Opus/Sonnet 5.5 et
# Gemini 4 Argon arrivés. Re-banc 22/10 22:10 même demande : sonnet-5-5-high
# 59 s, opus-5-5-high 136 s, gemini-4-argon-high 253 s, tous corrects ;
# flash-3.8-high 583 s (sous le timeout de 900 s) en dernier recours. Liste
# ordonnée : un modèle refusé fait sortir agy en quelques secondes
# (« invalid model selection » / « NOT_FOUND ») → on passe au suivant.
# 26/12 (agy 1.6.4) : gemini-4-argon et gemini-3.8-flash ont quitté le
# catalogue, les deux derniers secours étaient donc morts. Banc du 26/12 sur
# la demande du jour : sonnet-5-5-high 46 s, opus-5-5-high 99 s (même angle
# mort que sonnet, pas mieux), gemini-4-neon-high 235 s (complet, plus gros).
AGY_MODELS = [m.strip() for m in os.getenv(
    "AGY_MODEL",
    "claude-sonnet-5-5-high,claude-opus-5-5-high,gemini-4-neon-high",
).split(",") if m.strip()]
AGY_MODEL = AGY_MODELS[0]
_AGY_MODEL_REJECTED = re.compile(r"invalid model selection|NOT_FOUND \(code 404\)")
WORKER_TIMEOUT_SECS = int(os.getenv("WORKSHOP_TIMEOUT_SECS", "900"))

# Modules a generated plugin may never import. Coarse by design: a candidate
# that legitimately needs one of these deserves a human-written plugin instead.
BANNED_IMPORTS = {"subprocess", "ctypes", "pty", "pickle", "multiprocessing", "shutil", "socket"}


def _stdout_is_log() -> bool:
    """build_skill and the dashboard start the workshop with stdout on the
    log file (to keep tracebacks): printing there too wrote every line twice."""
    try:
        out, log_file = os.fstat(sys.stdout.fileno()), os.stat(LOG_FILE)
        return (out.st_dev, out.st_ino) == (log_file.st_dev, log_file.st_ino)
    except (OSError, ValueError, AttributeError):
        return False


def log(msg: str):
    line = f"{datetime.datetime.now().isoformat(timespec='seconds')} {msg}"
    LOG_FILE.parent.mkdir(exist_ok=True)
    with open(LOG_FILE, "a", encoding="utf-8") as f:
        f.write(line + "\n")
    if not _stdout_is_log():
        print(line)


def notify_user(msg: str):
    status = notify.send(msg)
    if status != "disabled":
        log(f"notify: {status}")


def load_requests() -> list:
    if not REQUESTS_FILE.exists():
        return []
    return [json.loads(l) for l in REQUESTS_FILE.read_text(encoding="utf-8").splitlines() if l.strip()]


def save_requests(requests: list):
    REQUESTS_FILE.write_text(
        "".join(json.dumps(r, ensure_ascii=False) + "\n" for r in requests), encoding="utf-8"
    )


def update_request(ts: str, **fields) -> dict | None:
    """Re-read the file, patch the request whose id is `ts`, write it back.

    A build lasts minutes: writing back the list read at its start would undo
    an approval or a dismissal made meanwhile. Returns the patched request,
    None if no request has this id."""
    requests = load_requests()
    entry = next((r for r in requests if r.get("ts") == ts), None)
    if entry is None:
        return None
    entry.update(fields)
    save_requests(requests)
    return entry


_SLUG_STOPWORDS = {"le", "la", "les", "un", "une", "de", "des", "du", "d", "l",
                   "en", "et", "a", "au", "aux", "pour", "avec", "sur", "dans", "que"}


def slugify(capability: str) -> str:
    import unicodedata
    text = unicodedata.normalize("NFD", capability.lower())
    text = "".join(c for c in text if unicodedata.category(c) != "Mn")
    words = [w for w in re.sub(r"[^a-z0-9]+", " ", text).split() if w not in _SLUG_STOPWORDS]
    return "_".join(words[:4]) or "skill"


def build_prompt(slug: str, request: dict) -> str:
    return f"""Tu travailles dans le dépôt de Merlin, un assistant vocal français (Pipecat).

Lis d'abord plugins/README.md (le contrat des outils) et plugins/web_search.py (un exemple complet).

Crée exactement deux fichiers, et ne modifie AUCUN autre fichier :

1. candidates/{slug}.py — un plugin implémentant la capacité : « {request.get('capability')} »
   (demande originale de l'utilisateur : « {request.get('user_request') or request.get('capability')} »).
   Il doit respecter strictement le contrat de plugins/README.md (exports SCHEMA et handler,
   result_callback exactement une fois, jamais de blocage de l'event loop, descriptions en français).
   N'importe jamais ces modules : {", ".join(sorted(BANNED_IMPORTS))}.
   Le fichier sera déplacé tel quel dans plugins/ après revue humaine — les imports doivent
   fonctionner depuis n'importe quel emplacement du dépôt.

2. candidates/test_{slug}.py — un test autonome exécutable avec `venv/bin/python candidates/test_{slug}.py`
   depuis la racine du dépôt. Il doit : importer le plugin depuis candidates/{slug}.py via importlib,
   vérifier SCHEMA (FunctionSchema, nom = "{slug}") et que handler est une coroutine, puis appeler
   handler avec un faux FunctionCallParams (arguments réalistes, result_callback et llm.push_frame mockés)
   et vérifier que result_callback est appelé exactement une fois avec un dict. Exit code 0 si tout passe.

Avant de terminer, si le plugin lit des données d'un service réel joignable depuis ce Mac
(Home Assistant via plugins/_ha_common.py, par exemple), exécute-le une fois contre ce vrai
service, EN LECTURE SEULE : aucun appel qui change un état (ne lance aucune musique, n'allume
rien, n'écris rien). Compare ce qu'il renvoie avec ce que le service expose réellement et
corrige ce que cette vérification révèle. Le test du point 2, lui, reste hors-ligne.
Dans ton compte rendu final, dis ce que tu as vérifié sur le vrai service et ce que tu n'as pas pu vérifier.

Ne fais aucun commit git. Quand les deux fichiers sont écrits et que le test passe, termine."""


def agy_cmd(prompt: str, model: str) -> list[str]:
    return ["agy", "-p", prompt, "--dangerously-skip-permissions",
            "--model", model, "--print-timeout", f"{WORKER_TIMEOUT_SECS}s"]


def run_worker(worker: str, prompt: str) -> bool:
    worker = worker.strip()
    if worker == "agy":
        for model in AGY_MODELS:
            rc, output = _run_cli(f"agy ({model})", agy_cmd(prompt, model))
            if rc == 0:
                return True
            if rc is not None and _AGY_MODEL_REJECTED.search(output or ""):
                log(f"agy: model '{model}' rejected by the catalogue, trying the next one")
                continue
            return False
        return False
    if worker == "codex":
        # `--full-auto` n'existe plus sur `exec` (vérifié codex-cli 0.147.0) :
        # exec est non interactif, le sandbox workspace-write suffit pour
        # écrire les deux fichiers candidats et lancer le smoke test.
        rc, _ = _run_cli("codex", ["codex", "exec", "--sandbox", "workspace-write", prompt])
        return rc == 0
    log(f"unknown worker '{worker}', skipping")
    return False


def _run_cli(label: str, cmd: list[str]) -> tuple[int | None, str]:
    """(returncode, stdout+stderr) ; (None, "") si la CLI n'a pas pu tourner."""
    log(f"worker {label} starting")
    try:
        result = subprocess.run(cmd, cwd=REPO, capture_output=True, text=True,
                                timeout=WORKER_TIMEOUT_SECS)
    except (subprocess.TimeoutExpired, FileNotFoundError) as e:
        log(f"worker {label} failed to run: {e}")
        return None, ""
    output = (result.stdout or "") + (result.stderr or "")
    log(f"worker {label} exited rc={result.returncode}; tail: {output.strip()[-400:]}")
    return result.returncode, output


def gate_ast(plugin_path: Path) -> str | None:
    """Static safety scan. Returns an error string, or None if clean."""
    try:
        tree = ast.parse(plugin_path.read_text(encoding="utf-8"))
    except SyntaxError as e:
        return f"syntax error: {e}"
    has_schema = has_handler = False
    for node in ast.walk(tree):
        if isinstance(node, (ast.Import, ast.ImportFrom)):
            names = [a.name for a in node.names] if isinstance(node, ast.Import) else [node.module or ""]
            for name in names:
                root = name.split(".")[0]
                if root in BANNED_IMPORTS:
                    return f"banned import: {root}"
        if isinstance(node, ast.Attribute) and isinstance(node.value, ast.Name):
            if node.value.id == "os" and (node.attr.startswith("exec") or node.attr in ("system", "popen", "remove", "rmdir", "unlink")):
                return f"banned call: os.{node.attr}"
        if isinstance(node, ast.Assign):
            has_schema = has_schema or any(getattr(t, "id", None) == "SCHEMA" for t in node.targets)
        if isinstance(node, ast.AsyncFunctionDef) and node.name == "handler":
            has_handler = True
    if not has_schema:
        return "missing SCHEMA export"
    if not has_handler:
        return "missing async handler export"
    return None


def gate_test(test_path: Path) -> str | None:
    """Run the generated smoke test in a subprocess. None if it passes."""
    try:
        result = subprocess.run([str(VENV_PYTHON), str(test_path)], cwd=REPO,
                                capture_output=True, text=True, timeout=120)
    except subprocess.TimeoutExpired:
        return "smoke test timed out"
    if result.returncode != 0:
        return f"smoke test failed: {(result.stderr or result.stdout).strip()[-300:]}"
    return None


def commit_candidate(slug: str) -> bool:
    try:
        subprocess.run(["git", "add", f"candidates/{slug}.py", f"candidates/test_{slug}.py"],
                       cwd=REPO, check=True, capture_output=True)
        subprocess.run(["git", "commit", "-q", "-m",
                        f"workshop: candidate skill '{slug}' (awaiting human approval)\n\n"
                        f"Generated by the skill workshop; inert until promoted to plugins/\n"
                        f"with tools/approve_skill.py."],
                       cwd=REPO, check=True, capture_output=True)
        return True
    except subprocess.CalledProcessError as e:
        log(f"git commit failed: {e.stderr.decode(errors='replace')[-200:] if e.stderr else e}")
        return False


def process_one(ts: str | None = None) -> bool:
    """Build one pending request: the one whose id is `ts` (the dashboard and
    the app name the request they launch), else the oldest."""
    requests = load_requests()
    pending = next((r for r in requests if r.get("status") == "pending"
                    and (ts is None or r.get("ts") == ts)), None)
    if pending is None:
        log("no pending request")
        return False
    slug = slugify(pending.get("capability", ""))
    plugin_path = CANDIDATES / f"{slug}.py"
    test_path = CANDIDATES / f"test_{slug}.py"
    log(f"processing request: [{pending.get('capability')}] -> {slug}")
    CANDIDATES.mkdir(exist_ok=True)

    def record(**fields):
        # Patch this request only, on a fresh read (see update_request). A
        # request without an id (none since 2026-08) can only be saved whole.
        pending.update(fields)
        if pending.get("ts") is None:
            save_requests(requests)
        else:
            update_request(pending["ts"], **fields)

    record(status="building",
           building_ts=datetime.datetime.now().isoformat(timespec="seconds"))
    notify_user(f"🔨 Atelier Merlin : construction de « {pending.get('capability')} » lancée ({slug}).")

    outcome = None
    for worker in WORKERS:
        for stale in (plugin_path, test_path):
            stale.unlink(missing_ok=True)
        if not run_worker(worker, build_prompt(slug, pending)):
            continue
        if not plugin_path.exists() or not test_path.exists():
            log(f"worker {worker} finished but candidate files are missing")
            continue
        error = gate_ast(plugin_path) or gate_test(test_path)
        if error:
            log(f"worker {worker} candidate rejected: {error}")
            continue
        outcome = worker
        break

    if outcome is None:
        record(status="failed",
               failed_ts=datetime.datetime.now().isoformat(timespec="seconds"))
        log(f"all workers failed for '{slug}'")
        notify_user(f"❌ Atelier Merlin : échec de construction pour « {pending.get('capability')} » "
                    f"({slug}) — détails dans data/workshop.log.")
        return False

    committed = commit_candidate(slug)
    record(status="built", slug=slug, worker=outcome,
           built_ts=datetime.datetime.now().isoformat(timespec="seconds"))
    with open(READY_FILE, "a", encoding="utf-8") as f:
        f.write(json.dumps({
            "slug": slug,
            "capability": pending.get("capability", ""),
            "worker": outcome,
            "ts": pending["built_ts"],
            "announced": False,
        }, ensure_ascii=False) + "\n")
    log(f"candidate '{slug}' built by {outcome} (committed={committed}); "
        f"approve with: venv/bin/python tools/approve_skill.py {slug}")
    notify_user(f"✅ Atelier Merlin : « {pending.get('capability')} » ({slug}) a passé les gates. "
                f"Pour l'activer : dis « Olympia, active {slug.replace('_', ' ')} » "
                f"ou venv/bin/python tools/approve_skill.py {slug}")
    return True


if __name__ == "__main__":
    process_one(sys.argv[1] if len(sys.argv) > 1 else None)
