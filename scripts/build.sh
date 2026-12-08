#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_DIR="${ROOT_DIR}/dist/AgyPet.app"
BUNDLE_ID="${AGYPET_BUNDLE_ID:-io.github.agypet.app}"
RAW_VERSION="${AGYPET_VERSION:-0.1.0}"
VERSION="${RAW_VERSION#v}"
BUILD_NUMBER="${GITHUB_RUN_NUMBER:-1}"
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

# Safety guard before rm -rf
if [[ "${APP_DIR}" != *.app ]]; then
  echo "Error: --output path must end with .app (got: ${APP_DIR})" >&2
  exit 1
fi

TMP_WORK="$(mktemp -d)"
trap 'rm -rf "${TMP_WORK}"' EXIT

CONTENTS="${APP_DIR}/Contents"
MACOS="${CONTENTS}/MacOS"
RESOURCES="${CONTENTS}/Resources"

rm -rf "${APP_DIR}"
mkdir -p "${MACOS}" "${RESOURCES}"

shopt -s nullglob
SOURCES=("${ROOT_DIR}/Sources/"*.swift)
shopt -u nullglob
if [[ ${#SOURCES[@]} -eq 0 ]]; then
  echo "Error: no Swift source files found under ${ROOT_DIR}/Sources" >&2
  exit 1
fi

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
  compile_arch "arm64" "${TMP_WORK}/AgyPet-arm64"
  compile_arch "x86_64" "${TMP_WORK}/AgyPet-x86_64"
  lipo -create "${TMP_WORK}/AgyPet-arm64" "${TMP_WORK}/AgyPet-x86_64" -output "${MACOS}/AgyPet"
else
  compile_arch "${ARCH}" "${MACOS}/AgyPet"
fi

# Procedurally generate AppIcon.icns
ICONSET="${TMP_WORK}/AppIcon.iconset"
if /usr/bin/swift "${ROOT_DIR}/scripts/generate-icon.swift" "${ICONSET}"; then
  if ! iconutil -c icns "${ICONSET}" -o "${RESOURCES}/AppIcon.icns"; then
    echo "Warning: iconutil failed to generate AppIcon.icns" >&2
  fi
else
  echo "Warning: generate-icon.swift failed; continuing without custom AppIcon.icns" >&2
fi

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
    <string>${BUILD_NUMBER}</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
EOF

# Sign bundle without deprecated --deep flag
if [[ "${SIGN_IDENTITY}" != "-" ]] && security find-identity -v -p codesigning 2>/dev/null | grep -Fq "\"${SIGN_IDENTITY}\""; then
  codesign --force --sign "${SIGN_IDENTITY}" --identifier "${BUNDLE_ID}" "${APP_DIR}"
  echo "Signed with identity: ${SIGN_IDENTITY} (${BUNDLE_ID})"
else
  codesign --force --sign - --identifier "${BUNDLE_ID}" "${APP_DIR}"
  echo "Signed ad-hoc (${BUNDLE_ID}). Tip: run ./scripts/setup-signing.sh for persistent Accessibility across rebuilds."
fi

echo "Built ${APP_DIR} (${ARCH}, v${VERSION} build ${BUILD_NUMBER}) successfully."
ls -lh "${MACOS}/AgyPet"
