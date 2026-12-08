#!/usr/bin/python3
"""Antigravity Hook bridge for AgyPet desktop companion.

Handles:
- PreInvocation: shows a live 'working' pill underneath AgyPet for this conversation.
- Stop: updates the pill to 'done' (green checkmark) or 'error', or hides it when
  USER_CANCELED.

Single-writer design:
- pet-state.json is written exclusively by this hook (0600 permissions, atomic fsync+replace,
  non-blocking flock with 1s timeout).
- AgyPet.app only reads pet-state.json and writes its own UI state to pet-ui.json.
"""

import contextlib
import errno
import fcntl
import json
import os
import re
import sys
import time
import urllib.request
from pathlib import Path

SCHEMA_VERSION = 1
HOOK_DIR = Path(os.environ.get("AGYPET_HOOK_DIR", Path.home() / ".gemini" / "config" / "hooks"))
STATE_FILE = HOOK_DIR / "pet-state.json"
LOCK_FILE = HOOK_DIR / ".pet-state.lock"
CONFIG_FILE = HOOK_DIR / "notify-config.json"


def default_state() -> dict:
    return {
        "schemaVersion": SCHEMA_VERSION,
        "state": "idle",
        "recent": [],
        "updatedAt": 0.0,
        "eventSeq": 0,
    }


def load_json_dict(path: Path, default: dict) -> dict:
    try:
        if path.exists():
            parsed = json.loads(path.read_text(encoding="utf-8"))
            if isinstance(parsed, dict):
                return parsed
    except Exception:
        pass
    return dict(default)


def ensure_state_shape(state: dict) -> dict:
    out = default_state()
    if isinstance(state, dict):
        if isinstance(state.get("recent"), list):
            out["recent"] = [i for i in state["recent"] if isinstance(i, dict)]
        if isinstance(state.get("eventSeq"), int):
            out["eventSeq"] = state["eventSeq"]
        if isinstance(state.get("updatedAt"), (int, float)):
            out["updatedAt"] = float(state["updatedAt"])
        if isinstance(state.get("state"), str):
            out["state"] = state["state"]
    return out


def atomic_save_json(path: Path, data: dict) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.parent / f".{path.name}.{os.getpid()}.tmp"
    payload = json.dumps(data, ensure_ascii=False, indent=2).encode("utf-8")
    fd = os.open(str(tmp), os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    try:
        with os.fdopen(fd, "wb") as f:
            f.write(payload)
            f.flush()
            os.fsync(f.fileno())
        os.chmod(tmp, 0o600)
        os.replace(tmp, path)
        os.chmod(path, 0o600)
    except Exception:
        try:
            tmp.unlink()
        except Exception:
            pass
        raise


@contextlib.contextmanager
def acquire_lock(timeout: float = 1.0):
    """Acquire an exclusive non-blocking flock with bounded retry timeout."""
    HOOK_DIR.mkdir(parents=True, exist_ok=True)
    fd = os.open(str(LOCK_FILE), os.O_RDWR | os.O_CREAT, 0o600)
    os.chmod(LOCK_FILE, 0o600)
    deadline = time.monotonic() + timeout
    locked = False
    try:
        while True:
            try:
                fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
                locked = True
                break
            except OSError as exc:
                if exc.errno not in (errno.EACCES, errno.EAGAIN):
                    raise
                if time.monotonic() >= deadline:
                    break
                time.sleep(0.025)
        yield locked
    finally:
        if locked:
            try:
                fcntl.flock(fd, fcntl.LOCK_UN)
            except Exception:
                pass
        os.close(fd)


def get_conversation_meta(conversation_id: str, timeout: float = 1.0) -> dict:
    ls_addr = os.environ.get("ANTIGRAVITY_LS_ADDRESS", "").strip()
    csrf = os.environ.get("ANTIGRAVITY_CSRF_TOKEN", "").strip()
    if not ls_addr or not csrf or not conversation_id:
        return {}
    host = ls_addr.rsplit(":", 1)[0].strip("[]")
    if host not in ("127.0.0.1", "localhost", "::1"):
        return {}
    url = f"http://{ls_addr}/product.v1.ConversationService/GetConversation"
    body = json.dumps({"conversationId": conversation_id}).encode("utf-8")
    req = urllib.request.Request(
        url,
        data=body,
        method="POST",
        headers={
            "Content-Type": "application/json",
            "Connect-Protocol-Version": "1",
            "x-antigravity-csrf-token": csrf,
        },
    )
    try:
        # Bypass system/env proxies so loopback CSRF requests never leave localhost
        opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
        with opener.open(req, timeout=timeout) as resp:
            parsed = json.loads(resp.read().decode("utf-8"))
            return parsed if isinstance(parsed, dict) else {}
    except Exception:
        return {}


def inspect_transcript(transcript_path: str) -> tuple:
    """Inspect transcript.jsonl to detect subagents, branched chats, and first user prompt.

    Returns (first_user_prompt, is_subagent, is_branch).
    - Subagent conversations start with source='SYSTEM' / type='SYSTEM_MESSAGE' and have no USER_INPUT.
    - Branched conversations (/btw ephemeral side-questions or /fork) start at step_index > 0.
    """
    if not transcript_path:
        return "", False, False
    p = Path(os.path.expanduser(transcript_path))
    if not p.exists():
        return "", False, False
    first_step = None
    try:
        with p.open("r", encoding="utf-8", errors="ignore") as f:
            for _ in range(12):
                line = f.readline()
                if not line:
                    break
                try:
                    obj = json.loads(line)
                except Exception:
                    continue
                if not isinstance(obj, dict):
                    continue
                if first_step is None:
                    first_step = obj
                if obj.get("type") == "USER_INPUT":
                    content = str(obj.get("content") or "")
                    m = re.search(r"<USER_REQUEST>\s*(.*?)\s*</USER_REQUEST>", content, re.S)
                    text = m.group(1) if m else content
                    text = re.sub(r"@\[[^\]]+\]\s*", "", text).strip()
                    step_idx = obj.get("step_index")
                    is_branch = isinstance(step_idx, int) and step_idx > 0
                    if text:
                        return text, False, is_branch
    except Exception:
        pass

    # If the first step is SYSTEM / SYSTEM_MESSAGE and no USER_INPUT was found, it's a subagent
    if isinstance(first_step, dict):
        src = str(first_step.get("source") or "")
        typ = str(first_step.get("type") or "")
        if src == "SYSTEM" or typ == "SYSTEM_MESSAGE":
            return "", True, False
    return "", False, False


def clean_display(text: str, limit: int = 44) -> str:
    collapsed = " ".join(re.sub(r"@\[[^\]]+\]\s*", "", text or "").split())
    if len(collapsed) > limit:
        return collapsed[: limit - 1] + "…"
    return collapsed


def build_exact_query(text: str, max_len: int = 24) -> str:
    """Build an exact verbatim substring for Cmd+K search (NO ellipsis, never mid-ASCII-word)."""
    cleaned = re.sub(r"@\[[^\]]+\]\s*", "", text or "")
    cleaned = " ".join(cleaned.split()).strip()
    if not cleaned:
        return ""
    first_clause = re.split(r"[\r\n。！？!?；;]", cleaned)[0].strip()
    candidate = first_clause if len(first_clause) >= 8 else cleaned
    if len(candidate) <= max_len:
        return candidate
    cut = candidate[:max_len]
    if (
        cut[-1].isascii()
        and cut[-1].isalnum()
        and len(candidate) > max_len
        and candidate[max_len].isascii()
        and candidate[max_len].isalnum()
    ):
        if " " in cut:
            cut = cut.rsplit(" ", 1)[0]
    return cut.strip()


def project_name_from_payload(payload: dict) -> str:
    workspace_paths = payload.get("workspacePaths") or []
    cwd = payload.get("cwd") or ""
    project_path = workspace_paths[0] if (isinstance(workspace_paths, list) and workspace_paths) else cwd
    return Path(project_path).name if project_path else ""


def compute_pet_state(recent: list) -> str:
    visible = [i for i in recent if i.get("visible")]
    if any(i.get("status") == "working" for i in visible):
        return "working"
    if any(i.get("status") == "error" for i in visible):
        return "error"
    if any(i.get("status") == "done" for i in visible):
        return "done"
    return "idle"


def build_remote_url(conversation_id: str) -> str:
    cfg = load_json_dict(CONFIG_FILE, {})
    instance_id = str(cfg.get("remoteInstanceId", "")).strip()
    if (
        instance_id
        and conversation_id
        and re.fullmatch(r"[A-Za-z0-9._-]+", instance_id)
        and re.fullmatch(r"[A-Za-z0-9._-]+", conversation_id)
    ):
        return f"https://antigravity.google.com/r/{instance_id}?p=c%2F{conversation_id}"
    return ""


def resolve_title_and_query(payload: dict, meta: dict, first_prompt: str, existing: dict = None) -> tuple:
    annotations_title = ((meta.get("annotations") or {}).get("title") or "").strip()
    state_summary = ((meta.get("state") or {}).get("summary") or "").strip()
    last_input = re.sub(r"@\[[^\]]+\]\s*", "", (payload.get("lastUserInput") or "")).strip()

    raw_title = annotations_title or first_prompt or state_summary or last_input or "Antigravity Session"
    display_title = clean_display(raw_title, 42)

    if annotations_title:
        query = build_exact_query(annotations_title, 36)
    elif len(first_prompt) >= 6:
        query = build_exact_query(first_prompt, 24)
    elif len(last_input) >= 6:
        query = build_exact_query(last_input, 24)
    else:
        query = build_exact_query(state_summary or last_input or first_prompt, 24)

    if not query and existing:
        query = str(existing.get("query") or "").rstrip("…").strip()

    return display_title, query


def handle_pre_invocation(payload: dict) -> None:
    conversation_id = str(payload.get("conversationId") or "").strip()
    if not conversation_id:
        return

    # Fast unlocked deduplication: PreInvocation fires on every model step in a turn.
    # If this conversation is already shown as working, skip immediately with zero I/O or HTTP.
    quick_state = ensure_state_shape(load_json_dict(STATE_FILE, default_state()))
    quick_existing = next(
        (i for i in quick_state["recent"] if i.get("conversationId") == conversation_id), None
    )
    if (
        quick_existing
        and quick_existing.get("status") == "working"
        and quick_existing.get("visible") is True
        and not str(quick_existing.get("query") or "").endswith("…")
    ):
        return

    # Perform transcript inspection & optional local LS lookup strictly OUTSIDE the file lock
    first_prompt, is_subagent, is_branch = inspect_transcript(payload.get("transcriptPath", ""))
    last_input = str(payload.get("lastUserInput") or "").strip()
    if is_subagent or (not first_prompt and not last_input):
        return

    meta = get_conversation_meta(conversation_id, timeout=0.6)
    parent_id = (meta.get("metadata") or {}).get("parentConversationId", "")
    if parent_id:
        return

    project = project_name_from_payload(payload)
    title, query = resolve_title_and_query(payload, meta, first_prompt, quick_existing)
    remote_url = build_remote_url(conversation_id) or None
    now = time.time()

    with acquire_lock(timeout=1.0) as locked:
        if not locked:
            return
        state = ensure_state_shape(load_json_dict(STATE_FILE, default_state()))
        recent = state["recent"]
        existing = next((i for i in recent if i.get("conversationId") == conversation_id), None)
        if (
            existing
            and existing.get("status") == "working"
            and existing.get("visible") is True
            and not str(existing.get("query") or "").endswith("…")
        ):
            return

        entry = {
            "conversationId": conversation_id,
            "title": title,
            "project": project,
            "body": clean_display(last_input, 70),
            "query": query,
            "status": "working",
            "timestamp": now,
            "unread": False,
            "visible": True,
            "isBranch": is_branch,
            "remoteURL": remote_url,
        }

        recent = [i for i in recent if i.get("conversationId") != conversation_id]
        recent.insert(0, entry)
        state["recent"] = recent[:14]
        state["state"] = compute_pet_state(state["recent"])
        state["updatedAt"] = now
        atomic_save_json(STATE_FILE, state)


def handle_stop(payload: dict) -> None:
    reason = str(payload.get("terminationReason") or "")
    if payload.get("fullyIdle") is False:
        return

    conversation_id = str(payload.get("conversationId") or "").strip()
    if not conversation_id:
        return
    now = time.time()

    if reason == "USER_CANCELED":
        with acquire_lock(timeout=1.0) as locked:
            if not locked:
                return
            state = ensure_state_shape(load_json_dict(STATE_FILE, default_state()))
            for item in state["recent"]:
                if item.get("conversationId") == conversation_id:
                    item["status"] = "done"
                    item["unread"] = False
                    item["visible"] = False
                    item["timestamp"] = now
            state["state"] = compute_pet_state(state["recent"])
            state["updatedAt"] = now
            atomic_save_json(STATE_FILE, state)
        return

    # Network & transcript reads happen outside the file lock
    first_prompt, is_subagent, is_branch = inspect_transcript(payload.get("transcriptPath", ""))
    last_input = str(payload.get("lastUserInput") or "").strip()
    if is_subagent or (not first_prompt and not last_input):
        return

    meta = get_conversation_meta(conversation_id, timeout=1.2)
    parent_id = (meta.get("metadata") or {}).get("parentConversationId", "")
    if parent_id:
        return

    project = project_name_from_payload(payload)
    status = "error" if reason == "ERROR" else "done"
    remote_url = build_remote_url(conversation_id) or None

    with acquire_lock(timeout=1.0) as locked:
        if not locked:
            return
        state = ensure_state_shape(load_json_dict(STATE_FILE, default_state()))
        recent = state["recent"]
        existing = next((i for i in recent if i.get("conversationId") == conversation_id), None)
        title, query = resolve_title_and_query(payload, meta, first_prompt, existing)

        entry = {
            "conversationId": conversation_id,
            "title": title,
            "project": project,
            "body": clean_display(last_input, 70),
            "query": query,
            "status": status,
            "timestamp": now,
            "unread": True,
            "visible": True,
            "isBranch": is_branch,
            "remoteURL": remote_url,
        }

        recent = [i for i in recent if i.get("conversationId") != conversation_id]
        recent.insert(0, entry)
        state["recent"] = recent[:14]
        state["state"] = compute_pet_state(state["recent"])
        state["updatedAt"] = now
        state["eventSeq"] = int(state.get("eventSeq", 0)) + 1
        atomic_save_json(STATE_FILE, state)


def main() -> None:
    event_name = ""
    try:
        raw = sys.stdin.read().strip()
        if not raw:
            return
        payload = json.loads(raw)
        if not isinstance(payload, dict):
            return
        event_name = str(payload.get("hookEventName") or "")
        if event_name == "PreInvocation":
            handle_pre_invocation(payload)
        elif event_name == "Stop":
            handle_stop(payload)
    except Exception:
        pass
    finally:
        if event_name == "Stop":
            print(json.dumps({"decision": "allow"}))
        else:
            print(json.dumps({"injectSteps": []}))


if __name__ == "__main__":
    main()
