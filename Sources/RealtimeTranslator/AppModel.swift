import AppKit
import AVFoundation
import Foundation
import RealtimeTranslatorCore
import SwiftUI
import UniformTypeIdentifiers

enum TranscriptRefinementState: Equatable {
    case inactive(detail: String)
    case ready(model: String)
    case processing(model: String)
    case applied(model: String, updatedAt: Date)
    case failed(detail: String)

    var title: String {
        switch self {
        case .inactive:
            return "Groq OFF"
        case let .ready(model):
            return "Groq Ready"
            + " (\(model))"
        case let .processing(model):
            return "Groq Running"
            + " (\(model))"
        case let .applied(model, _):
            return "Groq Applied"
            + " (\(model))"
        case .failed:
            return "Groq Failed"
        }
    }

    var detail: String {
        switch self {
        case let .inactive(detail):
            return detail
        case .ready:
            return "次のセグメントで補正を試行します"
        case .processing:
            return "最新セグメントを文脈つきで補正中です"
        case let .applied(_, updatedAt):
            return "直近セグメントに適用済み \(updatedAt.formatted(.dateTime.hour().minute().second()))"
        case let .failed(detail):
            return detail
        }
    }

    var accent: Color {
        switch self {
        case .inactive:
            return .gray.opacity(0.8)
        case .ready:
            return .mint
        case .processing:
            return .orange
        case .applied:
            return .green
        case .failed:
            return .red
        }
    }
}

private struct TranscriptRefinementJob: Sendable {
    let card: TranscriptCard
    let recentCards: [TranscriptCard]
    let conferenceOverviewNotes: String
    let currentPresentationAbstract: String
    let groqModel: String
}

private struct GroqSpeechJob: Sendable {
    let chunk: SpeechChunk
}

@MainActor
final class AppModel: ObservableObject {
    private static let maxLiveTranscriptCards = 10_000
    private static let maxLiveAnswerDrafts = 2_000

    @Published var transcriptCards: [TranscriptCard] = []
    @Published var livePreviewText = ""
    @Published var answerDrafts: [PresentationAnswerDraft] = []
    @Published var presentationDocuments: [PresentationDocumentRecord] = []
    @Published var appMode: AppMode = .audience

    @Published var isListening = false
    @Published var backendReady = false
    @Published var translationInstalled = false
    @Published var statusText = "Backendを起動して待機中"
    @Published var micLevel: Double = 0
    @Published var micLevelDBFS: Double = -60
    @Published var lowInputWarning: String?
    @Published var selectedModel = "small.en"
    @Published var sourceLanguage = "en"
    @Published var pythonCommand: String = AppModel.defaultPythonCommand()
    @Published var showCaptionPanel = false
    @Published var panelOpacity = 0.94
    @Published var panelScale = 1.0
    @Published var pendingSegments = 0
    @Published var availableInputDevices: [AudioInputDeviceOption] = []
    @Published var selectedInputDeviceID = ""
    @Published var inputGainDB = 18.0
    @Published var speechThreshold = 0.004
    @Published var silenceHoldSeconds = 0.85
    @Published var maxChunkSeconds = 7.0

    @Published var isNetworkAvailable = false
    @Published var groqAPIKey = ProcessInfo.processInfo.environment["GROQ_API_KEY"]
        ?? ProcessInfo.processInfo.environment["XAI_API_KEY"]
        ?? LocalSecretsStore.load(account: "groq_api_key")
        ?? ""
    @Published var groqAnswerModel = "llama-3.3-70b-versatile"
    @Published var groqRefinementModel = "llama-3.3-70b-versatile"
    @Published var availableGroqModels: [String] = GroqModelCatalogService.fallbackModels
    @Published var conferenceOverviewNotes = ""
    @Published var currentPresentationAbstract = ""
    @Published var answerEngineStatus = "回答エンジンを確認中"
    @Published var transcriptRefinementState: TranscriptRefinementState = .inactive(detail: "Groq補正の利用条件を確認中")
    @Published var isGeneratingAnswer = false
    @Published var latestAnswerError: String?
    @Published var lastBackupText = "未バックアップ"

    let availableModels = ["base.en", "small.en", "medium.en", "distil-large-v3"]
    let supportedSourceLanguages = ["en", "auto"]

    private let backend = BackendClient()
    private let audioCapture = AudioCaptureController()
    private let liveSpeechRecognizer = LiveSpeechRecognizer()
    private let captionPanel = CaptionPanelController()
    private let backupStore = BackupStore()
    private let answerService = PresentationAnswerService()
    private let refinementService = ContextualTranscriptRefinementService()
    private let groqSpeechService = GroqSpeechTranscriptionService()
    private let groqModelCatalog = GroqModelCatalogService()
    private let networkReachability = NetworkReachability()
    private lazy var documentImporter = PresentationDocumentImporter(backupStore: backupStore)

    private var periodicBackupTask: Task<Void, Never>?
    private var pendingQuestionEnglish: [String] = []
    private var pendingQuestionJapanese: [String] = []
    private var pendingTranscriptRefinementJobs: [TranscriptRefinementJob] = []
    private var activeTranscriptRefinementTask: Task<Void, Never>?
    private var pendingGroqSpeechJobs: [GroqSpeechJob] = []
    private var activeGroqSpeechTask: Task<Void, Never>?
    private var isUsingSpeechLivePreview = false
    private var isLivePreviewRequestInFlight = false
    private var livePreviewRequestID: String?
    private var queuedLivePreview: LiveTranscriptionPreview?
    private var lastHealthyInputAt = Date.distantPast

    init() {
        restoreFromBackupIfAvailable()
        refreshInputDevices()
        applyAudioProcessingConfiguration()

        backend.onMessage = { [weak self] message in
            Task { @MainActor [weak self] in
                self?.handleBackendMessage(message)
            }
        }

        audioCapture.onMicLevel = { [weak self] level in
            Task { @MainActor [weak self] in
                self?.handleMicLevel(level)
            }
        }

        audioCapture.onChunk = { [weak self] chunk in
            Task { @MainActor [weak self] in
                self?.submit(chunk: chunk)
            }
        }

        audioCapture.onLivePreview = { [weak self] preview in
            Task { @MainActor [weak self] in
                self?.submitLivePreview(preview)
            }
        }

        audioCapture.onStatus = { [weak self] message in
            Task { @MainActor [weak self] in
                self?.statusText = message
            }
        }

        liveSpeechRecognizer.onPartialText = { [weak self] text in
            Task { @MainActor [weak self] in
                guard let self, self.appMode.usesLivePreview, self.isUsingSpeechLivePreview else {
                    return
                }
                self.livePreviewText = text
            }
        }

        liveSpeechRecognizer.onFinalText = { [weak self] text in
            Task { @MainActor [weak self] in
                self?.handleLiveSpeechFinalText(text)
            }
        }

        liveSpeechRecognizer.onStatus = { [weak self] message in
            Task { @MainActor [weak self] in
                guard let self, self.appMode.usesLivePreview, self.isUsingSpeechLivePreview else {
                    return
                }
                self.statusText = message
            }
        }

        networkReachability.onStatusChange = { [weak self] isAvailable in
            Task { @MainActor [weak self] in
                self?.isNetworkAvailable = isAvailable
                self?.refreshAnswerEngineStatus()
                self?.refreshGroqModels()
                self?.refreshTranscriptRefinementState()
            }
        }
        networkReachability.start()

        captionPanel.bind(model: self)
        if showCaptionPanel {
            captionPanel.show(opacity: panelOpacity)
        }

        reconnectBackend()
        refreshAnswerEngineStatus()
        refreshGroqModels()
        refreshTranscriptRefinementState()
        startPeriodicBackup()
    }

    var latestCard: TranscriptCard? {
        transcriptCards.first
    }

    var latestAnswer: PresentationAnswerDraft? {
        answerDrafts.first
    }

    var canArchiveHistory: Bool {
        !transcriptCards.isEmpty || !answerDrafts.isEmpty
    }

    var currentInputDeviceName: String {
        availableInputDevices.first(where: { $0.id == selectedInputDeviceID })?.name
            ?? AVCaptureDevice.default(for: .audio)?.localizedName
            ?? "システムの標準入力"
    }

    var micLevelLabel: String {
        if micLevelDBFS <= -59.5 {
            return "−60 dBFS"
        }
        return "\(Int(micLevelDBFS.rounded())) dBFS"
    }

    var inputGainLabel: String {
        "+\(Int(inputGainDB.rounded())) dB"
    }

    var translationEngineStatus: String {
        if appMode.usesGroqSpeechRecognition {
            return canUseGroqOnlinePipeline
                ? "Groq Speech + contextual refinement (\(groqSpeechModelIdentifier) / \(groqRefinementModel))"
                : "Groq online pipeline unavailable"
        }
        guard appMode.translationEnabled else {
            return "Disabled in Transcript mode"
        }
        if shouldUseGroqTranscriptRefinement {
            return "Groq contextual refinement (\(groqRefinementModel))"
        }
        return translationInstalled ? "Offline Argos fallback" : "Offline fallback unavailable"
    }

    var backendRuntimeLabel: String {
        backendLaunchConfiguration.displayName
    }

    var transcriptionEngineStatus: String {
        if appMode.usesGroqSpeechRecognition {
            return "Online: Groq Speech (\(groqSpeechModelIdentifier))"
        }
        if appMode.usesLivePreview, isUsingSpeechLivePreview {
            return "Apple Speech live partials"
        }
        return "Local Whisper (\(selectedModel))"
    }

    var groqSpeechModelLabel: String {
        groqSpeechModelIdentifier
    }

    var groqModelsStatus: String {
        availableGroqModels.isEmpty ? "No models" : "\(availableGroqModels.count) models"
    }

    func setAppMode(_ mode: AppMode) {
        let wasListening = isListening
        if wasListening {
            stopListening()
        }
        appMode = mode
        latestAnswerError = nil
        pendingQuestionEnglish.removeAll()
        pendingQuestionJapanese.removeAll()
        cancelTranscriptRefinementPipeline()
        cancelGroqSpeechPipeline()
        applyAudioProcessingConfiguration()
        if mode.usesLivePreview {
            livePreviewText = latestCard?.englishText ?? livePreviewText
        } else {
            resetLivePreviewPipeline()
        }
        if (backendReady || isListening), !mode.usesGroqSpeechRecognition {
            backend.warmup(
                model: selectedModel,
                sourceLanguage: sourceLanguage,
                translationEnabled: mode.translationEnabled
            )
        }
        refreshAnswerEngineStatus()
        refreshTranscriptRefinementState(forceReady: true)
        persistSnapshot()

        if wasListening {
            Task {
                await startListening()
            }
        }
    }

    func refreshInputDevices() {
        availableInputDevices = AudioInputDeviceManager.inputDevices()
        let currentDefaultID = AudioInputDeviceManager.defaultInputDeviceID()

        if selectedInputDeviceID.isEmpty {
            selectedInputDeviceID = currentDefaultID ?? availableInputDevices.first?.id ?? ""
        } else if !availableInputDevices.contains(where: { $0.id == selectedInputDeviceID }) {
            selectedInputDeviceID = currentDefaultID ?? availableInputDevices.first?.id ?? ""
        }
    }

    func selectInputDevice(_ id: String) {
        selectedInputDeviceID = id
        applySelectedInputDeviceIfNeeded(announce: true)
        persistSnapshot()
    }

    func updateSpeechThreshold(_ value: Double) {
        speechThreshold = value
        applyAudioProcessingConfiguration()
        persistSnapshot()
    }

    func updateInputGainDB(_ value: Double) {
        inputGainDB = value
        applyAudioProcessingConfiguration()
        persistSnapshot()
    }

    func updateSilenceHoldSeconds(_ value: Double) {
        silenceHoldSeconds = value
        applyAudioProcessingConfiguration()
        persistSnapshot()
    }

    func updateMaxChunkSeconds(_ value: Double) {
        maxChunkSeconds = value
        applyAudioProcessingConfiguration()
        persistSnapshot()
    }

    func updateConferenceOverviewNotes(_ value: String) {
        conferenceOverviewNotes = value
        persistSnapshot()
    }

    func updateCurrentPresentationAbstract(_ value: String) {
        currentPresentationAbstract = value
        persistSnapshot()
    }

    func updateGroqRefinementModel(_ value: String) {
        groqRefinementModel = value
        refreshTranscriptRefinementState(forceReady: true)
        persistSnapshot()
    }

    func updateGroqAnswerModel(_ value: String) {
        groqAnswerModel = value
        persistSnapshot()
    }

    func updateGroqAPIKey(_ value: String) {
        groqAPIKey = value
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            LocalSecretsStore.delete(account: "groq_api_key")
        } else {
            LocalSecretsStore.save(trimmed, account: "groq_api_key")
        }
        refreshAnswerEngineStatus()
        refreshGroqModels()
        refreshTranscriptRefinementState(forceReady: true)
    }

    func refreshGroqModels() {
        let trimmed = groqAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isNetworkAvailable, !trimmed.isEmpty else {
            availableGroqModels = GroqModelCatalogService.fallbackModels
            validateSelectedGroqModels()
            return
        }

        Task {
            do {
                let models = try await groqModelCatalog.fetchAvailableTextModels(apiKey: trimmed)
                await MainActor.run {
                    self.availableGroqModels = models.isEmpty ? GroqModelCatalogService.fallbackModels : models
                    self.validateSelectedGroqModels()
                }
            } catch {
                await MainActor.run {
                    self.availableGroqModels = GroqModelCatalogService.fallbackModels
                    self.validateSelectedGroqModels()
                }
            }
        }
    }

    func reconnectBackend() {
        if isListening {
            stopListening()
        }
        cancelTranscriptRefinementPipeline()
        cancelGroqSpeechPipeline()
        liveSpeechRecognizer.stop()
        isUsingSpeechLivePreview = false
        audioCapture.setLiveSpeechRecognizer(nil)
        resetLivePreviewPipeline(keepDisplayedText: true)
        backendReady = false
        statusText = "バックエンドへ接続中"
        refreshTranscriptRefinementState()
        backend.restart(configuration: backendLaunchConfiguration)
    }

    func toggleListening() {
        if isListening {
            stopListening()
        } else {
            Task {
                await startListening()
            }
        }
    }

    func startListening() async {
        guard !appMode.usesGroqSpeechRecognition || canUseGroqOnlinePipeline else {
            statusText = missingGroqOnlineRequirementMessage()
            refreshTranscriptRefinementState()
            return
        }

        refreshInputDevices()
        applySelectedInputDeviceIfNeeded(announce: false)
        liveSpeechRecognizer.stop()
        isUsingSpeechLivePreview = false
        audioCapture.setLiveSpeechRecognizer(nil)
        applyAudioProcessingConfiguration()
        statusText = appMode.usesGroqSpeechRecognition
            ? "Groq Speech を準備中"
            : "Whisperをウォームアップ中"

        if appMode.usesLivePreview {
            do {
                try await liveSpeechRecognizer.start(
                    locale: speechRecognitionLocale,
                    requiresOnDeviceRecognition: true
                )
                isUsingSpeechLivePreview = true
                applyAudioProcessingConfiguration()
                statusText = "Apple Speech を使って単語ごとに逐次文字起こしします"
            } catch {
                isUsingSpeechLivePreview = false
                audioCapture.setLiveSpeechRecognizer(nil)
                applyAudioProcessingConfiguration()
                statusText = "Apple Speech を使えないため区切りベースの文字起こしへフォールバックします: \(error.localizedDescription)"
            }
        }

        if (!appMode.usesLivePreview || !isUsingSpeechLivePreview), !appMode.usesGroqSpeechRecognition {
            backend.startIfNeeded(configuration: backendLaunchConfiguration)
            backend.warmup(
                model: selectedModel,
                sourceLanguage: sourceLanguage,
                translationEnabled: appMode.translationEnabled
            )
        }

        do {
            try await audioCapture.start()
            isListening = true
            lastHealthyInputAt = Date()
            lowInputWarning = nil
            switch appMode {
            case .presenter:
                statusText = "Listening… 発表モードで質問と回答案を処理します"
            case .onlinePresenter:
                statusText = "Listening… Groq で認識・補正・回答案生成を処理します"
            case .audience:
                statusText = "Listening… 英語音声を検出すると自動で字幕化します"
            case .transcriptOnly:
                statusText = isUsingSpeechLivePreview
                    ? "Listening… 発話を単語レベルで逐次表示します"
                    : "Listening… 区切りベースの文字起こしで動作します"
            }
        } catch {
            liveSpeechRecognizer.stop()
            isUsingSpeechLivePreview = false
            audioCapture.setLiveSpeechRecognizer(nil)
            statusText = "マイク開始に失敗: \(error.localizedDescription)"
        }
    }

    func stopListening() {
        audioCapture.stop()
        liveSpeechRecognizer.stop()
        isUsingSpeechLivePreview = false
        audioCapture.setLiveSpeechRecognizer(nil)
        isListening = false
        lowInputWarning = nil
        micLevelDBFS = -60
        cancelTranscriptRefinementPipeline()
        cancelGroqSpeechPipeline()
        resetLivePreviewPipeline(keepDisplayedText: true)
        statusText = "停止しました"
        refreshTranscriptRefinementState()
    }

    func clearTranscript() {
        cancelTranscriptRefinementPipeline()
        cancelGroqSpeechPipeline()
        resetLivePreviewPipeline()
        transcriptCards.removeAll()
        answerDrafts.removeAll()
        pendingQuestionEnglish.removeAll()
        pendingQuestionJapanese.removeAll()
        latestAnswerError = nil
        statusText = "字幕履歴と回答案をクリアしました"
        refreshTranscriptRefinementState(forceReady: true)
        persistSnapshot()
    }

    func archiveHistory() {
        guard canArchiveHistory else {
            statusText = "アーカイブする履歴がありません"
            return
        }

        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.canCreateDirectories = true
        panel.directoryURL = backupStore.historyArchivesDirectory
        panel.nameFieldStringValue = Self.defaultHistoryArchiveFilename()
        panel.message = "文字起こし履歴と回答案をJSONへ保存し、保存済みの履歴は現在の履歴一覧から外します。"

        guard panel.runModal() == .OK, let destinationURL = panel.url else {
            return
        }

        cancelTranscriptRefinementPipeline()

        let transcriptsToArchive = transcriptCards
        let answersToArchive = answerDrafts
        let archivedTranscriptIDs = Set(transcriptsToArchive.map(\.id))
        let archivedAnswerIDs = Set(answersToArchive.map(\.id))
        let archive = TranscriptHistoryArchive(
            id: UUID().uuidString,
            name: destinationURL.deletingPathExtension().lastPathComponent,
            archivedAt: Date(),
            appMode: appMode,
            selectedModel: selectedModel,
            sourceLanguage: sourceLanguage,
            conferenceOverviewNotes: conferenceOverviewNotes,
            currentPresentationAbstract: currentPresentationAbstract,
            presentationDocumentFilenames: presentationDocuments.map(\.originalFilename),
            transcripts: transcriptsToArchive,
            answers: answersToArchive
        )

        statusText = "履歴アーカイブを保存中"
        backupStore.saveHistoryArchive(archive, to: destinationURL) { [weak self] result in
            Task { @MainActor [weak self] in
                guard let self else {
                    return
                }

                switch result {
                case let .success(fileURL):
                    self.transcriptCards.removeAll(where: { archivedTranscriptIDs.contains($0.id) })
                    self.answerDrafts.removeAll(where: { archivedAnswerIDs.contains($0.id) })
                    self.trimLiveHistoryIfNeeded()
                    self.refreshTranscriptRefinementState(forceReady: true)
                    self.persistSnapshot()
                    self.statusText = "履歴を \(fileURL.lastPathComponent) にアーカイブしました"
                case let .failure(error):
                    self.refreshTranscriptRefinementState(forceReady: true)
                    self.statusText = "履歴アーカイブに失敗: \(error.localizedDescription)"
                }
            }
        }
    }

    func installTranslationModel() {
        statusText = "英日翻訳モデルをインストール中"
        backend.installTranslationModel(from: "en", to: "ja")
    }

    func toggleCaptionPanel() {
        showCaptionPanel.toggle()
        if showCaptionPanel {
            captionPanel.show(opacity: panelOpacity)
        } else {
            captionPanel.hide()
        }
        persistSnapshot()
    }

    func updatePanelOpacity(_ value: Double) {
        panelOpacity = value
        captionPanel.setOpacity(value)
        persistSnapshot()
    }

    func importReferencePDFs() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf]
        panel.allowsMultipleSelection = true
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.message = "論文PDFやスライドPDFを読み込むと、Presenter / Online QA モードで回答案生成に使います。"

        guard panel.runModal() == .OK else {
            return
        }

        let urls = panel.urls
        statusText = "PDFを読み込み中"
        Task {
            await importReferencePDFs(from: urls)
        }
    }

    func clearReferencePDFs() {
        presentationDocuments.forEach { document in
            backupStore.removeImportedDocument(named: document.storedFilename)
        }
        presentationDocuments.removeAll()
        latestAnswerError = nil
        refreshAnswerEngineStatus()
        statusText = "読み込んだPDFをクリアしました"
        persistSnapshot()
    }

    func refreshAnswerEngineStatus() {
        let apiKeyAvailable = !groqAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        Task {
            let summary = await answerService.engineSummary(
                isNetworkAvailable: isNetworkAvailable,
                apiKeyAvailable: apiKeyAvailable
            )
            await MainActor.run {
                self.answerEngineStatus = summary
            }
        }
    }

    private func importReferencePDFs(from urls: [URL]) async {
        do {
            let imported = try documentImporter.importPDFs(from: urls)
            presentationDocuments.insert(contentsOf: imported.reversed(), at: 0)
            statusText = "\(imported.count) 件のPDFを読み込みました"
            refreshAnswerEngineStatus()
            persistSnapshot()
        } catch {
            statusText = "PDF読込に失敗: \(error.localizedDescription)"
        }
    }

    private func submit(chunk: SpeechChunk) {
        guard !(appMode.usesLivePreview && isUsingSpeechLivePreview) else {
            return
        }
        if appMode.usesGroqSpeechRecognition {
            enqueueGroqSpeech(chunk: chunk)
            return
        }
        pendingSegments += 1
        statusText = "Whisperで処理中"
        backend.transcribe(
            audioBase64: PCMEncoder.encode(chunk.samples),
            sampleRate: 16_000,
            trigger: chunk.trigger,
            model: selectedModel,
            sourceLanguage: sourceLanguage,
            translationEnabled: appMode.translationEnabled
        )
    }

    private func submitLivePreview(_ preview: LiveTranscriptionPreview) {
        guard isListening, appMode.usesLivePreview else {
            return
        }
        queuedLivePreview = preview
        dispatchNextLivePreviewIfPossible()
    }

    private func handleBackendMessage(_ message: BackendMessage) {
        switch message.type {
        case .backendReady:
            backendReady = true
            translationInstalled = message.translationInstalled ?? false
            if !shouldSuppressBackendStatusText {
                statusText = "バックエンド待機中"
            }
            refreshTranscriptRefinementState()
            dispatchNextLivePreviewIfPossible()
        case .status:
            if !shouldSuppressBackendStatusText {
                statusText = message.message ?? statusText
            }
        case .preview:
            handleLivePreviewMessage(message)
        case .translationReady:
            translationInstalled = true
            if !shouldSuppressBackendStatusText {
                statusText = "英日翻訳モデルを利用できます"
            }
            refreshTranscriptRefinementState()
        case .segment:
            pendingSegments = max(0, pendingSegments - 1)
            ingestSegment(
                id: message.segmentID ?? UUID().uuidString,
                english: message.text ?? "",
                japanese: message.translation ?? "",
                trigger: ChunkTrigger(rawValue: message.trigger ?? "") ?? .silence,
                latencyMs: message.latencyMs ?? 0
            )
        case .error:
            pendingSegments = max(0, pendingSegments - 1)
            isLivePreviewRequestInFlight = false
            livePreviewRequestID = nil
            if !shouldSuppressBackendStatusText {
                statusText = message.message ?? "バックエンドエラー"
            }
            refreshTranscriptRefinementState()
            dispatchNextLivePreviewIfPossible()
        }
    }

    private func handleLiveSpeechFinalText(_ text: String) {
        guard appMode.usesLivePreview, isUsingSpeechLivePreview else {
            return
        }

        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return
        }

        livePreviewText = trimmed
        transcriptCards.insert(
            TranscriptCard(
                id: UUID().uuidString,
                englishText: trimmed,
                japaneseText: "",
                createdAt: Date(),
                trigger: .silence,
                latencyMs: 0
            ),
            at: 0
        )
        trimLiveHistoryIfNeeded()
        persistSnapshot()
    }

    private func handleLivePreviewMessage(_ message: BackendMessage) {
        if let requestID = message.requestID, requestID == livePreviewRequestID {
            livePreviewRequestID = nil
        }
        isLivePreviewRequestInFlight = false

        let english = message.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if appMode.usesLivePreview, !english.isEmpty {
            livePreviewText = english
        }

        dispatchNextLivePreviewIfPossible()
    }

    private func dispatchNextLivePreviewIfPossible() {
        guard appMode.usesLivePreview, !isUsingSpeechLivePreview else {
            resetLivePreviewPipeline()
            return
        }
        guard backendReady, isListening, !isLivePreviewRequestInFlight else {
            return
        }
        guard let preview = queuedLivePreview else {
            return
        }

        queuedLivePreview = nil
        isLivePreviewRequestInFlight = true
        let requestID = UUID().uuidString
        livePreviewRequestID = requestID
        backend.transcribePreview(
            requestID: requestID,
            audioBase64: PCMEncoder.encode(preview.samples),
            sampleRate: 16_000,
            model: selectedModel,
            sourceLanguage: sourceLanguage
        )
    }

    private func handlePresenterModeSegment(_ card: TranscriptCard) {
        guard appMode.usesAnswerGeneration else {
            pendingQuestionEnglish.removeAll()
            pendingQuestionJapanese.removeAll()
            return
        }

        pendingQuestionEnglish.append(card.englishText)
        if !card.japaneseText.isEmpty {
            pendingQuestionJapanese.append(card.japaneseText)
        }

        guard card.trigger != .maxDuration else {
            return
        }

        let questionEnglish = pendingQuestionEnglish.joined(separator: " ")
        let questionJapanese = pendingQuestionJapanese.joined(separator: " ")
        pendingQuestionEnglish.removeAll()
        pendingQuestionJapanese.removeAll()

        let trimmed = questionEnglish.trimmingCharacters(in: .whitespacesAndNewlines)
        guard shouldAttemptAnswerGeneration(for: trimmed) else {
            return
        }

        Task {
            await generateAnswerDraft(
                questionEnglish: trimmed,
                questionJapanese: questionJapanese
            )
        }
    }

    private func generateAnswerDraft(
        questionEnglish: String,
        questionJapanese: String
    ) async {
        guard appMode.usesAnswerGeneration else {
            return
        }

        guard !presentationDocuments.isEmpty else {
            latestAnswerError = "Presenter / Online QA モードではPDFを読み込むと回答案を生成できます。"
            statusText = "PDFを読み込むと回答案を生成できます"
            return
        }

        isGeneratingAnswer = true
        latestAnswerError = nil
        statusText = "回答案を生成中"

        do {
            let draft = try await answerService.generateAnswer(
                questionEnglish: questionEnglish,
                questionJapanese: questionJapanese,
                documents: presentationDocuments,
                transcriptHistory: Array(transcriptCards.prefix(10)),
                conferenceOverviewNotes: conferenceOverviewNotes,
                currentPresentationAbstract: currentPresentationAbstract,
                isNetworkAvailable: isNetworkAvailable,
                groqAPIKey: groqAPIKey,
                groqModel: groqAnswerModel
            )
            answerDrafts.insert(draft, at: 0)
            trimLiveHistoryIfNeeded()
            statusText = "回答案を更新しました"
            persistSnapshot()
        } catch {
            latestAnswerError = error.localizedDescription
            statusText = "回答案を生成できませんでした"
        }

        isGeneratingAnswer = false
        refreshAnswerEngineStatus()
    }

    private func enqueueTranscriptRefinement(
        card: TranscriptCard,
        recentCards: [TranscriptCard],
        conferenceOverviewNotes: String,
        currentPresentationAbstract: String,
        groqModel: String
    ) {
        pendingTranscriptRefinementJobs.append(
            TranscriptRefinementJob(
                card: card,
                recentCards: recentCards,
                conferenceOverviewNotes: conferenceOverviewNotes,
                currentPresentationAbstract: currentPresentationAbstract,
                groqModel: groqModel
            )
        )
        startNextTranscriptRefinementIfNeeded()
    }

    private func startNextTranscriptRefinementIfNeeded() {
        guard activeTranscriptRefinementTask == nil else {
            return
        }
        guard shouldUseGroqTranscriptRefinement else {
            pendingTranscriptRefinementJobs.removeAll()
            transcriptRefinementState = makeInactiveTranscriptRefinementState()
            return
        }
        guard !pendingTranscriptRefinementJobs.isEmpty else {
            if case .processing = transcriptRefinementState {
                transcriptRefinementState = .ready(model: groqRefinementModel)
            }
            return
        }

        let job = pendingTranscriptRefinementJobs.removeFirst()
        transcriptRefinementState = .processing(model: job.groqModel)
        activeTranscriptRefinementTask = Task { [weak self] in
            guard let self else {
                return
            }
            await self.refineTranscriptCard(job)
        }
    }

    private func refineTranscriptCard(_ job: TranscriptRefinementJob) async {
        defer {
            activeTranscriptRefinementTask = nil
            startNextTranscriptRefinementIfNeeded()
        }

        do {
            let result = try await refinementService.refineSegment(
                rawEnglishText: job.card.englishText,
                fallbackJapanese: job.card.japaneseText,
                recentCards: job.recentCards,
                conferenceOverviewNotes: job.conferenceOverviewNotes,
                currentPresentationAbstract: job.currentPresentationAbstract,
                groqAPIKey: groqAPIKey.trimmingCharacters(in: .whitespacesAndNewlines),
                model: job.groqModel
            )
            let updatedCard = updateTranscriptCard(
                id: job.card.id,
                englishText: result.english,
                japaneseText: result.japanese
            )
            if appMode.prefersRefinedQuestionAccumulation, let updatedCard {
                handlePresenterModeSegment(updatedCard)
            }
            transcriptRefinementState = .applied(model: job.groqModel, updatedAt: Date())
        } catch is CancellationError {
            return
        } catch {
            if appMode.prefersRefinedQuestionAccumulation {
                handlePresenterModeSegment(job.card)
            }
            let detail = describeTranscriptRefinementError(error, fallbackJapanese: job.card.japaneseText)
            transcriptRefinementState = .failed(detail: detail)
            statusText = detail
        }
    }

    private func updateTranscriptCard(
        id: String,
        englishText: String,
        japaneseText: String
    ) -> TranscriptCard? {
        guard let index = transcriptCards.firstIndex(where: { $0.id == id }) else {
            return nil
        }

        let existing = transcriptCards[index]
        let updated = TranscriptCard(
            id: existing.id,
            englishText: englishText.trimmingCharacters(in: .whitespacesAndNewlines),
            japaneseText: japaneseText.trimmingCharacters(in: .whitespacesAndNewlines),
            createdAt: existing.createdAt,
            trigger: existing.trigger,
            latencyMs: existing.latencyMs
        )
        transcriptCards[index] = updated
        persistSnapshot()
        return updated
    }

    private func handleMicLevel(_ rms: Double) {
        micLevelDBFS = Self.dbfs(from: rms)
        micLevel = Self.normalizedMeterLevel(from: rms)

        guard isListening else {
            lowInputWarning = nil
            return
        }

        if rms >= speechThreshold * 0.6 {
            lastHealthyInputAt = Date()
            lowInputWarning = nil
            return
        }

        guard Date().timeIntervalSince(lastHealthyInputAt) >= 4 else {
            return
        }

        lowInputWarning = "入力レベルがかなり低いです。Input で使うマイクを確認してください。"
    }

    private func applyAudioProcessingConfiguration() {
        audioCapture.updateSegmentationConfiguration(makeSegmentationConfiguration())
        audioCapture.updateInputGain(factor: Float(inputGainFactor))
        audioCapture.setLiveSpeechRecognizer(isUsingSpeechLivePreview ? liveSpeechRecognizer : nil)
        audioCapture.updateLivePreviewConfiguration(makeLivePreviewConfiguration())
    }

    private func makeSegmentationConfiguration() -> AudioSegmenterConfiguration {
        AudioSegmenterConfiguration(
            sampleRate: 16_000,
            speechThreshold: Float(speechThreshold),
            silenceHoldSeconds: silenceHoldSeconds,
            maxChunkSeconds: maxChunkSeconds,
            minChunkSeconds: 0.55,
            preRollSeconds: 0.20,
            continuationOverlapSeconds: 0.24
        )
    }

    private func makeLivePreviewConfiguration() -> LiveTranscriptionPreviewConfiguration? {
        guard appMode.usesLivePreview, !isUsingSpeechLivePreview else {
            return nil
        }
        return LiveTranscriptionPreviewConfiguration(
            sampleRate: 16_000,
            speechThreshold: Float(speechThreshold),
            emitIntervalSeconds: 0.8,
            silenceResetSeconds: silenceHoldSeconds,
            minPreviewSeconds: 0.45,
            preRollSeconds: 0.18,
            maxBufferSeconds: 5.5
        )
    }

    private func resetLivePreviewPipeline(keepDisplayedText: Bool = false) {
        isLivePreviewRequestInFlight = false
        livePreviewRequestID = nil
        queuedLivePreview = nil
        if !keepDisplayedText {
            livePreviewText = ""
        }
    }

    private func applySelectedInputDeviceIfNeeded(announce: Bool) {
        guard !selectedInputDeviceID.isEmpty else {
            return
        }

        let currentDefaultID = AudioInputDeviceManager.defaultInputDeviceID()
        let didChangeDevice = currentDefaultID != selectedInputDeviceID
        if didChangeDevice {
            do {
                try AudioInputDeviceManager.setDefaultInputDevice(id: selectedInputDeviceID)
            } catch {
                statusText = "入力デバイス切替に失敗: \(error.localizedDescription)"
                return
            }
        }

        if announce {
            statusText = "入力デバイスを \(currentInputDeviceName) に切り替えました"
        }

        if didChangeDevice, isListening {
            stopListening()
            Task {
                await startListening()
            }
        }
    }

    private func restoreFromBackupIfAvailable() {
        guard let snapshot = backupStore.loadLatest() else {
            return
        }

        appMode = snapshot.appMode
        transcriptCards = snapshot.transcripts
        answerDrafts = snapshot.answers
        trimLiveHistoryIfNeeded()
        presentationDocuments = snapshot.documents
        selectedModel = snapshot.selectedModel
        sourceLanguage = snapshot.sourceLanguage
        conferenceOverviewNotes = snapshot.conferenceOverviewNotes
        currentPresentationAbstract = snapshot.currentPresentationAbstract
        groqAnswerModel = snapshot.groqAnswerModel
        groqRefinementModel = snapshot.groqRefinementModel
        showCaptionPanel = snapshot.showCaptionPanel
        panelOpacity = snapshot.panelOpacity
        panelScale = snapshot.panelScale
        selectedInputDeviceID = snapshot.selectedInputDeviceID ?? ""
        inputGainDB = snapshot.inputGainDB
        speechThreshold = snapshot.speechThreshold
        silenceHoldSeconds = snapshot.silenceHoldSeconds
        maxChunkSeconds = snapshot.maxChunkSeconds
        lastBackupText = "復元済み \(snapshot.savedAt.formatted(.dateTime.hour().minute().second()))"
    }

    private func startPeriodicBackup() {
        periodicBackupTask = Task { [weak self] in
            while let self, !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 45_000_000_000)
                await MainActor.run {
                    self.persistSnapshot(archival: true)
                }
            }
        }
    }

    private func persistSnapshot(archival: Bool = false) {
        let snapshot = AppSnapshot(
            savedAt: Date(),
            appMode: appMode,
            transcripts: transcriptCards,
            answers: answerDrafts,
            documents: presentationDocuments,
            selectedModel: selectedModel,
            sourceLanguage: sourceLanguage,
            conferenceOverviewNotes: conferenceOverviewNotes,
            currentPresentationAbstract: currentPresentationAbstract,
            groqAnswerModel: groqAnswerModel,
            groqRefinementModel: groqRefinementModel,
            showCaptionPanel: showCaptionPanel,
            panelOpacity: panelOpacity,
            panelScale: panelScale,
            selectedInputDeviceID: selectedInputDeviceID.isEmpty ? nil : selectedInputDeviceID,
            inputGainDB: inputGainDB,
            speechThreshold: speechThreshold,
            silenceHoldSeconds: silenceHoldSeconds,
            maxChunkSeconds: maxChunkSeconds
        )

        backupStore.save(snapshot: snapshot, archival: archival) { [weak self] date in
            Task { @MainActor [weak self] in
                self?.lastBackupText = "ローカル保存 \(date.formatted(.dateTime.hour().minute().second()))"
            }
        }
    }

    private static func defaultPythonCommand() -> String {
        if let override = ProcessInfo.processInfo.environment["REALTIMETRANSLATOR_PYTHON"],
           !override.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return override
        }
        let repoRoot = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let venv = repoRoot.appendingPathComponent(".venv/bin/python3").path
        if FileManager.default.isExecutableFile(atPath: venv) {
            return venv
        }
        return "python3"
    }

    private static func defaultHistoryArchiveFilename(for date: Date = .now) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HH-mm"
        return "transcript-history-\(formatter.string(from: date))"
    }

    private static func dbfs(from rms: Double) -> Double {
        let clamped = max(rms, 0.000_001)
        return max(-60, 20 * log10(clamped))
    }

    private static func normalizedMeterLevel(from rms: Double) -> Double {
        let normalized = (dbfs(from: rms) + 60) / 60
        return min(max(pow(normalized, 1.5), 0), 1)
    }

    private var inputGainFactor: Double {
        pow(10, inputGainDB / 20)
    }

    private var shouldUseGroqTranscriptRefinement: Bool {
        appMode.translationEnabled
        && isNetworkAvailable
        && !groqAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var canUseGroqOnlinePipeline: Bool {
        isNetworkAvailable
        && !groqAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var shouldSuppressBackendStatusText: Bool {
        appMode.usesLivePreview && isUsingSpeechLivePreview
    }

    private var speechRecognitionLocale: Locale {
        Locale(identifier: "en-US")
    }

    private func refreshTranscriptRefinementState(forceReady: Bool = false) {
        guard shouldUseGroqTranscriptRefinement else {
            transcriptRefinementState = makeInactiveTranscriptRefinementState()
            return
        }
        guard activeTranscriptRefinementTask == nil else {
            return
        }
        if forceReady {
            transcriptRefinementState = .ready(model: groqRefinementModel)
            return
        }

        switch transcriptRefinementState {
        case .processing:
            return
        case let .applied(model, _) where model == groqRefinementModel:
            return
        case .failed:
            return
        case let .ready(model) where model == groqRefinementModel:
            return
        default:
            transcriptRefinementState = .ready(model: groqRefinementModel)
        }
    }

    private func makeInactiveTranscriptRefinementState() -> TranscriptRefinementState {
        if !appMode.translationEnabled {
            return .inactive(detail: "Transcript モードでは補正と翻訳を無効化")
        }
        if appMode.usesGroqSpeechRecognition {
            if !isNetworkAvailable {
                return .inactive(detail: "Online QA モードはネットワーク接続が必要")
            }
            if groqAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return .inactive(detail: "Online QA モードは Groq API key が必要")
            }
            return .inactive(detail: "Groq online pipeline を待機中")
        }
        if !backendReady {
            return .inactive(detail: "バックエンド起動待ち")
        }
        if !isNetworkAvailable {
            return .inactive(detail: translationInstalled ? "オフライン訳で動作中。ネットワーク待ち" : "ネットワーク待ち。オフライン訳も未導入")
        }
        if groqAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .inactive(detail: translationInstalled ? "Groq API key 未設定。オフライン訳で動作中" : "Groq API key 未設定")
        }
        return .inactive(detail: translationInstalled ? "Groq未使用。オフライン訳で動作中" : "Groq未使用")
    }

    private func cancelTranscriptRefinementPipeline() {
        pendingTranscriptRefinementJobs.removeAll()
        activeTranscriptRefinementTask?.cancel()
        activeTranscriptRefinementTask = nil
    }

    private func cancelGroqSpeechPipeline() {
        pendingGroqSpeechJobs.removeAll()
        activeGroqSpeechTask?.cancel()
        activeGroqSpeechTask = nil
        pendingSegments = 0
    }

    private func trimLiveHistoryIfNeeded() {
        if transcriptCards.count > Self.maxLiveTranscriptCards {
            transcriptCards.removeLast(transcriptCards.count - Self.maxLiveTranscriptCards)
        }
        if answerDrafts.count > Self.maxLiveAnswerDrafts {
            answerDrafts.removeLast(answerDrafts.count - Self.maxLiveAnswerDrafts)
        }
    }

    private func describeTranscriptRefinementError(_ error: Error, fallbackJapanese: String) -> String {
        let fallbackDescription = fallbackJapanese.isEmpty
            ? "英語原文を表示しています"
            : "オフライン訳を表示しています"

        if let groqError = error as? GroqClientError {
            return "Groq補正失敗: \(groqError.userFacingSummary)。\(fallbackDescription)"
        }

        let message = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        if message.isEmpty {
            return "Groq補正失敗。\(fallbackDescription)"
        }
        return "Groq補正失敗: \(message)。\(fallbackDescription)"
    }

    private var backendLaunchConfiguration: BackendLaunchConfiguration {
        if let override = Self.backendBinaryOverrideURL() {
            return .standaloneBinary(
                executableURL: override,
                displayName: "Standalone backend: \(override.lastPathComponent)"
            )
        }
        if let bundledBinary = Self.bundledBackendBinaryURL() {
            return .standaloneBinary(
                executableURL: bundledBinary,
                displayName: "Bundled standalone backend"
            )
        }
        return .python(command: pythonCommand)
    }

    private static func backendBinaryOverrideURL() -> URL? {
        let env = ProcessInfo.processInfo.environment["REALTIMETRANSLATOR_BACKEND_BINARY"]?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !env.isEmpty else {
            return nil
        }
        let url = URL(fileURLWithPath: env)
        return FileManager.default.isExecutableFile(atPath: url.path) ? url : nil
    }

    private static func bundledBackendBinaryURL() -> URL? {
        guard let resourcesURL = Bundle.main.resourceURL else {
            return nil
        }
        let candidates = [
            resourcesURL
                .appendingPathComponent("BackendRuntime", isDirectory: true)
                .appendingPathComponent("RealtimeTranslatorBackend", isDirectory: false),
            resourcesURL
                .appendingPathComponent("BackendRuntime", isDirectory: true)
                .appendingPathComponent("RealtimeTranslatorBackend", isDirectory: true)
                .appendingPathComponent("RealtimeTranslatorBackend", isDirectory: false),
        ]
        return candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0.path) })
    }

    private func validateSelectedGroqModels() {
        var didChange = false
        if !availableGroqModels.contains(groqRefinementModel) {
            groqRefinementModel = availableGroqModels.first ?? "llama-3.3-70b-versatile"
            didChange = true
        }
        if !availableGroqModels.contains(groqAnswerModel) {
            groqAnswerModel = availableGroqModels.first ?? "llama-3.3-70b-versatile"
            didChange = true
        }
        if didChange {
            persistSnapshot()
        }
    }

    private func enqueueGroqSpeech(chunk: SpeechChunk) {
        pendingSegments += 1
        pendingGroqSpeechJobs.append(GroqSpeechJob(chunk: chunk))
        startNextGroqSpeechIfNeeded()
    }

    private func startNextGroqSpeechIfNeeded() {
        guard appMode.usesGroqSpeechRecognition, isListening, activeGroqSpeechTask == nil else {
            return
        }
        guard !pendingGroqSpeechJobs.isEmpty else {
            return
        }

        let job = pendingGroqSpeechJobs.removeFirst()
        statusText = "Groq Speech で処理中"
        activeGroqSpeechTask = Task { [weak self] in
            guard let self else {
                return
            }
            await self.processGroqSpeech(job)
        }
    }

    private func processGroqSpeech(_ job: GroqSpeechJob) async {
        defer {
            pendingSegments = max(0, pendingSegments - 1)
            activeGroqSpeechTask = nil
            startNextGroqSpeechIfNeeded()
        }

        do {
            let result = try await groqSpeechService.transcribeSegment(
                samples: job.chunk.samples,
                sampleRate: 16_000,
                language: groqSpeechLanguage,
                prompt: groqSpeechPrompt,
                apiKey: groqAPIKey.trimmingCharacters(in: .whitespacesAndNewlines),
                model: groqSpeechModelIdentifier
            )
            ingestSegment(
                id: UUID().uuidString,
                english: result.text,
                japanese: "",
                trigger: job.chunk.trigger,
                latencyMs: result.latencyMs
            )
        } catch is CancellationError {
            return
        } catch {
            statusText = describeGroqSpeechError(error)
            refreshTranscriptRefinementState()
        }
    }

    private func ingestSegment(
        id: String,
        english: String,
        japanese: String,
        trigger: ChunkTrigger,
        latencyMs: Double
    ) {
        let trimmedEnglish = english.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedJapanese = japanese.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !trimmedEnglish.isEmpty else {
            statusText = "音声が短すぎるためスキップしました"
            refreshTranscriptRefinementState()
            return
        }

        let recentCards = Array(transcriptCards.prefix(6))
        let card = TranscriptCard(
            id: id,
            englishText: trimmedEnglish,
            japaneseText: trimmedJapanese,
            createdAt: Date(),
            trigger: trigger,
            latencyMs: latencyMs
        )
        transcriptCards.insert(card, at: 0)
        trimLiveHistoryIfNeeded()
        if appMode.usesLivePreview {
            livePreviewText = trimmedEnglish
        }
        statusText = if appMode.translationEnabled {
            trimmedJapanese.isEmpty ? "英語字幕を更新しました" : "英日字幕を更新しました"
        } else {
            "英語文字起こしを更新しました"
        }
        persistSnapshot()

        if shouldUseGroqTranscriptRefinement {
            if !appMode.prefersRefinedQuestionAccumulation {
                handlePresenterModeSegment(card)
            }
            enqueueTranscriptRefinement(
                card: card,
                recentCards: recentCards,
                conferenceOverviewNotes: conferenceOverviewNotes,
                currentPresentationAbstract: currentPresentationAbstract,
                groqModel: groqRefinementModel
            )
        } else {
            handlePresenterModeSegment(card)
            transcriptRefinementState = makeInactiveTranscriptRefinementState()
        }
    }

    private var groqSpeechModelIdentifier: String {
        let override = ProcessInfo.processInfo.environment["GROQ_SPEECH_MODEL"]?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return override.isEmpty ? GroqSpeechTranscriptionService.defaultModel : override
    }

    private var groqSpeechLanguage: String? {
        let trimmed = sourceLanguage.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed == "auto" ? nil : trimmed
    }

    private var groqSpeechPrompt: String {
        let sections = [
            "Conference terms: \(normalizedGroqSpeechContext(conferenceOverviewNotes, maxCharacters: 260))",
            "Current talk: \(normalizedGroqSpeechContext(currentPresentationAbstract, maxCharacters: 220))",
            "Recent context: \(recentGroqSpeechContext)",
        ]
        return truncatedGroqSpeechPrompt(
            sections.joined(separator: "\n"),
            maxCharacters: 640
        )
    }

    private var recentGroqSpeechContext: String {
        let recent = transcriptCards
            .prefix(2)
            .reversed()
            .map(\.englishText)
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return recent.isEmpty ? "None" : recent
    }

    private func normalizedGroqSpeechContext(_ text: String, maxCharacters: Int) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return "None"
        }
        return truncatedGroqSpeechPrompt(trimmed, maxCharacters: maxCharacters)
    }

    private func truncatedGroqSpeechPrompt(_ text: String, maxCharacters: Int) -> String {
        guard text.count > maxCharacters else {
            return text
        }
        return String(text.prefix(maxCharacters))
    }

    private func missingGroqOnlineRequirementMessage() -> String {
        if !isNetworkAvailable {
            return "Online QA モードはネットワーク接続が必要です"
        }
        return "Online QA モードは Groq API key が必要です"
    }

    private func shouldAttemptAnswerGeneration(for questionEnglish: String) -> Bool {
        let trimmed = questionEnglish.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return false
        }

        let questionMarkers: Set<String> = [
            "why", "how", "what", "when", "where", "which", "who",
            "could", "would", "can", "do", "does", "did", "is", "are"
        ]
        let tokens = Set(
            trimmed
                .lowercased()
                .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
                .map(String.init)
        )

        if trimmed.count >= 7 {
            return true
        }

        return !tokens.intersection(questionMarkers).isEmpty
    }

    private func describeGroqSpeechError(_ error: Error) -> String {
        if let groqError = error as? GroqClientError {
            return "Groq Speech 失敗: \(groqError.userFacingSummary)"
        }

        let message = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        if message.isEmpty {
            return "Groq Speech 失敗"
        }
        return "Groq Speech 失敗: \(message)"
    }
}
