# Release Checklist

## Repo Readiness

- Confirm no secrets are committed. `GROQ_API_KEY` is stored in Keychain at runtime and should not be added to the repo.
- Keep generated artifacts out of Git. This repo now ignores `.build/`, `.venv/`, `build/`, `dist/`, `*.spec`, and `__pycache__/`.
- Choose and add an OSS license before making the GitHub repository public. The project currently has no `LICENSE` file.
- Review third-party dependency licenses before publishing release artifacts.

## One-Touch Build Commands

- Backend only: `./scripts/build_backend_binary.sh`
- `.app` bundle: `./scripts/build_macos_app.sh`
- Full release zip: `./scripts/release_macos.sh`

## Recommended Release Inputs

- `APP_VERSION=0.1.0`
- `APP_BUILD_NUMBER=2026031601`
- `APP_BUNDLE_IDENTIFIER=io.github.koseiyamamoto.realtimetranslator`
- `APPLE_DEVELOPER_IDENTITY="Developer ID Application: ..."` for signed outside-App-Store distribution
- `APPLE_NOTARY_PROFILE=...` if notarizing with `notarytool`

## What Gets Built

- `dist/RealtimeTranslatorBackend/`
  - Standalone backend executable built with PyInstaller
- `dist/macos/RealtimeTranslator.app`
  - macOS app bundle containing the Swift app, SwiftPM resources, and the standalone backend
- `dist/macos/RealtimeTranslator-macos-arm64.zip`
  - Release archive ready for GitHub Releases

## Remaining Manual Checks

- Test the built `.app` on a clean Apple Silicon Mac that does not have the development toolchain.
- Verify first-launch microphone permission prompt appears and the app can start the backend.
- Verify the bundled backend can warm up Whisper and produce a transcript without falling back to the repo-local Python environment.
- If using Developer ID signing, notarize and staple before uploading to GitHub Releases.
