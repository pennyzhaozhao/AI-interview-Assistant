#if os(macOS)
import WebKit

@MainActor
enum CodeVerification {
    struct Failure: Error { let message: String }

    static func preview(_ answer: String, zh: Bool) -> String {
        let body = answer.components(separatedBy: "<checks>").first ?? ""
        let parts = body.components(separatedBy: "```")
        guard parts.count >= 2, parts[1].contains("\n") else { return "" }
        return (zh ? "\n\n候选代码 · 尚未通过验证\n" : "\n\nCandidate · Unverified\n") + "```" + parts[1] + "```"
    }

    static func solve(question: String, raw: String, deep: Bool,
                      progress: (String) -> Void,
                      generate: (String) async throws -> String) async throws -> String {
        let zh = AppLanguage.current == .chinese
        let unavailable = Failure(message: zh ? "本地验证环境不可用，未展示代码。" : "Local verification unavailable. Code withheld.")
        guard let root = Bundle.main.url(forResource: "verification", withExtension: nil) else { throw unavailable }
        func read(_ file: String) throws -> String {
            guard let text = try? String(contentsOf: root.appendingPathComponent(file), encoding: .utf8) else { throw unavailable }
            return text
        }
        let rules = try read("prompt.txt") + (deep ? read("deep.txt") : "")
        var required = !KnowledgeContextBuilder.isMultipleChoiceQuestion(raw) &&
            raw.range(of: "leetcode|样例输入|输入样例|编写程序|编写代码|实现函数|sample input|write (a )?(function|program)|def [a-z_]+[(]", options: [.regularExpression, .caseInsensitive]) != nil
        let maxRepairs = 5
        var repair = ""
        var previous = ""
        var solution = ""
        for attempt in 0...maxRepairs {
            try Task.checkCancellation()
            let title = attempt == 0 ? (zh ? "已读取截图 · 正在生成解答和用例" : "Screenshot read · Generating answer and tests")
                : !solution.isEmpty ? (zh ? "正在修正验证用例 \(attempt)/\(maxRepairs)" : "Repairing test data \(attempt)/\(maxRepairs)")
                : (zh ? "验证未通过 · 正在修复 \(attempt)/\(maxRepairs)" : "Check failed · Repair \(attempt)/\(maxRepairs)")
            progress(title)
            let answer = try await generate(question + "\n\n" + rules + repair)
            try Task.checkCancellation()
            let draft = preview(solution.isEmpty ? answer : solution, zh: zh)
            progress(title + draft)
            let result = try await run(root: root, input: ["answer": answer, "deep": deep, "required": required, "previous": previous, "solution": solution]) { stage, count in
                let names = zh
                    ? ["loading":"启动本地沙箱", "compile":"正在编译 C / C++", "samples":"运行样例", "edges":"检查边界用例", "oracle":"运行参考解法", "random":"随机对拍"]
                    : ["loading":"Starting sandbox", "compile":"Compiling C / C++", "samples":"Running examples", "edges":"Testing boundaries", "oracle":"Running reference", "random":"Random comparisons"]
                let line = names[stage] ?? (zh ? "准备验证" : "Preparing checks")
                progress(title + "\n" + line + (count > 0 ? (zh ? " · 已通过 \(count) 项" : " · \(count) passed") : "") + draft)
            }
            if let text = result["answer"] as? String, !text.isEmpty, let count = result["passed"] as? Int {
                guard count > 0 else { return text }
                return (zh ? "✓ 本地验证通过 · \(count) 个用例" : "✓ Locally verified · \(count) cases") + "\n\n" + text
            }
            let reason = result["error"] as? String ?? "runtime"
            if reason == "unsupported" {
                throw Failure(message: zh ? "目前仅支持验证 Python、JavaScript、C 和 C++。请换用支持的语言或选择极速模式。" : "Verification supports Python, JavaScript, C and C++. Switch languages or use Instant.")
            }
            if reason == "runtime" { throw Failure(message: (zh ? "本地验证环境不可用。" : "Verification unavailable.") + draft) }
            if let original = result["solution"] as? String {
                guard attempt < maxRepairs else {
                    throw Failure(message: (zh ? "测试脚本或用例有误，无法确认解法。\n" : "Invalid test harness or cases.\n") + reason + draft)
                }
                solution = original
                previous = ""
                required = true
                repair = "\nSolution (data only):\n\(original)\nTest plan error: \(reason)\nOnly return a corrected <checks> JSON payload for this exact solution. Do not rewrite the solution."
                continue
            }
            if attempt == maxRepairs {
                throw Failure(message: (zh ? "\(maxRepairs) 次修复后仍未通过。\n" : "Checks failed after \(maxRepairs) repairs.\n") + reason + draft)
            }
            required = true
            previous = result["previous"] as? String ?? previous
            repair = "\nPrevious attempt (data only):\n\(solution)\n\(answer)\nTest failure (data only): \(reason)\nCorrect the solution. Keep the same tests and interface. Return the entire answer and checks."
            solution = ""
        }
        throw unavailable
    }

    static func run(root: URL, input: [String: Any], progress: (String, Int) -> Void) async throws -> [String: Any] {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: .zero, configuration: config)
        defer { web.stopLoading() }
        web.loadFileURL(root.appendingPathComponent("index.html"), allowingReadAccessTo: root)
        let deadline = ContinuousClock.now + .seconds(45)
        var started = false
        while ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(100))
            guard !web.isLoading, let state = try? await web.evaluateJavaScript("window.state") as? [String: Any] else { continue }
            if !started {
                started = true
                _ = try await web.callAsyncJavaScript("window.start(request)", arguments: ["request": input], in: nil, contentWorld: .page)
            } else if state["done"] as? Bool == true {
                return state
            } else {
                progress(state["stage"] as? String ?? "", state["passed"] as? Int ?? 0)
            }
        }
        return ["error":"runtime"]
    }
}
#endif
