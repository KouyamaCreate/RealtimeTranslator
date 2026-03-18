import Foundation
import RealtimeTranslatorCore

enum AppMode: String, Codable, CaseIterable, Identifiable {
    case audience
    case presenter
    case onlinePresenter
    case transcriptOnly

    var id: String { rawValue }

    var title: String {
        switch self {
        case .audience:
            return "Audience"
        case .presenter:
            return "Presenter"
        case .onlinePresenter:
            return "Online QA"
        case .transcriptOnly:
            return "Transcript"
        }
    }

    var subtitle: String {
        switch self {
        case .audience:
            return "字幕・翻訳重視"
        case .presenter:
            return "回答生成も有効"
        case .onlinePresenter:
            return "Groq STT・補正・回答"
        case .transcriptOnly:
            return "翻訳なし・連続文字起こし"
        }
    }

    var translationEnabled: Bool {
        switch self {
        case .audience, .presenter, .onlinePresenter:
            return true
        case .transcriptOnly:
            return false
        }
    }

    var usesAnswerGeneration: Bool {
        self == .presenter || self == .onlinePresenter
    }

    var usesLivePreview: Bool {
        self == .transcriptOnly
    }

    var usesGroqSpeechRecognition: Bool {
        self == .onlinePresenter
    }

    var prefersRefinedQuestionAccumulation: Bool {
        self == .onlinePresenter
    }
}

struct AudioInputDeviceOption: Identifiable, Equatable, Codable, Sendable {
    let id: String
    let name: String
}

struct TranscriptCard: Identifiable, Equatable, Codable, Sendable {
    let id: String
    let englishText: String
    let japaneseText: String
    let createdAt: Date
    let trigger: ChunkTrigger
    let latencyMs: Double
}

struct PresentationAnswerDraft: Identifiable, Equatable, Codable, Sendable {
    let id: String
    let createdAt: Date
    let questionEnglish: String
    let questionJapanese: String
    let answerEnglish: String
    let answerJapanese: String
    let sourceReferences: [String]
    let backendLabel: String
}

struct TranscriptHistoryArchive: Codable, Sendable {
    let id: String
    let name: String
    let archivedAt: Date
    let appMode: AppMode
    let selectedModel: String
    let sourceLanguage: String
    let conferenceOverviewNotes: String
    let currentPresentationAbstract: String
    let presentationDocumentFilenames: [String]
    let transcripts: [TranscriptCard]
    let answers: [PresentationAnswerDraft]
}

struct AppSnapshot: Codable, Sendable {
    let savedAt: Date
    let appMode: AppMode
    let transcripts: [TranscriptCard]
    let answers: [PresentationAnswerDraft]
    let documents: [PresentationDocumentRecord]
    let selectedModel: String
    let sourceLanguage: String
    let conferenceOverviewNotes: String
    let currentPresentationAbstract: String
    let groqAnswerModel: String
    let groqRefinementModel: String
    let showCaptionPanel: Bool
    let panelOpacity: Double
    let panelScale: Double
    let selectedInputDeviceID: String?
    let inputGainDB: Double
    let speechThreshold: Double
    let silenceHoldSeconds: Double
    let maxChunkSeconds: Double

    init(
        savedAt: Date,
        appMode: AppMode,
        transcripts: [TranscriptCard],
        answers: [PresentationAnswerDraft],
        documents: [PresentationDocumentRecord],
        selectedModel: String,
        sourceLanguage: String,
        conferenceOverviewNotes: String,
        currentPresentationAbstract: String,
        groqAnswerModel: String,
        groqRefinementModel: String,
        showCaptionPanel: Bool,
        panelOpacity: Double,
        panelScale: Double,
        selectedInputDeviceID: String?,
        inputGainDB: Double,
        speechThreshold: Double,
        silenceHoldSeconds: Double,
        maxChunkSeconds: Double
    ) {
        self.savedAt = savedAt
        self.appMode = appMode
        self.transcripts = transcripts
        self.answers = answers
        self.documents = documents
        self.selectedModel = selectedModel
        self.sourceLanguage = sourceLanguage
        self.conferenceOverviewNotes = conferenceOverviewNotes
        self.currentPresentationAbstract = currentPresentationAbstract
        self.groqAnswerModel = groqAnswerModel
        self.groqRefinementModel = groqRefinementModel
        self.showCaptionPanel = showCaptionPanel
        self.panelOpacity = panelOpacity
        self.panelScale = panelScale
        self.selectedInputDeviceID = selectedInputDeviceID
        self.inputGainDB = inputGainDB
        self.speechThreshold = speechThreshold
        self.silenceHoldSeconds = silenceHoldSeconds
        self.maxChunkSeconds = maxChunkSeconds
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        savedAt = try container.decode(Date.self, forKey: .savedAt)
        appMode = try container.decode(AppMode.self, forKey: .appMode)
        transcripts = try container.decode([TranscriptCard].self, forKey: .transcripts)
        answers = try container.decode([PresentationAnswerDraft].self, forKey: .answers)
        documents = try container.decode([PresentationDocumentRecord].self, forKey: .documents)
        selectedModel = try container.decode(String.self, forKey: .selectedModel)
        sourceLanguage = try container.decode(String.self, forKey: .sourceLanguage)
        let legacyConferenceContextNotes = try container.decodeIfPresent(String.self, forKey: .conferenceContextNotes) ?? ""
        conferenceOverviewNotes = try container.decodeIfPresent(String.self, forKey: .conferenceOverviewNotes) ?? legacyConferenceContextNotes
        currentPresentationAbstract = try container.decodeIfPresent(String.self, forKey: .currentPresentationAbstract) ?? ""
        groqAnswerModel = try container.decodeIfPresent(String.self, forKey: .groqAnswerModel) ?? "llama-3.3-70b-versatile"
        groqRefinementModel = try container.decodeIfPresent(String.self, forKey: .groqRefinementModel) ?? "llama-3.3-70b-versatile"
        showCaptionPanel = try container.decode(Bool.self, forKey: .showCaptionPanel)
        panelOpacity = try container.decode(Double.self, forKey: .panelOpacity)
        panelScale = try container.decode(Double.self, forKey: .panelScale)
        selectedInputDeviceID = try container.decodeIfPresent(String.self, forKey: .selectedInputDeviceID)
        inputGainDB = try container.decodeIfPresent(Double.self, forKey: .inputGainDB) ?? 18
        speechThreshold = try container.decodeIfPresent(Double.self, forKey: .speechThreshold) ?? 0.004
        silenceHoldSeconds = try container.decodeIfPresent(Double.self, forKey: .silenceHoldSeconds) ?? 0.85
        maxChunkSeconds = try container.decodeIfPresent(Double.self, forKey: .maxChunkSeconds) ?? 7.0
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(savedAt, forKey: .savedAt)
        try container.encode(appMode, forKey: .appMode)
        try container.encode(transcripts, forKey: .transcripts)
        try container.encode(answers, forKey: .answers)
        try container.encode(documents, forKey: .documents)
        try container.encode(selectedModel, forKey: .selectedModel)
        try container.encode(sourceLanguage, forKey: .sourceLanguage)
        try container.encode(conferenceOverviewNotes, forKey: .conferenceOverviewNotes)
        try container.encode(currentPresentationAbstract, forKey: .currentPresentationAbstract)
        try container.encode(groqAnswerModel, forKey: .groqAnswerModel)
        try container.encode(groqRefinementModel, forKey: .groqRefinementModel)
        try container.encode(showCaptionPanel, forKey: .showCaptionPanel)
        try container.encode(panelOpacity, forKey: .panelOpacity)
        try container.encode(panelScale, forKey: .panelScale)
        try container.encodeIfPresent(selectedInputDeviceID, forKey: .selectedInputDeviceID)
        try container.encode(inputGainDB, forKey: .inputGainDB)
        try container.encode(speechThreshold, forKey: .speechThreshold)
        try container.encode(silenceHoldSeconds, forKey: .silenceHoldSeconds)
        try container.encode(maxChunkSeconds, forKey: .maxChunkSeconds)
    }

    private enum CodingKeys: String, CodingKey {
        case savedAt
        case appMode
        case transcripts
        case answers
        case documents
        case selectedModel
        case sourceLanguage
        case conferenceOverviewNotes
        case currentPresentationAbstract
        case conferenceContextNotes
        case groqAnswerModel
        case groqRefinementModel
        case showCaptionPanel
        case panelOpacity
        case panelScale
        case selectedInputDeviceID
        case inputGainDB
        case speechThreshold
        case silenceHoldSeconds
        case maxChunkSeconds
    }
}
