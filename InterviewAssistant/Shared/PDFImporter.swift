import Foundation
import PDFKit
#if os(macOS)
import Vision

enum DocumentOCR {
    static func recognize(_ handler: VNImageRequestHandler) throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
        try handler.perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
            .joined(separator: "\n")
    }

    static func recognize(url: URL) throws -> String {
        try recognize(VNImageRequestHandler(url: url, options: [:]))
    }

    static func recognize(page: PDFPage) -> String {
        autoreleasepool {
            let bounds = page.bounds(for: .cropBox)
            let side = max(bounds.width, bounds.height)
            guard side > 0 else { return "" }
            let scale = 2600 / side
            let size = CGSize(width: bounds.width * scale, height: bounds.height * scale)
            let image = page.thumbnail(of: size, for: .cropBox)
            guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return "" }
            return (try? recognize(VNImageRequestHandler(cgImage: cg, options: [:]))) ?? ""
        }
    }
}
#endif

enum PDFImporter {
    static func extractText(from url: URL, maxCharacters: Int? = nil) -> String {
        let didAccess = url.startAccessingSecurityScopedResource()
        defer {
            if didAccess {
                url.stopAccessingSecurityScopedResource()
            }
        }
        guard let document = PDFDocument(url: url) else { return "" }
        var text = ""
        for index in 0..<document.pageCount {
            guard let page = document.page(at: index) else { continue }
            var content = page.string ?? ""
            #if os(macOS)
            if content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                content = DocumentOCR.recognize(page: page)
            }
            #endif
            text += content
            text += "\n"
            if let maxCharacters, text.count >= maxCharacters { break }
        }
        if let maxCharacters, text.count > maxCharacters {
            return String(text.prefix(maxCharacters))
        }
        return text
    }
}
