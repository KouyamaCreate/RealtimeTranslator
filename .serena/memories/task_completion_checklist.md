# Task Completion Checklist
- Run `swift build` after Swift changes.
- Run `swift test` when touching segmentation, retrieval, or other core logic.
- Run `python3 -m py_compile Sources/RealtimeTranslator/Resources/Backend/transcriber.py` after backend edits.
- If backend dependency or runtime behavior changes, verify `./scripts/setup_backend.sh` still matches required packages.
- For UI-affecting changes, do a short `swift run RealtimeTranslator` smoke test to catch launch regressions.
- If presenter-mode answer generation changes, verify the expected online/offline path: Grok when network + `XAI_API_KEY` are present, Foundation Models only as offline fallback.