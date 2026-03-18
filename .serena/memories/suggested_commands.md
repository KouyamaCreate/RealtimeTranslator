# Suggested Commands
- `./scripts/setup_backend.sh` — create `.venv`, install Python backend deps, and install the Argos en->ja translation package.
- `swift run RealtimeTranslator` — launch the macOS app.
- `swift build` — build the app.
- `swift test` — run Swift unit tests.
- `python3 -m py_compile Sources/RealtimeTranslator/Resources/Backend/transcriber.py` — syntax check the Python backend.
- `rg <pattern>` — preferred fast text search in the repo.
- `find . -maxdepth 3 -type f | sort` — quick file inventory on macOS.