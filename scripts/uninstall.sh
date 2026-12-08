#!/usr/bin/env bash
set -euo pipefail

HOOK_DIR="${HOME}/.gemini/config/hooks"
HOOKS_JSON="${HOME}/.gemini/config/hooks.json"
BUNDLE_ID="${AGYPET_BUNDLE_ID:-io.github.agypet.app}"

APP_CANDIDATES=(
  "${HOME}/Applications/AgyPet.app"
  "/Applications/AgyPet.app"
)

echo "==> Unregistering Login Item (if enabled)..."
for app in "${APP_CANDIDATES[@]}"; do
  if [[ -x "${app}/Contents/MacOS/AgyPet" ]]; then
    "${app}/Contents/MacOS/AgyPet" --unregister-login-item 2>/dev/null || true
  fi
done

echo "==> Stopping AgyPet..."
pkill -x AgyPet 2>/dev/null || true
sleep 0.2

echo "==> Removing agy-pet entry from ${HOOKS_JSON}..."
if [[ -f "${HOOKS_JSON}" ]]; then
  /usr/bin/python3 - "${HOOKS_JSON}" << 'PYEOF'
import json
import os
import sys
from pathlib import Path

p = Path(sys.argv[1])
try:
    data = json.loads(p.read_text(encoding="utf-8"))
except Exception:
    sys.exit(0)

if isinstance(data, dict) and "agy-pet" in data:
    del data["agy-pet"]
    tmp = p.parent / f".hooks.json.{os.getpid()}.tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        f.write(json.dumps(data, ensure_ascii=False, indent=2) + "\n")
        f.flush()
        os.fsync(f.fileno())
    os.replace(tmp, p)
PYEOF
fi

echo "==> Removing installed app and hook state files..."
for app in "${APP_CANDIDATES[@]}"; do
  if [[ -d "${app}" ]]; then
    rm -rf "${app}"
    echo "    Removed ${app}"
  fi
done

rm -f \
  "${HOOK_DIR}/pet-hook.py" \
  "${HOOK_DIR}/pet-state.json" \
  "${HOOK_DIR}/pet-state.json.tmp" \
  "${HOOK_DIR}/.pet-state.json."*.tmp \
  "${HOOK_DIR}/pet-ui.json" \
  "${HOOK_DIR}/pet-ui.json.tmp" \
  "${HOOK_DIR}/.pet-ui.json."*.tmp \
  "${HOOK_DIR}/pet-prefs.json" \
  "${HOOK_DIR}/.pet-state.lock"

defaults delete "${BUNDLE_ID}" 2>/dev/null || true

echo ""
echo "AgyPet uninstalled cleanly."
if [[ -f "${HOOK_DIR}/notify-config.json" ]]; then
  echo "Note: User config preserved at ${HOOK_DIR}/notify-config.json (delete manually if no longer needed)."
fi
echo "Optional cleanup:"
echo "  - Reset Accessibility permission: tccutil reset Accessibility ${BUNDLE_ID}"
echo "  - Remove local signing cert (if created): make sign-remove"
