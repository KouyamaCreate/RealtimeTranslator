# Style And Conventions
- Swift code is split between UI/integration (`Sources/RealtimeTranslator`) and pure logic (`Sources/RealtimeTranslatorCore`). Keep segmentation and testable logic in the core target when possible.
- UI is macOS-native SwiftUI with AppKit interop only where needed, especially for the Keynote-friendly floating panel.
- Prefer concise Japanese status text in the UI, with English labels only where they improve recognizability for technical settings.
- Use local/offline processing assumptions: microphone capture in Swift, ASR/translation in the Python backend, no cloud dependency.
- Keep file edits ASCII unless existing content or language needs justify otherwise; Japanese UI strings are already established in this project.