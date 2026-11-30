import SwiftUI
#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif

extension Color {
    /// The background behind document text on each platform.
    static var textBackground: Color {
        #if os(macOS)
        Color(nsColor: .textBackgroundColor)
        #else
        Color(uiColor: .systemBackground)
        #endif
    }
}

enum Pasteboard {
    static func copy(_ text: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
        #endif
    }

    /// Copies the whole transcript as readable paragraphs, each starting with its time when `timestamps` is on.
    static func copyTranscript(_ cues: [Cue], timestamps: Bool) {
        let gap = AppSettings.shared.paragraphGap
        copy(timestamps ? TranscriptExporter.timestampedText(cues, paragraphGap: gap)
                        : TranscriptExporter.plainText(cues, paragraphGap: gap))
    }
}
