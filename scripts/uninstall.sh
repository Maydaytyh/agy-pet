#!/usr/bin/env bash
set -euo pipefail

INSTALL_APP="${HOME}/Applications/AgyPet.app"
HOOK_DIR="${HOME}/.gemini/config/hooks"
HOOKS_JSON="${HOME}/.gemini/config/hooks.json"

echo "==> Stopping AgyPet..."
pkill -x AgyPet 2>/dev/null || true

echo "==> Removing agy-pet entry from ${HOOKS_JSON}..."
if [[ -f "${HOOKS_JSON}" ]]; then
  /usr/bin/python3 - "${HOOKS_JSON}" << 'PYEOF'
import json
import sys
from pathlib import Path

p = Path(sys.argv[1])
try:
    data = json.loads(p.read_text(encoding="utf-8"))
except Exception:
    sys.exit(0)

if isinstance(data, dict) and "agy-pet" in data:
    del data["agy-pet"]
    if data:
        p.write_text(json.dumps(data, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    else:
        p.unlink()
PYEOF
fi

echo "==> Removing installed files..."
rm -rf "${INSTALL_APP}"
rm -f "${HOOK_DIR}/pet-hook.py" "${HOOK_DIR}/pet-state.json" "${HOOK_DIR}/pet-prefs.json" "${HOOK_DIR}/.pet-state.lock"

echo "AgyPet uninstalled cleanly."
