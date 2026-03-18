#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

"$ROOT_DIR/scripts/build_macos_app.sh"

APP_DIR="$ROOT_DIR/dist/macos/RealtimeTranslator.app"
ZIP_BASENAME="${APP_ARCHIVE_BASENAME:-RealtimeTranslator-macos-arm64}"
ZIP_PATH="$ROOT_DIR/dist/macos/${ZIP_BASENAME}.zip"
CHECKSUM_PATH="${ZIP_PATH}.sha256"

rm -f "$ZIP_PATH" "$CHECKSUM_PATH"
ditto -c -k --sequesterRsrc --keepParent "$APP_DIR" "$ZIP_PATH"

if [[ -n "${APPLE_NOTARY_PROFILE:-}" && "${APPLE_DEVELOPER_IDENTITY:-}" != "" && "${APPLE_DEVELOPER_IDENTITY:-}" != "-" ]]; then
  xcrun notarytool submit "$ZIP_PATH" --keychain-profile "$APPLE_NOTARY_PROFILE" --wait
  xcrun stapler staple "$APP_DIR"
  rm -f "$ZIP_PATH"
  ditto -c -k --sequesterRsrc --keepParent "$APP_DIR" "$ZIP_PATH"
fi

shasum -a 256 "$ZIP_PATH" > "$CHECKSUM_PATH"

echo "Release archive built:"
echo "  $ZIP_PATH"
echo "Checksum:"
echo "  $CHECKSUM_PATH"
