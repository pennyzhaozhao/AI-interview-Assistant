import Foundation

struct JomiKnowledgeSummary: Codable, Hashable, Sendable {
    var id: String
    var name: String
    var description: String
}

struct JomiInterviewDraft: Codable, Hashable, Sendable {
    var company = ""
    var role = ""
    var round = ""
    /// ISO-8601 with an explicit offset. Empty means the model could not determine it.
    var startAt = ""
    var mode = ""
    var location = ""
    var jobDescription = ""
    var websiteURL = ""
    var recommendedKnowledgeBaseIDs: [String] = []

    var parsedStartAt: Date? { JomiPhase3.parseISO8601(startAt) }
    var canCreate: Bool {
        !company.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !role.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && parsedStartAt != nil
    }
}

struct JomiImportFilePreview: Codable, Hashable, Sendable {
    var id: String
    var fileName: String
    var excerpt: String
    /// Local path is never placed in a model prompt.
    var localPath: String = ""
}

struct JomiImportAssignment: Codable, Hashable, Sendable {
    var fileID: String
    var targetKnowledgeBaseID: String?
    var newKnowledgeBaseName: String?
    var summary: String
}

struct JomiImportPlan: Codable, Hashable, Sendable {
    var assignments: [JomiImportAssignment]
    var bindToCurrentInterview = true
}

struct JomiToolCall: Codable, Hashable, Sendable {
    var name: String
    var arguments: [String: JomiJSONValue]
}

enum JomiJSONValue: Codable, Hashable, Sendable {
    case string(String), bool(Bool), number(Double), array([JomiJSONValue]), object([String: JomiJSONValue]), null

    init(from decoder: Decoder) throws {
        let box = try decoder.singleValueContainer()
        if box.decodeNil() { self = .null }
        else if let value = try? box.decode(Bool.self) { self = .bool(value) }
        else if let value = try? box.decode(Double.self) { self = .number(value) }
        else if let value = try? box.decode(String.self) { self = .string(value) }
        else if let value = try? box.decode([JomiJSONValue].self) { self = .array(value) }
        else { self = .object(try box.decode([String: JomiJSONValue].self)) }
    }

    func encode(to encoder: Encoder) throws {
        var box = encoder.singleValueContainer()
        switch self {
        case .string(let value): try box.encode(value)
        case .bool(let value): try box.encode(value)
        case .number(let value): try box.encode(value)
        case .array(let value): try box.encode(value)
        case .object(let value): try box.encode(value)
        case .null: try box.encodeNil()
        }
    }
}

enum JomiPhase3 {
    static let readableTools: Set<String> = [
        "open_page", "test_api_connection", "list_interviews", "get_interview",
        "draft_interview", "plan_kb_import", "draft_feedback", "get_feedback_status",
        "fetch_company_info"
    ]
    static let confirmedWriteTools: Set<String> = [
        "create_interview", "update_interview", "prepare_interview", "import_files",
        "bind_kbs", "submit_feedback", "save_company_info"
    ]

    static func isAllowedTool(_ name: String) -> Bool { readableTools.contains(name) || confirmedWriteTools.contains(name) }
    static func requiresConfirmation(_ name: String) -> Bool { confirmedWriteTools.contains(name) }

    static func interviewSystemPrompt(now: Date, timeZone: TimeZone, knowledgeBases: [JomiKnowledgeSummary]) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        formatter.timeZone = timeZone
        let kbJSON = (try? String(data: JSONEncoder().encode(knowledgeBases), encoding: .utf8)) ?? "[]"
        return """
        You extract interview invitations and job descriptions for Jomi. Return one JSON object only.
        Never infer or invent missing facts. Use an empty string for every unknown string and [] for no recommendations.
        startAt must be ISO-8601 with an explicit UTC offset only when the source provides enough date and time information; otherwise use "".
        mode is exactly "online", "offline", or "". websiteURL is copied only when an explicit http/https company website appears in the source.
        Recommend knowledge bases only from the supplied IDs, using role/JD and names/descriptions, never unseen contents.
        Keys: company, role, round, startAt, mode, location, jobDescription, websiteURL, recommendedKnowledgeBaseIDs.
        Current instant: \(formatter.string(from: now)); timezone: \(timeZone.identifier).
        Knowledge bases: \(kbJSON)
        """
    }

    static func parseInterview(_ raw: String, validKnowledgeBaseIDs: Set<String>) throws -> JomiInterviewDraft {
        let data = Data(try jsonObject(in: raw).utf8)
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        guard let object else { throw phaseError("The model did not return an interview object.") }
        func string(_ key: String) -> String { (object[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
        let modeValue = string("mode").lowercased()
        let start = string("startAt")
        let ids = (object["recommendedKnowledgeBaseIDs"] as? [String] ?? []).filter(validKnowledgeBaseIDs.contains)
        return JomiInterviewDraft(
            company: string("company"), role: string("role"), round: string("round"),
            startAt: parseISO8601(start) == nil ? "" : start,
            mode: ["online", "offline"].contains(modeValue) ? modeValue : "",
            location: string("location"), jobDescription: string("jobDescription"),
            websiteURL: explicitHTTPSURL(string("websiteURL")) ?? "",
            recommendedKnowledgeBaseIDs: Array(Set(ids)).sorted())
    }

    static func importSystemPrompt(knowledgeBases: [JomiKnowledgeSummary]) -> String {
        let kbJSON = (try? String(data: JSONEncoder().encode(knowledgeBases), encoding: .utf8)) ?? "[]"
        return """
        Classify file previews for a local Jomi knowledge-base import. Return JSON only: {"assignments":[...] }.
        Each assignment has fileID, targetKnowledgeBaseID (an supplied ID or null), newKnowledgeBaseName (string or null), summary.
        Use only the file name/excerpt and supplied knowledge-base names/descriptions. Never claim to have seen the rest of a file.
        Prefer an existing knowledge base when it clearly fits. Otherwise provide a short new name. Include every fileID exactly once.
        Knowledge bases: \(kbJSON)
        """
    }

    static func parseImportPlan(_ raw: String, files: [JomiImportFilePreview], validKnowledgeBaseIDs: Set<String>) throws -> JomiImportPlan {
        struct Envelope: Decodable { let assignments: [JomiImportAssignment] }
        let envelope = try JSONDecoder().decode(Envelope.self, from: Data(try jsonObject(in: raw).utf8))
        let validFiles = Set(files.map(\.id))
        var seen = Set<String>()
        let clean = envelope.assignments.compactMap { item -> JomiImportAssignment? in
            guard validFiles.contains(item.fileID), seen.insert(item.fileID).inserted else { return nil }
            let target = item.targetKnowledgeBaseID.flatMap { validKnowledgeBaseIDs.contains($0) ? $0 : nil }
            let newName = item.newKnowledgeBaseName?.trimmingCharacters(in: .whitespacesAndNewlines)
            guard target != nil || !(newName ?? "").isEmpty else { return nil }
            return JomiImportAssignment(fileID: item.fileID, targetKnowledgeBaseID: target, newKnowledgeBaseName: target == nil ? newName : nil, summary: item.summary)
        }
        guard Set(clean.map(\.fileID)) == validFiles else { throw phaseError("The model did not classify every file.") }
        return JomiImportPlan(assignments: clean)
    }

    static func filePrompt(_ files: [JomiImportFilePreview]) -> String {
        let safe = files.map { JomiImportFilePreview(id: $0.id, fileName: $0.fileName, excerpt: String($0.excerpt.prefix(1500))) }
        return (try? String(data: JSONEncoder().encode(safe), encoding: .utf8)) ?? "[]"
    }

    static func parseToolCall(_ raw: String) throws -> JomiToolCall {
        let call = try JSONDecoder().decode(JomiToolCall.self, from: Data(try jsonObject(in: raw).utf8))
        guard isAllowedTool(call.name) else { throw phaseError("The model requested an unsupported tool.") }
        return call
    }

    static func parseISO8601(_ value: String) -> Date? {
        guard value.range(of: #"(?:Z|[+-]\d{2}:\d{2})$"#, options: .regularExpression) != nil else { return nil }
        let withFraction = ISO8601DateFormatter(); withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return withFraction.date(from: value) ?? ISO8601DateFormatter().date(from: value)
    }

    static func explicitHTTPSURL(_ value: String) -> String? {
        guard let url = URL(string: value), ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host != nil else { return nil }
        return url.absoluteString
    }

    private static func jsonObject(in raw: String) throws -> String {
        guard let first = raw.firstIndex(of: "{"), let last = raw.lastIndex(of: "}"), first <= last else { throw phaseError("The model did not return JSON.") }
        return String(raw[first...last])
    }

    private static func phaseError(_ message: String) -> NSError {
        NSError(domain: "JomiPhase3", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
