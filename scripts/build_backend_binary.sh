#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

PYTHON_BIN="${BACKEND_PYTHON:-$ROOT_DIR/.venv/bin/python3}"
SPEC_DIR="$ROOT_DIR/build/pyinstaller"
BACKEND_ENTRY="Sources/RealtimeTranslator/Resources/Backend/transcriber.py"

if [[ ! -x "$PYTHON_BIN" ]]; then
  echo "Python backend environment not found at: $PYTHON_BIN" >&2
  echo "Run ./scripts/setup_backend.sh first, or set BACKEND_PYTHON." >&2
  exit 1
fi

"$PYTHON_BIN" - <<'PY'
import importlib.util
import sys

required = ["numpy", "argostranslate", "faster_whisper"]
missing = [name for name in required if importlib.util.find_spec(name) is None]
if missing:
    raise SystemExit(
        "Missing backend dependencies: "
        + ", ".join(missing)
        + ". Run ./scripts/setup_backend.sh first."
    )
PY

if ! "$PYTHON_BIN" -c "import PyInstaller" >/dev/null 2>&1; then
  "$PYTHON_BIN" -m pip install pyinstaller
fi

rm -rf "$ROOT_DIR/build/RealtimeTranslatorBackend" "$ROOT_DIR/dist/RealtimeTranslatorBackend" "$SPEC_DIR"
mkdir -p "$SPEC_DIR"

"$PYTHON_BIN" -m PyInstaller \
  --clean \
  --noconfirm \
  --onedir \
  --name RealtimeTranslatorBackend \
  --specpath "$SPEC_DIR" \
  "$BACKEND_ENTRY"

BACKEND_BIN="$ROOT_DIR/dist/RealtimeTranslatorBackend/RealtimeTranslatorBackend"
if [[ ! -x "$BACKEND_BIN" ]]; then
  echo "Expected backend binary not found: $BACKEND_BIN" >&2
  exit 1
fi

echo "Standalone backend built:"
echo "  $BACKEND_BIN"
