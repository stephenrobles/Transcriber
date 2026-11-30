import AppIntents
import AVFoundation
import CoreTransferable
import Foundation
import Speech
import UniformTypeIdentifiers

// Shortcuts actions. This file is the same in the App Store build (Mac, iPhone and iPad, branch 1.4 and
// later) and in this direct-download Mac build: both use the bundle identifier fm.beard.Transcriber,
// so a shortcut made with one runs with the other.
//
//   Transcribe Media    an audio or video file in, a Transcript out
//   Export Transcript   a Transcript in, an SRT, WebVTT, text or Markdown file out
//
// A Transcript also offers every format as a text property, so a shortcut can use
// "Transcript ▸ SRT Subtitles" or "Transcript ▸ Text" without the second action.
//
// Type names, parameter names, the format raw values and the language identifiers are saved inside
// people's shortcuts. Add to them freely; never rename or remove one that has shipped.
//
// No title or description here may name Apple: App Store Connect turns away an iPhone build
// whose actions do.

// MARK: - Format

/// The export formats as a Shortcuts choice.
nonisolated enum TranscriptFormat: String, AppEnum {
    case srt = "srt"
    case vtt = "vtt"
    case text = "text"
    case timestampedText = "timestampedText"
    case markdown = "markdown"

    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Transcript Format")
    static let caseDisplayRepresentations: [TranscriptFormat: DisplayRepresentation] = [
        .srt: "SRT Subtitles",
        .vtt: "WebVTT Subtitles",
        .text: "Plain Text",
        .timestampedText: "Text with Timestamps",
        .markdown: "Markdown",
    ]

    var exportFormat: ExportFormat {
        switch self {
        case .srt: .srt
        case .vtt: .vtt
        case .text: .text
        case .timestampedText: .timestampedText
        case .markdown: .markdown
        }
    }
}

// MARK: - Language

/// A spoken language the on-device engine can transcribe. The identifier is the engine's locale
/// identifier ("en_US"), which is what a saved shortcut remembers.
nonisolated struct TranscriptionLanguage: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Language")
    static let defaultQuery = TranscriptionLanguageQuery()

    let id: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(LanguageCatalog.name(Locale(identifier: id)))")
    }
}

nonisolated struct TranscriptionLanguageQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [TranscriptionLanguage] {
        identifiers.map { TranscriptionLanguage(id: $0) }
    }

    func suggestedEntities() async throws -> [TranscriptionLanguage] {
        await Self.supported()
    }

    func entities(matching string: String) async throws -> [TranscriptionLanguage] {
        await Self.supported().filter {
            LanguageCatalog.name(Locale(identifier: $0.id)).localizedCaseInsensitiveContains(string)
        }
    }

    /// Every language either engine offers on this device, by name.
    private static func supported() async -> [TranscriptionLanguage] {
        var identifiers = Set(await SpeechTranscriber.supportedLocales.map(\.identifier))
        identifiers.formUnion(await DictationTranscriber.supportedLocales.map(\.identifier))
        return identifiers
            .sorted { LanguageCatalog.name(Locale(identifier: $0)) < LanguageCatalog.name(Locale(identifier: $1)) }
            .map { TranscriptionLanguage(id: $0) }
    }
}

// MARK: - Transcript

/// The result of Transcribe Media. It lives only inside the running shortcut, and carries the
/// transcript in every format so later actions can pick one without transcribing again.
struct TranscriptEntity: TransientAppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Transcript")

    @Property(title: "Name")
    var name: String

    @Property(title: "Text")
    var text: String

    @Property(title: "Text with Timestamps")
    var timestampedText: String

    @Property(title: "SRT Subtitles")
    var srt: String

    @Property(title: "WebVTT Subtitles")
    var vtt: String

    @Property(title: "Markdown")
    var markdown: String

    @Property(title: "Language")
    var language: String

    @Property(title: "Duration")
    var duration: Measurement<UnitDuration>

    @Property(title: "Word Count")
    var wordCount: Int

    init() {
        name = ""
        text = ""
        timestampedText = ""
        srt = ""
        vtt = ""
        markdown = ""
        language = ""
        duration = Measurement(value: 0, unit: .seconds)
        wordCount = 0
    }

    init(name: String, words: [TranscriptWord], cues: [Cue], duration: TimeInterval, locale: Locale,
         cueSettings: CueSettings, paragraphGap: TimeInterval) {
        self.init()
        self.name = name
        func export(_ format: ExportFormat) -> String {
            guard !cues.isEmpty else { return "" }
            return TranscriptExporter.export(cues, as: format, title: name, cueSettings: cueSettings, paragraphGap: paragraphGap)
        }
        // The text properties end without the file's trailing newline, so they drop cleanly into other text.
        text = export(.text).trimmingCharacters(in: .newlines)
        timestampedText = export(.timestampedText).trimmingCharacters(in: .newlines)
        srt = export(.srt)
        vtt = export(.vtt)
        markdown = export(.markdown)
        language = LanguageCatalog.name(locale)
        self.duration = Measurement(value: duration, unit: .seconds)
        wordCount = words.count
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", subtitle: "\(String(text.prefix(120)))", image: .init(systemName: "text.bubble"))
    }

    /// The contents of the file Export Transcript writes for `format`.
    func contents(as format: TranscriptFormat) -> String {
        switch format {
        case .srt: srt
        case .vtt: vtt
        case .text: text.isEmpty ? "" : text + "\n"
        case .timestampedText: timestampedText.isEmpty ? "" : timestampedText + "\n"
        case .markdown: markdown
        }
    }
}

/// Handing a Transcript straight to an action that wants text (Copy to Clipboard, Create Note) gives the plain text.
extension TranscriptEntity: Transferable {
    static var transferRepresentation: some TransferRepresentation {
        ProxyRepresentation(exporting: \.text)
    }
}

// MARK: - Errors

nonisolated enum TranscriberIntentError: Error, CustomLocalizedStringResourceConvertible {
    case unreadableFile(String)
    case failed(String)

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .unreadableFile(let name): "Transcriber couldn't read “\(name)”."
        case .failed(let message): "\(message)"
        }
    }
}

// MARK: - Transcribe Media

struct TranscribeMediaIntent: AppIntent, ProgressReportingIntent {
    static let title: LocalizedStringResource = "Transcribe Media"
    static let description = IntentDescription(
        "Transcribes the speech in an audio or video file, entirely on this device, and passes the transcript to the next action. Use Export Transcript to get it as an SRT, WebVTT, text or Markdown file, or pick one of the transcript's properties (Text, SRT Subtitles and so on) to use it as text.",
        categoryName: "Transcription",
        searchKeywords: ["transcribe", "transcript", "subtitles", "captions", "srt", "vtt", "speech to text", "dictation"],
        resultValueName: "Transcript"
    )
    // Runs without opening the app. Before the long-running task support in the 27 releases, an
    // iPhone gives a background action about 30 seconds, so there a long recording asks to continue in the app.
    static var supportedModes: IntentModes { [.background, .foreground(.dynamic)] }

    @Parameter(title: "Media", description: "An audio or video file.", supportedContentTypes: [.audio, .movie])
    var media: IntentFile

    @Parameter(title: "Language", description: "The spoken language. Leave it empty to use the language chosen in Transcriber's settings.")
    var language: TranscriptionLanguage?

    static var parameterSummary: some ParameterSummary {
        Summary("Transcribe \(\.$media)") {
            \.$language
        }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<TranscriptEntity> {
        let defaults = await MainActor.run {
            let settings = AppSettings.shared
            return (locale: settings.locale, cueSettings: settings.cueSettings, paragraphGap: settings.paragraphGap)
        }
        let locale = language.map { Locale(identifier: $0.id) } ?? defaults.locale
        let source = try IntentMedia(media)
        defer { source.cleanUp() }

        let duration = (try? await AVURLAsset(url: source.url).load(.duration).seconds) ?? 0
        try await continueInForegroundIfNeeded(duration: duration)

        progress.totalUnitCount = 1000
        progress.localizedDescription = "Transcribing \(source.displayName)"
        let progress = progress
        let url = source.url
        let work: @Sendable () async throws -> [TranscriptWord] = {
            var words: [TranscriptWord] = []
            for try await event in TranscriptionEngine.transcribe(url: url, locale: locale) {
                switch event {
                case .status(let text):
                    progress.localizedAdditionalDescription = text
                case .downloading(let fraction):
                    progress.localizedAdditionalDescription = "Downloading the speech model… \(Int(fraction * 100))%"
                case .progress(let fraction):
                    progress.localizedAdditionalDescription = "Transcribing…"
                    progress.completedUnitCount = max(progress.completedUnitCount, Int64(fraction * 1000))
                case .words(let new):
                    words.append(contentsOf: new)
                case .volatile:
                    break
                }
            }
            return words
        }

        let words: [TranscriptWord]
        do {
            words = try await run(work)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw TranscriberIntentError.failed(error.localizedDescription)
        }
        progress.completedUnitCount = progress.totalUnitCount

        let cues = CueBuilder.cues(from: words, settings: defaults.cueSettings)
        let transcript = TranscriptEntity(name: source.baseName, words: words, cues: cues, duration: duration, locale: locale,
                                          cueSettings: defaults.cueSettings, paragraphGap: defaults.paragraphGap)
        return .result(value: transcript)
    }

    /// On iPhone and iPad the system's long-running task keeps the work alive past the usual
    /// background limit and shows its progress; the Mac has no such limit.
    private func run(_ work: @escaping @Sendable () async throws -> [TranscriptWord]) async throws -> [TranscriptWord] {
        #if os(iOS)
        if #available(iOS 27.0, *) {
            return try await performBackgroundTask(operation: work)
        }
        #endif
        return try await work()
    }

    /// Before iOS 27 a background action is ended after about 30 seconds, which a long recording
    /// outlasts. Bringing Transcriber forward lifts the limit. If that isn't possible here
    /// (a voice-only request, say), the action carries on in the background and does what it can.
    private func continueInForegroundIfNeeded(duration: TimeInterval) async throws {
        #if os(iOS)
        if #unavailable(iOS 27.0), duration > 300, systemContext.currentMode.canContinueInForeground {
            try? await continueInForeground("Transcriber stays open while it transcribes a long recording.", alwaysConfirm: false)
        }
        #endif
    }
}

@available(iOS 27.0, macOS 27.0, *)
extension TranscribeMediaIntent: LongRunningIntent {}

/// The file a shortcut handed over, as a local file the media reader can open: the original
/// where it is reachable, otherwise a temporary copy that is removed afterwards.
nonisolated struct IntentMedia {
    let url: URL
    let displayName: String
    private let access: ScopedAccess?
    private let temporaryFolder: URL?

    init(_ file: IntentFile) throws {
        let fallbackExtension = file.type?.preferredFilenameExtension
        var name = file.filename.isEmpty ? "Media" : file.filename
        if (name as NSString).pathExtension.isEmpty, let fallbackExtension { name += "." + fallbackExtension }
        displayName = name

        if let fileURL = file.fileURL {
            let access = ScopedAccess(url: fileURL)
            if FileManager.default.isReadableFile(atPath: fileURL.path) {
                url = fileURL
                self.access = access
                temporaryFolder = nil
                return
            }
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Shortcuts-" + UUID().uuidString, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let target = folder.appendingPathComponent(name.replacingOccurrences(of: "/", with: "-"))
            try file.data.write(to: target)
            url = target
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw TranscriberIntentError.unreadableFile(name)
        }
        access = nil
        temporaryFolder = folder
    }

    /// The file's name without its extension: the transcript's name.
    var baseName: String {
        let base = (displayName as NSString).deletingPathExtension
        return base.isEmpty ? "Transcript" : base
    }

    func cleanUp() {
        if let temporaryFolder { try? FileManager.default.removeItem(at: temporaryFolder) }
    }
}

// MARK: - Export Transcript

struct ExportTranscriptIntent: AppIntent {
    static let title: LocalizedStringResource = "Export Transcript"
    static let description = IntentDescription(
        "Turns a transcript from Transcribe Media into a file: SRT or WebVTT subtitles, plain text, text with timestamps, or Markdown. The file is named after the media it came from.",
        categoryName: "Transcription",
        searchKeywords: ["export", "subtitles", "captions", "srt", "vtt", "txt", "markdown", "save"],
        resultValueName: "Transcript File"
    )
    static var supportedModes: IntentModes { .background }

    @Parameter(title: "Transcript", description: "The result of Transcribe Media.")
    var transcript: TranscriptEntity

    @Parameter(title: "Format", default: .srt, requestDisambiguationDialog: "Which format?")
    var format: TranscriptFormat

    static var parameterSummary: some ParameterSummary {
        Summary("Export \(\.$transcript) as \(\.$format)")
    }

    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
        let fileExtension = format.exportFormat.fileExtension
        let base = transcript.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = (base.isEmpty ? "Transcript" : base).replacingOccurrences(of: "/", with: "-") + "." + fileExtension
        // .srt has no declared type; asking for one that is plain text keeps the file readable as text everywhere.
        let file = IntentFile(data: Data(transcript.contents(as: format).utf8), filename: name,
                              type: UTType(filenameExtension: fileExtension, conformingTo: .plainText) ?? .plainText)
        return .result(value: file)
    }
}

// MARK: - App Shortcuts

nonisolated struct TranscriberShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: TranscribeMediaIntent(),
            phrases: [
                "Transcribe with \(.applicationName)",
                "Transcribe a file with \(.applicationName)",
            ],
            shortTitle: "Transcribe Media",
            systemImageName: "text.bubble"
        )
    }
}
