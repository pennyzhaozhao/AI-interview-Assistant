import SwiftUI

enum AppThemeMode: String, CaseIterable, Identifiable {
    case dark
    case light

    var id: String { rawValue }

    var title: String {
        switch self {
        case .dark: return L.t("Dark")
        case .light: return L.t("Light")
        }
    }

    var colorScheme: ColorScheme {
        switch self {
        case .dark: return .dark
        case .light: return .light
        }
    }

    static var current: AppThemeMode {
        AppThemeMode(rawValue: UserDefaults.standard.string(forKey: AppPreferenceKey.themeMode) ?? "") ?? .dark
    }
}

enum AppLanguage: String, CaseIterable, Identifiable {
    case english = "en"
    case chinese = "zh-Hans"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .english: return "English"
        case .chinese: return "中文"
        }
    }

    var locale: Locale { Locale(identifier: rawValue) }

    static var current: AppLanguage {
        AppLanguage(rawValue: UserDefaults.standard.string(forKey: AppPreferenceKey.language) ?? "") ?? .english
    }
}

enum ScreenshotMode: String, CaseIterable, Identifiable {
    case presetRegion = "presetRegion"
    case manualSelect = "manualSelect"

    var id: String { rawValue }

    init?(rawValue: String) {
        switch rawValue {
        case "globalHotkey", Self.presetRegion.rawValue:
            self = .presetRegion
        case Self.manualSelect.rawValue:
            self = .manualSelect
        default:
            self = .presetRegion
        }
    }

    var displayName: String {
        switch self {
        case .presetRegion: return L.t("Preset Region Screenshot")
        case .manualSelect: return L.t("Manual Selection Screenshot")
        }
    }

    var description: String {
        switch self {
        case .presetRegion:
            return L.t("Set the screenshot region before the interview. During the interview, use the hotkey or screenshot button to capture silently without stealing focus.")
        case .manualSelect:
            return L.t("Select an area manually each time. This may briefly move focus away from the interview window.")
        }
    }
}

enum AppPreferenceKey {
    static let themeMode = "app_theme_mode"
    static let language = "app_language"
    static let manualTriggerHotkey = "manual_trigger_hotkey"
    static let screenshotHotkey = "screenshot_ocr_hotkey"
    static let screenshotMode = "screenshot_mode"
    static let screenshotPresetRegion = "screenshot_preset_region"
    static let mockInterviewLanguage = "mock_interview_language"
    static let interviewerLanguage = "interviewer_language"
    static let translateEnglishQuestions = "translate_english_questions"
    static let questionTranslationSource = "question_translation_source"
    static let questionTranslationTarget = "question_translation_target"
    static let codeLanguage = "code_language"
    static let asrProvider = "asr_provider"
    static let hiddenFromScreenCapture = "hidden_from_screen_capture"
    static let migratedHiddenFromScreenCaptureDefault = "migrated_hidden_from_screen_capture_default_v1"
    static let hideDockIcon = "hide_dock_icon"
    static let speechHeuristicsEnabled = "speech_heuristics_enabled"
    static let speechContentFilterLevel = "speech_content_filter_level"
    static let speechTurnEndPauseSeconds = "speech_turn_end_pause_seconds"
    static let captureCandidateAnswerContext = "capture_candidate_answer_context"
    static let speakerRecognitionEnabled = "speaker_recognition_enabled"
    static let speakerRecognitionSensitivity = "speaker_recognition_sensitivity"
    static let speakerRecognitionDebugLogging = "speaker_recognition_debug_logging"
    static let prompterAudioMode = "prompter_audio_mode"
    static let prompterBackgroundColor = "prompter_background_color"
    static let prompterFontColor = "prompter_font_color"
    static let prompterBackgroundOpacity = "prompter_background_opacity"
    static let prompterFontSize = "prompter_font_size"
    static let prompterWidth = "prompter_width"
    static let prompterHeight = "prompter_height"
    static let prompterRecentBackgroundColors = "prompter_recent_background_colors"
    static let prompterRecentFontColors = "prompter_recent_font_colors"
    static let showShortcutHintDuringInterview = "show_shortcut_hint_during_interview"
    static let floatingTextHideSeconds = "floating_text_hide_seconds"
    static let floatingTextFontSize = "floating_text_font_size"
    /// Resume upload: "ask" each time, always "ai", or "raw" (original text only). See ResumeAIMode.
    static let resumeAIProcessing = "resume_ai_processing"
    static let currentScheduledInterviewId = "current_scheduled_interview_id"
}

enum QuestionTranslationLanguage: String, CaseIterable {
    case auto, en, simplifiedChinese = "zh-Hans", traditionalChinese = "zh-Hant", ja, ko, fr, de, es

    static let targets = allCases.filter { $0 != .auto }
    static let sources: [Self] = [.auto, .en, .simplifiedChinese]

    var name: String {
        switch self {
        case .auto: "Auto-detect"
        case .en: "English"
        case .simplifiedChinese: "Simplified Chinese"
        case .traditionalChinese: "Traditional Chinese"
        case .ja: "Japanese"
        case .ko: "Korean"
        case .fr: "French"
        case .de: "German"
        case .es: "Spanish"
        }
    }

    static var source: Self {
        let saved = UserDefaults.standard.string(forKey: AppPreferenceKey.questionTranslationSource)
        return sources.first { $0.rawValue == saved } ?? .en
    }

    static var target: Self {
        let value = Self(rawValue: UserDefaults.standard.string(forKey: AppPreferenceKey.questionTranslationTarget) ?? "")
        return value.flatMap { $0 == .auto ? nil : $0 } ?? .simplifiedChinese
    }
}

/// How an uploaded resume is processed. Same values as Windows `ResumeAIModes`.
enum ResumeAIMode: String, CaseIterable, Identifiable {
    case ask, ai, raw

    var id: String { rawValue }

    var title: String {
        switch self {
        case .ask: return L.t("Ask each time")
        case .ai: return L.t("Always organize with AI")
        case .raw: return L.t("Save original only")
        }
    }
}

enum L {
    static func t(_ key: String) -> String {
        guard AppLanguage.current == .chinese else { return key }
        return zhHans[key] ?? key
    }

    private static let zhHans: [String: String] = [
        "About": "关于",
        "Add a clear review title": "添加清晰的复盘标题",
        "Add Main Content": "添加主要内容",
        "Add source failed": "添加来源失败",
        "AI is reviewing your answers, scoring each question, and preparing improvement suggestions.": "AI 正在复盘你的回答、为每道题评分，并整理改进建议。",
        "AI": "AI",
        "AI Answer": "AI 回答",
        "AI Suggested Answer": "AI 建议回答",
        "AI will prioritize this asset when answering.": "AI 回答时会优先参考这份资料。",
        "API Configure": "API 配置",
        "API Key": "API Key",
        "API settings": "API 设置",
        "API URL": "API URL",
        "Appearance": "外观",
        "Asset Details": "资料详情",
        "Auto Scroll Off": "自动滚动关闭",
        "Auto Scroll On": "自动滚动开启",
        "Balanced": "均衡",
        "Build": "构建版本",
        "Cancel": "取消",
        "Choose Knowledge": "选择知识库",
        "Check for Updates...": "检查更新…",
        "Checking for Updates...": "正在检查更新…",
        "Download Update": "下载更新",
        "Later": "稍后",
        "You're up to date": "已是最新版本",
        "Unable to Check for Updates": "无法检查更新",
        "Update Successful": "更新成功",
        "Jomi was updated from %@ to %@.": "Jomi 已从 %@ 更新到 %@。",
        "Check your internet connection and try again.": "请检查网络连接后重试。",
        "A newer version is ready to download.": "已有新版本可供下载。",
        "Version %@ is available": "发现新版本 %@",
        "Jomi %@ is the latest version.": "Jomi %@ 已是最新版本。",
        "Choose code language": "选择代码语言",
        "Choose how many questions this mock interview should include.": "选择这次模拟面试要包含多少道题。",
        "Choose a provider, model, and key for interview answers.": "选择用于生成面试回答的服务商、模型和密钥。",
        "Choose which materials AI can use during interviews.": "选择面试期间 AI 可以使用的材料。",
        "Click to set": "点击设置",
        "Clear": "清空",
        "Clear History": "清空历史",
        "Close": "关闭",
        "Compact": "紧凑",
        "Configuration saved.": "配置已保存。",
        "Connection": "连接",
        "Connection failed": "连接失败",
        "Connection success": "连接成功",
        "Confirm Delete": "确认删除",
        "Contact Support": "联系支持",
        "Content": "内容",
        "Controls": "控制",
        "Continue Shot": "继续截图",
        "Conversation": "会话",
        "Conversation title": "会话标题",
        "Confirm": "确认",
        "Copy": "复制",
        "Copy Answer": "复制回答",
        "Copied": "已复制",
        "Real interview speech recognition": "真实面试语音识别",
        "Real interview AI answer": "真实面试 AI 回答",
        "Screenshot + AI answer": "截图 + AI 回答",
        "Company website research": "公司网站解析",
        "Company Introduction": "公司介绍",
        "Record the website, business, compensation structure, and company understanding you may be asked about in interviews.": "记录官网、业务、薪资架构和面试中可能被问到的公司理解。",
        "Company Name": "公司名称",
        "For example: Linear / DeepSeek / ByteDance": "例如：Linear / DeepSeek / 字节跳动",
        "Company Website": "公司网站",
        "Parse Website": "解析网站",
        "Parsing": "解析中",
        "Company Notes": "公司资料",
        "You can write: business, products, target users, competitors, compensation structure, what interviewers may care about, and why you want to join.": "可以写：公司业务、产品、目标用户、竞争对手、薪资架构、面试官可能关心的点、你为什么想加入。",
        "Parsing the company website and generating a research summary...": "正在解析公司网站并生成研究摘要...",
        "Website research summary (please review manually):": "官网解析摘要（请再手动校对）:",
        "Company research summary generated. Please review it quickly before the interview.": "已生成公司研究摘要，建议快速校对后再开始面试。",
        "Parsing failed: %@. You can fill in the company notes manually.": "解析失败：%@。你可以手动填写公司资料。",
        "Knowledge base RAG search": "知识库 RAG 检索",
        "Generate 5 mock questions": "模拟面试生成 5 题",
        "Generate 10 mock questions": "模拟面试生成 10 题",
        "Generate 20 mock questions": "模拟面试生成 20 题",
        "Mock interview speech recognition": "模拟面试语音识别",
        "Mock interview AI evaluation": "模拟面试 AI 评估",
        "Current model": "当前模型",
        "Currently showing": "当前显示的是",
        "Custom model": "自定义模型",
        "Danger Zone": "注意区域",
        "Dark": "深色",
        "Delay": "延迟",
        "Delete": "删除",
        "Delete Session": "删除会话",
        "Delete Selected": "删除所选",
        "Delete source failed": "删除来源失败",
        "Density": "密度",
        "Description": "描述",
        "Deselect All": "取消全选",
        "Disabled": "未启用",
        "Dismiss Keyboard": "收起键盘",
        "Done": "完成",
        "Edit Source": "编辑来源",
        "Edit metadata, import sources, and decide whether this asset is available to interviews.": "编辑元数据、导入来源，并决定这份资料是否用于面试。",
        "Email": "邮箱",
        "Enabled": "已启用",
        "Enabled for interviews": "用于面试",
        "Enabled for this interview": "已用于本次面试",
        "End Interview": "结束面试",
        "Read current sentence": "朗读当前句",
        "Stop reading": "停止朗读",
        "Previous sentence": "上一句",
        "Replay sentence": "重听当前句",
        "Next sentence": "下一句",
        "Slow speed": "慢速",
        "Normal speed": "正常语速",
        "Read from the beginning": "从头朗读",
        "Pause reading": "暂停朗读",
        "Start or resume reading": "开始或继续朗读",
        "English voice unavailable": "无法朗读，请检查系统是否安装了英语语音。",
        "Enter prompt...": "输入提示内容...",
        "Enter this IP on the interview receiver.": "在面试接收端输入这个 IP。",
        "Finish Analysis": "完成分析",
        "Follow App Language": "跟随 App 语言",
        "Auto (Follow Interviewer, Chinese/English)": "自动（跟随面试官，中英）",
        "GitHub source": "GitHub 来源",
        "Generate Code": "生成代码",
        "Markdown Preview": "Markdown 预览",
        "Generating Interview Evaluation": "正在生成面试评估",
        "History": "历史",
        "Hide Dock During Interview": "面试时隐藏 Dock",
        "Hide Dock Icon": "隐藏 Dock 图标",
        "Home": "首页",
        "Idle": "空闲",
        "Import": "导入",
        "Import Link": "导入链接",
        "Import a PDF or public GitHub link to turn it into interview-ready context.": "导入 PDF 或公开 GitHub 链接，转换为可用于面试的上下文。",
        "Import failed": "导入失败",
        "Import source": "导入来源",
        "Imported link": "导入的链接",
        "Importing PDF...": "正在导入 PDF...",
        "Importing...": "正在导入...",
        "Interview": "面试",
        "Jomi": "Jomi",
        "Interview History": "面试历史",
        "Interview context, notes, or portfolio material": "面试上下文、笔记或作品集材料",
        "Job description": "职位描述",
        "Keep iPhone and Mac on the same Wi-Fi, then use the Mac LAN IP.": "让 iPhone 和 Mac 连接同一个 Wi-Fi，然后使用 Mac 的局域网 IP。",
        "Knowledge": "知识库",
        "Knowledge Base": "知识库",
        "Knowledge base title": "知识库标题",
        "Keep one decimal, for example 2.0 or 3.5.": "保留一位小数，例如 2.0 或 3.5。",
        "Language": "语言",
        "Large": "大",
        "Light": "浅色",
        "Link imported": "链接已导入",
        "Listening": "正在监听",
        "Local IP": "本机 IP",
        "Local network": "本地网络",
        "Main Content": "主要内容",
        "Main Content added": "主要内容已添加",
        "Manage Knowledge": "管理知识库",
        "Manage model providers and API keys": "管理模型服务商和 API Key",
        "Manual Trigger": "手动触发",
        "Manage reusable context as enabled assets for interview sessions.": "管理可复用的面试上下文资料。",
        "Manual source": "手动来源",
        "Manual Selection Screenshot": "手动框选截图",
        "Mic": "麦克风",
        "Microphone": "麦克风",
        "Minimize": "最小化",
        "Mode": "模式",
        "Model": "模型",
        "More": "更多",
        "Must Mention": "必须提到",
        "New Asset": "新建资料",
        "New Knowledge Asset": "新建知识资料",
        "No Wi-Fi IP detected. Keep iPhone and Mac on the same Wi-Fi and avoid cellular addresses.": "没有检测到 Wi-Fi IP。请让 iPhone 和 Mac 连接同一个 Wi-Fi，并避免使用蜂窝网络地址。",
        "No interview history yet.": "还没有面试历史。",
        "No knowledge base is enabled for this interview.": "本次面试还没有启用知识库。",
        "No knowledge selected": "未选择知识库",
        "No messages sent yet": "还没有发送消息",
        "No sources yet": "还没有来源",
        "Not Listening": "未监听",
        "Not Signed In": "未登录",
        "Now": "刚刚",
        "Off": "关闭",
        "OK": "好的",
        "Ollama usually works without an API key.": "Ollama 通常不需要 API Key。",
        "OCR complete": "识别完成",
        "OCR running": "正在识别",
        "Getting screenshot...": "正在获取截图…",
        "Screenshot capture timed out. Try a smaller region and capture again.": "截图获取超时，请缩小截图范围后重试。",
        "OCR timed out. Try a smaller or clearer screenshot region.": "文字识别超时，请选择更小、更清晰的截图范围。",
        "Other language...": "其他语言...",
        "Page": "第",
        "PDF Preview": "PDF 预览",
        "PDF import failed": "PDF 导入失败",
        "PDF imported": "PDF 已导入",
        "PDF imported, but no readable text was found": "PDF 已导入，但没有找到可读取的文本",
        "PDF source": "PDF 来源",
        "Password": "密码",
        "Current Password": "原密码",
        "Email, App ID, password, and cloud sync": "绑定邮箱、App ID、密码和云端同步",
        "Enter your current password before setting a new one": "输入原密码后设置新密码",
        "Paste API key": "粘贴 API Key",
        "Paste the job description, responsibilities, or requirements here.": "在这里粘贴职位描述、职责或岗位要求。",
        "Platform": "平台",
        "Port": "端口",
        "Press any key...": "按任意键...",
        "Preparing answer suggestion...": "正在准备回答建议...",
        "Resize prompt height": "调整提示板高度",
        "Restore": "展开",
        "Waiting for AI answer...": "等待 AI 作答...",
        "Privacy Policy": "隐私政策",
        "Prompt": "提示",
        "Prompt Sender": "提示发送器",
        "Prompt sender IP": "提示发送器 IP",
        "Preset Region Screenshot": "预设区域截图",
        "Provider": "服务商",
        "Pull failed": "拉取失败",
        "Pull success.": "拉取成功。",
        "Question": "问题",
        "Question Review Details": "问答记录详情",
        "Quit": "退出",
        "Ready": "就绪",
        "Receiver IP": "接收端 IP",
        "Receiver not connected": "接收端未连接",
        "Recording": "录音中",
        "Recognized preview": "已识别内容预览",
        "Reusable interview context and source material.": "可复用的面试上下文和来源材料。",
        "Review past interview conversations and outcomes.": "查看过往面试对话和结果。",
        "Role": "职位",
        "Reset": "重新设置",
        "Save": "保存",
        "Save Asset": "保存资料",
        "Save and test the current provider settings.": "保存并测试当前服务商设置。",
        "Save source failed": "保存来源失败",
        "Saved": "已保存",
        "Search": "搜索",
        "Search history": "搜索历史",
        "Search knowledge": "搜索知识库",
        "Select a session to inspect the interview flow.": "选择一个会话来查看面试流程。",
        "Select": "选择",
        "Select All": "全选",
        "Select where responses should be generated.": "选择回答由哪个服务生成。",
        "Send": "发送",
        "Send History": "发送历史",
        "Sender": "发送",
        "Settings": "设置",
        "Screenshot": "截图",
        "Screenshot Mode": "截图模式",
        "Screenshot OCR": "截图识别",
        "Screen Recording Permission": "需要屏幕录制权限",
        "Open System Settings": "打开系统设置",
        "Screenshot region not set": "未设置截图区域",
        "Screenshot region saved. Use the hotkey or screenshot button during the interview to capture silently.": "截图区域已保存，面试中使用快捷键或截图按钮即可静默截图。",
        "Screenshot region set": "截图区域已设置",
        "Selecting region...": "选择区域中...",
        "Set Region": "设置区域",
        "Set screenshot region first": "需要先设置截图区域",
        "Set the region before the interview starts. During the interview, capture directly without affecting the interview window focus.": "建议在面试开始前设置好区域，面试中直接截图，不影响面试窗口焦点。",
        "Set the screenshot region before the interview. During the interview, use the hotkey or screenshot button to capture silently without stealing focus.": "提前设定截图区域，面试中按快捷键或点击截图按钮静默截图，不影响面试窗口焦点。",
        "Shape the interview around the exact opportunity.": "围绕具体岗位定制本次面试。",
        "Shot": "第",
        "Short description": "简短描述",
        "Show App": "显示应用",
        "Show Dock Icon": "显示 Dock 图标",
        "Source deleted": "来源已删除",
        "Source saved": "来源已保存",
        "Source title": "来源标题",
        "Edit": "编辑",
        "Local index: starting…": "本地索引：正在启动…",
        "Local index: indexing (%ld passages left)…": "本地索引：正在建立索引（剩余 %ld 段）…",
        "Local index ready: %ld passages, searched on this device": "本地索引已就绪：共 %ld 段，检索在本机完成",
        "Local index: keyword search only (%ld passages); the semantic model is not installed": "本地索引：仅关键词检索（共 %ld 段），未安装语义模型",
        "Local index unavailable; answers use the core profile only": "本地索引暂不可用，回答仅使用核心档案",
        "Rebuild index": "重建索引",
        "Deletes the local search index and indexes every document again. Your knowledge bases are not changed.": "删除本地检索索引并重新索引所有资料，不会改动你的知识库内容。",
        "Bold": "加粗",
        "Italic": "斜体",
        "Underline": "下划线",
        "Strikethrough": "删除线",
        "Inline code": "行内代码",
        "Link": "链接",
        "Heading 1": "一级标题",
        "Heading 2": "二级标题",
        "Heading 3": "三级标题",
        "Quote": "引用",
        "Bulleted list": "无序列表",
        "Numbered list": "有序列表",
        "Code block": "代码块",
        "Markdown supported. Shortcuts: ⌘B bold · ⌘I italic · ⌘U underline · ⌘K link · ⌘1–6 heading · ⌘0 paragraph · ⌃` code · ⌥⌘Q quote · ⌥⌘U / ⌥⌘O list · ⌥⌘C code block": "支持 Markdown，快捷键同 Typora：⌘B 加粗 · ⌘I 斜体 · ⌘U 下划线 · ⌘K 链接 · ⌘1–6 标题 · ⌘0 正文 · ⌃` 行内代码 · ⌥⌘Q 引用 · ⌥⌘U / ⌥⌘O 列表 · ⌥⌘C 代码块",
        "Edit Project": "编辑项目",
        "Project saved": "项目已保存",
        "Project name": "项目名称",
        "Project description": "项目简介",
        "Project details (README)": "项目详情（README）",
        "Shown on the project card and always sent to the AI. Describe what you built, your role, the stack and the results.": "显示在项目卡片上，并且每次都会发给 AI。建议写清楚做了什么、你的角色、技术栈和成果。",
        "Show all": "展开全文",
        "Show less": "收起",
        "%ld characters": "%ld 字",
        "Open the editor to see the rest.": "其余内容请点编辑查看。",
        "Sources": "来源",
        "Select an area manually each time. This may briefly move focus away from the interview window.": "每次手动框选区域，可能导致面试窗口短暂失焦。",
        "Analyzing": "分析中...",
        "captured, continue or finish": "已截取，继续截图或完成分析",
        "shots suffix": "张",
        "Standby": "待命",
        "Start Interview": "开始面试",
        "Starting": "正在启动",
        "Starting...": "正在开始...",
        "Stored locally in Keychain.": "已本地存储在 Keychain。",
        "Support": "支持",
        "Report a Problem": "反馈问题",
        "Describe the issue, optionally attach diagnostic logs, and track its progress.": "描述遇到的问题，可选择附加日志和图片，并查看处理进度。",
        "Feedback": "问题反馈",
        "Feedback History": "反馈记录",
        "Track the progress of problems you have reported.": "查看已反馈问题的处理进度。",
        "New Feedback": "新增反馈",
        "New reports and their review status will appear here.": "新反馈及其处理状态会显示在这里。",
        "Image attached": "已附图片",
        "Refresh Status": "刷新状态",
        "New": "新反馈",
        "Under Review": "处理中",
        "Resolved": "已解决",
        "Tell us what happened. You can follow the review status from Settings.": "请告诉我们发生了什么。提交后可在设置中查看处理状态。",
        "What went wrong?": "遇到了什么问题？",
        "Attach Diagnostic Logs": "附加诊断日志",
        "Attach an Image": "上传图片",
        "Optional. The image is compressed before upload.": "可选，图片会在上传前自动压缩。",
        "Choose Image": "选择图片",
        "Logs are redacted before upload. API keys, voiceprints, resumes, screenshots, and interview history are not included.": "日志会在上传前脱敏，不包含 API 密钥、声纹、简历、截图或面试历史。",
        "Submit Feedback": "提交反馈",
        "Submitting...": "正在提交...",
        "Feedback Could Not Be Sent": "反馈提交失败",
        "Feedback submitted. Your tracking code is %@.": "反馈已提交，查询编号为 %@。",
        "Feedback Conversation": "反馈对话",
        "Developer": "开发者",
        "You": "你",
        "Send Reply": "发送回复",
        "Please enter a reply.": "请输入回复内容。",
        "Developer replies will appear here after refreshing.": "刷新后可查看开发者的最新回复。",
        "Please describe the problem before submitting.": "请先描述问题再提交。",
        "The feedback service returned an invalid response.": "反馈服务返回了无效响应。",
        "The feedback service returned error %d.": "反馈服务返回错误 %d。",
        "The selected image could not be read.": "无法读取所选图片。",
        "The selected image is too large to upload.": "所选图片过大，无法上传。",
        "Switch to Wi-Fi and try again.": "建议切换到 Wi-Fi 后重试。",
        "System": "系统",
        "System Audio": "系统音频",
        "Target role": "目标岗位",
        "Terms of Service": "服务条款",
        "Test Connection": "测试连接",
        "Testing...": "正在测试...",
        "The original PDF file is not available. Re-import this PDF to enable preview.": "原始 PDF 文件不可用。请重新导入该 PDF 以启用预览。",
        "Theme": "主题",
        "Thinking": "思考中",
        "This interview does not have AI question records yet.": "这场面试还没有 AI 问题记录。",
        "This cannot be undone.": "删除后无法恢复。",
        "Title": "标题",
        "URL format error": "URL 格式错误",
        "Unexpected response": "响应异常",
        "Unknown": "未知",
        "Untitled Knowledge Asset": "未命名知识资料",
        "Upload PDF": "上传 PDF",
        "Upload failed": "上传失败",
        "Upload success.": "上传成功。",
        "Upload Diagnostic Logs": "上传诊断日志",
        "Upload Diagnostic Logs?": "上传诊断日志？",
        "Upload Logs": "上传日志",
        "Diagnostic Logs": "诊断日志",
        "Upload redacted recent diagnostics and receive a report code for support.": "上传经过脱敏的近期诊断信息，并获取用于联系客服的报告编号。",
        "Recent app diagnostics and device/version information will be redacted and uploaded. API keys, voiceprints, resumes, screenshots, and interview history are not included.": "近期应用诊断信息与设备/版本信息会在脱敏后上传；不会包含 API 密钥、声纹、简历、截图或面试历史。",
        "Upload complete. Your report code is %@. Send this code to support.": "上传完成。你的报告编号是 %@，请将该编号告诉客服。",
        "Log upload failed: %@": "日志上传失败：%@",
        "The log service returned an invalid response.": "日志服务返回了无效响应。",
        "The log service returned error %d.": "日志服务返回错误 %d。",
        "Uploading...": "正在上传...",
        "Please set a screenshot region in Settings before using preset region capture.": "请在设置中设置好截图区域后，再使用预设区域截图。",
        "Choose whether screenshots use a preset region for silent capture during interviews.": "选择面试中截图是否使用预设区域静默捕获",
        "Version": "版本",
        "Version, support, and app information": "版本、支持和应用信息",
        "Waiting": "等待中",
        "Waiting for connection": "等待连接",
        "Waiting for answer keywords": "等待回答关键词",
        "Waiting for answer": "等待回答",
        "Waiting for interview question": "等待面试问题",
        "Waiting for interview question...": "等待面试问题...",
        "New question detected · Tap to answer": "检测到新问题 · 点击回答",
        "🙋 You are answering": "🙋 你在作答",
        "🙋 Sounds like your answer — ignored": "🙋 内容像是你的回答，已忽略",
        "Filter My Own Speech by Content": "按内容过滤我说的话",
        "In microphone mode, transcripts that read like your own answer instead of an interviewer question are ignored. Works alongside voiceprints.": "麦克风模式下，识别文本如果更像你自己的回答而不是面试官提问，会被忽略。可与声纹识别同时使用。",
        "Relaxed": "宽松",
        "⚠️ Doubao Voice disconnected. Reconnecting…": "⚠️ 豆包语音连接断开，正在重连…",
        "Reconnect failed": "重连失败",
        "(The question is in the attached screenshot.)": "（题目在附带的截图中。）",
        "AI provider, model, API key and connection test": "AI 服务商、模型、API Key 与连接测试",
        "Keyboard Shortcuts": "快捷键设置",
        "Screenshot, scrolling, new question and screenshot submission shortcuts": "截图、文字翻动、切换新问题与提交截图等快捷键",
        "Set shortcuts for common actions. Select one, then press the new key combination.": "为常用操作设置快捷键，选中后直接按下新的按键组合即可更新。",
        "Action": "功能",
        "Shortcut": "快捷键",
        "Scroll Text Up": "文字上翻",
        "Scroll Text Down": "文字下翻",
        "Answer New Question": "切换新问题",
        "Screenshot Shortcut": "截图快捷键",
        "Submit Screenshots": "提交截图",
        "Press the new shortcut…": "按下新的快捷键…",
        "Restore Defaults": "恢复默认键",
        "Refreshing…": "刷新中…",
        "Refresh List": "刷新列表",
        "The list shows built-in models. Refresh it to load the provider's newest models, or type any model name below.": "当前为内置模型列表。点击“刷新列表”可获取服务商的最新模型，也可以在下方直接输入任意模型名。",
        "Model list updated from %@ on %@. Type any other model name below.": "模型列表已于 %2$@ 从 %1$@ 更新。也可以在下方输入其他模型名。",
        "Loaded %d models from %@.": "已从 %2$@ 获取 %1$d 个模型。",
        "This provider did not return a model list (HTTP %d).": "该服务商未返回模型列表（HTTP %d）。",
        "This provider did not return a model list.": "该服务商未返回模型列表。",
        "The API URL is invalid.": "API 地址无效。",
        "Account balance: %@": "账户余额：%@",
        " (top-up %@%@ + granted %@%@)": "（充值 %@%@ + 赠送 %@%@）",
        " — insufficient balance": " —— 余额不足",
        "This provider has no balance API for API keys; check the balance in its console.": "该服务商未提供可用 API Key 查询余额的接口，请到其控制台查看余额。",
        "Use a combination with ⌘, ⌥, ⌃ or ⇧ (or a function key).": "请使用带 ⌘、⌥、⌃ 或 ⇧ 的组合键（或功能键）。",
        "Already used by “%@”.": "已被“%@”使用。",
        "This shortcut is taken by another app.": "这个快捷键已被其他应用占用。",
        "Shortcuts work while the prompter is open. Answer New Question only works while the new-question bar is shown, and Delete / Submit only while you are taking screenshots; otherwise the key combinations stay with other apps. Press Esc to cancel recording.": "快捷键在提示板打开时生效。“切换新问题”只在出现新问题提示条时生效，“删除前一张截图 / 提交截图”只在截图过程中生效；其余时间这些按键仍交给其他应用使用。录制时按 Esc 取消。",
        "Pause Before Answering": "停顿多久后开始回答",
        "The interviewer's speech is treated as one question until they stay quiet this long. Use the manual trigger to answer right away.": "面试官停顿不超过这个时长时，前后的话都算同一个问题；停顿超过后才开始生成回答。需要立刻回答时可以用手动触发。",
        "Capture My Answers as Context": "采集我的回答作为上下文",
        "The prompter still answers only system audio. Microphone speech is kept in a limited session cache so AI can understand follow-up questions.": "提示板仍然只回答扬声器中的系统声音。麦克风内容只会保存在限长的本次会话缓存中，帮助 AI 理解后续追问。",
        "%.1f s": "%.1f 秒",
        "Standard": "标准",
        "Strict": "严格",
        "Speaker Recognition": "说话人识别",
        "Prompter Theme": "提示板主题",
        "Customize the prompt board appearance and size": "调整提示板的颜色、文字与尺寸",
        "Prompter Preview": "提示板预览",
        "Background Color": "背景颜色",
        "Font Color": "字体颜色",
        "Add Color": "添加颜色",
        "Saved Colors": "已保存颜色",
        "Delete Color": "删除颜色",
        "Live preview is displayed below the camera": "实时预览已显示在摄像头下方",
        "Changes are reflected in the floating prompt board immediately.": "设置变化会立即反映到悬浮提示板。",
        "Restore Default Style": "恢复默认样式",
        "Opacity": "透明度",
        "Font Size": "字体大小",
        "Width": "宽度",
        "Height": "高度",
        "Tell me about a project you are proud of.": "介绍一个你最自豪的项目。",
        "I led the project from discovery through launch and improved the key metric by 28%.": "我带领项目从调研推进到上线，并将核心指标提升了 28%。",
        "Set Up Voices": "设置声音",
        "Back to Settings": "返回设置",
        "Voices": "声音",
        "Voice": "声音",
        "None": "无",
        "Choose the voice that belongs to you during an interview.": "选择面试时代表你的声音；选择“无”可关闭识别。",
        "Turn off voice recognition": "关闭说话人识别",
        "Add Voice…": "添加声音…",
        "Active": "正在使用",
        "Available": "可用",
        "Rename Voice": "重命名声音",
        "Voice Name": "声音名称",
        "Enter a name that will help you recognize this voice.": "输入一个便于辨认的声音名称。",
        "Delete Voice": "删除声音",
        "This removes the voiceprint from this device.": "这会从本机删除该声纹。",
        "Voice recognition is off.": "说话人识别已关闭。",
        "Active voice updated.": "已切换当前声音。",
        "Recognition Sensitivity": "识别灵敏度",
        "Higher sensitivity is stricter when deciding whether a speaker is you.": "灵敏度越高，判断说话人是否为你时越严格。",
        "Add a Voice": "添加声音",
        "Voice Added": "声音已添加",
        "This voice is now selected for speaker recognition.": "此声音已设为当前识别声音。",
        "Speak naturally using the microphone and room you normally use for interviews.": "请使用平时面试的麦克风和环境自然说话。",
        "Start Voice Setup": "开始设置声音",
        "Preparing Microphone…": "正在准备麦克风…",
        "Processing…": "正在处理…",
        "Voice setup is complete.": "声音设置完成。",
        "Identify My Voice": "识别我的声音",
        "Sensitivity": "灵敏度",
        "Speaker Debug Logging": "声纹调试日志",
        "Enroll My Voice": "注册我的声音",
        "Re-enroll My Voice": "重新注册声音",
        "Re-enroll Voice": "重新注册声音",
        "Re-enroll or Test Voice": "重新注册或测试声音",
        "Your voiceprint stays on this device and is never uploaded.": "你的声纹仅保存在本机，绝不会上传。",
        "Voiceprints are biometric data. They are encrypted in Keychain and never uploaded.": "声纹属于生物特征数据，会加密保存在钥匙串中，绝不会上传。",
        "Speaker model ready": "声纹模型已就绪",
        "Speaker model is not downloaded": "尚未下载声纹模型",
        "Downloading...": "正在下载…",
        "Download Speaker Model (28.3 MB)": "下载声纹模型（28.3 MB）",
        "Downloading the on-device speaker model...": "正在下载端侧声纹模型…",
        "Speaker model downloaded and verified": "声纹模型已下载并校验",
        "Read this passage for about 15 seconds using the same microphone and room you will use for interviews.": "请使用面试时相同的麦克风和环境，朗读这段文字约 15 秒。",
        "Recording...": "正在录音…",
        "Keep speaking naturally until recording finishes.": "请自然朗读，直到录音结束。",
        "Voice enrollment complete. Run the self-check once to calibrate it.": "声音注册完成，请进行一次自检以校准阈值。",
        "Self-check": "声音自检",
        "Say one natural sentence to calibrate the matching threshold.": "自然说一句话，用于校准匹配阈值。",
        "Start Self-check": "开始自检",
        "Say one sentence now.": "现在请说一句话。",
        "Similarity: %.2f": "相似度：%.2f",
        "Self-check passed and thresholds were calibrated.": "自检完成，阈值已校准。",
        "Delete Voiceprint": "删除声纹",
        "No voice profile is enrolled": "尚未注册声纹",
        "Record at least three voice samples": "请至少录制三段声音样本",
        "The voice sample was too short or unclear": "声音样本太短或不够清晰",
        "Download the speaker model first": "请先下载声纹模型",
        "The downloaded speaker model failed verification": "下载的声纹模型校验失败",
        "Director Mode": "导演模式",
        "Director": "导演",
        "Host a prompt board or connect as a controller": "开启提示板，或作为控制端连接",
        "Start": "开始",
        "YOUR IP ADDRESS": "你的 IP 地址",
        "ENTER HOST IP ADDRESS": "输入 HOST IP 地址",
        "Connect": "连接",
        "Connecting…": "连接中…",
        "Connecting to %@…": "正在连接 %@…",
        "Waiting for host: %@": "正在等待 Host：%@",
        "Connection failed; retrying: %@": "连接失败，正在重试：%@",
        "Enter a valid host IP address": "请输入有效的 Host IP 地址",
        "Connected": "已连接",
        "Connected to host": "已连接 Host",
        "Waiting for host connection": "等待连接 Host",
        "WEB CONTROLLER": "网页控制端",
        "Scan to send without the app": "扫码即可发送，无需安装 App",
        "The Host prompt board must be running on the same Wi-Fi.": "Host 提示板需要在同一 Wi-Fi 下运行。",
        "Web controller ready": "网页控制端已就绪",
        "Starting web controller…": "正在启动网页控制端…",
        "Local network access is denied. Allow Jomi in System Settings → Privacy & Security → Local Network, then reopen the app.": "本地网络访问已被拒绝。请在系统设置 → 隐私与安全性 → 本地网络中允许 Jomi，然后重新打开应用。",
        "QUESTION": "问题",
        "USER in AI mode": "用户处于 AI 模式",
        "USER in Director mode": "用户处于导演模式",
        "Waiting for the Host to hear or capture a question": "等待 Host 听到或截取题目",
        "SEND MARKDOWN CONTENT": "发送 MARKDOWN 内容",
        "Supports headings, lists, code blocks and links": "支持标题、列表、代码块和链接",
        "User switched to AI mode": "用户已切换至 AI 模式",
        "User switched to Director mode": "用户已切换至导演模式",
        "Host opened the prompt board": "对方已打开提示板",
        "Host closed the prompt board": "对方已关闭提示板",
        "AI Deep Feedback": "AI 深度评价",
        "Answer with your own voice. AI asks, records, and evaluates after the interview.": "用你自己的表达回答。AI 负责提问、记录，并在结束后评估。",
        "Behavioral": "行为面",
        "Double-click to view image": "双击查看大图",
        "Edit the transcript before submitting. No AI help is shown during mock interviews.": "提交前可以编辑语音转写稿。模拟面试过程中不会显示 AI 帮助回答。",
        "Formal Interview": "正式面试",
        "Interview in progress": "正在面试中",
        "The user is already interviewing (%@). End the current interview before starting another one.": "用户正在面试中（%@）。请先结束当前面试，再开始新的面试。",
        "Dual-device mode — Scan to Connect": "双机位模式——扫码连接",
        "Dual-device mode — Floating Text": "双机位模式——浮动文字",
        "Dual-device mode — Remote Control": "双机位模式——远程控制",
        "Generating...": "正在生成...",
        "Generating mock interview questions from your role, JD, and selected knowledge bases.": "正在根据你的岗位、JD 和选中的知识库生成模拟面试题。",
        "History Type": "历史类型",
        "Improvement Suggestions": "改进建议",
        "Interview Evaluation": "面试评估",
        "Interview Setup": "面试设置",
        "Interviewer": "面试官",
        "Interviewer Language": "面试官语言",
        "Interviewer Speech Language": "面试官语音语言",
        "Show Chinese translation of English questions": "英文问题显示中文翻译",
        "Question translation": "问题翻译",
        "Source language": "原语言",
        "Target language": "译成",
        "Auto-detect": "自动识别",
        "Simplified Chinese": "简体中文",
        "Traditional Chinese": "繁体中文",
        "Japanese": "日语",
        "Korean": "韩语",
        "French": "法语",
        "German": "德语",
        "Spanish": "西班牙语",
        "Uses your configured AI to translate completed questions.": "使用已配置的 AI 翻译面试官说完的问题。",
        "Mock": "模拟",
        "Mock Interview": "模拟面试",
        "Mock Interview Complete": "模拟面试完成",
        "Mock Interview Failed": "模拟面试启动失败",
        "Mock Interview Options": "模拟面试设置",
        "Choose Interview Mode": "选择面试模式",
        "Choose the devices and interaction method for this interview.": "请选择本次面试的设备与交互方式。",
        "Dual-device Mode": "双机位模式",
        "Computer Mode": "电脑模式",
        "Connect a second device for discreet assistance.": "连接第二台设备获得隐蔽辅助。",
        "Use the existing prompt board on this computer.": "使用当前电脑上的原有提示板。",
        "Interaction Method": "交互方式",
        "Continue": "继续",
        "Scan to Connect": "扫码连接",
        "Floating Text": "浮动文字",
        "Remote Control": "远程控制",
        "Remote Control · Later": "远程控制 · 稍后实现",
        "Full desktop remote control will be added in the next phase.": "完整桌面远程控制将在下一阶段实现。",
        "Control this Mac from another device": "使用另一台设备控制这台 Mac",
        "Share without audio": "不共享音频",
        "Audio sharing is coming next. The current version shares the screen and accepts mouse, keyboard, scroll, and clipboard (Ctrl/⌘+C, Ctrl/⌘+V) input.": "音频共享将在后续版本接入。当前版本可共享屏幕画面，并接收鼠标、键盘、滚动输入，复制粘贴（Ctrl/⌘+C、Ctrl/⌘+V）会自动同步剪贴板。",
        "Keep both devices on the same trusted local network. The link contains a private session token.": "请确保两台设备位于同一个可信局域网；连接中包含本次会话的私密令牌。",
        "Click to copy": "点击复制",
        "Dual-device modes start muted. Use shortcuts or the companion device to switch audio modes.": "双机位模式默认静音，可使用快捷键或副设备切换音频模式。",
        "Scan with a phone or another device": "使用手机或其他设备扫码",
        "After continuing, the computer prompt board stays hidden. Answers and audio controls appear on the companion device.": "继续后电脑端不会显示提示板，回答与音频控制会显示在副设备上。",
        "Answer only (no explanation)": "只显示答案（不含解析）",
        "Text visibility": "文字可见度",
        "Text size": "文字大小",
        "Auto-hide after": "自动隐藏时间",
        "0 s keeps the text visible.": "设为 0 s 时文字始终显示。",
        "The draggable text uses adaptive difference blending so it remains faintly readable across changing backgrounds.": "可拖拽文字使用自适应差值混合，在不同背景上保持低可见度。",
        "Switch Audio Mode": "切换音频模式",
        "Make Floating Text Lighter": "调浅浮动文字",
        "Make Floating Text Darker": "调深浮动文字",
        "Exit Dual-device Mode": "退出双机位模式",
        "Accessibility (mouse & keyboard control)": "辅助功能（控制鼠标和键盘）",
        "Not allowed: the remote device can see the screen but cannot control the mouse or keyboard.": "未授权：远程设备可以看到画面，但无法控制鼠标和键盘。",
        "Open Accessibility Settings": "打开辅助功能设置",
        "Screen Recording (screen sharing)": "屏幕录制（共享画面）",
        "Not allowed: the remote device cannot see this screen.": "未授权：远程设备无法看到这台 Mac 的画面。",
        "Open Screen Recording Settings": "打开屏幕录制设置",
        "Re-check Permissions": "重新检测权限",
        "System Settings → Privacy & Security. If Jomi is already switched on but still shows as not allowed, remove it with “−”, add it again, then fully quit (⌘Q) and reopen the app. Screen Recording always needs a relaunch.": "位置：系统设置 → 隐私与安全性。如果 Jomi 的开关已打开但这里仍显示未授权，请用“−”移除后重新添加，然后完全退出（⌘Q）并重新打开 App。屏幕录制权限始终需要重启 App 才生效。",
        "Quit App to Apply Permissions": "退出 App 以应用权限",
        "Allowed": "已授权",
        "Authorize this exact app: %@": "请授权这个路径的 App：%@",
        "This build is signed to run locally (ad-hoc). macOS treats every rebuild as a new app, so the permission must be removed and added again after each Xcode build. Select a development team under Signing & Capabilities to keep it.": "当前版本是本地临时签名（ad-hoc）。macOS 会把每次重新构建视为一个新 App，所以每次用 Xcode 构建后都要在辅助功能里移除并重新添加。在 Signing & Capabilities 中选择开发团队即可避免。",
        "Reserved by macOS (Quit / Log Out / Lock Screen).": "macOS 系统保留（退出 / 退出登录 / 锁定屏幕）。",
        "Reserved by macOS (Force Quit).": "macOS 系统保留（强制退出）。",
        "Reserved by macOS (App Switcher).": "macOS 系统保留（应用切换）。",
        "Reserved by macOS (switch windows).": "macOS 系统保留（切换窗口）。",
        "Reserved by macOS (Spotlight / input sources / emoji).": "macOS 系统保留（聚焦搜索 / 输入法 / 表情）。",
        "Reserved by macOS (screenshots).": "macOS 系统保留（截屏）。",
        "Reserved by macOS (full screen).": "macOS 系统保留（全屏）。",
        "Reserved by macOS (show/hide Dock).": "macOS 系统保留（显示/隐藏程序坞）。",
        "Reserved by macOS (hide app).": "macOS 系统保留（隐藏应用）。",
        "Reserved by macOS (minimize).": "macOS 系统保留（最小化）。",
        "Reserved by macOS (Mission Control / Spaces).": "macOS 系统保留（调度中心 / 切换桌面）。",
        "Reserved by macOS (accessibility).": "macOS 系统保留（辅助功能）。",
        "Show shortcut hint during interviews": "面试期间显示快捷键提示窗",
        "Show a draggable, translucent shortcut reference window while an interview is active.": "面试进行时显示可拖拽的低透明度快捷键参考窗口。",
        "Interview Shortcuts": "面试快捷键",
        "All shortcuts stay globally active while an interview is open. Actions that are not currently applicable do nothing. Press Esc to cancel recording.": "面试进行期间所有快捷键均保持全局生效；当前场景不适用的操作不会执行。按 Esc 可取消快捷键录制。",
        "Choose the role you want to play in this mock interview.": "选择你希望在模拟面试中扮演的角色",
        "Interviewer Perspective": "面试官视角",
        "Ask interview questions and evaluate the candidate's answers.": "提出面试问题，考察候选人的回答与表现。",
        "Candidate Perspective": "面试者视角",
        "Answer realistic interview questions and practice your communication.": "回答模拟面试问题，练习表达与应答能力。",
        "Mock Interview · Interviewer": "模拟面试 · 面试官视角",
        "Mock Interview Preparation": "模拟面试准备",
        "Configure your questions and start a personalized mock interview.": "配置你的面试题目，开启个性化模拟面试。",
        "Target Role": "目标岗位",
        "Questions will be tailored to this opportunity.": "面试问题会围绕这个岗位进行调整。",
        "Link Knowledge Bases": "关联知识库",
        "Use multiple enabled knowledge bases to customize this interview.": "可关联多个已启用的知识库来定制本次面试。",
        "sources": "个来源",
        "Question Source": "题目来源",
        "Choose how this interview should build its questions.": "选择适合你的面试出题方式。",
        "AI Generated": "AI 智能生成",
        "Create new questions from the role and knowledge.": "根据岗位及知识库生成全新的面试题目。",
        "Q&A Banks": "知识库面试题库",
        "Practice the structured questions you prepared.": "练习提前准备的结构化面试问答。",
        "Mixed": "混合模式",
        "Combine prepared questions with fresh AI questions.": "结合已有面试题库与 AI 生成的新题目。",
        "Select Interview Q&A Banks": "选择面试问答题库",
        "%d selected": "已选 %d 个题库",
        "main questions": "道主问题",
        "No enabled structured Q&A banks were found in the linked knowledge bases.": "关联的知识库中没有已启用的结构化问答题库。",
        "Question Order": "出题顺序",
        "Random": "随机抽取",
        "Bank Order": "题库顺序",
        "Q&A Bank": "知识库题目",
        "Interview Length": "面试题量",
        "Choose the number of main questions for this session.": "选择本次模拟面试的主问题数量。",
        "AI Dynamic Follow-ups": "AI 动态追问",
        "Ask deeper questions from your answer without using the main-question quota.": "根据你的实际回答深入追问，不占用主问题数量。",
        "Interview Progress": "面试进度",
        "Microphone connected": "麦克风已连接",
        "Live Transcript": "实时转录",
        "AI Interviewer": "AI 面试官",
        "My Answer": "我的回答",
        "Transcribing...": "正在转录...",
        "This interview record is saved automatically.": "本次面试记录将自动保存",
        "Voice Answer": "语音回答",
        "Text Answer": "文字回答",
        "You can switch answer modes at any time.": "可随时切换回答方式",
        "Recording and transcribing your answer...": "正在录音并实时转录你的回答...",
        "Press the microphone when you are ready.": "准备好后点击麦克风开始回答。",
        "Repeat Question": "重复问题",
        "Complete Answer": "完成回答",
        "Preparing Next Question...": "正在准备下一题...",
        "Programming Language": "编程语言",
        "Default language for coding questions": "编程题默认使用的语言",
        "Previous Question": "上一题",
        "Next Question": "下一题",
        "Unable to assess this answer.": "暂时无法评估这次回答。",
        "Mute": "静音",
        "Mock Interviewer Language": "模拟面试官语言",
        "No feedback yet.": "还没有反馈。",
        "Pick one project from your background. What problem did you solve and what was your personal contribution?": "从你的经历中选一个项目。你解决了什么问题？你的个人贡献是什么？",
        "Project Deep Dive": "项目深挖",
        "questions": "题",
        "Role Fit": "岗位匹配",
        "Score": "得分",
        "Start Another Mock Interview": "再来一场模拟面试",
        "Start Mock Interview from Home": "从主页开始模拟面试",
        "Start Mock Interview": "开始模拟面试",
        "Start Recording": "开始录音",
        "Stop Recording": "停止录音",
        "Fill in the role, job description, model, and knowledge bases on the Home page, then click Mock Interview.": "请先在主页填写岗位、JD、模型和知识库，然后点击模拟面试。",
        "Strengths": "表现优势",
        "Submit Answer": "提交回答",
        "Submit Interview": "提交面试",
        "Suggested Answer": "参考优化答案",
        "Tell me about yourself and why this role fits your experience.": "请介绍一下你自己，以及为什么这个岗位适合你的经历。",
        "What strengths would you bring to this position, and what evidence supports them?": "你会给这个岗位带来哪些优势？有什么经历可以证明？",
        "Your Answer": "你的回答",
        "Evaluation complete.": "评估已完成。",
        "The evaluation was generated, but its format could not be parsed. Please try another mock interview.": "评估已生成，但格式无法解析。建议重新进行一次模拟面试。",
        "Completed the mock interview with recorded answers.": "完成了整场模拟面试，并留下了可复盘的回答记录。",
        "The answers provide material for follow-up coaching and formal interview personalization.": "你的回答已经可以作为后续训练和正式面试个性化回答的素材。",
        "Maintained continuity across multiple interview questions.": "能够连续完成多道追问，说明表达耐力和准备度已经有基础。",
        "Use the STAR structure to make each answer easier to evaluate.": "用 STAR 结构组织回答，让面试官更容易判断情境、行动和结果。",
        "Add concrete metrics, trade-offs, and personal contribution for each project example.": "每个项目例子补充具体指标、取舍过程和你的个人贡献。",
        "Prepare one concise closing sentence that connects your experience to the target role.": "准备一句简洁收尾，把经历明确连接到目标岗位。",
        "Your answer has been recorded.": "你的回答已记录。",
        "Strengthen it by adding context, your specific action, measurable result, and one reflection tied to the role.": "建议补充背景、你的具体行动、可衡量结果，以及和岗位相关的一句复盘。",
        "For this question, keep your original example but restructure it:": "这题可以保留你原来的例子，但重新组织为：",
        "first state the situation and goal, then name your personal decision, explain the trade-off, quantify the result, and end by connecting the learning to": "先说明情境和目标，再讲你的个人决策，解释取舍，量化结果，最后把收获连接到",
        "this role": "这个岗位",
        "Export Evaluation PDF": "导出评估 PDF",
        "Mock Interview Evaluation": "模拟面试评估",
        "Question Review": "问答记录",
        "Created At": "创建时间",
        "Job Role": "岗位",
        "Overall Score": "总分",
        "AI Improvement Suggestion": "AI 改进建议",
        "PDF export failed.": "PDF 导出失败。",
        "Allow microphone and speech-recognition access in System Settings first.": "请先在系统设置中允许麦克风和语音识别权限。",
        "API Key (optional for Ollama)": "API Key（Ollama 可留空）",
        "AI output": "AI 输出",
        "API keys and speech-service credentials are stored in Apple Keychain. They are used only to connect directly to the provider you configure. Voiceprints are encrypted in Keychain and never uploaded.": "API Key 和语音服务凭证保存在 Apple 钥匙串中，只用于直接连接你配置的服务商。声纹会加密保存在钥匙串中，绝不会上传。",
        "Availability": "可用性",
        "Credentials": "凭证",
        "Do not send confidential or restricted content to an external model or speech provider unless you have permission.": "除非已获得许可，请不要将机密或受限内容发送给外部模型或语音服务商。",
        "External model and speech features depend on the providers you configure. Fully local availability depends on your installed local models and Apple speech resources.": "外部模型和语音功能取决于你配置的服务商。完全本地化的可用性取决于你安装的本地模型和 Apple 语音资源。",
        "Generated responses can be incomplete or inaccurate. Review suggestions before relying on them.": "生成的回答可能不完整或不准确，请在采用之前自行核对。",
        "Jomi is a preparation and assistance tool. You are responsible for complying with interview rules, workplace or school policies, and local laws.": "Jomi 是一款面试准备与辅助工具。你需要自行遵守面试规则、工作单位或学校的规定以及当地法律。",
        "Jomi stores interview history, knowledge bases, API configuration, and preferences locally on your device.": "Jomi 会将面试历史、知识库、API 配置和偏好设置保存在你的设备本地。",
        "Local storage": "本地存储",
        "Third-party services": "第三方服务",
        "Using the app": "使用应用",
        "When you use an external AI or speech provider, the question, relevant context, screenshot, or audio required for that request may be sent directly to that provider under its own privacy terms.": "当你使用外部 AI 或语音服务时，该请求所需的问题、相关上下文、截图或音频可能会被直接发送给对应服务商，并受其隐私条款约束。",
        "You can use Ollama and Apple on-device speech recognition for a more local workflow. You can delete locally stored interview and knowledge content from the app.": "你可以使用 Ollama 和 Apple 本地语音识别获得更本地化的使用方式，也可以在应用中删除本地保存的面试和知识库内容。",
        "Your choices": "你的选择",
        "Your content": "你的内容",
        "The selected folder is used directly. Existing Jomi data is loaded; otherwise, your current data is copied there. Restart the app after changing folders.": "所选文件夹将直接作为数据目录。如果其中已有 Jomi 数据，应用会直接读取；否则会将当前数据复制到该目录。更改后请重新启动应用。",
        "Choose Folder": "选择文件夹",
        "Clear All Data": "清空全部数据",
        "Clear Local Data": "清空本地数据",
        "Configure speech recognition and the LLM separately. Credentials stay in the local Keychain, and requests go directly to the selected provider.": "语音识别与 LLM 分开配置。所有凭证只保存在本机钥匙串，请求直接发送给对应服务商。",
        "Could not change the storage location: %@": "无法更改存储位置：%@",
        "Could not clear local data: %@": "无法清空本地数据：%@",
        "Data Storage": "数据存储",
        "Delete Previous Screenshot": "删除前一张截图",
        "Direct connection": "直接连接",
        "Doubao Streaming Speech 2.0 · Concurrent": "豆包流式语音 2.0 · 并发版",
        "Doubao Streaming Speech 2.0 · Hourly": "豆包流式语音 2.0 · 小时版",
        "Get this from the app details in the Doubao Voice console": "从豆包语音控制台的应用信息中获取",
        "Hide Prompter During Screen Sharing": "屏幕共享时隐藏提示板",
        "Interview history, knowledge bases, and screenshots are stored together in this folder.": "历史记录、知识库和截图统一保存在这个文件夹中。",
        "Interview history, knowledge bases, and screenshots were deleted.": "历史记录、知识库和截图已删除。",
        "Local only": "仅本地",
        "Open Folder": "打开文件夹",
        "Recognition Engine": "识别引擎",
        "Recognition Model": "识别模型",
        "Request Permission": "请求权限",
        "Screen Recording Permission Granted": "屏幕录制权限已开启",
        "Screen Recording Permission Not Granted": "尚未获得屏幕录制权限",
        "Screenshot Incomplete": "截图未完成",
        "Speech Recognition": "语音识别",
        "Storage": "存储",
        "Storage Location": "存储位置",
        "Streaming Speech 1.0 · Hourly": "流式语音 1.0 · 小时版",
        "The 2.0 hourly plan is recommended. Create an app in the Doubao Voice console, enable the matching model, then copy its App ID and Access Token.": "推荐选择 2.0 小时版。请先在豆包语音控制台创建应用并开通对应模型，然后复制该应用的 App ID 和 Access Token。",
        "The API key stays in the local Keychain and is never uploaded to a Jomi service. Ollama usually needs no key.": "API Key 只保存在本机钥匙串，不会上传到 Jomi 服务。Ollama 通常无需 Key。",
        "Existing Jomi data was found. Quit and reopen Jomi to load it.": "发现已有的 Jomi 数据。请完全退出并重新打开应用以加载这些数据。",
        "This permanently deletes all interview history, knowledge bases, and saved screenshots. API keys and app preferences are not affected.": "这会永久删除所有面试历史、知识库和已保存截图，但不会影响 API Key 和应用偏好设置。",
        "Upload File": "上传文件",
        "Used to transcribe the interviewer in real time. Doubao requires an App ID and Access Token; Apple on-device recognition requires no credentials.": "用于实时识别面试官语音。豆包语音识别使用 App ID 与 Access Token；Apple 本地识别无需凭证。",
        "View Doubao streaming speech documentation": "查看豆包双向流式语音识别文档",
        "When enabled, the prompter is hidden from screenshots and screen sharing.": "开启后，提示板不会出现在截图或屏幕共享画面中。",
        "Your data was copied successfully. Quit and reopen Jomi to use the new storage location.": "数据已成功复制。请完全退出并重新打开 Jomi，以使用新的存储位置。",
        "%d screenshots captured": "已获取 %d 张截图",
        "✅ Apple on-device speech recognition is available.": "✅ Apple 本地语音识别可以使用。",
        "✅ Connection successful: connected directly to %@": "✅ 连接成功：已直接连接到 %@",
        "A suggestion could not be generated. Try again later or capture a clearer question region.": "暂时无法生成建议。请稍后重试，或重新截取更清晰的题目区域。",
        "Apple On-Device Recognition": "Apple 本地识别",
        "Code": "代码",
        "Code generation failed. Try another language or try again.": "代码生成失败，请换一种语言或重试。",
        "Connection timed out": "连接超时",
        "Detecting...": "检测中...",
        "Disable this knowledge base": "关闭该知识库",
        "Doubao Speech Recognition 2.0": "豆包语音识别 2.0",
        "Doubao Voice %d: %@": "豆包语音 %d：%@",
        "Doubao Voice connection failed: %@": "豆包语音连接失败：%@",
        "Doubao Voice connection failed. Check the App ID, Access Token, and model access.": "豆包语音连接失败，请检查 App ID、Access Token 和模型权限。",
        "Doubao Voice handshake failed (%@). The selected plan is %@. Confirm that the same plan is enabled for this App ID and that the Access Token belongs to the same app.": "豆包语音握手失败（%@）。当前选择的是%@，请确认控制台为这个 App ID 开通了相同版本，并检查 Access Token 是否属于同一个应用。",
        "Doubao speech recognition is unavailable. Switching to Apple on-device recognition...": "豆包语音暂不可用，正在切换 Apple 本地识别...",
        "Drag to select a screenshot region  |  ESC to cancel": "拖动选择截图区域  |  ESC 取消",
        "Enable this knowledge base": "开启该知识库",
        "Enter the Doubao Voice App ID and Access Token in API settings first": "请先在 API 配置中填写豆包语音 App ID 和 Access Token",
        "Enter the Doubao Voice App ID and Access Token first.": "请先填写豆包语音 App ID 和 Access Token。",
        "Enter the Doubao Voice App ID and Access Token.": "请填写豆包语音 App ID 和 Access Token。",
        "File imported": "文件已导入",
        "File imported, but no readable text was found": "文件已导入，但没有找到可读取的文本",
        "Generating code...": "代码生成中...",
        "Jomi does not have Screen & System Audio Recording access, or macOS denied the request: %@. Enable the current version in System Settings → Privacy & Security → Screen & System Audio Recording, then quit and reopen the app.": "Jomi 没有屏幕与系统音频录制权限，或 macOS 拒绝了当前捕获请求：%@。请在系统设置 → 隐私与安全性 → 屏幕与系统音频录制中启用当前版本，然后完全退出并重新打开应用。",
        "Microphone and speech-recognition permission required": "需要麦克风和语音识别权限",
        "Microphone permission required": "需要麦克风权限",
        "Neither Doubao nor Apple on-device speech recognition could start": "豆包语音和 Apple 本地识别都未能启动",
        "No clear question was recognized. Try capturing a larger region.": "没有识别到清晰题目，可以重新截取更大的区域。",
        "No content suitable for analysis was extracted from the company website.": "没有从公司网站提取到可供分析的内容。",
        "No display was found, so system audio cannot be captured.": "未找到显示器，无法捕获系统音频。",
        "OCR failed: %@": "OCR 识别失败：%@",
        "Screen-recording permission is required. Allow Jomi in System Settings → Privacy & Security → Screen & System Audio Recording, then quit and reopen the app.": "需要屏幕录制权限。请在系统设置 → 隐私与安全性 → 屏幕与系统音频录制中允许 Jomi，然后完全退出并重新打开应用。",
        "Screenshot failed: %@. If macOS denied this version, enable Jomi in System Settings → Privacy & Security → Screen & System Audio Recording, then quit and reopen the app.": "截图失败：%@。如果 macOS 拒绝了当前版本，请在系统设置 → 隐私与安全性 → 屏幕与系统音频录制中启用 Jomi，然后完全退出并重新打开应用。",
        "Starting Doubao speech recognition...": "正在启动豆包语音识别...",
        "System audio is available only on macOS": "系统声音仅支持 macOS",
        "System-audio capture was interrupted: %@": "系统音频捕获中断：%@",
        "The current AI provider did not return company information.": "当前 AI 服务未返回公司资料。",
        "The current microphone has no available audio input. Check the input device in Zoom/Teams and System Settings.": "当前麦克风设备没有可用的音频输入，请检查 Zoom/Teams 与系统声音设置中的输入设备。",
        "The Doubao Voice endpoint is invalid.": "豆包语音接口地址无效。",
        "The server closed the connection (%d)": "服务端关闭连接（%d）",
        "The server closed the connection: %@": "服务端关闭连接：%@",
        "The server returned an unknown error": "服务端返回未知错误",
        "The Volcano ASR response could not be parsed": "火山 ASR 返回无法解析",
        "Unable to encode the initialization request": "无法编码初始化请求",
        "Unable to save credentials: %@ (%d)": "无法保存凭证：%@（%d）",
        "Unknown handshake error": "未知握手错误",
        "Volcano ASR connection failed: %@": "火山 ASR 连接失败：%@",
        "Volcano ASR error %d: %@": "火山 ASR 错误 %d：%@",
        "Volcano ASR error: %d": "火山 ASR 错误：%d",
        "concurrent plan": "并发版",
        "hourly plan": "小时版",
        "⚠️ Doubao Voice disconnected: %@": "⚠️ 豆包语音连接断开：%@",
        "⚠️ The microphone changed. Reconnecting…": "⚠️ 麦克风设备已变化，正在重新连接…",
        "⚠️ The system-audio route changed. Reconnecting…": "⚠️ 系统音频通道已变化，正在重新连接…",
        "🎙 Listening...": "🎙 监听中...",
        "🎙 Listening with Doubao Voice...": "🎙 豆包语音监听中...",
        "🎙 Using Apple on-device recognition (Doubao failed to start: %@)": "🎙 Apple 本地识别中（豆包语音启动失败：%@）",
        "🔊 Listening to system audio with Doubao Voice...": "🔊 豆包语音系统声音监听中...",
        "🔊 Listening to system audio...": "🔊 系统声音监听中...",
        "🔍 Transcribing...": "🔍 识别中...",
        "🔗 Doubao Voice connected": "🔗 豆包语音已连接",
        "🔴 Doubao Voice is transcribing system audio...": "🔴 豆包语音正在识别系统声音...",
        "🔴 Recording with Doubao Voice...": "🔴 豆包语音录音中...",
        "🔴 Recording...": "🔴 录音中...",
        "❌ Unable to capture system audio: %@": "❌ 无法捕获系统音频：%@",
        "✅ Doubao Voice connection successful.": "✅ 豆包语音连接成功。",
        "connected": "已连接",
        "%d new skills added.": "新增 %d 项技能。",
        "%d projects added.": "已添加 %d 个项目。",
        "AI summary": "AI 摘要",
        "AI summary failed (the original is saved; regenerate later):": "AI 摘要生成失败（原文已保存，可稍后重新生成）：",
        "AI summary updated.": "AI 摘要已更新。",
        "Add": "添加",
        "Add a skill": "添加技能",
        "Add project": "添加项目",
        "Answer preferences for the AI, for this knowledge base only. For example: keep answers under 3 sentences; use the STAR structure; use simple English.": "仅对此知识库生效的 AI 回答偏好。例如：回答不超过 3 句话；使用 STAR 结构；用简单的英语。",
        "Click to choose a file. AI turns it into an editable Markdown original plus a summary and skill tags.": "点击选择文件。AI 会将其整理为可编辑的 Markdown 原文，并生成摘要和技能标签。",
        "Converting resume to Markdown…": "正在将简历转换为 Markdown…",
        "Copied to “%@”": "已复制到「%@」",
        "Copy to…": "复制到…",
        "Custom instructions": "自定义指令",
        "Delete resume?": "删除简历？",
        "Duplicate": "复制",
        "Duplicated as “%@”": "已复制为「%@」",
        "Edit original": "编辑原文",
        "Enter a valid GitHub link.": "请输入有效的 GitHub 链接。",
        "Extract skills from the resume": "从简历中提取技能",
        "Extracting skills from the resume…": "正在从简历中提取技能…",
        "From resume": "从简历提取",
        "Generating AI summary…": "正在生成 AI 摘要…",
        "Generating project summaries…": "正在生成项目摘要…",
        "GitHub link detected — added to Projects.": "检测到 GitHub 链接，已添加到项目。",
        "GitHub rate limit reached. Try again in a few minutes.": "已达到 GitHub 访问频率限制，请几分钟后重试。",
        "GitHub repository not found or not public.": "未找到该 GitHub 仓库，或仓库未公开。",
        "Import link": "导入链接",
        "Keep as material": "作为普通资料",
        "Materials": "资料",
        "New Knowledge Base": "新建知识库",
        "New note": "新建笔记",
        "New Q&A bank": "新建问答题库",
        "Interview Q&A Bank": "面试问答题库",
        "Edit Q&A Bank": "编辑问答题库",
        "Question bank title": "题库名称",
        "Structured Q&A bank": "结构化问答题库",
        "Question bank saved": "题库已保存",
        "Add primary question": "添加一级问题",
        "Add question": "添加问题",
        "New question": "新问题",
        "New follow-up": "新追问",
        "Outline": "目录",
        "Add a question or paste a batch for AI to organize.": "添加问题，或批量粘贴后让 AI 自动整理。",
        "Primary question": "一级问题",
        "Untitled primary question": "未命名一级问题",
        "Answer": "答案",
        "Follow-ups": "追问",
        "Follow-up": "追问",
        "Add follow-up": "添加追问",
        "Follow-up question": "追问问题",
        "Follow-up answer": "追问答案",
        "Drag to reorder": "拖拽排序",
        "%ld follow-ups": "%ld 个追问",
        "No questions yet": "暂无问题",
        "Add a primary question or paste a batch for AI to organize.": "添加一级问题，或批量粘贴后让 AI 自动整理。",
        "Batch import": "批量导入",
        "Batch paste import": "批量粘贴导入",
        "Choose text file": "选择文本文件",
        "Paste questions and answers in any reasonable format. AI will identify primary questions, follow-ups, and their answers.": "粘贴任意常见格式的问题和答案，AI 会识别一级问题、追问及其对应答案。",
        "The AI did not return a valid question bank.": "AI 没有返回有效的题库结构。",
        "No questions were found in the imported text.": "导入内容中没有识别到问题。",
        "Set up an AI provider in Settings before using batch import.": "使用批量导入前，请先在设置中配置 AI 服务。",
        "No other knowledge bases": "没有其他知识库",
        "No readable text was found in this file.": "该文件中没有可读取的文本。",
        "No skills yet. They are extracted when you upload a resume, or add them yourself (comma-separated).": "暂无技能。上传简历时会自动提取，也可以自己添加（用逗号分隔）。",
        "Not uploaded": "未上传",
        "Note": "笔记",
        "Notes, study documents, web pages and more. Pasting a GitHub link adds it to Projects automatically.": "笔记、学习文档、网页等。粘贴 GitHub 链接会自动添加到项目。",
        "One knowledge base per target role: resume, skills, projects and materials live here.": "每个目标职位一个知识库：简历、技能、项目和资料都放在这里。",
        "Open link": "打开链接",
        "Open on GitHub": "在 GitHub 打开",
        "Paste a GitHub repository link, or a profile link to import the 6 most recently updated repositories.": "粘贴 GitHub 仓库链接，或粘贴个人主页链接以导入最近更新的 6 个仓库。",
        "Paste a web page, PDF or Google Drive link": "粘贴网页、PDF 或 Google Drive 链接",
        "Project import failed:": "项目导入失败：",
        "Projects": "项目",
        "Reading the repository from GitHub…": "正在从 GitHub 读取仓库…",
        "Regenerate summary": "重新生成摘要",
        "Remove": "移除",
        "Replace": "替换",
        "Replace resume?": "替换简历？",
        "Resume": "简历",
        "Resume original (Markdown)": "简历原文（Markdown）",
        "Resume processed. %d skills extracted.": "简历已处理，提取了 %d 项技能。",
        "Saved automatically": "已自动保存",
        "Set as resume": "设为简历",
        "Skill extraction failed:": "技能提取失败：",
        "Skills": "技能",
        "The AI did not return a summary.": "AI 没有返回摘要。",
        "The AI summary is regenerated after you save the original.": "保存原文后会重新生成 AI 摘要。",
        "The resume original and AI summary will be removed from this knowledge base. Skills are kept.": "将从此知识库中移除简历原文和 AI 摘要，技能会保留。",
        "These projects are already in this knowledge base.": "这些项目已在此知识库中。",
        "This knowledge base already has a resume. Uploading replaces its original and AI summary.": "此知识库已有简历。上传将替换原文和 AI 摘要。",
        "Upload resume (PDF / Word)": "上传简历（PDF / Word）",
        "Uploaded": "已上传",
        "Use as resume?": "设为简历？",
        "“%@” already has a resume. Copying will replace it.": "「%@」已有简历，复制将替换它。",
        "“%@” looks like a resume. Set it as this knowledge base's resume? AI will clean up the original and extract skills.": "「%@」看起来是一份简历。要设为此知识库的简历吗？AI 会整理原文并提取技能。",
        "Ask each time": "每次询问",
        "Always organize with AI": "总是用 AI 整理",
        "Save original only": "只保存原文",
        "Organize uploaded resumes with AI": "上传简历时用 AI 整理",
        "Organize this resume with AI?": "用 AI 整理这份简历吗？",
        "Organize with AI": "用 AI 整理",
        "Creates an editable Markdown original, a summary and skill tags, and adds the projects linked in the resume to Projects.": "生成可编辑的 Markdown 原文、摘要和技能标签，并把简历中带链接的项目自动加入“项目”。",
        "Saves the resume text as it is. Click “Generate AI summary” any time later.": "直接保存简历文字，之后可以随时点“AI 生成摘要”。",
        "Remember my choice (change it in Settings)": "记住我的选择（可在设置中更改）",
        "Generate AI summary": "AI 生成摘要",
        "Original saved. Click “Generate AI summary” whenever you want the summary, skills and projects.": "原文已保存。需要摘要、技能和项目时，点“AI 生成摘要”即可。",
        "Original saved. Set up an AI provider in Settings, then click “Generate AI summary”.": "原文已保存。在设置中配置 AI 服务后，可以点“AI 生成摘要”。",
        "Adding the projects linked in the resume…": "正在添加简历中的项目…",
        "%d projects added from the resume.": "已从简历中添加 %d 个项目。",
        "Click to choose a file. You can let AI turn it into an editable Markdown original with a summary, skill tags and linked projects.": "点击选择文件。可以选择让 AI 整理成可编辑的 Markdown 原文，并生成摘要、技能标签和项目。",
        "Interview Schedule": "面试日程",
        "Schedule": "日程",
        "Next Interview": "下一场面试",
        "Keep every interview, preparation note, and follow-up in one place.": "集中管理每场面试、准备资料和后续进展。",
        "New Interview": "新增面试",
        "Upcoming": "即将到来",
        "Ended": "已结束",
        "All": "全部",
        "%d upcoming": "即将到来 %d 场",
        "Today": "今天",
        "Tomorrow": "明天",
        "Within 7 Days": "本周（7 天内）",
        "Your interview schedule is empty.": "这里还空空的。",
        "Add an interview to start preparing.": "点「新增面试」开始准备吧。",
        "Current": "当前准备中",
        "Interview ended — remember to update the status.": "面试已结束，记得更新状态。",
        "Join Meeting": "进入会议",
        "Update Status": "更新状态",
        "Prepare": "准备面试",
        "Copy as Next Round": "复制为下一轮",
        "Stop Calendar Sync": "取消同步日历",
        "Sync to Calendar": "同步日历",
        "Export .ics": "导出 .ics",
        "Delete Interview": "删除面试",
        "This removes the schedule item but keeps its interview history.": "日程会被删除，但已有面试记录会保留。",
        "Unable to Export": "无法导出",
        "Online": "线上",
        "Offline": "线下",
        "Meeting Link": "会议链接",
        "Tencent Meeting": "腾讯会议",
        "Feishu": "飞书",
        "DingTalk": "钉钉",
        "in %d days": "还有 %d 天",
        "in %d hours": "还有 %d 小时",
        "in %d minutes": "还有 %d 分钟",
        "In progress": "进行中",
        "Edit Interview": "编辑面试",
        "Company *": "公司 *",
        "Role *": "职位 *",
        "Round": "轮次",
        "Status": "状态",
        "Date *": "日期 *",
        "Time *": "时间 *",
        "Duration": "时长",
        "%d minutes": "%d 分钟",
        "Address": "地址",
        "Interview Address": "面试地址",
        "Another interview starts within 2 hours. You can still save this one.": "与已有面试相隔不到 2 小时，仍可继续保存。",
        "This time has already passed. Save anyway?": "这个时间已经过去了，确定吗？",
        "Linked Knowledge Bases": "绑定知识库",
        "Sync to System Calendar": "同步到系统日历",
        "Adds reminders 1 day and 1 hour before.": "将提前 1 天和 1 小时提醒。",
        "This time has already passed": "这个时间已经过去了",
        "Save Anyway": "仍然保存",
        "Are you sure you want to add this interview?": "确定要添加这场面试吗？",
        "First Round": "一面",
        "Pending": "待面试",
        "Completed": "已面完",
        "Awaiting Result": "等结果",
        "Passed": "通过",
        "Failed": "未通过",
        "Offer": "已拿 offer",
        "Withdrawn": "已放弃",
        "Current Interview": "当前面试",
        "No Interview (Free Draft)": "不关联面试（自由填写）",
        "View in Schedule": "在日程中查看",
        "Changes save automatically to this interview": "修改会自动保存到这场面试",
        "Loaded “%@ · %@”. Good luck!": "已载入「%@ · %@」，祝你顺利！",
        "Calendar or Export Error": "日历或导出出错",
        "Calendar access is off. Enable it in System Settings › Privacy & Security › Calendars, or export an .ics file instead.": "日历权限未开启。请前往“系统设置 › 隐私与安全性 › 日历”开启，或改为导出 .ics 文件。",
        "No writable system calendar is available.": "没有可写入的系统日历。",
    ]
}

extension Color {
    static var appBG: Color { AppThemeMode.current == .dark ? Color(hex: "#0B1020") : Color(hex: "#F9FAFC") }
    static var appPanel: Color { AppThemeMode.current == .dark ? Color(hex: "#111827") : Color(hex: "#FFFFFF") }
    static var appSurface: Color { AppThemeMode.current == .dark ? Color(hex: "#111827") : Color(hex: "#FFFFFF") }
    static var appSurfaceHover: Color { AppThemeMode.current == .dark ? Color(hex: "#1E293B") : Color(hex: "#F1F5FA") }
    static var appField: Color { AppThemeMode.current == .dark ? Color.white.opacity(0.055) : Color(hex: "#F1F5F9") }
    static var appBorder: Color { AppThemeMode.current == .dark ? Color.white.opacity(0.06) : Color(hex: "#E2E8F0") }
    static var appText: Color { AppThemeMode.current == .dark ? Color(hex: "#F8FAFC") : Color(hex: "#172033") }
    static var appMuted: Color { AppThemeMode.current == .dark ? Color(hex: "#94A3B8") : Color(hex: "#728197") }
    static var appPrimary: Color { AppThemeMode.current == .dark ? Color(hex: "#6366F1") : Color(hex: "#2F6BFF") }
    static var appPrimaryHover: Color { AppThemeMode.current == .dark ? Color(hex: "#4F46E5") : Color(hex: "#2458DA") }
    static var appGreen: Color { AppThemeMode.current == .dark ? Color(hex: "#22C55E") : Color(hex: "#20964A") }
    static var appYellow: Color { AppThemeMode.current == .dark ? Color(hex: "#F59E0B") : Color(hex: "#C47A12") }
    static var appDanger: Color { AppThemeMode.current == .dark ? Color(hex: "#EF4444") : Color(hex: "#DC2626") }
    static var appButton: Color { AppThemeMode.current == .dark ? Color.white.opacity(0.075) : Color(hex: "#EEF3F8") }
    static var appAccent: Color { Color.appPrimary }

    init(hex: String) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var value: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&value)
        let red = Double((value >> 16) & 0xff) / 255
        let green = Double((value >> 8) & 0xff) / 255
        let blue = Double(value & 0xff) / 255
        self.init(.sRGB, red: red, green: green, blue: blue, opacity: 1)
    }
}

enum AppRadius {
    static let card: CGFloat = 20
    static let button: CGFloat = 16
    static let input: CGFloat = 16
    static let modal: CGFloat = 24
}

extension Font {
    static let appTitle = Font.system(size: 40, weight: .bold)
    static let appTitleCompact = Font.system(size: 32, weight: .bold)
    static let appSection = Font.system(size: 24, weight: .semibold)
    static let appBody = Font.system(size: 16)
    static let appBodyMedium = Font.system(size: 16, weight: .medium)
    static let appCaption = Font.system(size: 14)
    static let appCaptionMedium = Font.system(size: 14, weight: .medium)
    static let appSmall = Font.system(size: 12)
}

struct PremiumCardModifier: ViewModifier {
    var radius: CGFloat = AppRadius.card
    var padding: CGFloat = 20
    var hover: Bool = false

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill((hover ? Color.appSurfaceHover : Color.appSurface).opacity(AppThemeMode.current == .dark ? 0.82 : 0.96))
                    .overlay {
                        RoundedRectangle(cornerRadius: radius, style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: [Color.white.opacity(AppThemeMode.current == .dark ? 0.08 : 0.52), Color.clear],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: radius, style: .continuous)
                            .stroke(Color.appBorder, lineWidth: 1)
                    }
                    .shadow(color: Color(hex: "#52677A").opacity(AppThemeMode.current == .dark ? 0.35 : 0.10), radius: 28, x: 0, y: 12)
            }
    }
}

struct DarkFieldModifier: ViewModifier {
    func body(content: Content) -> some View {
        content
            .font(.appBody)
            .foregroundStyle(Color.appText)
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(Color.appField)
            .clipShape(RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
    }
}

enum AppButtonKind {
    case primary
    case secondary
    case ghost
}

struct AppButtonStyle: ButtonStyle {
    var prominent = false
    var kind: AppButtonKind?

    func makeBody(configuration: Configuration) -> some View {
        let resolved = kind ?? (prominent ? AppButtonKind.primary : AppButtonKind.secondary)

        configuration.label
            .font(.appCaptionMedium)
            .foregroundStyle(foreground(for: resolved))
            .padding(.horizontal, 18)
            .frame(minHeight: 46)
            .background(background(for: resolved, pressed: configuration.isPressed))
            .clipShape(RoundedRectangle(cornerRadius: AppRadius.button, style: .continuous))
            .opacity(configuration.isPressed ? 0.84 : 1)
    }

    private func foreground(for kind: AppButtonKind) -> Color {
        switch kind {
        case .primary: return Color.white
        case .secondary, .ghost: return Color.appText
        }
    }

    @ViewBuilder
    private func background(for kind: AppButtonKind, pressed: Bool) -> some View {
        switch kind {
        case .primary:
            (pressed ? Color.appPrimaryHover : Color.appPrimary)
        case .secondary:
            (pressed ? Color.appSurfaceHover : Color.appButton)
        case .ghost:
            Color.clear
        }
    }
}

struct StatusPill: View {
    let text: String
    var tint: Color = .appPrimary

    var body: some View {
        Text(text)
            .font(.appSmall.weight(.semibold))
            .foregroundStyle(tint)
            .lineLimit(1)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(tint.opacity(0.12))
            .clipShape(Capsule())
    }
}

struct PremiumMenuPicker: View {
    @Binding var selection: String
    let options: [(value: String, label: String)]
    var minWidth: CGFloat = 160

    var body: some View {
        Menu {
            ForEach(options, id: \.value) { option in
                Button {
                    selection = option.value
                } label: {
                    if option.value == selection {
                        Label(option.label, systemImage: "checkmark")
                    } else {
                        Text(option.label)
                    }
                }
            }
        } label: {
            HStack(spacing: 10) {
                Text(selectedLabel)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.appText)
                    .lineLimit(1)
                Spacer(minLength: 12)
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Color.appMuted)
            }
            .padding(.horizontal, 14)
            .frame(minWidth: minWidth, minHeight: 40)
            .background(controlBackground)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize(horizontal: true, vertical: false)
    }

    private var selectedLabel: String {
        options.first(where: { $0.value == selection })?.label ?? selection
    }

    private var controlBackground: some View {
        RoundedRectangle(cornerRadius: 13, style: .continuous)
            .fill(
                LinearGradient(
                    colors: AppThemeMode.current == .dark
                        ? [Color(hex: "#263247"), Color(hex: "#182131")]
                        : [Color.white, Color(hex: "#F3F6FB")],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
            .overlay {
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .stroke(
                        AppThemeMode.current == .dark
                            ? Color.white.opacity(0.10)
                            : Color(hex: "#D9E2EE"),
                        lineWidth: 1
                    )
            }
            .shadow(
                color: Color.black.opacity(AppThemeMode.current == .dark ? 0.20 : 0.07),
                radius: 8,
                x: 0,
                y: 3
            )
    }
}

struct PremiumSegmentedPicker: View {
    @Binding var selection: String
    let options: [(value: String, label: String)]

    var body: some View {
        HStack(spacing: 4) {
            ForEach(options, id: \.value) { option in
                Button {
                    withAnimation(.easeOut(duration: 0.16)) {
                        selection = option.value
                    }
                } label: {
                    Text(option.label)
                        .font(.system(size: 14, weight: option.value == selection ? .semibold : .medium))
                        .foregroundStyle(option.value == selection ? Color.white : Color.appText.opacity(0.78))
                        .frame(maxWidth: .infinity, minHeight: 36)
                        .padding(.horizontal, 10)
                        .background {
                            if option.value == selection {
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(
                                        LinearGradient(
                                            colors: [Color.appPrimary, Color(hex: "#4F8CFF")],
                                            startPoint: .topLeading,
                                            endPoint: .bottomTrailing
                                        )
                                    )
                                    .shadow(color: Color.appPrimary.opacity(0.22), radius: 6, x: 0, y: 3)
                            }
                        }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .background {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(AppThemeMode.current == .dark ? Color(hex: "#182131") : Color(hex: "#F2F5FA"))
                .overlay {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(Color.appBorder.opacity(0.9), lineWidth: 1)
                }
        }
    }
}

extension View {
    func darkField() -> some View {
        modifier(DarkFieldModifier())
    }

    func premiumCard(radius: CGFloat = AppRadius.card, padding: CGFloat = 20, hover: Bool = false) -> some View {
        modifier(PremiumCardModifier(radius: radius, padding: padding, hover: hover))
    }

    @ViewBuilder
    func appInsetGroupedListStyle() -> some View {
        #if os(iOS)
        self.listStyle(.insetGrouped)
        #else
        self.listStyle(.plain)
        #endif
    }
}
