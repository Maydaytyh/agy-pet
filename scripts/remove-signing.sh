#!/usr/bin/env bash
set -euo pipefail

CERT_NAME="${AGYPET_SIGN_IDENTITY:-AgyPet Local Dev}"
KEYCHAIN="${HOME}/Library/Keychains/login.keychain-db"

echo "==> Removing local code-signing identity '${CERT_NAME}' from ${KEYCHAIN}..."
if security delete-identity -c "${CERT_NAME}" "${KEYCHAIN}" 2>/dev/null; then
  echo "Removed identity '${CERT_NAME}'."
else
  echo "No matching identity '${CERT_NAME}' found in ${KEYCHAIN} (or already removed)."
fi
