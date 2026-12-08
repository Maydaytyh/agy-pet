#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_DIR="${ROOT_DIR}/dist/AgyPet.app"
BUNDLE_ID="${AGYPET_BUNDLE_ID:-io.github.agypet.app}"
VERSION="${AGYPET_VERSION:-1.0.0}"
ARCH="${AGYPET_ARCH:-$(uname -m)}"
SIGN_IDENTITY="${AGYPET_SIGN_IDENTITY:-AgyPet Local Dev}"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --output|-o) APP_DIR="$2"; shift 2 ;;
    --bundle-id) BUNDLE_ID="$2"; shift 2 ;;
    --arch) ARCH="$2"; shift 2 ;;
    --sign) SIGN_IDENTITY="$2"; shift 2 ;;
    *) echo "Unknown argument: $1" >&2; exit 1 ;;
  esac
done

CONTENTS="${APP_DIR}/Contents"
MACOS="${CONTENTS}/MacOS"
RESOURCES="${CONTENTS}/Resources"

rm -rf "${APP_DIR}"
mkdir -p "${MACOS}" "${RESOURCES}"

SOURCES=(
  "${ROOT_DIR}/Sources/Models.swift"
  "${ROOT_DIR}/Sources/Jumper.swift"
  "${ROOT_DIR}/Sources/PetView.swift"
  "${ROOT_DIR}/Sources/SessionPillView.swift"
  "${ROOT_DIR}/Sources/AppDelegate.swift"
  "${ROOT_DIR}/Sources/main.swift"
)

FRAMEWORKS=(-framework Cocoa -framework ApplicationServices -framework ServiceManagement)

compile_arch() {
  local target_arch="$1"
  local out_bin="$2"
  /usr/bin/swiftc -O -target "${target_arch}-apple-macosx14.0" \
    "${SOURCES[@]}" \
    -o "${out_bin}" \
    "${FRAMEWORKS[@]}"
}

if [[ "${ARCH}" == "universal" ]]; then
  TMP_BUILD="$(mktemp -d)"
  trap 'rm -rf "${TMP_BUILD}"' EXIT
  compile_arch "arm64" "${TMP_BUILD}/AgyPet-arm64"
  compile_arch "x86_64" "${TMP_BUILD}/AgyPet-x86_64"
  lipo -create "${TMP_BUILD}/AgyPet-arm64" "${TMP_BUILD}/AgyPet-x86_64" -output "${MACOS}/AgyPet"
else
  compile_arch "${ARCH}" "${MACOS}/AgyPet"
fi

# Procedurally generate AppIcon.icns
TMP_ICON="$(mktemp -d)"
ICONSET="${TMP_ICON}/AppIcon.iconset"
if /usr/bin/swift "${ROOT_DIR}/scripts/generate-icon.swift" "${ICONSET}" 2>/dev/null; then
  iconutil -c icns "${ICONSET}" -o "${RESOURCES}/AppIcon.icns" 2>/dev/null || true
fi
rm -rf "${TMP_ICON}"

cat > "${CONTENTS}/Info.plist" << EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>AgyPet</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>${BUNDLE_ID}</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>AgyPet</string>
    <key>CFBundleDisplayName</key>
    <string>AgyPet</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${VERSION}</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
EOF

# Sign with configured/local identity if available; otherwise fall back to ad-hoc signing
if [[ "${SIGN_IDENTITY}" != "-" ]] && security find-identity -v -p codesigning 2>/dev/null | grep -Fq "\"${SIGN_IDENTITY}\""; then
  codesign --force --deep --sign "${SIGN_IDENTITY}" --identifier "${BUNDLE_ID}" "${APP_DIR}"
  echo "Signed with identity: ${SIGN_IDENTITY} (${BUNDLE_ID})"
else
  codesign --force --deep --sign - --identifier "${BUNDLE_ID}" "${APP_DIR}"
  echo "Signed ad-hoc (${BUNDLE_ID}). Tip: run ./scripts/setup-signing.sh for persistent Accessibility across rebuilds."
fi

echo "Built ${APP_DIR} (${ARCH}) successfully."
ls -lh "${MACOS}/AgyPet"
