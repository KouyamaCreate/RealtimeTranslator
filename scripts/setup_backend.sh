#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

python3 -m venv .venv
source .venv/bin/activate

python -m pip install --upgrade pip
python -m pip install -r backend-requirements.txt

python - <<'PY'
import argostranslate.package

argostranslate.package.update_package_index()
package = next(
    (
        candidate
        for candidate in argostranslate.package.get_available_packages()
        if candidate.from_code == "en" and candidate.to_code == "ja"
    ),
    None,
)

if package is None:
    raise SystemExit("en->ja package not found")

download_path = package.download()
argostranslate.package.install_from_path(download_path)
print("Installed Argos Translate package:", package.from_code, "->", package.to_code)
PY

echo "Backend setup complete. Launch the app with: swift run RealtimeTranslator"
