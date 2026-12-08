#!/usr/bin/env bash
set -euo pipefail

# Creates a local 10-year self-signed Code Signing certificate in the user's login keychain
# so macOS Accessibility permissions persist across local AgyPet rebuilds.

CERT_NAME="${AGYPET_SIGN_IDENTITY:-AgyPet Local Dev}"
KEYCHAIN="${HOME}/Library/Keychains/login.keychain-db"

if security find-identity -v -p codesigning "${KEYCHAIN}" 2>/dev/null | grep -Fq "\"${CERT_NAME}\""; then
  echo "Certificate '${CERT_NAME}' already exists and is valid."
  exit 0
fi

TMPDIR_CERT="$(mktemp -d)"
trap 'rm -rf "${TMPDIR_CERT}"' EXIT

cat > "${TMPDIR_CERT}/cert.cnf" << EOF
[ req ]
default_bits       = 2048
distinguished_name = req_dn
x509_extensions    = v3_codesign
prompt             = no

[ req_dn ]
CN = ${CERT_NAME}
O  = Local Development

[ v3_codesign ]
basicConstraints = critical, CA:false
keyUsage         = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
EOF

openssl req -x509 -newkey rsa:2048 -nodes \
  -keyout "${TMPDIR_CERT}/key.pem" \
  -out "${TMPDIR_CERT}/cert.pem" \
  -days 3650 \
  -config "${TMPDIR_CERT}/cert.cnf" 2>/dev/null

openssl pkcs12 -export \
  -inkey "${TMPDIR_CERT}/key.pem" \
  -in "${TMPDIR_CERT}/cert.pem" \
  -out "${TMPDIR_CERT}/cert.p12" \
  -passout pass:agypet-temp \
  -keypbe PBE-SHA1-3DES -certpbe PBE-SHA1-3DES -macalg sha1 2>/dev/null \
  || openssl pkcs12 -export -legacy \
     -inkey "${TMPDIR_CERT}/key.pem" \
     -in "${TMPDIR_CERT}/cert.pem" \
     -out "${TMPDIR_CERT}/cert.p12" \
     -passout pass:agypet-temp 2>/dev/null

security import "${TMPDIR_CERT}/cert.p12" \
  -k "${KEYCHAIN}" \
  -P "agypet-temp" \
  -T /usr/bin/codesign \
  -T /usr/bin/security

echo "Approving code-signing trust (macOS will ask for Touch ID or password)..."
security add-trusted-cert -r trustRoot -p codeSign -k "${KEYCHAIN}" "${TMPDIR_CERT}/cert.pem"

security find-identity -v -p codesigning "${KEYCHAIN}"
echo "Done! Future builds will automatically sign with '${CERT_NAME}'."
