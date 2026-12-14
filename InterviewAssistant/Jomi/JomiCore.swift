import Foundation
import CoreGraphics

// Offline Jomi (phase 2). A line-for-line port of the Windows core
// (Windows platform/src/InterviewAssistant.App/Services/Jomi/*.cs) so both apps answer the same way.
// Data comes from shared/help and shared/jomi, bundled as folder resources.

// MARK: - Help articles

struct HelpArticle: Equatable, Sendable {
    let id: String
    let title: String
    let questions: [String]
    let keywords: [String]
    let actions: [String]
    let body: String
}

enum HelpArticleParser {
    /// Reads the small front-matter subset the help files use (see shared/jomi/README.md). Nil when malformed.
    static func parse(_ text: String) -> HelpArticle? {
        var normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        if normalized.hasPrefix("\u{FEFF}") { normalized.removeFirst() }
        guard normalized.hasPrefix("---\n") else { return nil }
        let afterOpen = normalized.index(normalized.startIndex, offsetBy: 4)
        guard let close = normalized.range(of: "\n---", range: afterOpen..<normalized.endIndex) else { return nil }
        let header = String(normalized[afterOpen..<close.lowerBound])
        var body = ""
        if let lineEnd = normalized[close.upperBound...].firstIndex(of: "\n") {
            body = String(normalized[normalized.index(after: lineEnd)...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        var id = "", title = ""
        var questions: [String] = [], keywords: [String] = [], actions: [String] = []
        var inQuestions = false
        for raw in header.components(separatedBy: "\n") {
            let line = raw.trimmingTrailingWhitespace()
            if line.isEmpty { continue }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("- "), inQuestions {
                let value = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                if !value.isEmpty { questions.append(value) }
                continue
            }
            guard let colon = line.firstIndex(of: ":"), colon != line.startIndex else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces)
            let rest = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            inQuestions = false
            switch key {
            case "id": id = rest
            case "title": title = rest
            case "questions": inQuestions = true
            case "keywords": keywords += splitList(rest)
            case "actions": actions += splitList(rest)
            default: break
            }
        }
        guard !id.isEmpty, !title.isEmpty else { return nil }
        return HelpArticle(id: id, title: title, questions: questions, keywords: keywords, actions: actions, body: body)
    }

    private static func splitList(_ value: String) -> [String] {
        value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
}

private extension String {
    func trimmingTrailingWhitespace() -> String {
        var result = self
        while let last = result.last, last.isWhitespace { result.removeLast() }
        return result
    }
}

/// Tokens for offline matching: CJK character bigrams and Latin words, without filler words.
enum JomiText {
    // Question words, pronouns and particles: they say nothing about which feature is meant.
    private static let stopChars = Set("怎么吗呢吧啊呀了的我你他她它是在和与或要想可以这那哪个些什如何为样请嘛哦嗯")

    private static let stopWords: Set<String> = [
        "i", "me", "my", "mine", "the", "a", "an", "to", "do", "does", "did", "is", "are", "was", "be", "am", "how", "what", "where",
        "why", "which", "who", "can", "could", "would", "should", "will", "it", "its", "in", "on", "of", "for", "and", "or", "with",
        "this", "that", "you", "your", "there", "have", "has", "please", "jomi", "app", "use", "using", "want", "need", "get", "any",
        "some", "not", "no", "dont", "doesnt", "isnt", "cant", "won't", "wont", "from", "at", "by", "if", "so", "just", "about", "up",
        "set", "make", "anything",
    ]

    static func isCJK(_ character: Character) -> Bool {
        guard let scalar = character.unicodeScalars.first else { return false }
        return (0x3400...0x9FFF).contains(scalar.value) || (0xF900...0xFAFF).contains(scalar.value)
    }

    static func normalize(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    static func containsCJK(_ text: String) -> Bool { text.contains(where: isCJK) }

    static func tokens(_ text: String) -> Set<String> {
        var tokens = Set<String>()
        var segment: [Character] = []
        var word = ""

        func flushSegment() {
            if segment.count == 1 { tokens.insert(String(segment)) }
            if segment.count > 1 {
                for index in 0..<(segment.count - 1) { tokens.insert(String(segment[index...index + 1])) }
            }
            segment.removeAll()
        }
        func flushWord() {
            guard !word.isEmpty else { return }
            let value = word.trimmingCharacters(in: CharacterSet(charactersIn: ".+#-"))
            word = ""
            guard !value.isEmpty, !stopWords.contains(value) else { return }
            tokens.insert(stem(value))
        }

        for character in normalize(text) {
            if isCJK(character) {
                flushWord()
                if stopChars.contains(character) { flushSegment() } else { segment.append(character) }
            } else if character.isLetter || character.isNumber || ".+#'".contains(character) {
                flushSegment()
                if character != "'" { word.append(character) }
            } else {
                flushSegment()
                flushWord()
            }
        }
        flushSegment()
        flushWord()
        return tokens
    }

    /// Very small English stemmer: enough that "files"/"file", "settings"/"setting" meet.
    private static func stem(_ value: String) -> String {
        if value.count > 4, value.hasSuffix("ies") { return String(value.dropLast(3)) + "y" }
        if value.count > 3, value.hasSuffix("s"), !value.hasSuffix("ss") { return String(value.dropLast()) }
        return value
    }
}

struct HelpMatch { let article: HelpArticle; let score: Double }

struct HelpSearchResult {
    let answer: HelpArticle?
    let suggestions: [HelpArticle]
}

/// Embeds texts (true = as queries) with the local model, or returns nil when it is unavailable.
typealias JomiEmbedder = @Sendable ([String], Bool) -> [[Float]]?

/// Offline help retrieval: lexical matching decides; when it is not confident and the local embedding model is
/// available, the semantic ranking fills the "did you mean" list. Same scores and thresholds as Windows.
final class HelpRetriever: @unchecked Sendable {
    static let answerThreshold = 0.45
    static let suggestThreshold = 0.18
    static let semanticSuggestFloor = 0.80

    private struct Prepared {
        let article: HelpArticle
        let units: [Set<String>]
        let all: Set<String>
        let cjkKeywords: [String]
        let latinKeywords: [Set<String>]
    }

    private let prepared: [Prepared]
    private let embed: JomiEmbedder?
    private let lock = NSLock()
    private var articleVectors: [[Float]]?

    init(articles: [HelpArticle], embed: JomiEmbedder? = nil) {
        self.embed = embed
        prepared = articles.map { article in
            var units = [JomiText.tokens(article.title)]
            units += article.questions.map(JomiText.tokens)
            var all = units.reduce(into: Set<String>()) { $0.formUnion($1) }
            for keyword in article.keywords { all.formUnion(JomiText.tokens(keyword)) }
            let cjk = article.keywords.filter(JomiText.containsCJK).map(JomiText.normalize)
            let latin = article.keywords.filter { !JomiText.containsCJK($0) }.map(JomiText.tokens).filter { !$0.isEmpty }
            return Prepared(article: article, units: units, all: all, cjkKeywords: cjk, latinKeywords: latin)
        }
    }

    var articles: [HelpArticle] { prepared.map(\.article) }

    func find(_ id: String) -> HelpArticle? { prepared.first { $0.article.id == id }?.article }

    /// Lexical scores, best first.
    func rank(_ query: String) -> [HelpMatch] {
        let tokens = JomiText.tokens(query)
        let normalized = JomiText.normalize(query)
        guard !tokens.isEmpty else { return [] }
        return prepared
            .map { HelpMatch(article: $0.article, score: Self.score($0, tokens, normalized)) }
            .sorted { $0.score > $1.score }
    }

    private static func score(_ item: Prepared, _ query: Set<String>, _ normalized: String) -> Double {
        var best = 0.0
        for unit in item.units where !unit.isEmpty {
            let shared = unit.intersection(query).count
            best = max(best, 2.0 * Double(shared) / Double(unit.count + query.count))
        }
        let coverage = Double(query.intersection(item.all).count) / Double(query.count)
        let hits = item.cjkKeywords.filter { $0.count >= 2 && normalized.contains($0) }.count
            + item.latinKeywords.filter { $0.isSubset(of: query) }.count
        return 0.55 * best + 0.3 * coverage + min(0.3, 0.12 * Double(hits))
    }

    func search(_ query: String) -> HelpSearchResult {
        let ranked = rank(query)
        if let top = ranked.first {
            let second = ranked.count > 1 ? ranked[1].score : 0
            if top.score >= Self.answerThreshold, top.score >= 0.7 || second < top.score * 0.85 {
                return HelpSearchResult(answer: top.article, suggestions: [])
            }
        }
        var suggestions = Array(ranked.filter { $0.score >= Self.suggestThreshold }.prefix(3).map(\.article))
        if suggestions.count < 3 {
            for article in semanticRank(query) where suggestions.count < 3 && !suggestions.contains(article) {
                suggestions.append(article)
            }
        }
        return HelpSearchResult(answer: nil, suggestions: suggestions)
    }

    private func semanticRank(_ query: String) -> [HelpArticle] {
        guard let embed, !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        lock.lock()
        if articleVectors == nil {
            articleVectors = embed(prepared.map { "passage: " + $0.article.title + "\n" + $0.article.questions.joined(separator: "\n") }, false)
        }
        let vectors = articleVectors
        lock.unlock()
        guard let vectors, vectors.count == prepared.count, let queryVector = embed([query], true)?.first else { return [] }
        return zip(prepared, vectors)
            .map { ($0.article, Self.cosine($1, queryVector)) }
            .filter { $0.1 >= Self.semanticSuggestFloor }
            .sorted { $0.1 > $1.1 }
            .map { $0.0 }
    }

    private static func cosine(_ left: [Float], _ right: [Float]) -> Double {
        guard left.count == right.count, !left.isEmpty else { return 0 }
        var dot = 0.0, a = 0.0, b = 0.0
        for index in left.indices {
            dot += Double(left[index] * right[index])
            a += Double(left[index] * left[index])
            b += Double(right[index] * right[index])
        }
        return a == 0 || b == 0 ? 0 : dot / (a * b).squareRoot()
    }
}

// MARK: - Spec (strings, errors, intents)

struct JomiStrings {
    private struct File: Decodable { let zh: [String: String]; let en: [String: String] }
    private let zh: [String: String]
    private let en: [String: String]

    init(json: Data) throws {
        let file = try JSONDecoder().decode(File.self, from: json)
        zh = file.zh
        en = file.en
    }

    func keys(chinese: Bool) -> [String] { Array((chinese ? zh : en).keys) }

    func has(_ key: String) -> Bool { zh[key] != nil || en[key] != nil }

    func get(_ key: String, chinese: Bool, _ args: [String] = []) -> String {
        var value = (chinese ? zh[key] : en[key]) ?? en[key] ?? key
        for (index, arg) in args.enumerated() { value = value.replacingOccurrences(of: "{\(index)}", with: arg) }
        return value
    }
}

struct JomiErrorEntry: Sendable {
    let code: String
    let whereZh: String, whereEn: String
    let causeZh: String, causeEn: String
    let stepsZh: [String], stepsEn: [String]
    let actions: [String]
    let helpId: String?

    func whereText(chinese: Bool) -> String { chinese ? whereZh : whereEn }
    func cause(chinese: Bool) -> String { chinese ? causeZh : causeEn }
    func steps(chinese: Bool) -> [String] { chinese ? stepsZh : stepsEn }
}

struct JomiErrorCatalog {
    private struct Localized: Decodable { let zh: String; let en: String }
    private struct LocalizedList: Decodable { let zh: [String]; let en: [String] }
    private struct Entry: Decodable {
        let code: String
        let `where`: Localized
        let cause: Localized
        let steps: LocalizedList
        let actions: [String]?
        let helpId: String?
    }
    private struct File: Decodable { let errors: [Entry] }

    private let entries: [String: JomiErrorEntry]

    init(json: Data) throws {
        let file = try JSONDecoder().decode(File.self, from: json)
        var entries: [String: JomiErrorEntry] = [:]
        for item in file.errors {
            entries[item.code] = JomiErrorEntry(
                code: item.code, whereZh: item.`where`.zh, whereEn: item.`where`.en, causeZh: item.cause.zh, causeEn: item.cause.en,
                stepsZh: item.steps.zh, stepsEn: item.steps.en, actions: item.actions ?? [], helpId: item.helpId)
        }
        self.entries = entries
    }

    var codes: [String] { Array(entries.keys) }

    func get(_ code: String?) -> JomiErrorEntry? { code.flatMap { entries[$0] } }

    /// 401/403 → ai.401, 402/429 → ai.429, 5xx → ai.server. Other statuses are not explained.
    static func code(forHTTPStatus status: Int) -> String? {
        switch status {
        case 401, 403: return "ai.401"
        case 402, 429: return "ai.429"
        case 500...599: return "ai.server"
        default: return nil
        }
    }

    /// Maps an AI request failure to a catalog code; nil for cancellations and errors Jomi cannot explain.
    /// AIService throws NSError(domain: "InterviewAssistant", code: <HTTP status>) for HTTP failures.
    static func code(forAIError error: Error) -> String? {
        if error is CancellationError { return nil }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .cancelled: return nil
            case .timedOut, .cannotConnectToHost, .cannotFindHost, .notConnectedToInternet, .networkConnectionLost, .dnsLookupFailed,
                 .secureConnectionFailed:
                return "ai.timeout"
            default: return nil
            }
        }
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain {
            return code(forAIError: URLError(URLError.Code(rawValue: nsError.code)))
        }
        if nsError.domain == "InterviewAssistant" { return code(forHTTPStatus: nsError.code) }
        return nil
    }
}

struct JomiIntent: Equatable {
    let id: String
    var code: String? = nil
    var fallbackActions: [String] = []
    /// For a settings request: the setting key (jomi, capture, dock, theme, language).
    var setting: String? = nil
    /// The value the user asked for, or nil when they only asked about it.
    var value: String? = nil
    static let help = JomiIntent(id: "help")
}

/// shared/jomi/intents.json: ordered keyword rules that run before help retrieval.
struct JomiIntentRouter {
    private struct Rule: Decodable {
        let id: String
        let exact: Bool?
        let patterns: [String]
        let codePattern: String?
        let requiresUnreadError: Bool?
        let skipWhenHowQuestion: Bool?
        let needsAI: Bool?
        let fallbackActions: [String]?
        let setting: String?
        let values: [String: [String]]?
    }
    private struct SettingWords: Decodable { let question: [String]?; let command: [String]? }
    private struct File: Decodable { let howWords: [String]; let settingWords: SettingWords?; let intents: [Rule] }

    private struct Prepared {
        let rule: Rule
        let patterns: [String]
        let code: NSRegularExpression?
    }

    private let rules: [Prepared]
    private let howWords: [String]
    // Kept with their spaces: "will " must not match "willing".
    private let questionWords: [String]
    private let commandWords: [String]

    init(json: Data) throws {
        let file = try JSONDecoder().decode(File.self, from: json)
        howWords = file.howWords.filter { !$0.isEmpty }
        questionWords = (file.settingWords?.question ?? []).map { $0.lowercased() }.filter { !$0.isEmpty }
        commandWords = (file.settingWords?.command ?? []).map { $0.lowercased() }.filter { !$0.isEmpty }
        rules = file.intents.map { rule in
            Prepared(rule: rule,
                     patterns: rule.patterns.map(JomiText.normalize).filter { !$0.isEmpty },
                     code: rule.codePattern.flatMap { try? NSRegularExpression(pattern: $0) })
        }
    }

    /// Lower-cased, trimmed, without trailing punctuation.
    static func clean(_ text: String) -> String {
        var value = JomiText.normalize(text)
        while let last = value.last, "?？!！.。~～,， ".contains(last) { value.removeLast() }
        return value
    }

    /// The request part of a message: its first line, up to a colon ("加到 Java 知识库：HashMap 是什么？" → "加到 Java 知识库").
    static func head(_ text: String) -> String {
        var head = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let newline = head.firstIndex(where: { $0 == "\n" || $0 == "\r\n" }) { head = String(head[..<newline]) }
        let characters = Array(head)
        for index in characters.indices {
            let character = characters[index]
            let isURL = index + 2 < characters.count && characters[index + 1] == "/" && characters[index + 2] == "/"
            if character == "：" || (character == ":" && !isURL) {
                return index == 0 ? head : String(characters[..<index])
            }
        }
        return head
    }

    /// "How / where / why" in the request part only: pasted content may well contain "是什么".
    func isHowQuestion(_ text: String) -> Bool {
        let padded = " " + Self.clean(Self.head(text)) + " "
        return howWords.contains { Self.hasHowWord(padded, $0) }
    }

    /// English how-words need a word start: "show me" is not "how ".
    private static func hasHowWord(_ padded: String, _ word: String) -> Bool {
        guard let first = word.unicodeScalars.first, first.isASCII, CharacterSet.letters.contains(first) else { return padded.contains(word) }
        var searchStart = padded.startIndex
        while let range = padded.range(of: word, range: searchStart..<padded.endIndex) {
            if range.lowerBound == padded.startIndex { return true }
            let before = padded[padded.index(before: range.lowerBound)]
            if !(before.isASCII && (before.isLetter || before.isNumber)) { return true }
            searchStart = padded.index(after: range.lowerBound)
        }
        return false
    }

    func route(_ text: String, hasUnreadError: Bool) -> JomiIntent {
        let clean = Self.clean(text)
        guard !clean.isEmpty else { return .help }
        let how = isHowQuestion(text)
        for item in rules {
            let rule = item.rule
            if rule.requiresUnreadError == true, !hasUnreadError { continue }
            if rule.skipWhenHowQuestion == true, how { continue }
            var code: String?
            if let regex = item.code,
               let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
               let range = Range(match.range, in: text) {
                code = text[range].uppercased()
            }
            let matched = code != nil || (rule.exact == true
                ? item.patterns.contains(clean)
                : item.patterns.contains { Self.contains(clean, $0) })
            if matched {
                return JomiIntent(id: rule.id, code: code, fallbackActions: rule.fallbackActions ?? [],
                                  setting: rule.setting, value: rule.setting == nil ? nil : wantedValue(rule, text))
            }
        }
        return .help
    }

    /// The values a setting can take.
    func settingValues(_ setting: String) -> [String] {
        (rules.first { $0.rule.setting == setting }?.rule.values ?? [:]).keys.sorted()
    }

    /// The value a settings request asks for: the value whose longest word appears in the text ("取消隐藏" beats "隐藏").
    /// Nil when no value word appears, or when the text is only a question ("共享屏幕会被看到吗？").
    private func wantedValue(_ rule: Rule, _ text: String) -> String? {
        guard let values = rule.values, !values.isEmpty else { return nil }
        let lower = " " + JomiText.normalize(text) + " "
        let asking = questionWords.contains { lower.contains($0) }
        let commanding = commandWords.contains { lower.contains($0) }
        if asking && !commanding { return nil }
        var best: String?
        var bestLength = 0
        for value in values.keys.sorted() {
            for word in values[value] ?? [] {
                let clean = JomiText.normalize(word)
                if !clean.isEmpty, clean.count > bestLength, Self.containsWord(lower, clean) { best = value; bestLength = clean.count }
            }
        }
        return best
    }

    /// Like `contains`, but only ASCII letters and digits break a word ("ai" matches in "ai模式").
    private static func containsWord(_ text: String, _ word: String) -> Bool {
        if JomiText.containsCJK(word) { return text.contains(word) }
        func ascii(_ character: Character) -> Bool { character.isASCII && (character.isLetter || character.isNumber) }
        var searchStart = text.startIndex
        while let range = text.range(of: word, range: searchStart..<text.endIndex) {
            let before = range.lowerBound == text.startIndex || !ascii(text[text.index(before: range.lowerBound)])
            let after = range.upperBound == text.endIndex || !ascii(text[range.upperBound])
            if before && after { return true }
            searchStart = text.index(after: range.lowerBound)
        }
        return false
    }

    /// ASCII patterns must match whole words ("bug" not in "debug"); CJK patterns match anywhere.
    private static func contains(_ text: String, _ pattern: String) -> Bool {
        if JomiText.containsCJK(pattern) { return text.contains(pattern) }
        var searchStart = text.startIndex
        while let range = text.range(of: pattern, range: searchStart..<text.endIndex) {
            let before = range.lowerBound == text.startIndex || !isWordCharacter(text[text.index(before: range.lowerBound)])
            let after = range.upperBound == text.endIndex || !isWordCharacter(text[range.upperBound])
            if before && after { return true }
            searchStart = text.index(after: range.lowerBound)
        }
        return false
    }

    private static func isWordCharacter(_ character: Character) -> Bool { character.isLetter || character.isNumber }
}

/// Everything Jomi reads from shared/: help in both languages, strings, errors and intents.
struct JomiBundle {
    let helpZh: [HelpArticle]
    let helpEn: [HelpArticle]
    let strings: JomiStrings
    let errors: JomiErrorCatalog
    let intents: JomiIntentRouter

    /// - Parameter directory: a folder containing `help/<lang>/*.md` and `jomi/*.json` (the app bundle's resources).
    static func load(from directory: URL) throws -> JomiBundle {
        func articles(_ language: String) -> [HelpArticle] {
            let folder = directory.appendingPathComponent("help/\(language)", isDirectory: true)
            let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            return files.filter { $0.pathExtension == "md" }
                .compactMap { try? String(contentsOf: $0, encoding: .utf8) }
                .compactMap(HelpArticleParser.parse)
                .sorted { $0.id < $1.id }
        }
        func spec(_ name: String) throws -> Data {
            try Data(contentsOf: directory.appendingPathComponent("jomi/\(name)"))
        }
        return JomiBundle(
            helpZh: articles("zh"),
            helpEn: articles("en"),
            strings: try JomiStrings(json: spec("strings.json")),
            errors: try JomiErrorCatalog(json: spec("errors.json")),
            intents: try JomiIntentRouter(json: spec("intents.json")))
    }

    /// - Parameter files: relative paths such as `help/zh/ai-model.md` and `jomi/strings.json` (an online content package).
    static func load(files: [String: String]) throws -> JomiBundle {
        func articles(_ language: String) -> [HelpArticle] {
            files.filter { $0.key.hasPrefix("help/\(language)/") && $0.key.hasSuffix(".md") }
                .compactMap { HelpArticleParser.parse($0.value) }
                .sorted { $0.id < $1.id }
        }
        func spec(_ name: String) throws -> Data {
            guard let text = files["jomi/" + name] else { throw JomiContentError.invalid("Missing jomi/" + name) }
            return Data(text.utf8)
        }
        return JomiBundle(
            helpZh: articles("zh"),
            helpEn: articles("en"),
            strings: try JomiStrings(json: spec("strings.json")),
            errors: try JomiErrorCatalog(json: spec("errors.json")),
            intents: try JomiIntentRouter(json: spec("intents.json")))
    }
}

/// Immutable after loading; NSRegularExpression is safe to share for matching.
extension JomiBundle: @unchecked Sendable {}

// MARK: - Online content

enum JomiContentError: Error, LocalizedError {
    case invalid(String)
    var errorDescription: String? {
        switch self { case .invalid(let message): return message }
    }
}

/// Jomi's help and spec as served by the support Worker (GET /v1/jomi/content), so answers can change without
/// a new release. Same format as the Windows `JomiContentPackage`. The bundled copy is always the fallback.
struct JomiContentPackage: Sendable {
    /// The package layout this app understands; the Worker answers 404 for other formats.
    static let format = 1
    static let maxBytes = 4 * 1024 * 1024
    private static let specFiles: Set<String> = ["jomi/strings.json", "jomi/errors.json", "jomi/intents.json"]

    let version: String
    let files: [String: String]
    /// The original bytes, stored as the local cache.
    let data: Data

    static func parse(_ data: Data) throws -> JomiContentPackage {
        guard data.count <= maxBytes else { throw JomiContentError.invalid("Jomi content is too large.") }
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw JomiContentError.invalid("Jomi content is not an object.")
        }
        guard (root["format"] as? NSNumber)?.intValue == format else { throw JomiContentError.invalid("Unsupported Jomi content format.") }
        let version = root["version"] as? String ?? ""
        guard version.range(of: "^[A-Za-z0-9._-]{1,64}$", options: .regularExpression) != nil else {
            throw JomiContentError.invalid("Invalid Jomi content version.")
        }
        guard let list = root["files"] as? [String: Any] else { throw JomiContentError.invalid("Jomi content has no files.") }
        var files: [String: String] = [:]
        for (path, value) in list {
            // Only the paths the app reads; anything else is ignored.
            guard let text = value as? String else { continue }
            let isHelp = path.range(of: "^help/(zh|en)/[A-Za-z0-9._-]+\\.md$", options: .regularExpression) != nil
            if isHelp || specFiles.contains(path) { files[path] = text }
        }
        return JomiContentPackage(version: version, files: files, data: data)
    }

    /// Builds the bundle and checks it can replace `bundled`; throws when it cannot.
    func bundle(replacing bundled: JomiBundle) throws -> JomiBundle {
        let bundle = try JomiBundle.load(files: files)
        guard !bundle.helpZh.isEmpty, !bundle.helpEn.isEmpty else { throw JomiContentError.invalid("Jomi content has no help articles.") }
        // Every text this app version shows must still exist, in both languages.
        for chinese in [true, false] {
            let keys = Set(bundle.strings.keys(chinese: chinese))
            if let missing = bundled.strings.keys(chinese: chinese).first(where: { !keys.contains($0) }) {
                throw JomiContentError.invalid("Jomi content is missing the text \"\(missing)\".")
            }
        }
        return bundle
    }
}

/// Downloads newer Jomi content and keeps the last good copy on this device. Sends nothing about the user:
/// a plain GET with If-None-Match. Every failure leaves the current content in place.
final class JomiContentUpdater: @unchecked Sendable {
    static let minInterval: TimeInterval = 10 * 60

    private let endpoint: URL
    private let cacheURL: URL
    private let bundled: JomiBundle
    private let session: URLSession
    private let lock = NSLock()
    private var lastCheck = Date.distantPast
    private var running = false
    private var version: String?

    init(endpoint: URL, cacheDirectory: URL, bundled: JomiBundle, session: URLSession = .shared) {
        self.endpoint = endpoint
        cacheURL = cacheDirectory.appendingPathComponent("jomi-content.json")
        self.bundled = bundled
        self.session = session
    }

    /// Version of the downloaded content in use, or nil while the bundled copy is used.
    var currentVersion: String? { lock.withLock { version } }

    /// The content downloaded earlier, if it is still usable with this app; nil otherwise.
    func loadCached() -> JomiBundle? {
        guard let data = try? Data(contentsOf: cacheURL) else { return nil }
        do {
            let package = try JomiContentPackage.parse(data)
            let bundle = try package.bundle(replacing: bundled)
            lock.withLock { version = package.version }
            return bundle
        } catch {
            NSLog("[Jomi] content cache ignored: %@", error.localizedDescription)
            return nil
        }
    }

    /// Asks the Worker for newer content (at most every `minInterval` unless forced).
    /// Returns the new bundle, or nil when nothing changed or anything failed.
    func check(force: Bool = false) async -> JomiBundle? {
        let now = Date()
        let start: (go: Bool, known: String?) = lock.withLock {
            guard !running, force || now.timeIntervalSince(lastCheck) >= Self.minInterval else { return (false, nil) }
            running = true
            lastCheck = now
            return (true, version)
        }
        guard start.go else { return nil }
        let known = start.known
        defer { lock.withLock { running = false } }

        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("Jomi", forHTTPHeaderField: "User-Agent")
        if let known { request.setValue("\"\(known)\"", forHTTPHeaderField: "If-None-Match") }
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200, data.count <= JomiContentPackage.maxBytes else { return nil }
            let package = try JomiContentPackage.parse(data)
            guard package.version != known else { return nil }
            let bundle = try package.bundle(replacing: bundled)
            try FileManager.default.createDirectory(at: cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try package.data.write(to: cacheURL, options: .atomic)
            lock.withLock { version = package.version }
            NSLog("[Jomi] content updated to %@", package.version)
            return bundle
        } catch {
            NSLog("[Jomi] content check failed: %@", error.localizedDescription)
            return nil
        }
    }
}

// MARK: - Messages

struct JomiSuggestion: Codable, Hashable, Sendable {
    var label: String
    var articleId: String?
    var query: String?
}

enum JomiCardKind: String, Codable, Sendable { case feedback, prepare, interview, kbImport, companyInfo, kbText, kbCreate }

enum JomiCardState: String, Codable, Sendable { case draft, sending, sent, failed, cancelled, done }

/// A confirmation card. Nothing it describes happens until the user clicks its confirm button.
struct JomiCard: Codable, Hashable, Sendable {
    var kind: JomiCardKind = .feedback
    var state: JomiCardState = .draft
    var issue: String = ""
    var includeLogs: Bool = true
    var resultCode: String?
    var interviewId: String?
    var interviewTitle: String?
    var interviewDraft: JomiInterviewDraft?
    var calendarSync = true
    var hasConflict = false
    var importFiles: [JomiImportFilePreview]?
    var importPlan: JomiImportPlan?
    var companyInfoMarkdown: String?
    var sourceURL: String?
    // kbText: pasted text for a knowledge base. kbTargetId nil means "new knowledge base named kbNewName".
    var kbTargetId: String?
    var kbNewName: String?
    var kbEntryTitle: String?
    var kbEntryContent: String?
    var kbRecommended = false
    var kbBind = false
    /// kbCreate: the name is kbNewName.
    var kbDescription: String?
    /// interview: the text the draft was read from, so a follow-up ("是百度公司的") can refine it.
    var draftSource: String?

    init(kind: JomiCardKind = .feedback, state: JomiCardState = .draft, issue: String = "", includeLogs: Bool = true,
         resultCode: String? = nil, interviewId: String? = nil, interviewTitle: String? = nil,
         interviewDraft: JomiInterviewDraft? = nil, calendarSync: Bool = true, hasConflict: Bool = false,
         importFiles: [JomiImportFilePreview]? = nil, importPlan: JomiImportPlan? = nil,
         companyInfoMarkdown: String? = nil, sourceURL: String? = nil,
         kbTargetId: String? = nil, kbNewName: String? = nil, kbEntryTitle: String? = nil, kbEntryContent: String? = nil,
         kbRecommended: Bool = false, kbBind: Bool = false, kbDescription: String? = nil, draftSource: String? = nil) {
        self.kind = kind; self.state = state; self.issue = issue; self.includeLogs = includeLogs
        self.resultCode = resultCode; self.interviewId = interviewId; self.interviewTitle = interviewTitle
        self.interviewDraft = interviewDraft; self.calendarSync = calendarSync; self.hasConflict = hasConflict
        self.importFiles = importFiles; self.importPlan = importPlan
        self.companyInfoMarkdown = companyInfoMarkdown; self.sourceURL = sourceURL
        self.kbTargetId = kbTargetId; self.kbNewName = kbNewName; self.kbEntryTitle = kbEntryTitle
        self.kbEntryContent = kbEntryContent; self.kbRecommended = kbRecommended; self.kbBind = kbBind
        self.kbDescription = kbDescription; self.draftSource = draftSource
    }

    private enum CodingKeys: String, CodingKey {
        case kind, state, issue, includeLogs, resultCode, interviewId, interviewTitle, interviewDraft,
             calendarSync, hasConflict, importFiles, importPlan, companyInfoMarkdown, sourceURL,
             kbTargetId, kbNewName, kbEntryTitle, kbEntryContent, kbRecommended, kbBind, kbDescription, draftSource
    }

    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        kind = try box.decodeIfPresent(JomiCardKind.self, forKey: .kind) ?? .feedback
        state = try box.decodeIfPresent(JomiCardState.self, forKey: .state) ?? .draft
        issue = try box.decodeIfPresent(String.self, forKey: .issue) ?? ""
        includeLogs = try box.decodeIfPresent(Bool.self, forKey: .includeLogs) ?? true
        resultCode = try box.decodeIfPresent(String.self, forKey: .resultCode)
        interviewId = try box.decodeIfPresent(String.self, forKey: .interviewId)
        interviewTitle = try box.decodeIfPresent(String.self, forKey: .interviewTitle)
        interviewDraft = try box.decodeIfPresent(JomiInterviewDraft.self, forKey: .interviewDraft)
        calendarSync = try box.decodeIfPresent(Bool.self, forKey: .calendarSync) ?? true
        hasConflict = try box.decodeIfPresent(Bool.self, forKey: .hasConflict) ?? false
        importFiles = try box.decodeIfPresent([JomiImportFilePreview].self, forKey: .importFiles)
        importPlan = try box.decodeIfPresent(JomiImportPlan.self, forKey: .importPlan)
        companyInfoMarkdown = try box.decodeIfPresent(String.self, forKey: .companyInfoMarkdown)
        sourceURL = try box.decodeIfPresent(String.self, forKey: .sourceURL)
        kbTargetId = try box.decodeIfPresent(String.self, forKey: .kbTargetId)
        kbNewName = try box.decodeIfPresent(String.self, forKey: .kbNewName)
        kbEntryTitle = try box.decodeIfPresent(String.self, forKey: .kbEntryTitle)
        kbEntryContent = try box.decodeIfPresent(String.self, forKey: .kbEntryContent)
        kbRecommended = try box.decodeIfPresent(Bool.self, forKey: .kbRecommended) ?? false
        kbBind = try box.decodeIfPresent(Bool.self, forKey: .kbBind) ?? false
        kbDescription = try box.decodeIfPresent(String.self, forKey: .kbDescription)
        draftSource = try box.decodeIfPresent(String.self, forKey: .draftSource)
    }
}

enum JomiMood: String, Sendable { case idle, listen, think, speak, success, oops }

struct JomiMessage: Codable, Identifiable, Hashable, Sendable {
    var id = UUID().uuidString
    /// "user" or "jomi".
    var role = "jomi"
    var text = ""
    var source: String?
    var actions: [String] = []
    var suggestions: [JomiSuggestion] = []
    var card: JomiCard?
    /// Prefill for a feedback draft opened from this message (the unanswered question, or the error).
    var feedbackPrefill: String?
    var createdAt = Date()
    /// Sprite mood when this message appears. Not persisted.
    var mood: String = JomiMood.speak.rawValue
    /// What Jomi did to reach this reply ("理解你的意思：…", "请 AI 模型思考…"), shown folded under it.
    var steps: [String]?
    var thinkSeconds: Double?
    /// The live "thinking" bubble while Jomi works. Never saved.
    var isPending = false

    var isUser: Bool { role == "user" }

    static func user(_ text: String) -> JomiMessage { JomiMessage(role: "user", text: text) }

    private enum CodingKeys: String, CodingKey {
        case id, role, text, source, actions, suggestions, card, feedbackPrefill, createdAt, steps, thinkSeconds
    }
}

struct JomiInterviewInfo: Sendable {
    let id: String
    let title: String
    let startAt: Date
}

struct JomiFeedbackInfo: Sendable {
    let code: String
    let status: String
    let issue: String
    let updatedAt: Date
}

/// What Jomi may know about the app when answering. Never API keys, logs or knowledge-base content.
struct JomiContext: Sendable {
    var chinese = false
    /// Online mode: an AI model is configured and the user has not switched Jomi to offline.
    var hasAI = false
    /// An AI model is configured (whether or not Jomi is in online mode).
    var aiConfigured = false
    /// "windows" or "macos": some setting names differ (taskbar / Dock).
    var platform = "macos"
    /// Current values of the settings Jomi may change. Missing keys are unsupported.
    var settings: [String: String] = [:]
    var unreadErrorCode: String?
    var unreadErrorDetail: String?
    var linked: JomiInterviewInfo?
    var upcoming: [JomiInterviewInfo] = []
    var feedback: [JomiFeedbackInfo] = []
    var now = Date()
}

// MARK: - Agent

/// Offline Jomi: intent rules, help retrieval, error guide, feedback and prepare cards.
final class JomiAgent: @unchecked Sendable {
    let bundle: JomiBundle
    private let zh: HelpRetriever
    private let en: HelpRetriever

    init(bundle: JomiBundle, embed: JomiEmbedder? = nil) {
        self.bundle = bundle
        zh = HelpRetriever(articles: bundle.helpZh, embed: embed)
        en = HelpRetriever(articles: bundle.helpEn, embed: embed)
    }

    func t(_ key: String, _ chinese: Bool, _ args: String...) -> String { bundle.strings.get(key, chinese: chinese, args) }

    func help(_ chinese: Bool) -> HelpRetriever { chinese ? zh : en }

    func actionLabel(_ action: String, chinese: Bool) -> String {
        if let setting = Self.parseSettingAction(action) {
            return t("setting.button", chinese, settingValueLabel(setting.key, setting.value, chinese: chinese))
        }
        // "open_kb:<id>" / "open_interview:<id>": one label per kind.
        if let colon = action.firstIndex(of: ":"), ["open_kb", "open_interview"].contains(String(action[..<colon])) {
            return t("action." + action[..<colon], chinese)
        }
        return t("action." + action, chinese)
    }

    // MARK: Settings

    static let settingActionPrefix = "set_setting:"

    static func settingAction(_ key: String, _ value: String) -> String { settingActionPrefix + key + ":" + value }

    /// "set_setting:capture:on" → (capture, on); nil for other actions.
    static func parseSettingAction(_ action: String) -> (key: String, value: String)? {
        guard action.hasPrefix(settingActionPrefix) else { return nil }
        let parts = action.dropFirst(settingActionPrefix.count).split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else { return nil }
        return (String(parts[0]), String(parts[1]))
    }

    func settingName(_ key: String, _ context: JomiContext) -> String {
        key == "dock"
            ? t("setting.dock.name", context.chinese, t("platform.dock." + context.platform, context.chinese))
            : t("setting." + key + ".name", context.chinese)
    }

    func settingValueLabel(_ key: String, _ value: String, chinese: Bool) -> String { t("setting.value." + key + "." + value, chinese) }

    func isValidSetting(_ key: String, _ value: String) -> Bool { bundle.intents.settingValues(key).contains(value) }

    private func settingNote(_ key: String, _ value: String, _ context: JomiContext) -> String {
        let noteKey = "setting.note." + key + "." + value
        guard bundle.strings.has(noteKey) else { return "" }
        return "\n\n" + t(noteKey, context.chinese, t("platform.dock." + context.platform, context.chinese))
    }

    /// Reply to "hide the prompt board when I share my screen", "switch to dark mode", "go offline"…
    /// Nothing changes here: a change is offered as a button (set_setting:key:value) the user clicks.
    func setting(_ key: String, wanted requested: String?, text: String, _ context: JomiContext) -> JomiMessage {
        let chinese = context.chinese
        guard let current = context.settings[key] else { return answerHelp(text, context) }
        let values = bundle.intents.settingValues(key)
        let other = values.first { $0 != current } ?? current
        let name = settingName(key, context)
        let wanted = requested.flatMap { values.contains($0) ? $0 : nil }
        if key == "jomi", (wanted ?? other) == "online", wanted != current, !context.aiConfigured {
            return JomiMessage(text: t("mode.needsAPI", chinese), actions: ["open_settings:api"])
        }
        guard let wanted else {
            return JomiMessage(text: t("setting.status", chinese, name, settingValueLabel(key, current, chinese: chinese)) + settingNote(key, current, context),
                               actions: [Self.settingAction(key, other)])
        }
        if wanted == current {
            return JomiMessage(text: t("setting.already", chinese, name, settingValueLabel(key, current, chinese: chinese)) + settingNote(key, current, context),
                               mood: JomiMood.success.rawValue)
        }
        return JomiMessage(
            text: t("setting.confirm", chinese, name, settingValueLabel(key, current, chinese: chinese), settingValueLabel(key, wanted, chinese: chinese)),
            actions: [Self.settingAction(key, wanted)], mood: JomiMood.listen.rawValue)
    }

    /// Confirmation after the app applied a setting the user clicked.
    func settingApplied(_ key: String, _ value: String, _ context: JomiContext) -> JomiMessage {
        JomiMessage(text: t("setting.done", context.chinese, settingName(key, context), settingValueLabel(key, value, chinese: context.chinese))
                        + settingNote(key, value, context),
                    mood: JomiMood.success.rawValue)
    }

    /// An online-only request while offline: offer to go online (when a model is set up) and the manual route.
    func needsAI(_ fallbackActions: [String], _ context: JomiContext) -> JomiMessage {
        context.aiConfigured
            ? JomiMessage(text: t("needsAI.offline", context.chinese), actions: [Self.settingAction("jomi", "online")] + fallbackActions)
            : JomiMessage(text: t("needsAI", context.chinese), actions: ["open_settings:api"] + fallbackActions)
    }

    func welcome(_ context: JomiContext) -> JomiMessage {
        if let code = context.unreadErrorCode, bundle.errors.get(code) != nil {
            var explained = explainError(code, detail: context.unreadErrorDetail, context)
            explained.text = t("welcome.error", context.chinese) + "\n\n" + explained.text
            return explained
        }
        let next = context.linked ?? context.upcoming.first {
            $0.startAt >= context.now && $0.startAt <= context.now.addingTimeInterval(7 * 86_400)
        }
        var message = JomiMessage()
        if let next {
            message.text = t("welcome.upcoming", context.chinese, when(next.startAt, context), next.title)
        } else {
            message.text = t("welcome.default", context.chinese)
        }
        message.suggestions = quickReplies(context, interviewFirst: next != nil)
        return message
    }

    func quickReplies(_ context: JomiContext, interviewFirst: Bool) -> [JomiSuggestion] {
        let keys = interviewFirst
            ? ["quick.prepare", "quick.upcoming", "quick.ai", "quick.feedback"]
            : ["quick.ai", "quick.resume", "quick.schedule", "quick.screenshot", "quick.feedback"]
        return keys.map { JomiSuggestion(label: t($0, context.chinese), query: t($0, context.chinese)) }
    }

    func respond(_ text: String, _ context: JomiContext) -> JomiMessage {
        let chinese = context.chinese
        let intent = bundle.intents.route(text, hasUnreadError: context.unreadErrorCode != nil)
        if let key = intent.setting { return setting(key, wanted: intent.value, text: text, context) }
        switch intent.id {
        case "greeting":
            return JomiMessage(text: t("greeting", chinese), suggestions: quickReplies(context, interviewFirst: context.linked != nil))
        case "thanks":
            return JomiMessage(text: t("thanks", chinese), mood: JomiMood.success.rawValue)
        case "feedback_status":
            return feedbackStatus(intent.code, context)
        case "error_explain":
            if let code = context.unreadErrorCode { return explainError(code, detail: context.unreadErrorDetail, context) }
            return JomiMessage(text: t("error.none", chinese))
        case "feedback":
            return feedbackDraft(feedbackIssue(from: text, context), context)
        case "schedule_list":
            return scheduleList(context)
        case "prepare":
            return prepare(context)
        default:
            if intent.id.hasPrefix("ai_"), !intent.fallbackActions.isEmpty {
                return needsAI(intent.fallbackActions, context)
            }
            return answerHelp(text, context)
        }
    }

    func answerHelp(_ text: String, _ context: JomiContext) -> JomiMessage {
        let result = help(context.chinese).search(text)
        if let article = result.answer { return articleMessage(article, context) }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !result.suggestions.isEmpty {
            return JomiMessage(
                text: t("didyoumean", context.chinese),
                actions: ["feedback_draft"],
                suggestions: result.suggestions.map { JomiSuggestion(label: $0.title, articleId: $0.id) },
                feedbackPrefill: trimmed)
        }
        return JomiMessage(text: t("nomatch", context.chinese), actions: ["feedback_draft"], feedbackPrefill: trimmed, mood: JomiMood.oops.rawValue)
    }

    func article(id: String, _ context: JomiContext) -> JomiMessage? {
        help(context.chinese).find(id).map { articleMessage($0, context) }
    }

    func articleMessage(_ article: HelpArticle, _ context: JomiContext) -> JomiMessage {
        JomiMessage(
            text: article.body,
            source: t("source.help", context.chinese, article.title),
            actions: article.actions.filter { $0 != "feedback_draft" || article.id == "feedback" })
    }

    func explainError(_ code: String, detail: String?, _ context: JomiContext) -> JomiMessage {
        let chinese = context.chinese
        guard let entry = bundle.errors.get(code) else { return JomiMessage(text: t("error.none", chinese)) }
        var text = "**" + t("error.title", chinese, entry.whereText(chinese: chinese)) + "**\n\n"
        text += t("error.cause", chinese) + (chinese ? "：" : ": ") + entry.cause(chinese: chinese) + "\n\n"
        text += t("error.steps", chinese) + (chinese ? "：" : ":") + "\n"
        for (index, step) in entry.steps(chinese: chinese).enumerated() { text += "\(index + 1). \(step)\n" }
        var prefill = t("feedback.errorPrefix", chinese, entry.whereText(chinese: chinese), code)
        if let detail, !detail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            prefill += "\n" + Self.truncate(detail.trimmingCharacters(in: .whitespacesAndNewlines), 300)
        }
        return JomiMessage(
            text: text.trimmingCharacters(in: .whitespacesAndNewlines),
            source: t("source.error", chinese, t("error.code", chinese, code)),
            actions: entry.actions.map { $0 == "feedback_draft" ? "feedback_report" : $0 },
            feedbackPrefill: prefill,
            mood: JomiMood.oops.rawValue)
    }

    func feedbackDraft(_ issue: String, _ context: JomiContext) -> JomiMessage {
        JomiMessage(text: t("feedback.intro", context.chinese), card: JomiCard(kind: .feedback, issue: issue), mood: JomiMood.listen.rawValue)
    }

    /// The user's message minus the request itself; empty when it was only "I want to give feedback".
    func feedbackIssue(from text: String, _ context: JomiContext) -> String {
        let clean = JomiIntentRouter.clean(text)
        let significant = clean.filter { $0.isLetter || $0.isNumber }.count
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if significant <= 8 || trimmed == bundle.strings.get("quick.feedback", chinese: true) || trimmed == bundle.strings.get("quick.feedback", chinese: false) {
            if let code = context.unreadErrorCode, let entry = bundle.errors.get(code) {
                return t("feedback.errorPrefix", context.chinese, entry.whereText(chinese: context.chinese), code)
            }
            return ""
        }
        return trimmed
    }

    func feedbackStatus(_ code: String?, _ context: JomiContext) -> JomiMessage {
        let chinese = context.chinese
        if let code {
            guard let record = context.feedback.first(where: { $0.code.caseInsensitiveCompare(code) == .orderedSame }) else {
                return JomiMessage(text: t("feedback.status.notFound", chinese, code), actions: ["open_settings:feedback"])
            }
            return JomiMessage(text: t("feedback.status.title", chinese) + "\n" + feedbackLine(record, chinese), actions: ["open_settings:feedback"])
        }
        if context.feedback.isEmpty { return JomiMessage(text: t("feedback.status.none", chinese), actions: ["feedback_draft"]) }
        let lines = context.feedback.sorted { $0.updatedAt > $1.updatedAt }.prefix(3).map { "- " + feedbackLine($0, chinese) }
        return JomiMessage(text: t("feedback.status.title", chinese) + "\n" + lines.joined(separator: "\n"), actions: ["open_settings:feedback"])
    }

    func statusLabel(_ status: String, chinese: Bool) -> String {
        switch status {
        case "review": return t("status.review", chinese)
        case "resolved": return t("status.resolved", chinese)
        default: return t("status.new", chinese)
        }
    }

    private func feedbackLine(_ record: JomiFeedbackInfo, _ chinese: Bool) -> String {
        let issue = record.issue.replacingOccurrences(of: "\n", with: " ")
        return t("feedback.status.line", chinese, "`" + record.code + "`", statusLabel(record.status, chinese: chinese), Self.truncate(issue, 40))
    }

    func scheduleList(_ context: JomiContext) -> JomiMessage {
        let chinese = context.chinese
        let upcoming = context.upcoming
            .filter { $0.startAt >= context.now.addingTimeInterval(-2 * 3600) }
            .sorted { $0.startAt < $1.startAt }
            .prefix(5)
        guard !upcoming.isEmpty else { return JomiMessage(text: t("schedule.none", chinese), actions: ["open_page:schedule"]) }
        let lines = upcoming.map { "- " + $0.title + " · " + when($0.startAt, context) }
        return JomiMessage(text: t("schedule.list", chinese) + "\n" + lines.joined(separator: "\n"), actions: ["open_page:schedule"])
    }

    func prepare(_ context: JomiContext) -> JomiMessage {
        guard let linked = context.linked else {
            return JomiMessage(text: t("prepare.none", context.chinese), actions: ["open_page:schedule"])
        }
        return JomiMessage(
            text: t("prepare.confirm", context.chinese, linked.title),
            card: JomiCard(kind: .prepare, interviewId: linked.id, interviewTitle: linked.title),
            mood: JomiMood.listen.rawValue)
    }

    /// "今天 14:00", "明天 09:30", "3 天后" — relative to `context.now`.
    func when(_ start: Date, _ context: JomiContext) -> String {
        let chinese = context.chinese
        if start < context.now { return t("time.passed", chinese) }
        let calendar = Calendar.current
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm"
        let time = formatter.string(from: start)
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: context.now), to: calendar.startOfDay(for: start)).day ?? 0
        switch days {
        case 0: return t("time.today", chinese, time)
        case 1: return t("time.tomorrow", chinese, time)
        default: return t("time.days", chinese, String(days))
        }
    }

    private static func truncate(_ value: String, _ maximum: Int) -> String {
        value.count <= maximum ? value : String(value.prefix(maximum)) + "…"
    }
}

/// Local chat history: JSON next to the app data, at most `limit` messages, never uploaded.
enum JomiConversationStore {
    static let limit = 200

    static func load(_ url: URL) -> [JomiMessage] {
        guard let data = try? Data(contentsOf: url),
              var messages = try? JSONDecoder().decode([JomiMessage].self, from: data) else { return [] }
        for index in messages.indices where messages[index].card?.state == .sending { messages[index].card?.state = .failed }
        return trim(messages)
    }

    static func save(_ url: URL, _ messages: [JomiMessage]) {
        guard let data = try? JSONEncoder().encode(trim(messages)) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    static func trim(_ messages: [JomiMessage]) -> [JomiMessage] {
        messages.count <= limit ? messages : Array(messages.suffix(limit))
    }
}

/// Placement of the sprite and the chat panel inside the content area (coordinates relative to that area).
enum JomiLayout {
    static let spriteSize: CGFloat = 78
    static let edgeMargin: CGFloat = 18
    static let dragThreshold: CGFloat = 5
    static let panelGap: CGFloat = 12
    static let panelMargin: CGFloat = 16
    static let compactWidth: CGFloat = 390
    static let compactMaxHeight: CGFloat = 600
    static let expandedMaxWidth: CGFloat = 760

    /// Sprite frame for a saved side and vertical ratio (0 = top, 1 = bottom of the free range).
    static func sprite(right: Bool, ratio: Double, in area: CGSize) -> CGRect {
        let x = right ? max(edgeMargin, area.width - edgeMargin - spriteSize) : edgeMargin
        let range = max(0, area.height - 2 * edgeMargin - spriteSize)
        let clamped = ratio.isFinite ? min(max(ratio, 0), 1) : 1
        return CGRect(x: x, y: edgeMargin + CGFloat(clamped) * range, width: spriteSize, height: spriteSize)
    }

    /// Where a released sprite snaps: nearest left/right edge, keeping its height.
    static func snap(origin: CGPoint, in area: CGSize) -> (right: Bool, ratio: Double) {
        let right = origin.x + spriteSize / 2 >= area.width / 2
        let range = max(1, area.height - 2 * edgeMargin - spriteSize)
        return (right, Double(min(max((origin.y - edgeMargin) / range, 0), 1)))
    }

    /// Panel next to the sprite on the side with more room, bottom aligned with it, kept inside the area.
    static func panel(sprite: CGRect, expanded: Bool, in area: CGSize) -> CGRect {
        let roomLeft = sprite.minX - panelGap - panelMargin
        let roomRight = area.width - sprite.maxX - panelGap - panelMargin
        let toLeft = roomLeft >= roomRight
        let room = max(0, toLeft ? roomLeft : roomRight)
        let maxHeight = max(160, area.height - 2 * panelMargin)
        var width = expanded ? min(expandedMaxWidth, room) : min(compactWidth, room)
        width = max(min(300, area.width - 2 * panelMargin), width)
        let height = expanded ? maxHeight : min(compactMaxHeight, maxHeight)
        var x = toLeft ? sprite.minX - panelGap - width : sprite.maxX + panelGap
        x = min(max(x, panelMargin), max(panelMargin, area.width - panelMargin - width))
        var y = expanded ? panelMargin : sprite.maxY - height
        y = min(max(y, panelMargin), max(panelMargin, area.height - panelMargin - height))
        return CGRect(x: x, y: y, width: width, height: height)
    }
}
