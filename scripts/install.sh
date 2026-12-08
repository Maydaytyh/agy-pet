#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
INSTALL_APP="${HOME}/Applications/AgyPet.app"
HOOK_DIR="${HOME}/.gemini/config/hooks"
HOOK_SCRIPT="${HOOK_DIR}/pet-hook.py"
HOOKS_JSON="${HOME}/.gemini/config/hooks.json"

mkdir -p "${HOME}/Applications" "${HOOK_DIR}"

echo "==> Building AgyPet.app..."
"${ROOT_DIR}/scripts/build.sh" --output "${INSTALL_APP}"

echo "==> Installing hook script to ${HOOK_SCRIPT}..."
cp "${ROOT_DIR}/hooks/pet-hook.py" "${HOOK_SCRIPT}"
chmod +x "${HOOK_SCRIPT}"

echo "==> Merging agy-pet hook into ${HOOKS_JSON} (preserving existing hooks)..."
/usr/bin/python3 - "${HOOKS_JSON}" "${HOOK_SCRIPT}" << 'PYEOF'
import json
import sys
from pathlib import Path

hooks_json = Path(sys.argv[1])
hook_script = sys.argv[2]

data = {}
if hooks_json.exists():
    try:
        data = json.loads(hooks_json.read_text(encoding="utf-8"))
        if not isinstance(data, dict):
            data = {}
    except Exception:
        backup = hooks_json.with_suffix(".json.bak")
        backup.write_text(hooks_json.read_text(encoding="utf-8"), encoding="utf-8")
        print(f"Warning: backed up malformed hooks.json to {backup}")
        data = {}

data["agy-pet"] = {
    "PreInvocation": [
        {"type": "command", "command": hook_script, "timeout": 5}
    ],
    "Stop": [
        {"type": "command", "command": hook_script, "timeout": 10}
    ],
}

hooks_json.parent.mkdir(parents=True, exist_ok=True)
hooks_json.write_text(json.dumps(data, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
PYEOF

echo "==> Launching AgyPet.app..."
pkill -x AgyPet 2>/dev/null || true
sleep 0.3
open "${INSTALL_APP}"

echo ""
echo "AgyPet installed and launched!"
echo "Next step (one-time): Right-click the floating cat -> Enable One-Click Jump (Accessibility) and add AgyPet.app."
