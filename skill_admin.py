"""Shared logic for promoting workshop candidates to live plugins, and for
closing a request once it is approved or dismissed.

Used by tools/approve_skill.py (manual CLI approval), by the approve_skill
plugin (voice approval of gate-passed candidates) and by dashboard_api.py
(approval and dismissal from the dashboard and the app).
"""
import datetime
import json
import re
import subprocess
import sys
from pathlib import Path

from loguru import logger

_HERE = Path(__file__).resolve().parent
REPO = _HERE
READY_FILE = REPO / "data" / "skill-ready.jsonl"
_SLUG_RE = re.compile(r"^[a-z0-9_]+$")


def built_entry(slug: str) -> dict | None:
    """Return the skill-ready entry for slug, i.e. proof it passed the gates."""
    if not READY_FILE.exists():
        return None
    for line in READY_FILE.read_text(encoding="utf-8").splitlines():
        if not line.strip():
            continue
        entry = json.loads(line)
        if entry.get("slug") == slug:
            return entry
    return None


def unannounced() -> list:
    """Gate-passed candidates nobody has been told about and that still wait
    for a decision: not announced, still in candidates/, not in plugins/."""
    if not READY_FILE.exists():
        return []
    waiting = []
    for line in READY_FILE.read_text(encoding="utf-8").splitlines():
        if not line.strip():
            continue
        entry = json.loads(line)
        slug = entry.get("slug") or ""
        if (not entry.get("announced") and _SLUG_RE.match(slug)
                and (REPO / "candidates" / f"{slug}.py").is_file()
                and not (REPO / "plugins" / f"{slug}.py").exists()):
            waiting.append(entry)
    return waiting


def mark_announced(slugs) -> None:
    """Record that Olympia has told someone about these candidates. Re-reads
    the file: a build may have added an entry since the session started."""
    slugs = set(slugs)
    if not slugs or not READY_FILE.exists():
        return
    entries = [json.loads(l) for l in READY_FILE.read_text(encoding="utf-8").splitlines() if l.strip()]
    for entry in entries:
        if entry.get("slug") in slugs:
            entry["announced"] = True
    READY_FILE.write_text(
        "".join(json.dumps(e, ensure_ascii=False) + "\n" for e in entries), encoding="utf-8")


def close_backlog(capability: str, outcome: str, note: str = "") -> bool:
    """Close the Family Brain backlog line that request_feature opened for
    this capability (`outcome`: "done" or "dismissed").

    Best effort, like the mirror that opens the line: never raises, False
    when nothing was closed (no such line, Family Brain unreachable)."""
    if not (capability or "").strip():
        return False
    try:
        if str(_HERE) not in sys.path:
            sys.path.insert(0, str(_HERE))
        from plugins._brain_common import get_brain
        res = get_brain().close_improvement(capability, outcome=outcome, note=note, actor="fred")
        return bool(res.get("ok"))
    except Exception as e:
        logger.debug(f"backlog close skipped for [{capability}]: {e}")
        return False


def mark_approved(slug: str) -> dict | None:
    """Record the approval on the request this candidate was built for, and
    close its backlog line. The status stays "built": the dashboard and the
    app tell an active tool from the plugin list, not from the status.

    Idempotent. None when no built request is waiting for this slug."""
    import workshop
    entry = next((r for r in reversed(workshop.load_requests())
                  if r.get("slug") == slug and r.get("status") == "built"
                  and r.get("ts") and not r.get("approved_ts")), None)
    if entry is None:
        return None
    updated = workshop.update_request(
        entry["ts"], approved_ts=datetime.datetime.now().isoformat(timespec="seconds"))
    close_backlog(entry.get("capability", ""), "done", note=f"outil {slug}")
    return updated


def _record_approval(slug: str):
    # Bookkeeping only: it must never turn a successful approval into an error.
    try:
        mark_approved(slug)
    except Exception as e:
        logger.warning(f"approval of '{slug}' not recorded on its request: {e}")


def retarget_test(text: str, slug: str) -> str:
    """Point a candidate's smoke test at the promoted plugin: the test moves
    to tools/, the plugin to plugins/.

    The worker writes the test and spells the plugin's location as it likes.
    Known spellings: the path in one string, `Path(__file__).parent / "x.py"`,
    `ROOT / "candidates" / "x.py"` (missed until 2026-12-24) and the module
    name `candidates.x` (missed since 2026-08-13)."""
    text = text.replace(f"candidates/test_{slug}.py", f"tools/test_{slug}.py")
    text = text.replace(f"candidates/{slug}.py", f"plugins/{slug}.py")
    text = text.replace('Path(__file__).parent / "', 'Path(__file__).parent.parent / "plugins" / "')
    text = re.sub(rf"""(["'])candidates\1(\s*/\s*["']{re.escape(slug)}\.py["'])""", r'"plugins"\2', text)
    text = text.replace(f"candidates.{slug}", f"plugins.{slug}")
    if "candidates" in text:
        logger.warning(f"test of '{slug}' still mentions candidates/ after promotion: "
                       f"check tools/test_{slug}.py by hand")
    return text


def promote(slug: str) -> Path:
    """Move a candidate into plugins/ (+ its test into tools/) and commit.

    Raises FileNotFoundError / CalledProcessError on failure.
    Returns the new plugin path.
    """
    candidate = REPO / "candidates" / f"{slug}.py"
    test = REPO / "candidates" / f"test_{slug}.py"
    target = REPO / "plugins" / f"{slug}.py"
    if target.exists():
        _record_approval(slug)
        return target  # already promoted
    if not candidate.exists():
        raise FileNotFoundError(f"no candidate at {candidate}")
    candidate.rename(target)
    if test.exists():
        text = retarget_test(test.read_text(encoding="utf-8"), slug)
        (REPO / "tools" / f"test_{slug}.py").write_text(text, encoding="utf-8")
        test.unlink()
    # Stage only this skill's files — never sweep unrelated working-tree changes.
    paths = [f"plugins/{slug}.py", f"candidates/{slug}.py"]
    if (REPO / "tools" / f"test_{slug}.py").exists():
        paths.append(f"tools/test_{slug}.py")
        paths.append(f"candidates/test_{slug}.py")
    subprocess.run(["git", "add", "--"] + paths, cwd=REPO, check=True, capture_output=True)
    subprocess.run(
        ["git", "commit", "-q", "-m", f"approve skill '{slug}': promote candidate to plugins/",
         "--only", "--"] + paths,
        cwd=REPO, check=True, capture_output=True,
    )
    _record_approval(slug)
    return target


def discard_candidate(slug: str) -> dict:
    """Delete a rejected candidate (plugin + smoke test) from candidates/ and
    commit the removal, so the folder only holds candidates still waiting.
    The code stays in git history (the workshop's candidate commit).

    Best effort: returns {"removed": [paths], "committed": bool}."""
    done = {"removed": [], "committed": False}
    if not _SLUG_RE.match(slug or ""):
        return done
    for rel in (f"candidates/{slug}.py", f"candidates/test_{slug}.py"):
        path = REPO / rel
        if path.is_file():
            path.unlink()
            done["removed"].append(rel)
    if not done["removed"]:
        return done
    try:
        # Only this candidate's files, and only those git knows (a candidate
        # whose commit failed at build time is simply deleted).
        tracked = subprocess.run(
            ["git", "ls-files", "--"] + done["removed"],
            cwd=REPO, check=True, capture_output=True, text=True,
        ).stdout.split()
        if tracked:
            subprocess.run(["git", "add", "--"] + tracked, cwd=REPO, check=True, capture_output=True)
            subprocess.run(
                ["git", "commit", "-q", "-m", f"dismiss skill '{slug}': remove rejected candidate",
                 "--only", "--"] + tracked,
                cwd=REPO, check=True, capture_output=True,
            )
            done["committed"] = True
    except (subprocess.CalledProcessError, OSError) as e:
        logger.warning(f"rejected candidate '{slug}' deleted but not committed: {e}")
    return done
