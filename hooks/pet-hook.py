#!/usr/bin/env python3
"""Antigravity Hook bridge for AgyPet desktop companion.

Handles:
- PreInvocation: shows a live 'working' pill underneath AgyPet for this conversation.
- Stop: updates the pill to 'done' (green checkmark) or 'error', or hides it when
  USER_CANCELED.

Uses only the Python 3 standard library and always emits valid JSON on stdout so it
never interrupts Antigravity's execution loop.
"""

import fcntl
import json
import os
import re
import sys
import time
import urllib.request
from pathlib import Path

HOOK_DIR = Path(os.environ.get("AGYPET_HOOK_DIR", Path.home() / ".gemini" / "config" / "hooks"))
STATE_FILE = HOOK_DIR / "pet-state.json"
LOCK_FILE = HOOK_DIR / ".pet-state.lock"
CONFIG_FILE = HOOK_DIR / "notify-config.json"


def load_json(path: Path, default: dict) -> dict:
    try:
        if path.exists():
            return json.loads(path.read_text(encoding="utf-8"))
    except Exception:
        pass
    return dict(default)


def atomic_save_json(path: Path, data: dict) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(".json.tmp")
    tmp.write_text(json.dumps(data, ensure_ascii=False, indent=2), encoding="utf-8")
    os.replace(tmp, path)


def get_conversation_meta(conversation_id: str, timeout: float = 1.0) -> dict:
    ls_addr = os.environ.get("ANTIGRAVITY_LS_ADDRESS", "").strip()
    csrf = os.environ.get("ANTIGRAVITY_CSRF_TOKEN", "").strip()
    if not ls_addr or not csrf or not conversation_id:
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
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            return json.loads(resp.read().decode("utf-8"))
    except Exception:
        return {}


def extract_first_user_prompt(transcript_path: str) -> str:
    """Read the first real user prompt from transcript.jsonl for a stable title & unique query."""
    if not transcript_path:
        return ""
    p = Path(os.path.expanduser(transcript_path))
    if not p.exists():
        return ""
    try:
        with p.open("r", encoding="utf-8", errors="ignore") as f:
            for _ in range(12):
                line = f.readline()
                if not line:
                    break
                obj = json.loads(line)
                if obj.get("type") == "USER_INPUT":
                    content = str(obj.get("content") or "")
                    m = re.search(r"<USER_REQUEST>\s*(.*?)\s*</USER_REQUEST>", content, re.S)
                    text = m.group(1) if m else content
                    text = re.sub(r"@\[[^\]]+\]\s*", "", text).strip()
                    if text:
                        return text
    except Exception:
        pass
    return ""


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
    project_path = workspace_paths[0] if workspace_paths else cwd
    return Path(project_path).name if project_path else ""


def default_state() -> dict:
    return {
        "state": "idle",
        "recent": [],
        "updatedAt": 0.0,
        "eventSeq": 0,
    }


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
    cfg = load_json(CONFIG_FILE, {})
    instance_id = str(cfg.get("remoteInstanceId", "")).strip()
    if instance_id and conversation_id:
        return f"https://antigravity.google.com/r/{instance_id}?p=c%2F{conversation_id}"
    return ""


def resolve_title_and_query(payload: dict, meta: dict, existing: dict = None) -> tuple:
    annotations_title = ((meta.get("annotations") or {}).get("title") or "").strip()
    state_summary = ((meta.get("state") or {}).get("summary") or "").strip()
    first_prompt = extract_first_user_prompt(payload.get("transcriptPath", ""))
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
    conversation_id = payload.get("conversationId", "") or ""
    if not conversation_id:
        return
    last_input = (payload.get("lastUserInput") or "").strip()
    project = project_name_from_payload(payload)
    now = time.time()

    HOOK_DIR.mkdir(parents=True, exist_ok=True)
    with open(LOCK_FILE, "w") as lf:
        fcntl.flock(lf, fcntl.LOCK_EX)
        state = load_json(STATE_FILE, default_state())
        recent = state.get("recent", [])
        existing = next((i for i in recent if i.get("conversationId") == conversation_id), None)

        if (
            existing
            and existing.get("status") == "working"
            and existing.get("visible") is True
            and not str(existing.get("query") or "").endswith("…")
            and (now - float(existing.get("timestamp", 0))) < 4.0
        ):
            return

        meta = get_conversation_meta(conversation_id, timeout=0.6)
        parent_id = (meta.get("metadata") or {}).get("parentConversationId", "")
        if parent_id:
            return

        title, query = resolve_title_and_query(payload, meta, existing)
        remote_url = build_remote_url(conversation_id) or None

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
            "remoteURL": remote_url,
        }

        recent = [i for i in recent if i.get("conversationId") != conversation_id]
        recent.insert(0, entry)
        state["recent"] = recent[:14]
        state["state"] = compute_pet_state(state["recent"])
        state["updatedAt"] = now
        atomic_save_json(STATE_FILE, state)


def handle_stop(payload: dict) -> None:
    reason = payload.get("terminationReason", "")
    if payload.get("fullyIdle") is False:
        return

    conversation_id = payload.get("conversationId", "") or ""
    if not conversation_id:
        return
    now = time.time()

    if reason == "USER_CANCELED":
        HOOK_DIR.mkdir(parents=True, exist_ok=True)
        with open(LOCK_FILE, "w") as lf:
            fcntl.flock(lf, fcntl.LOCK_EX)
            state = load_json(STATE_FILE, default_state())
            for item in state.get("recent", []):
                if item.get("conversationId") == conversation_id:
                    item["status"] = "done"
                    item["unread"] = False
                    item["visible"] = False
                    item["timestamp"] = now
            state["state"] = compute_pet_state(state.get("recent", []))
            state["updatedAt"] = now
            atomic_save_json(STATE_FILE, state)
        return

    meta = get_conversation_meta(conversation_id, timeout=1.2)
    parent_id = (meta.get("metadata") or {}).get("parentConversationId", "")
    if parent_id:
        return

    project = project_name_from_payload(payload)
    last_input = (payload.get("lastUserInput") or "").strip()
    status = "error" if reason == "ERROR" else "done"
    remote_url = build_remote_url(conversation_id) or None

    HOOK_DIR.mkdir(parents=True, exist_ok=True)
    with open(LOCK_FILE, "w") as lf:
        fcntl.flock(lf, fcntl.LOCK_EX)
        state = load_json(STATE_FILE, default_state())
        recent = state.get("recent", [])
        existing = next((i for i in recent if i.get("conversationId") == conversation_id), None)

        title, query = resolve_title_and_query(payload, meta, existing)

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
        event_name = payload.get("hookEventName", "")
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
