#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
INSTALL_APP="${HOME}/Applications/AgyPet.app"
HOOK_DIR="${HOME}/.gemini/config/hooks"
HOOK_SCRIPT="${HOOK_DIR}/pet-hook.py"
HOOKS_JSON="${HOME}/.gemini/config/hooks.json"
PREBUILT_APP=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --from-app) PREBUILT_APP="$2"; shift 2 ;;
    --dest) INSTALL_APP="$2"; shift 2 ;;
    *) echo "Unknown argument: $1" >&2; exit 1 ;;
  esac
done

if [[ "${INSTALL_APP}" != *.app ]]; then
  echo "Error: destination must end with .app (got: ${INSTALL_APP})" >&2
  exit 1
fi

mkdir -p "$(dirname "${INSTALL_APP}")" "${HOOK_DIR}"

echo "==> Stopping existing AgyPet (if running)..."
pkill -x AgyPet 2>/dev/null || true
sleep 0.25

if [[ -n "${PREBUILT_APP}" ]]; then
  if [[ ! -d "${PREBUILT_APP}" ]]; then
    echo "Error: prebuilt app not found at ${PREBUILT_APP}" >&2
    exit 1
  fi
  echo "==> Installing prebuilt AgyPet.app from ${PREBUILT_APP}..."
  rm -rf "${INSTALL_APP}"
  ditto "${PREBUILT_APP}" "${INSTALL_APP}"
else
  echo "==> Building AgyPet.app from source..."
  "${ROOT_DIR}/scripts/build.sh" --output "${INSTALL_APP}"
fi

echo "==> Installing hook script to ${HOOK_SCRIPT}..."
cp "${ROOT_DIR}/hooks/pet-hook.py" "${HOOK_SCRIPT}"
chmod 755 "${HOOK_SCRIPT}"

echo "==> Atomically merging agy-pet hook into ${HOOKS_JSON} (preserving existing hooks)..."
/usr/bin/python3 - "${HOOKS_JSON}" "${HOOK_SCRIPT}" << 'PYEOF'
import json
import os
import sys
import time
from pathlib import Path

hooks_json = Path(sys.argv[1])
hook_script = sys.argv[2]

data = {}
if hooks_json.exists():
    raw = hooks_json.read_text(encoding="utf-8")
    try:
        parsed = json.loads(raw)
        if isinstance(parsed, dict):
            data = parsed
        else:
            ts = time.strftime("%Y%m%d-%H%M%S")
            backup = hooks_json.with_name(f"hooks.json.bak-{ts}")
            backup.write_text(raw, encoding="utf-8")
            print(f"Warning: hooks.json was not a JSON object; backed up to {backup}")
    except Exception:
        ts = time.strftime("%Y%m%d-%H%M%S")
        backup = hooks_json.with_name(f"hooks.json.bak-{ts}")
        backup.write_text(raw, encoding="utf-8")
        print(f"Warning: backed up malformed hooks.json to {backup}")

data["agy-pet"] = {
    "PreInvocation": [
        {"type": "command", "command": hook_script, "timeout": 5}
    ],
    "Stop": [
        {"type": "command", "command": hook_script, "timeout": 10}
    ],
}

hooks_json.parent.mkdir(parents=True, exist_ok=True)
tmp = hooks_json.parent / f".hooks.json.{os.getpid()}.tmp"
with open(tmp, "w", encoding="utf-8") as f:
    f.write(json.dumps(data, ensure_ascii=False, indent=2) + "\n")
    f.flush()
    os.fsync(f.fileno())
os.replace(tmp, hooks_json)
PYEOF

echo "==> Launching ${INSTALL_APP}..."
open "${INSTALL_APP}"

echo ""
echo "AgyPet installed and launched!"
echo "One-time setup: Right-click the floating cat -> Enable One-Click Jump (Accessibility) and add AgyPet.app."
