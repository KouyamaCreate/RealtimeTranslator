#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

APP_NAME="RealtimeTranslator"
APP_VERSION="${APP_VERSION:-0.1.0}"
APP_BUILD_NUMBER="${APP_BUILD_NUMBER:-$(date +%Y%m%d%H%M%S)}"
APP_BUNDLE_IDENTIFIER="${APP_BUNDLE_IDENTIFIER:-io.github.koseiyamamoto.realtimetranslator}"
SIGN_IDENTITY="${APPLE_DEVELOPER_IDENTITY:--}"

if [[ "${FORCE_BACKEND_BUILD:-0}" == "1" || ! -x "$ROOT_DIR/dist/RealtimeTranslatorBackend/RealtimeTranslatorBackend" ]]; then
  "$ROOT_DIR/scripts/build_backend_binary.sh"
fi

swift build -c release
BIN_DIR="$(swift build -c release --show-bin-path)"

EXECUTABLE_PATH="$BIN_DIR/$APP_NAME"
RESOURCE_BUNDLE_PATH="$BIN_DIR/${APP_NAME}_${APP_NAME}.bundle"
BACKEND_RUNTIME_DIR="$ROOT_DIR/dist/RealtimeTranslatorBackend"
OUTPUT_DIR="$ROOT_DIR/dist/macos"
APP_DIR="$OUTPUT_DIR/$APP_NAME.app"

if [[ ! -x "$EXECUTABLE_PATH" ]]; then
  echo "Release executable not found: $EXECUTABLE_PATH" >&2
  exit 1
fi

if [[ ! -d "$RESOURCE_BUNDLE_PATH" ]]; then
  echo "SwiftPM resource bundle not found: $RESOURCE_BUNDLE_PATH" >&2
  exit 1
fi

if [[ ! -x "$BACKEND_RUNTIME_DIR/RealtimeTranslatorBackend" ]]; then
  echo "Standalone backend bundle not found: $BACKEND_RUNTIME_DIR" >&2
  exit 1
fi

rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"

ditto "$EXECUTABLE_PATH" "$APP_DIR/Contents/MacOS/$APP_NAME"
ditto "$RESOURCE_BUNDLE_PATH" "$APP_DIR/Contents/Resources/$(basename "$RESOURCE_BUNDLE_PATH")"
ditto "$BACKEND_RUNTIME_DIR" "$APP_DIR/Contents/Resources/BackendRuntime"

cat > "$APP_DIR/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "https://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>en</string>
  <key>CFBundleDisplayName</key>
  <string>${APP_NAME}</string>
  <key>CFBundleExecutable</key>
  <string>${APP_NAME}</string>
  <key>CFBundleIconFile</key>
  <string></string>
  <key>CFBundleIdentifier</key>
  <string>${APP_BUNDLE_IDENTIFIER}</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>${APP_NAME}</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>${APP_VERSION}</string>
  <key>CFBundleVersion</key>
  <string>${APP_BUILD_NUMBER}</string>
  <key>LSApplicationCategoryType</key>
  <string>public.app-category.productivity</string>
  <key>LSMinimumSystemVersion</key>
  <string>15.0</string>
  <key>NSHighResolutionCapable</key>
  <true/>
  <key>NSMicrophoneUsageDescription</key>
  <string>RealtimeTranslator uses the microphone to transcribe live conference audio into English and Japanese subtitles.</string>
  <key>NSSpeechRecognitionUsageDescription</key>
  <string>RealtimeTranslator uses Speech Recognition to display live English captions word by word during presentations.</string>
</dict>
</plist>
PLIST

sign_nested() {
  local item="$1"
  if [[ "$SIGN_IDENTITY" == "-" ]]; then
    codesign --force --sign - --timestamp=none "$item"
  else
    codesign --force --sign "$SIGN_IDENTITY" --timestamp "$item"
  fi
}

while IFS= read -r -d '' item; do
  sign_nested "$item"
done < <(
  find "$APP_DIR/Contents/Resources/BackendRuntime" -type f \
    \( -perm -111 -o -name '*.dylib' -o -name '*.so' \) -print0
)

sign_nested "$APP_DIR/Contents/MacOS/$APP_NAME"

if [[ "$SIGN_IDENTITY" == "-" ]]; then
  codesign --force --sign - --timestamp=none "$APP_DIR"
else
  codesign --force --sign "$SIGN_IDENTITY" --timestamp --options runtime "$APP_DIR"
fi

codesign --verify --deep --strict "$APP_DIR"

echo "macOS app bundle built:"
echo "  $APP_DIR"
