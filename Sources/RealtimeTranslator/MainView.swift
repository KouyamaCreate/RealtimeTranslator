import AppKit
import SwiftUI

struct MainView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        ZStack {
            AmbientBackdrop()
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    HeaderView(model: model)
                    HStack(alignment: .top, spacing: 20) {
                        ControlsColumn(model: model)
                            .frame(width: 400)
                        TranscriptColumn(model: model)
                    }
                }
                .padding(28)
            }
        }
        .background(WindowActivationBridge())
        .preferredColorScheme(.light)
    }
}

private struct WindowActivationBridge: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        ActivationView(frame: .zero)
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}

private final class ActivationView: NSView {
    private var didActivateWindow = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard !didActivateWindow, let window else {
            return
        }
        didActivateWindow = true
        DispatchQueue.main.async {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
    }
}

private struct HeaderView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        HStack(alignment: .top, spacing: 18) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Realtime Translator")
                    .font(.system(size: 34, weight: .bold, design: .rounded))
                Text("英語セッションの文字起こし・翻訳と、自身の発表時の回答案生成を1画面で扱うツール。")
                    .font(.headline)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            VStack(alignment: .trailing, spacing: 10) {
                StatusBadge(
                    title: model.isListening ? "LIVE" : "IDLE",
                    subtitle: model.statusText,
                    accent: model.isListening ? .green : .gray.opacity(0.8)
                )
                Text("入力: \(model.currentInputDeviceName) ・ \(model.micLevelLabel)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

private struct ControlsColumn: View {
    @ObservedObject var model: AppModel

    private var appModeBinding: Binding<AppMode> {
        Binding(
            get: { model.appMode },
            set: { model.setAppMode($0) }
        )
    }

    private var inputDeviceBinding: Binding<String> {
        Binding(
            get: { model.selectedInputDeviceID },
            set: { model.selectInputDevice($0) }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 14) {
                Text("Session Control")
                    .font(.title3.weight(.semibold))

                Picker("Mode", selection: appModeBinding) {
                    ForEach(AppMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.segmented)

                Text(model.appMode.subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

                if model.appMode.usesGroqSpeechRecognition {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("Speech Engine")
                            Spacer()
                            Text(model.groqSpeechModelLabel)
                                .foregroundStyle(.secondary)
                        }
                        Text("Online QA モードでは Groq Speech-to-Text を使い、質問の補正と回答案生成もそのまま Groq へ渡します。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Picker("Whisper Model", selection: $model.selectedModel) {
                        ForEach(model.availableModels, id: \.self) { modelName in
                            Text(modelName).tag(modelName)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                }

                Picker("Source", selection: $model.sourceLanguage) {
                    Text("English").tag("en")
                    Text("Auto").tag("auto")
                }
                .pickerStyle(.segmented)

                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Input")
                        Spacer()
                        Text(model.micLevelLabel)
                            .foregroundStyle(.secondary)
                    }

                    HStack(spacing: 10) {
                        if model.availableInputDevices.isEmpty {
                            Text("入力デバイスを検出できません")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        } else {
                            Picker("Input Device", selection: inputDeviceBinding) {
                                ForEach(model.availableInputDevices) { device in
                                    Text(device.name).tag(device.id)
                                }
                            }
                            .pickerStyle(.menu)
                            .labelsHidden()
                        }

                        Button(action: model.refreshInputDevices) {
                            Image(systemName: "arrow.clockwise")
                        }
                        .buttonStyle(.borderless)
                    }

                    if let warning = model.lowInputWarning {
                        Text(warning)
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }

                    HStack {
                        Text("Input Gain")
                        Spacer()
                        Text(model.inputGainLabel)
                            .foregroundStyle(.secondary)
                    }
                    Slider(
                        value: Binding(
                            get: { model.inputGainDB },
                            set: { model.updateInputGainDB($0) }
                        ),
                        in: 0 ... 30
                    )
                }

                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Chunk Length")
                        Spacer()
                        Text("\(model.maxChunkSeconds, specifier: "%.1f") s")
                            .foregroundStyle(.secondary)
                    }
                    Slider(
                        value: Binding(
                            get: { model.maxChunkSeconds },
                            set: { model.updateMaxChunkSeconds($0) }
                        ),
                        in: 4.0 ... 12.0
                    )

                    HStack {
                        Text("Pause To Split")
                        Spacer()
                        Text("\(model.silenceHoldSeconds, specifier: "%.2f") s")
                            .foregroundStyle(.secondary)
                    }
                    Slider(
                        value: Binding(
                            get: { model.silenceHoldSeconds },
                            set: { model.updateSilenceHoldSeconds($0) }
                        ),
                        in: 0.45 ... 1.40
                    )

                    HStack {
                        Text("Speech Threshold")
                        Spacer()
                        Text(String(format: "%.3f", model.speechThreshold))
                            .foregroundStyle(.secondary)
                    }
                    Slider(
                        value: Binding(
                            get: { model.speechThreshold },
                            set: { model.updateSpeechThreshold($0) }
                        ),
                        in: 0.001 ... 0.02
                    )
                }

                HStack(spacing: 12) {
                    Button(action: model.toggleListening) {
                        Label(model.isListening ? "Stop" : "Start", systemImage: model.isListening ? "stop.fill" : "play.fill")
                    }
                    .buttonStyle(PrimaryActionButtonStyle())

                    Button(action: model.toggleCaptionPanel) {
                        Label(model.showCaptionPanel ? "Hide Panel" : "Show Panel", systemImage: "rectangle.on.rectangle")
                    }
                    .buttonStyle(SecondaryActionButtonStyle())
                }

                HStack(spacing: 12) {
                    Button(action: model.archiveHistory) {
                        Label("Archive History", systemImage: "archivebox")
                    }
                    .buttonStyle(SecondaryActionButtonStyle())
                    .disabled(!model.canArchiveHistory)

                    Button(action: model.clearTranscript) {
                        Label("Clear History", systemImage: "trash")
                    }
                    .buttonStyle(SecondaryActionButtonStyle())
                }

                HStack(spacing: 12) {
                    Button(action: model.reconnectBackend) {
                        Label("Reconnect", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(SecondaryActionButtonStyle())
                }
            }
            .liquidCard(interactive: true)

            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Context")
                        .font(.title3.weight(.semibold))
                    Spacer()
                    Text("Groq transcript refinement")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Text("変更は保存と同時に次のセグメントから反映されます。学会全体の文脈と、いま聞いている発表の要約を分けて入れられます。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

                VStack(alignment: .leading, spacing: 8) {
                    Text("Conference Overview")
                        .font(.headline)
                    AppKitTextEditor(
                        text: Binding(
                            get: { model.conferenceOverviewNotes },
                            set: { model.updateConferenceOverviewNotes($0) }
                        )
                    )
                    .frame(minHeight: 88, maxHeight: 130)
                    .padding(10)
                    .background(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .fill(.white.opacity(0.18))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .stroke(.black.opacity(0.06))
                    )
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("Current Talk Abstract")
                        .font(.headline)
                    AppKitTextEditor(
                        text: Binding(
                            get: { model.currentPresentationAbstract },
                            set: { model.updateCurrentPresentationAbstract($0) }
                        )
                    )
                    .frame(minHeight: 88, maxHeight: 130)
                    .padding(10)
                    .background(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .fill(.white.opacity(0.18))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .stroke(.black.opacity(0.06))
                    )
                }
            }
            .liquidCard()

            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Panel")
                        .font(.title3.weight(.semibold))
                    Spacer()
                    Text(model.showCaptionPanel ? "Visible" : "Hidden")
                        .foregroundStyle(.secondary)
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("Opacity")
                    Slider(
                        value: Binding(
                            get: { model.panelOpacity },
                            set: { model.updatePanelOpacity($0) }
                        ),
                        in: 0.65 ... 1.0
                    )
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("Caption Scale")
                    Slider(value: $model.panelScale, in: 0.85 ... 1.4)
                }
            }
            .liquidCard()

            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Presenter Toolkit")
                        .font(.title3.weight(.semibold))
                    Spacer()
                    Circle()
                        .fill(model.appMode.usesAnswerGeneration ? .mint : .gray.opacity(0.5))
                        .frame(width: 10, height: 10)
                }

                KeyValueLine(key: "Answer Engine", value: model.answerEngineStatus)
                TranscriptRefinementLamp(state: model.transcriptRefinementState)
                KeyValueLine(key: "Refinement Engine", value: model.translationEngineStatus)
                KeyValueLine(key: "Network", value: model.isNetworkAvailable ? "online" : "offline")
                KeyValueLine(key: "Loaded PDFs", value: "\(model.presentationDocuments.count)")
                KeyValueLine(key: "Groq Models", value: model.groqModelsStatus)

                VStack(alignment: .leading, spacing: 8) {
                    Text("Groq API Key")
                        .font(.headline)
                    AppKitSecureField(
                        placeholder: "Groq API Key",
                        text: Binding(
                            get: { model.groqAPIKey },
                            set: { model.updateGroqAPIKey($0) }
                        )
                    )
                    .frame(height: 22)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(.white.opacity(0.18))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .stroke(.black.opacity(0.06))
                    )
                }

                HStack(spacing: 10) {
                    Picker(
                        "Groq refinement model",
                        selection: Binding(
                            get: { model.groqRefinementModel },
                            set: { model.updateGroqRefinementModel($0) }
                        )
                    ) {
                        ForEach(model.availableGroqModels, id: \.self) { modelID in
                            Text(modelID).tag(modelID)
                        }
                    }
                    .pickerStyle(.menu)

                    Picker(
                        "Groq answer model",
                        selection: Binding(
                            get: { model.groqAnswerModel },
                            set: { model.updateGroqAnswerModel($0) }
                        )
                    ) {
                        ForEach(model.availableGroqModels, id: \.self) { modelID in
                            Text(modelID).tag(modelID)
                        }
                    }
                    .pickerStyle(.menu)

                    Button(action: model.refreshGroqModels) {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(.borderless)
                }

                HStack(spacing: 12) {
                    Button(action: model.importReferencePDFs) {
                        Label("Load PDFs", systemImage: "doc.badge.plus")
                    }
                    .buttonStyle(SecondaryActionButtonStyle())

                    Button(action: model.clearReferencePDFs) {
                        Label("Clear PDFs", systemImage: "trash")
                    }
                    .buttonStyle(SecondaryActionButtonStyle())
                }

                if model.presentationDocuments.isEmpty {
                    Text("論文PDFやスライドPDFを読み込むと、Presenter / Online QA モードで質問ごとの回答案を自動生成します。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(model.presentationDocuments.prefix(6)) { document in
                            VStack(alignment: .leading, spacing: 3) {
                                Text(document.originalFilename)
                                    .font(.subheadline.weight(.semibold))
                                Text("\(document.pageCount) pages ・ \(document.characterCount) chars")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .liquidCard()

            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Backend")
                        .font(.title3.weight(.semibold))
                    Spacer()
                    Circle()
                        .fill(model.backendReady ? .green : .orange)
                        .frame(width: 10, height: 10)
                }

                KeyValueLine(key: "Backend Runtime", value: model.backendRuntimeLabel)
                KeyValueLine(key: "Transcription", value: model.transcriptionEngineStatus)
                KeyValueLine(key: "Input", value: model.currentInputDeviceName)
                KeyValueLine(key: "Level", value: model.micLevelLabel)
                KeyValueLine(key: "Translation", value: model.translationEngineStatus)
                KeyValueLine(key: "Pending", value: "\(model.pendingSegments)")
                KeyValueLine(key: "Backup", value: model.lastBackupText)

                if model.appMode.translationEnabled, !model.appMode.usesGroqSpeechRecognition, !model.translationInstalled {
                    Button(action: model.installTranslationModel) {
                        Label("Install Offline en→ja", systemImage: "square.and.arrow.down")
                    }
                    .buttonStyle(SecondaryActionButtonStyle())
                }
            }
            .liquidCard()
        }
    }
}

private struct TranscriptColumn: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            CaptionPreviewCard(model: model)

            if model.appMode.usesAnswerGeneration {
                PresenterAnswerCard(model: model)
            }

            CompactHistoryCard(model: model)
        }
    }
}

private struct AppKitTextEditor: NSViewRepresentable {
    @Binding var text: String

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false

        let textView = NSTextView()
        textView.isEditable = true
        textView.isSelectable = true
        textView.isRichText = false
        textView.usesFindBar = true
        textView.allowsUndo = true
        textView.importsGraphics = false
        textView.drawsBackground = false
        textView.font = NSFont.systemFont(ofSize: 13, weight: .regular)
        textView.textContainerInset = NSSize(width: 6, height: 8)
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.minSize = NSSize(width: 0, height: 0)
        textView.string = text
        textView.delegate = context.coordinator

        scrollView.documentView = textView
        context.coordinator.textView = textView
        return scrollView
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        guard let textView = context.coordinator.textView else {
            return
        }
        if textView.string != text {
            textView.string = text
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        @Binding var text: String
        weak var textView: NSTextView?

        init(text: Binding<String>) {
            _text = text
        }

        func textDidChange(_ notification: Notification) {
            guard let textView else {
                return
            }
            text = textView.string
        }
    }
}

private struct AppKitSecureField: NSViewRepresentable {
    let placeholder: String
    @Binding var text: String

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text)
    }

    func makeNSView(context: Context) -> NSSecureTextField {
        let field = NSSecureTextField()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .default
        field.font = NSFont.systemFont(ofSize: 13, weight: .regular)
        field.placeholderString = placeholder
        field.stringValue = text
        field.delegate = context.coordinator
        context.coordinator.field = field
        return field
    }

    func updateNSView(_ nsView: NSSecureTextField, context: Context) {
        if nsView.stringValue != text {
            nsView.stringValue = text
        }
        if nsView.placeholderString != placeholder {
            nsView.placeholderString = placeholder
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        @Binding var text: String
        weak var field: NSSecureTextField?

        init(text: Binding<String>) {
            _text = text
        }

        func controlTextDidChange(_ notification: Notification) {
            text = field?.stringValue ?? ""
        }
    }
}

private struct CaptionPreviewCard: View {
    @ObservedObject var model: AppModel

    private var latestJapanese: String {
        if let latest = model.latestCard, !latest.japaneseText.isEmpty {
            return latest.japaneseText
        }
        return "ここに最新の日本語訳が大きく表示されます"
    }

    private var latestEnglish: String {
        model.latestCard?.englishText ?? "Live English transcript appears here."
    }

    private var liveTranscript: String {
        if !model.livePreviewText.isEmpty {
            return model.livePreviewText
        }
        return model.latestCard?.englishText ?? "聞き取った英語がここに連続表示されます"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(model.appMode.usesLivePreview ? "Live Transcript" : "Live Preview")
                    .font(.title3.weight(.semibold))
                Spacer()
                MeterBar(level: model.micLevel)
                    .frame(width: 120)
            }

            if model.appMode.usesLivePreview {
                Text(liveTranscript)
                    .font(.system(size: 30, weight: .bold, design: .rounded))
                    .minimumScaleFactor(0.72)
                    .lineSpacing(6)

                Text("発話中の英語を短い間隔で上書き表示します。確定した区切りは下の履歴に残ります。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                Text(latestJapanese)
                    .font(.system(size: 26, weight: .bold, design: .rounded))
                    .minimumScaleFactor(0.75)
                    .lineSpacing(5)

                Text(latestEnglish)
                    .font(.title3.weight(.medium))
                    .foregroundStyle(.secondary)
            }
        }
        .liquidCard(interactive: true)
    }
}

private struct PresenterAnswerCard: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Suggested Answer")
                    .font(.title3.weight(.semibold))
                Spacer()
                if model.isGeneratingAnswer {
                    ProgressView()
                        .controlSize(.small)
                }
            }

            if let latest = model.latestAnswer {
                VStack(alignment: .leading, spacing: 10) {
                    Text(latest.answerJapanese)
                        .font(.headline.weight(.bold))
                    Text(latest.answerEnglish)
                        .font(.body)
                        .foregroundStyle(.secondary)

                    KeyValueLine(key: "Question", value: latest.questionEnglish)
                    KeyValueLine(key: "Engine", value: latest.backendLabel)
                    if !latest.sourceReferences.isEmpty {
                        Text("Sources: \(latest.sourceReferences.joined(separator: ", "))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            } else if let error = model.latestAnswerError {
                Text(error)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                Text("Presenter / Online QA モードでは、質問の最後まで入ったタイミングで英日回答案を生成します。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .liquidCard()
    }
}

private struct CompactHistoryCard: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("History")
                    .font(.title3.weight(.semibold))
                Spacer()
                Text("\(model.transcriptCards.count) items")
                    .foregroundStyle(.secondary)
            }

            if model.transcriptCards.isEmpty {
                Text("ここに過去の発話が小さい文字で溜まり、スクロールで追えます。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 18)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(model.transcriptCards) { card in
                            CompactTranscriptRow(card: card)
                        }
                    }
                }
                .frame(minHeight: 300, maxHeight: 380)
            }
        }
        .liquidCard()
    }
}

private struct CompactTranscriptRow: View {
    let card: TranscriptCard

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(card.createdAt.formatted(.dateTime.hour().minute().second()))
                Spacer()
                Text(card.trigger.rawValue)
                Text("\(Int(card.latencyMs)) ms")
            }
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.secondary)

            if !card.japaneseText.isEmpty {
                Text(card.japaneseText)
                    .font(.callout.weight(.semibold))
                Text(card.englishText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text(card.englishText)
                    .font(.callout.weight(.semibold))
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(.white.opacity(0.24))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(.black.opacity(0.06))
        )
    }
}

struct CaptionPanelView: View {
    @ObservedObject var model: AppModel

    private var latestJapanese: String {
        if let latest = model.latestCard, !latest.japaneseText.isEmpty {
            return latest.japaneseText
        }
        return "英語音声が入るとここに日本語訳を大きく表示します"
    }

    private var latestEnglish: String {
        model.latestCard?.englishText ?? "English transcript"
    }

    private var liveTranscript: String {
        if !model.livePreviewText.isEmpty {
            return model.livePreviewText
        }
        return model.latestCard?.englishText ?? "Listening for speech..."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                StatusBadge(
                    title: model.isListening ? "LIVE" : "PAUSED",
                    subtitle: model.statusText,
                    accent: model.isListening ? .green : .gray.opacity(0.8)
                )
                Spacer()
                MeterBar(level: model.micLevel)
                    .frame(width: 92)
            }

            if model.appMode.usesLivePreview {
                Text(liveTranscript)
                    .font(.system(size: 30 * model.panelScale, weight: .bold, design: .rounded))
                    .lineSpacing(6)
                    .minimumScaleFactor(0.62)
            } else {
                Text(latestJapanese)
                    .font(.system(size: 28 * model.panelScale, weight: .bold, design: .rounded))
                    .lineSpacing(5)
                    .minimumScaleFactor(0.65)

                Text(latestEnglish)
                    .font(.system(size: 17 * model.panelScale, weight: .medium, design: .rounded))
                    .foregroundStyle(.secondary)
            }

            Divider()
                .overlay(.black.opacity(0.08))

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(model.transcriptCards.prefix(12))) { card in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(card.createdAt.formatted(.dateTime.hour().minute().second()))
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                            if !card.japaneseText.isEmpty {
                                Text(card.japaneseText)
                                    .font(.caption.weight(.semibold))
                                Text(card.englishText)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            } else {
                                Text(card.englishText)
                                    .font(.caption.weight(.semibold))
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .frame(height: 128)
        }
        .padding(20)
        .background(.clear)
        .floatingPanelCard(interactive: true)
        .preferredColorScheme(.light)
    }
}

private struct StatusBadge: View {
    let title: String
    let subtitle: String
    let accent: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Circle()
                    .fill(accent)
                    .frame(width: 9, height: 9)
                Text(title)
                    .font(.caption.weight(.black))
                    .tracking(1)
            }

            Text(subtitle)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            Capsule(style: .continuous)
                .fill(.white.opacity(0.22))
        )
        .overlay(
            Capsule(style: .continuous)
                .stroke(.black.opacity(0.08))
        )
    }
}

private struct MeterBar: View {
    let level: Double

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule(style: .continuous)
                    .fill(.black.opacity(0.06))
                Capsule(style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [.mint, .cyan, .blue.opacity(0.9)],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .frame(width: level <= 0.01 ? 0 : max(proxy.size.width * level, 8))
            }
        }
        .frame(height: 10)
        .animation(.easeOut(duration: 0.16), value: level)
    }
}

private struct KeyValueLine: View {
    let key: String
    let value: String

    var body: some View {
        HStack(alignment: .top) {
            Text(key)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .multilineTextAlignment(.trailing)
        }
        .font(.subheadline)
    }
}

private struct TranscriptRefinementLamp: View {
    let state: TranscriptRefinementState

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Circle()
                .fill(state.accent)
                .frame(width: 11, height: 11)
                .padding(.top, 3)

            VStack(alignment: .leading, spacing: 4) {
                Text(state.title)
                    .font(.subheadline.weight(.semibold))
                Text(state.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            Spacer()
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(.white.opacity(0.18))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(.black.opacity(0.06))
        )
    }
}

private struct AmbientBackdrop: View {
    var body: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(nsColor: .windowBackgroundColor),
                    Color(red: 0.965, green: 0.968, blue: 0.975),
                ],
                startPoint: .top,
                endPoint: .bottom
            )

            RoundedRectangle(cornerRadius: 120, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [
                            Color(red: 0.98, green: 0.90, blue: 0.82).opacity(0.24),
                            Color(red: 0.89, green: 0.95, blue: 0.92).opacity(0.14),
                            Color(red: 0.84, green: 0.90, blue: 0.97).opacity(0.12),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .frame(width: 760, height: 300)
                .blur(radius: 46)
                .offset(x: -180, y: -230)

            Ellipse()
                .fill(Color(red: 0.82, green: 0.90, blue: 0.97).opacity(0.18))
                .frame(width: 520, height: 300)
                .blur(radius: 72)
                .offset(x: 260, y: -150)

            Ellipse()
                .fill(Color(red: 0.88, green: 0.95, blue: 0.91).opacity(0.18))
                .frame(width: 480, height: 320)
                .blur(radius: 74)
                .offset(x: 120, y: 280)

            Circle()
                .fill(
                    LinearGradient(
                        colors: [
                            Color(red: 1.0, green: 0.95, blue: 0.90).opacity(0.24),
                            Color.white.opacity(0.0),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .frame(width: 360, height: 360)
                .blur(radius: 86)
                .offset(x: -320, y: 140)

            Rectangle()
                .fill(Color.white.opacity(0.28))
                .blendMode(.screen)
        }
        .ignoresSafeArea()
    }
}

private struct PrimaryActionButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline.weight(.semibold))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .background(
                Capsule(style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: configuration.isPressed ? [.white.opacity(0.72), .cyan.opacity(0.42)] : [.white.opacity(0.92), .cyan.opacity(0.56)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
            )
            .foregroundStyle(.black)
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
    }
}

private struct SecondaryActionButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline.weight(.medium))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .background(
                Capsule(style: .continuous)
                    .fill(.white.opacity(configuration.isPressed ? 0.30 : 0.22))
            )
            .overlay(
                Capsule(style: .continuous)
                    .stroke(.black.opacity(0.08))
            )
            .foregroundStyle(.primary)
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
    }
}

private struct LiquidCardModifier: ViewModifier {
    let interactive: Bool
    let padding: CGFloat

    @ViewBuilder
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 30, style: .continuous)

        content
            .padding(padding)
            .background {
                ZStack {
                    shape
                        .fill(.white.opacity(0.10))
                    shape
                        .fill(
                            LinearGradient(
                                colors: [
                                    Color.white.opacity(0.22),
                                    Color(red: 0.98, green: 0.90, blue: 0.82).opacity(0.10),
                                    Color(red: 0.86, green: 0.93, blue: 0.95).opacity(0.10),
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )

                    if #available(macOS 26.0, *) {
                        Color.clear
                            .glassEffect(interactive ? .regular.interactive() : .regular, in: shape)
                    } else {
                        shape.fill(.ultraThinMaterial)
                    }
                }
            }
            .overlay {
                shape
                    .strokeBorder(.black.opacity(0.08))
            }
            .shadow(color: .black.opacity(0.035), radius: 18, y: 10)
    }
}

private struct FloatingPanelCardModifier: ViewModifier {
    let interactive: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 30, style: .continuous)

        content
            .background {
                ZStack {
                    shape
                        .fill(.white.opacity(0.08))
                    shape
                        .fill(
                            LinearGradient(
                                colors: [
                                    Color.white.opacity(0.26),
                                    Color.white.opacity(0.10),
                                    Color(red: 0.90, green: 0.95, blue: 0.97).opacity(0.12),
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )

                    if #available(macOS 26.0, *) {
                        Color.clear
                            .glassEffect(interactive ? .regular.interactive() : .regular, in: shape)
                    } else {
                        shape.fill(.ultraThinMaterial)
                    }
                }
            }
            .clipShape(shape)
            .overlay {
                shape
                    .strokeBorder(.white.opacity(0.24), lineWidth: 1)
                    .overlay(
                        shape
                            .strokeBorder(.black.opacity(0.08), lineWidth: 0.7)
                    )
            }
            .shadow(color: .black.opacity(0.14), radius: 16, y: 10)
    }
}

private extension View {
    func liquidCard(interactive: Bool = false, padding: CGFloat = 18) -> some View {
        modifier(LiquidCardModifier(interactive: interactive, padding: padding))
    }

    func floatingPanelCard(interactive: Bool = false) -> some View {
        modifier(FloatingPanelCardModifier(interactive: interactive))
    }
}
