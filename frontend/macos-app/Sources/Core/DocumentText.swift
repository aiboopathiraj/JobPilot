import Foundation
import PDFKit

enum DocumentTextError: LocalizedError, Equatable {
    case unreadable
    case locked
    case noSelectableText

    var errorDescription: String? {
        switch self {
        case .unreadable:
            return "the PDF couldn't be opened"
        case .locked:
            return "the PDF is password-protected"
        case .noSelectableText:
            return "the PDF has no selectable text (it may be a scanned image). Export a text-based PDF, or paste the resume text instead."
        }
    }
}

/// Extracts readable text from resume documents. PDFs are handled with PDFKit
/// so image-free, text-based PDFs work directly; plain text files never touch
/// PDFKit.
enum DocumentText {
    static let maxScanBytes = 12 * 1024 * 1024

    static func isPDF(_ url: URL) -> Bool {
        url.pathExtension.lowercased() == "pdf"
    }

    /// True when the bytes look like a PDF header (`%PDF`).
    static func hasPDFMagic(_ data: Data) -> Bool {
        guard data.count >= 4 else { return false }
        return data[data.startIndex] == 0x25
            && data[data.startIndex + 1] == 0x50
            && data[data.startIndex + 2] == 0x44
            && data[data.startIndex + 3] == 0x46
    }

    /// Reads selectable text from a PDF and normalizes whitespace for
    /// resume analysis. Throws a specific `DocumentTextError` when the PDF is
    /// unreadable, locked, or has no text layer.
    static func pdfText(at url: URL) throws -> String {
        guard let document = PDFDocument(url: url) else {
            throw DocumentTextError.unreadable
        }
        if document.isLocked {
            throw DocumentTextError.locked
        }
        var pages: [String] = []
        let pageCount = document.pageCount
        for index in 0..<pageCount {
            if let pageText = document.page(at: index)?.string, !pageText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                pages.append(pageText)
            }
        }
        let joined = pages.joined(separator: "\n")
        let cleaned = normalize(joined)
        guard !cleaned.isEmpty else {
            throw DocumentTextError.noSelectableText
        }
        return cleaned
    }

    /// Cleans PDF text output: unifies line endings, turns non-breaking and
    /// narrow spaces into spaces, strips form feeds/control junk, trims trailed
    /// whitespace per line and collapses runs of blank lines.
    static func normalize(_ raw: String) -> String {
        var text = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\u{000C}", with: "\n")
            .replacingOccurrences(of: "\u{00A0}", with: " ")
            .replacingOccurrences(of: "\u{202F}", with: " ")
            .replacingOccurrences(of: "\u{200B}", with: "")
            .replacingOccurrences(of: "\t", with: " ")
            .replacingOccurrences(of: "\u{0000}", with: "")
        let lines = text.components(separatedBy: "\n").map { line -> String in
            line
                .split(whereSeparator: { $0 == " " || $0 == "\t" })
                .joined(separator: " ")
        }
        var cleaned: [String] = []
        var lastWasBlank = false
        for line in lines {
            if line.isEmpty {
                if !lastWasBlank, !cleaned.isEmpty { cleaned.append("") }
                lastWasBlank = true
            } else {
                cleaned.append(line)
                lastWasBlank = false
            }
        }
        text = cleaned.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return text
    }
}
