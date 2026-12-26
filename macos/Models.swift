import SwiftUI
import Foundation
#if os(macOS)
import AppKit
#else
import UIKit
#endif

// MARK: - Core Question & Subject Models

struct QuestionOption: Codable, Hashable, Identifiable {
    var id: String { key }
    let key: String
    let text: String
}

struct Question: Codable, Identifiable, Hashable {
    let id: Int
    let chapterId: String
    let chapterLabel: String
    let source: String
    let num: Int
    let type: String
    let stem: String
    let options: [QuestionOption]
    let answer: String
    let explanation: String
    let knowledgePoint: String
    let isKey: Bool
    let tag: String

    /// 是否属于可转换为简答题的选择题（单选 / 多选）
    var isChoiceQuestion: Bool {
        (type == "单选题" || type == "多选题") && !options.isEmpty
    }

    /// 归一化考频等级（"高频" / "中频" / "低频" / nil），支持 "低频·易错" 等复合标签
    var frequencyLevel: String? {
        if tag.contains("高频") { return "高频" }
        if tag.contains("中频") { return "中频" }
        if tag.contains("低频") { return "低频" }
        return nil
    }

    /// 判断是否匹配给定考频筛选项（"全部" / "高频" / "高中频" / "中频" / "低频"）
    func matchesFrequency(_ filter: String) -> Bool {
        if filter == "全部" || filter == "ALL" || filter.isEmpty { return true }
        guard let lvl = frequencyLevel else { return false }
        if filter == "高中频" { return lvl == "高频" || lvl == "中频" }
        return lvl == filter
    }

    /// 全简答题模式下的标准答案：提取正确选项的实际文本内容（多选用「；」拼接）
    var shortAnswerText: String {
        guard isChoiceQuestion else { return answer }
        let normAns = answer.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if type == "单选题" {
            if let matched = options.first(where: { $0.key.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() == normAns }) {
                return matched.text
            }
        } else if type == "多选题" {
            let matchedTexts = options.filter { opt in
                let k = opt.key.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                return !k.isEmpty && normAns.contains(k)
            }.map(\.text)
            if !matchedTexts.isEmpty {
                return matchedTexts.joined(separator: "；")
            }
        }
        return answer
    }

    func effectiveType(allShortAnswer: Bool) -> String {
        allShortAnswer && isChoiceQuestion ? "简答题" : type
    }

    func effectiveAnswer(allShortAnswer: Bool) -> String {
        allShortAnswer && isChoiceQuestion ? shortAnswerText : answer
    }

    func asShortAnswerQuestion() -> Question {
        guard isChoiceQuestion else { return self }
        return Question(
            id: id,
            chapterId: chapterId,
            chapterLabel: chapterLabel,
            source: source,
            num: num,
            type: "简答题",
            stem: stem,
            options: [],
            answer: shortAnswerText,
            explanation: explanation,
            knowledgePoint: knowledgePoint,
            isKey: isKey,
            tag: tag
        )
    }
}

struct StudyRecord: Codable {
    var attempts: Int = 0
    var wrongs: Int = 0
    var lastWrongChoice: String = ""
}

struct WrongTierBucket: Identifiable, Hashable {
    let attempts: Int
    let wrongs: Int
    let count: Int

    var id: String { "\(attempts):\(wrongs)" }
    var label: String { attempts == 0 ? "重点未刷" : "做 \(attempts) 错 \(wrongs)" }
    var severity: Int {
        if attempts == 0 { return 0 }
        if wrongs >= 3 || (wrongs >= 2 && wrongs == attempts) { return 3 }
        if wrongs >= 2 || (attempts == 1 && wrongs == 1) { return 2 }
        return 1
    }

    static func isMoreSevere(_ lhs: WrongTierBucket, _ rhs: WrongTierBucket) -> Bool {
        if (lhs.attempts > 0) != (rhs.attempts > 0) {
            return lhs.attempts > 0
        }
        let leftRate = lhs.wrongs * rhs.attempts
        let rightRate = rhs.wrongs * lhs.attempts
        if leftRate != rightRate {
            return leftRate > rightRate
        }
        if lhs.wrongs != rhs.wrongs {
            return lhs.wrongs > rhs.wrongs
        }
        return lhs.attempts > rhs.attempts
    }
}

struct PracticeCheckpoint: Codable {
    var queueIds: [Int]
    var currentQuestionId: Int
    var currentIndex: Int
    var selectedType: String
    var selectedFrequency: String? = nil
    var selectedWrongTier: String? = nil
    var sessionResult: [Int: Bool]
    var sessionChosen: [Int: String]
    var sessionRevealed: [Int]
    var combo: Int
    var maxCombo: Int
    var updatedAt: TimeInterval? = nil
}

struct ExamAnswerRecord: Codable, Hashable, Identifiable {
    var id: Int { questionId }
    let questionId: Int
    let questionType: String
    let chapterId: String
    let chapterLabel: String
    let knowledgePoint: String
    let stem: String
    let options: [QuestionOption]
    let correctAnswer: String
    var userAnswer: String
    let explanation: String
    var isCorrect: Bool
    var scoreEarned: Double
    let maxScore: Double
}

struct ExamSessionRecord: Codable, Identifiable, Hashable {
    let id: String
    let bankId: String
    let bankName: String
    let startedAt: TimeInterval
    let finishedAt: TimeInterval
    let durationSeconds: Int
    let totalScore: Double
    var earnedScore: Double
    var percentage: Double
    var correctCount: Int
    var wrongCount: Int
    let totalCount: Int
    let typeConfig: [String: Int]
    var answers: [ExamAnswerRecord]
    var aiWeaknessAnalysis: String? = nil
}

struct ChapterMeta: Identifiable, Hashable {
    let id: String
    let label: String
    let count: Int
    let icon: String
}

struct CourseBank: Codable, Identifiable, Hashable {
    let id: String
    var name: String
    var icon: String
    var domainDescription: String
    var errorTaxonomy: [String]
    var focusDimensions: String
    var isBuiltIn: Bool
    var questionCount: Int

    static let emptyPlaceholder = CourseBank(
        id: "empty_placeholder",
        name: "未导入题库",
        icon: "tray.and.arrow.down",
        domainDescription: "尚未导入任何科目题库，请先前往「导入题库」",
        errorTaxonomy: ["概念理解偏差", "细节与条件遗漏", "公式/方法误用", "审题与表达疏漏"],
        focusDimensions: "核心概念辨析、高频考点与典型错题复盘",
        isBuiltIn: false,
        questionCount: 0
    )

    static let builtInAiIntro = CourseBank(
        id: "ai_intro",
        name: "人工智能导论",
        icon: "brain.head.profile",
        domainDescription: "计算机与AI基础、Python语法与数据结构、机器学习、深度学习、计算机视觉与大语言模型",
        errorTaxonomy: ["概念边界混淆", "术语与语法陷阱", "公式与算法细节", "审题与要点遗漏"],
        focusDimensions: "精准区分易混术语与模型结构、熟记核心公式（损失函数/召回率/IoU等）以及简答题得分关键词",
        isBuiltIn: true,
        questionCount: 570
    )
}

enum AppThemeMode: String, CaseIterable, Identifiable {
    case system = "system"
    case dark = "dark"
    case light = "light"
    case beige = "beige"

    var id: String { rawValue }
    var title: String {
        switch self {
        case .system: return "跟随系统"
        case .dark: return "深色"
        case .light: return "浅色"
        case .beige: return "护眼米色"
        }
    }
    var symbol: String {
        switch self {
        case .system: return "circle.lefthalf.filled"
        case .dark: return "moon.fill"
        case .light: return "sun.max.fill"
        case .beige: return "book.pages.fill"
        }
    }
    var preferredScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .dark: return .dark
        case .light, .beige: return .light
        }
    }
}

enum SidebarDestination: Hashable {
    case slashAll
    case slashChapter(String, String)
    case slashFrequency(String)
    case slashWrong
    case slashMastered
    case slashFavorites
    case slashNoted
    case bankSearch
    case examMode
    case examHistory
    case stats
    case aiDiagnosis
    case importBank
    case settings
}

struct CoachMessage: Identifiable, Hashable {
    let id = UUID()
    let role: String // "user" or "assistant"
    var content: String
}

struct ApiPreset: Identifiable {
    let id = UUID()
    let name: String
    let url: String
    let model: String

    static let all: [ApiPreset] = [
        ApiPreset(name: "DeepSeek", url: "https://api.deepseek.com/v1/chat/completions", model: "deepseek-chat"),
        ApiPreset(name: "通义千问", url: "https://dashscope.aliyuncs.com/compatible-mode/v1/chat/completions", model: "qwen-plus"),
        ApiPreset(name: "Kimi", url: "https://api.moonshot.cn/v1/chat/completions", model: "moonshot-v1-8k"),
        ApiPreset(name: "硅基流动", url: "https://api.siliconflow.cn/v1/chat/completions", model: "deepseek-ai/DeepSeek-V3"),
        ApiPreset(name: "OpenAI", url: "https://api.openai.com/v1/chat/completions", model: "gpt-4o-mini"),
    ]
}

// MARK: - Structured Variable-Driven Skill Template Engine

enum PromptTemplateEngine {
    static let availableVariables: [(token: String, desc: String)] = [
        ("{{SUBJECT_NAME}}", "当前科目名称"),
        ("{{SUBJECT_SCOPE}}", "学科覆盖范围"),
        ("{{REVIEW_FOCUS}}", "学科提分与考查重点"),
        ("{{ERROR_TAXONOMY}}", "4 类学科专属错因维度"),
        ("{{CHAPTER_LIST}}", "当前题库章节列表")
    ]

    static var defaultTemplate: String {
        if let url = Bundle.main.url(forResource: "ai_diagnosis_skill", withExtension: "md"),
           let content = try? String(contentsOf: url, encoding: .utf8),
           !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return content
        }
        return """
# 通用全科 AI 错题诊断仪表盘 Skill（固定结构 · 变量可填充协议）

你是《{{SUBJECT_NAME}}》课程的资深考前诊断教练。
- **学科覆盖范围**：{{SUBJECT_SCOPE}}
- **学科提分与考查重点**：{{REVIEW_FOCUS}}
- **当前题库章节结构**：{{CHAPTER_LIST}}
- **建议错因归类维度**：{{ERROR_TAXONOMY}}

你的输出会被 macOS 客户端实时流式解析并渲染为可视化仪表盘（饼状图、章节风险排行、易混概念对照卡、考前冲刺清单）。

## 不可变结构协议（严格遵守，禁止破坏标签与分隔符）
1. 禁止输出 Markdown 表格（|---|---|）、禁止输出 # 标题、禁止输出多余寒暄或代码块围栏。
2. 必须严格按以下 5 个标签块顺序输出，每个标签独占一行，数据行使用 | 分隔字段。
3. 所有分析必须紧扣《{{SUBJECT_NAME}}》真实错题分布与样本，简洁高干货，直击失分点。

[SUMMARY]
一句话总体诊断（35字以内，直指《{{SUBJECT_NAME}}》核心短板与提分方向）
备考阶段评级（仅限4-6字，如：基础巩固期 / 查漏补缺期 / 冲刺提分期）

[ERROR_PIE]
错因类型名 | 占比整数 | 一句话典型表现（28字以内）
（严格输出 4 行，优先参考「{{ERROR_TAXONOMY}}」归因，第2列为 1-100 的纯整数且 4 行之和等于 100）

[CHAPTER_RISK]
章节名称 | 风险等级 | 核心丢分点与诊断建议（32字以内）
（按失分风险从高到低输出当前科目各章节，第1列尽量匹配「{{CHAPTER_LIST}}」，第2列仅填：高危 / 中危 / 低危）

[CONFUSION]
易混概念A | 易混概念B | 一句话秒杀区分口诀（28字以内）
（结合《{{SUBJECT_NAME}}》真实错题输出 3-4 行最容易考混的概念/公式/方法对）

[ACTION_PLAN]
优先级 | 冲刺行动标题（12字以内） | 具体可执行步骤（45字以内）
（输出 3-4 行，第1列仅填：P0 / P1 / P2）
"""
    }

    static func render(template: String, bank: CourseBank, chapters: [ChapterMeta]) -> String {
        let chapterList = chapters.isEmpty
            ? "综合章节"
            : chapters.map { $0.label }.joined(separator: "、")
        let taxonomy = bank.errorTaxonomy.isEmpty
            ? "概念混淆、细节失误、公式/方法错误、审题遗漏"
            : bank.errorTaxonomy.joined(separator: " / ")

        return template
            .replacingOccurrences(of: "{{SUBJECT_NAME}}", with: bank.name)
            .replacingOccurrences(of: "{{SUBJECT_SCOPE}}", with: bank.domainDescription.isEmpty ? "全册综合知识点" : bank.domainDescription)
            .replacingOccurrences(of: "{{REVIEW_FOCUS}}", with: bank.focusDimensions.isEmpty ? "核心概念辨析、高频考点与典型错题复盘" : bank.focusDimensions)
            .replacingOccurrences(of: "{{ERROR_TAXONOMY}}", with: taxonomy)
            .replacingOccurrences(of: "{{CHAPTER_LIST}}", with: chapterList)
    }

    static func renderSingleCoachSystem(bank: CourseBank) -> String {
        "你是《\(bank.name)》极简纠错教练（侧重：\(bank.focusDimensions)）。只输出最精炼的2-3句错因点拨和记忆口诀，不超过120字，禁止寒暄。"
    }

    static func renderFollowUpSystem(bank: CourseBank, question q: Question, chosen: String) -> String {
        let optsText = q.options.map { "\($0.key). \($0.text)" }.joined(separator: " | ")
        return """
        你是《\(bank.name)》一对一答疑教练（学科范围：\(bank.domainDescription)）。
        学生正在针对下面这道题向你追问，请用简洁、通俗、直击考点的方式回答，每次回复尽量控制在 160 字以内。
        【当前题目】\(q.chapterLabel) · \(q.type)：\(q.stem)
        \(optsText.isEmpty ? "" : "【选项】\(optsText)")
        【学生所选】\(chosen)
        【正确答案】\(q.answer)
        【参考解析】\(q.explanation)
        """
    }
}

// MARK: - ExamStore (Multi-Subject Universal Store)

@MainActor
final class ExamStore: ObservableObject {
    static var defaultSystemPrompt: String { PromptTemplateEngine.defaultTemplate }

    // 科目管理
    @Published var banks: [CourseBank] = []
    @Published var activeBankId: String = CourseBank.builtInAiIntro.id

    // 当前活跃科目的题目与学习记录
    @Published var allQuestions: [Question] = []
    @Published var history: [Int: StudyRecord] = [:]
    @Published var favorites: Set<Int> = []
    @Published var mastered: Set<Int> = []
    @Published var removedFromWrong: Set<Int> = []
    @Published var notes: [Int: String] = [:]
    @Published var examRecords: [ExamSessionRecord] = []

    // 刷题偏好
    @Published var themeMode: AppThemeMode = .system {
        didSet { UserDefaults.standard.set(themeMode.rawValue, forKey: "mac_theme_mode") }
    }
    @Published var autoNext: Bool = true {
        didSet { UserDefaults.standard.set(autoNext, forKey: "mac_auto_next") }
    }
    @Published var delaySeconds: Double = 1.0 {
        didSet { UserDefaults.standard.set(delaySeconds, forKey: "mac_delay_sec") }
    }
    @Published var shuffleOrder: Bool = false {
        didSet { UserDefaults.standard.set(shuffleOrder, forKey: "mac_shuffle_order") }
    }
    @Published var allShortAnswerMode: Bool = false {
        didSet { UserDefaults.standard.set(allShortAnswerMode, forKey: "mac_all_short_answer") }
    }

    // API 与主 Skill 模板（含变量占位符）
    @Published var apiUrl: String = "https://api.deepseek.com/v1/chat/completions" {
        didSet { UserDefaults.standard.set(apiUrl, forKey: "mac_api_url") }
    }
    @Published var apiKey: String = "" {
        didSet { UserDefaults.standard.set(apiKey, forKey: "mac_api_key") }
    }
    @Published var apiModel: String = "deepseek-chat" {
        didSet { UserDefaults.standard.set(apiModel, forKey: "mac_api_model") }
    }
    @Published var systemPrompt: String = PromptTemplateEngine.defaultTemplate {
        didSet { UserDefaults.standard.set(systemPrompt, forKey: "mac_sys_prompt_v2") }
    }

    // 当前活跃科目的 AI 诊断报告与追问缓存
    @Published var lastAiReport: String = "" {
        didSet { saveBankString(lastAiReport, prefix: "report") }
    }
    @Published var lastAiTime: String = "" {
        didSet { saveBankString(lastAiTime, prefix: "report_time") }
    }
    @Published var aiProactiveEnabled: Bool = true {
        didSet { UserDefaults.standard.set(aiProactiveEnabled, forKey: "mac_ai_proactive") }
    }
    @Published var isAutoDiagnosing: Bool = false
    @Published var hasUnreadAiReport: Bool = false
    @Published var lastAutoAiError: String = ""
    @Published var wrongsSinceLastAi: Int = 0
    @Published var singleMistakeCache: [Int: String] = [:]
    @Published var questionChats: [Int: [CoachMessage]] = [:]

    // 外部联动（Antigravity / TaskSlip 本地控制协议）
    @Published var externalNavigationRequest: SidebarDestination? = nil
    @Published var currentNavigation: SidebarDestination = .slashAll
    @Published var dataRevision: Int = 0
    @Published var cloudSyncRevision: Int = 0

    // iCloud 云盘目录跨端同步状态
    @Published var cloudSyncFolderName: String = ""
    @Published var cloudSyncFolderPath: String = ""
    @Published var cloudAutoSyncEnabled: Bool = true {
        didSet {
            UserDefaults.standard.set(cloudAutoSyncEnabled, forKey: "cloud_auto_sync_enabled")
            if cloudAutoSyncEnabled {
                startCloudSyncMonitoring()
            } else {
                stopCloudSyncMonitoring()
            }
        }
    }
    @Published var isCloudSyncing: Bool = false
    @Published var cloudSyncStatus: String = ""
    @Published var cloudSyncError: String = ""
    var cloudSyncTask: Task<Void, Never>? = nil
    var cloudPushDebounceTask: Task<Void, Never>? = nil
    var cloudPollTask: Task<Void, Never>? = nil
    var cloudFilePresenter: CloudSyncFilePresenter? = nil
    var lastObservedCloudModDate: Date? = nil
    var lastSelfWriteAt: Date = .distantPast
    var pendingCloudResync: Bool = false
    var isApplyingCloudSync: Bool = false

    var hasValidApiKey: Bool {
        !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var activeBank: CourseBank {
        if let found = banks.first(where: { $0.id == activeBankId }) { return found }
        if let first = banks.first { return first }
        #if BLANK_EDITION
        return CourseBank.emptyPlaceholder
        #else
        return CourseBank.builtInAiIntro
        #endif
    }

    /// 渲染后的当前科目最终 AI 系统提示词（变量已自动填充，结构保持严格不变）
    var renderedSystemPrompt: String {
        PromptTemplateEngine.render(template: systemPrompt, bank: activeBank, chapters: activeChapters)
    }

    /// 根据当前科目题目动态生成的章节列表
    var activeChapters: [ChapterMeta] {
        var order: [String] = []
        var labelMap: [String: String] = [:]
        var countMap: [String: Int] = [:]

        for q in allQuestions {
            let cid = q.chapterId.isEmpty ? "default" : q.chapterId
            if countMap[cid] == nil {
                order.append(cid)
                labelMap[cid] = q.chapterLabel.isEmpty ? "综合章节" : q.chapterLabel
            }
            countMap[cid, default: 0] += 1
        }

        let iconPool = ["cpu", "brain.head.profile", "eye", "sparkles", "function", "atom", "network", "book.closed", "doc.text", "cube"]
        return order.enumerated().map { idx, cid in
            ChapterMeta(
                id: cid,
                label: labelMap[cid] ?? cid,
                count: countMap[cid] ?? 0,
                icon: iconPool[idx % iconPool.count]
            )
        }
    }

    // MARK: - Persistence Directory

    var appSupportDir: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        #if BLANK_EDITION
        let folderName = "AIExamSlashBlank"
        #else
        let folderName = "AIExamSlash"
        #endif
        let dir = base.appendingPathComponent(folderName, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private var banksMetaURL: URL {
        appSupportDir.appendingPathComponent("banks.json")
    }

    func bankQuestionsURL(_ bankId: String) -> URL {
        appSupportDir.appendingPathComponent("bank_\(bankId).json")
    }

    func examRecordsURL(_ bankId: String) -> URL {
        appSupportDir.appendingPathComponent("exam_records_\(bankId).json")
    }

    func loadExamRecords(forBankId bankId: String) -> [ExamSessionRecord] {
        guard !bankId.isEmpty else { return [] }
        if bankId == activeBankId && !examRecords.isEmpty { return examRecords }
        let url = examRecordsURL(bankId)
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([ExamSessionRecord].self, from: data) else {
            return []
        }
        return decoded.sorted { $0.finishedAt < $1.finishedAt }
    }

    func saveExamRecord(_ record: ExamSessionRecord) {
        guard !record.bankId.isEmpty else { return }
        var list = (record.bankId == activeBankId) ? examRecords : loadExamRecords(forBankId: record.bankId)
        if let idx = list.firstIndex(where: { $0.id == record.id }) {
            list[idx] = record
        } else {
            list.append(record)
        }
        list.sort { $0.finishedAt < $1.finishedAt }
        if let data = try? JSONEncoder().encode(list) {
            try? data.write(to: examRecordsURL(record.bankId), options: .atomic)
        }
        if record.bankId == activeBankId {
            examRecords = list
        }
        touchBankUpdated(record.bankId)
    }

    func updateExamAiAnalysis(recordId: String, bankId: String, analysis: String) {
        var list = (bankId == activeBankId) ? examRecords : loadExamRecords(forBankId: bankId)
        guard let idx = list.firstIndex(where: { $0.id == recordId }) else { return }
        list[idx].aiWeaknessAnalysis = analysis
        if let data = try? JSONEncoder().encode(list) {
            try? data.write(to: examRecordsURL(bankId), options: .atomic)
        }
        if bankId == activeBankId {
            examRecords = list
        }
        touchBankUpdated(bankId)
    }

    func deleteExamRecord(id: String) {
        guard !activeBankId.isEmpty else { return }
        examRecords.removeAll { $0.id == id }
        if let data = try? JSONEncoder().encode(examRecords) {
            try? data.write(to: examRecordsURL(activeBankId), options: .atomic)
        }
        touchBankUpdated(activeBankId)
    }

    var averageExamPercentage: Double? {
        guard !examRecords.isEmpty else { return nil }
        return examRecords.reduce(0.0) { $0 + $1.percentage } / Double(examRecords.count)
    }

    private var practiceCheckpoints: [String: PracticeCheckpoint] = [:]

    private var checkpointsURL: URL {
        appSupportDir.appendingPathComponent("practice_checkpoints.json")
    }

    func practiceCheckpoint(for scopeKey: String) -> PracticeCheckpoint? {
        practiceCheckpoints[scopeKey]
    }

    func allPracticeCheckpoints() -> [String: PracticeCheckpoint] {
        practiceCheckpoints
    }

    func replacePracticeCheckpoints(_ newMap: [String: PracticeCheckpoint]) {
        practiceCheckpoints = newMap
        if let data = try? JSONEncoder().encode(practiceCheckpoints) {
            try? data.write(to: checkpointsURL, options: .atomic)
        }
    }

    func removePracticeCheckpoints(forBankId bankId: String) {
        let prefix = "\(bankId)|"
        let before = practiceCheckpoints.count
        practiceCheckpoints = practiceCheckpoints.filter { !$0.key.hasPrefix(prefix) }
        if practiceCheckpoints.count != before,
           let data = try? JSONEncoder().encode(practiceCheckpoints) {
            try? data.write(to: checkpointsURL, options: .atomic)
        }
    }

    func loadDeletedBanks() -> [String: TimeInterval] {
        guard let data = UserDefaults.standard.data(forKey: "cloud_deleted_banks"),
              let decoded = try? JSONDecoder().decode([String: TimeInterval].self, from: data) else {
            return [:]
        }
        return decoded
    }

    func saveDeletedBanks(_ map: [String: TimeInterval]) {
        if let data = try? JSONEncoder().encode(map) {
            UserDefaults.standard.set(data, forKey: "cloud_deleted_banks")
        }
    }

    func recordBankDeleted(_ bankId: String) {
        var map = loadDeletedBanks()
        map[bankId] = Date().timeIntervalSince1970
        saveDeletedBanks(map)
    }

    func clearBankDeletedTombstone(_ bankId: String) {
        var map = loadDeletedBanks()
        if map.removeValue(forKey: bankId) != nil {
            saveDeletedBanks(map)
        }
    }

    func savePracticeCheckpoint(_ cp: PracticeCheckpoint, for scopeKey: String) {
        var stamped = cp
        stamped.updatedAt = Date().timeIntervalSince1970
        practiceCheckpoints[scopeKey] = stamped
        if let data = try? JSONEncoder().encode(practiceCheckpoints) {
            try? data.write(to: checkpointsURL, options: .atomic)
        }
        scheduleCloudSyncPush()
    }

    func clearPracticeCheckpoint(for scopeKey: String) {
        practiceCheckpoints.removeValue(forKey: scopeKey)
        if let data = try? JSONEncoder().encode(practiceCheckpoints) {
            try? data.write(to: checkpointsURL, options: .atomic)
        }
        scheduleCloudSyncPush()
    }

    func touchBankUpdated(_ bankId: String) {
        guard !bankId.isEmpty else { return }
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "mac_bank_updated_\(bankId)")
        scheduleCloudSyncPush()
    }

    private func loadPracticeCheckpoints() {
        guard let data = try? Data(contentsOf: checkpointsURL),
              let decoded = try? JSONDecoder().decode([String: PracticeCheckpoint].self, from: data) else {
            return
        }
        practiceCheckpoints = decoded
    }

    init() {
        loadPrefs()
        loadPracticeCheckpoints()
        loadBanksCatalog()
        selectBank(activeBankId)
    }

    private func loadPrefs() {
        let ud = UserDefaults.standard
        if let t = ud.string(forKey: "mac_theme_mode"), let m = AppThemeMode(rawValue: t) {
            themeMode = m
        }
        if ud.object(forKey: "mac_auto_next") != nil { autoNext = ud.bool(forKey: "mac_auto_next") }
        if ud.object(forKey: "mac_shuffle_order") != nil { shuffleOrder = ud.bool(forKey: "mac_shuffle_order") }
        if ud.object(forKey: "mac_all_short_answer") != nil { allShortAnswerMode = ud.bool(forKey: "mac_all_short_answer") }
        let d = ud.double(forKey: "mac_delay_sec")
        if d >= 0.5 && d <= 5.0 { delaySeconds = d }
        if let u = ud.string(forKey: "mac_api_url"), !u.isEmpty { apiUrl = u }
        if let k = ud.string(forKey: "mac_api_key") { apiKey = k }
        if let m = ud.string(forKey: "mac_api_model"), !m.isEmpty { apiModel = m }
        if let p = ud.string(forKey: "mac_sys_prompt_v2"), !p.isEmpty, p.contains("{{SUBJECT_NAME}}") {
            systemPrompt = p
        } else {
            systemPrompt = PromptTemplateEngine.defaultTemplate
        }
        if ud.object(forKey: "mac_ai_proactive") != nil { aiProactiveEnabled = ud.bool(forKey: "mac_ai_proactive") }
        if let savedBank = ud.string(forKey: "mac_active_bank_id"), !savedBank.isEmpty {
            activeBankId = savedBank
        }
        if let folderName = ud.string(forKey: "cloud_sync_folder_name") {
            cloudSyncFolderName = folderName
        }
        if let folderPath = ud.string(forKey: "cloud_sync_folder_path") {
            cloudSyncFolderPath = folderPath
        }
        if ud.object(forKey: "cloud_auto_sync_enabled") != nil {
            cloudAutoSyncEnabled = ud.bool(forKey: "cloud_auto_sync_enabled")
        }
    }

    private func loadBanksCatalog() {
        var loaded: [CourseBank] = []
        if let data = try? Data(contentsOf: banksMetaURL),
           let decoded = try? JSONDecoder().decode([CourseBank].self, from: data) {
            loaded = decoded
        }
        #if !BLANK_EDITION
        if !loaded.contains(where: { $0.id == CourseBank.builtInAiIntro.id }) {
            loaded.insert(CourseBank.builtInAiIntro, at: 0)
        }
        #endif
        banks = loaded
        saveBanksCatalog()
    }

    func saveBanksCatalogPublic() {
        saveBanksCatalog()
    }

    private func saveBanksCatalog() {
        if let data = try? JSONEncoder().encode(banks) {
            try? data.write(to: banksMetaURL, options: .atomic)
        }
    }

    // MARK: - Bank Switching & CRUD

    func selectBank(_ bankId: String) {
        #if BLANK_EDITION
        guard !banks.isEmpty else {
            activeBankId = ""
            allQuestions = []
            history = [:]
            favorites = []
            mastered = []
            removedFromWrong = []
            notes = [:]
            examRecords = []
            lastAiReport = ""
            lastAiTime = ""
            singleMistakeCache = [:]
            questionChats = [:]
            wrongsSinceLastAi = 0
            hasUnreadAiReport = false
            lastAutoAiError = ""
            return
        }
        let targetId = banks.contains(where: { $0.id == bankId }) ? bankId : (banks.first?.id ?? "")
        #else
        let targetId = banks.contains(where: { $0.id == bankId }) ? bankId : (banks.first?.id ?? CourseBank.builtInAiIntro.id)
        #endif
        activeBankId = targetId
        UserDefaults.standard.set(targetId, forKey: "mac_active_bank_id")

        // 加载题目
        let qs = loadQuestionsForBank(targetId)
        allQuestions = qs
        if let idx = banks.firstIndex(where: { $0.id == targetId }), banks[idx].questionCount != qs.count {
            banks[idx].questionCount = qs.count
            saveBanksCatalog()
        }

        // 加载该科目独立的学习记录、收藏、报告与考试记录
        loadPerBankState(targetId)
        let recURL = examRecordsURL(targetId)
        if let data = try? Data(contentsOf: recURL),
           let decoded = try? JSONDecoder().decode([ExamSessionRecord].self, from: data) {
            examRecords = decoded.sorted { $0.finishedAt < $1.finishedAt }
        } else {
            examRecords = []
        }
        singleMistakeCache = [:]
        questionChats = [:]
        wrongsSinceLastAi = 0
        hasUnreadAiReport = false
        lastAutoAiError = ""
    }

    func loadQuestionsForBank(_ bankId: String) -> [Question] {
        // 优先加载用户自定义存储的题库文件（支持往内置科目追加题目）
        let customUrl = bankQuestionsURL(bankId)
        if let data = try? Data(contentsOf: customUrl),
           let decoded = try? JSONDecoder().decode([Question].self, from: data) {
            return decoded
        }
        if bankId == CourseBank.builtInAiIntro.id,
           let url = Bundle.main.url(forResource: "questions", withExtension: "json"),
           let data = try? Data(contentsOf: url),
           let decoded = try? JSONDecoder().decode([Question].self, from: data) {
            return decoded
        }
        return []
    }

    private func loadPerBankState(_ bankId: String) {
        let ud = UserDefaults.standard
        let isLegacy = (bankId == CourseBank.builtInAiIntro.id)

        let histKey = "mac_history_\(bankId)"
        if let data = ud.data(forKey: histKey) ?? (isLegacy ? ud.data(forKey: "mac_history_json") : nil),
           let decoded = try? JSONDecoder().decode([Int: StudyRecord].self, from: data) {
            history = decoded
        } else {
            history = [:]
        }

        let favKey = "mac_favorites_\(bankId)"
        if let arr = (ud.array(forKey: favKey) ?? (isLegacy ? ud.array(forKey: "mac_favorites") : nil)) as? [Int] {
            favorites = Set(arr)
        } else {
            favorites = []
        }

        let masterKey = "mac_mastered_\(bankId)"
        if let arr = ud.array(forKey: masterKey) as? [Int] {
            mastered = Set(arr)
        } else {
            mastered = []
        }

        let removedWrongKey = "mac_removed_wrong_\(bankId)"
        if let arr = ud.array(forKey: removedWrongKey) as? [Int] {
            removedFromWrong = Set(arr)
        } else {
            removedFromWrong = []
        }

        let notesKey = "mac_notes_\(bankId)"
        if let data = ud.data(forKey: notesKey),
           let decoded = try? JSONDecoder().decode([Int: String].self, from: data) {
            notes = decoded
        } else {
            notes = [:]
        }

        let repKey = "mac_report_\(bankId)"
        lastAiReport = ud.string(forKey: repKey) ?? (isLegacy ? (ud.string(forKey: "mac_last_report") ?? "") : "")

        let timeKey = "mac_report_time_\(bankId)"
        lastAiTime = ud.string(forKey: timeKey) ?? (isLegacy ? (ud.string(forKey: "mac_last_report_time") ?? "") : "")
    }

    private func saveBankString(_ value: String, prefix: String) {
        UserDefaults.standard.set(value, forKey: "mac_\(prefix)_\(activeBankId)")
    }

    func addImportedBank(_ bank: CourseBank, questions: [Question], switchToIt: Bool = true) {
        var normalized = bank
        normalized.questionCount = questions.count
        if let data = try? JSONEncoder().encode(questions) {
            try? data.write(to: bankQuestionsURL(normalized.id), options: .atomic)
        }
        banks.append(normalized)
        saveBanksCatalog()
        clearBankDeletedTombstone(normalized.id)
        touchBankUpdated(normalized.id)
        if switchToIt {
            selectBank(normalized.id)
        }
    }

    func appendQuestions(toBankId bankId: String, newQuestions: [Question]) {
        var existing = loadQuestionsForBank(bankId)
        let maxId = existing.map { $0.id }.max() ?? 0
        let existingStems = Set(existing.map { $0.stem.trimmingCharacters(in: .whitespacesAndNewlines) })
        var nextId = maxId + 1
        for q in newQuestions {
            let trimmedStem = q.stem.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedStem.isEmpty || existingStems.contains(trimmedStem) { continue }
            existing.append(Question(
                id: nextId,
                chapterId: q.chapterId,
                chapterLabel: q.chapterLabel,
                source: q.source,
                num: nextId,
                type: q.type,
                stem: q.stem,
                options: q.options,
                answer: q.answer,
                explanation: q.explanation,
                knowledgePoint: q.knowledgePoint,
                isKey: q.isKey,
                tag: q.tag
            ))
            nextId += 1
        }
        if let data = try? JSONEncoder().encode(existing) {
            try? data.write(to: bankQuestionsURL(bankId), options: .atomic)
        }
        if let idx = banks.firstIndex(where: { $0.id == bankId }) {
            banks[idx].questionCount = existing.count
            saveBanksCatalog()
        }
        if activeBankId == bankId {
            allQuestions = existing
        }
        touchBankUpdated(bankId)
    }

    func updateBankProfile(_ updated: CourseBank) {
        guard let idx = banks.firstIndex(where: { $0.id == updated.id }) else { return }
        banks[idx] = updated
        saveBanksCatalog()
    }

    /// 创建或更新科目题库（供外部控制协议使用，支持与 TaskSlip Project 绑定）
    @discardableResult
    func upsertBank(_ bank: CourseBank, switchToIt: Bool = false) -> CourseBank {
        if let idx = banks.firstIndex(where: { $0.id == bank.id }) {
            var merged = banks[idx]
            if !bank.name.isEmpty { merged.name = bank.name }
            if !bank.icon.isEmpty { merged.icon = bank.icon }
            if !bank.domainDescription.isEmpty { merged.domainDescription = bank.domainDescription }
            if !bank.errorTaxonomy.isEmpty { merged.errorTaxonomy = bank.errorTaxonomy }
            if !bank.focusDimensions.isEmpty { merged.focusDimensions = bank.focusDimensions }
            banks[idx] = merged
            saveBanksCatalog()
            if switchToIt { selectBank(merged.id) }
            return merged
        } else {
            var created = bank
            created.questionCount = loadQuestionsForBank(bank.id).count
            banks.append(created)
            saveBanksCatalog()
            if switchToIt { selectBank(created.id) }
            return created
        }
    }

    /// 向指定科目批量追加题目并返回新增数量与分配后的题号列表
    @discardableResult
    func appendQuestionsWithReport(toBankId bankId: String, newQuestions: [Question]) -> (addedCount: Int, skippedCount: Int, addedIds: [Int], totalCount: Int) {
        var existing = loadQuestionsForBank(bankId)
        let maxId = existing.map { $0.id }.max() ?? 0
        var existingStems = Set(existing.map { $0.stem.trimmingCharacters(in: .whitespacesAndNewlines) })
        var nextId = maxId + 1
        var addedIds: [Int] = []
        var skipped = 0

        for q in newQuestions {
            let trimmedStem = q.stem.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedStem.isEmpty || existingStems.contains(trimmedStem) {
                skipped += 1
                continue
            }
            existingStems.insert(trimmedStem)
            existing.append(Question(
                id: nextId,
                chapterId: q.chapterId,
                chapterLabel: q.chapterLabel,
                source: q.source,
                num: nextId,
                type: q.type,
                stem: q.stem,
                options: q.options,
                answer: q.answer,
                explanation: q.explanation,
                knowledgePoint: q.knowledgePoint,
                isKey: q.isKey,
                tag: q.tag
            ))
            addedIds.append(nextId)
            nextId += 1
        }
        if let data = try? JSONEncoder().encode(existing) {
            try? data.write(to: bankQuestionsURL(bankId), options: .atomic)
        }
        if let idx = banks.firstIndex(where: { $0.id == bankId }) {
            banks[idx].questionCount = existing.count
            saveBanksCatalog()
        }
        if activeBankId == bankId {
            allQuestions = existing
            dataRevision += 1
        }
        return (addedIds.count, skipped, addedIds, existing.count)
    }

    /// 将指定题目或关键词匹配的题目标记为薄弱/重点（isKey = true），并可移出已掌握列表使其重新进入待刷队列
    @discardableResult
    func markQuestionsWeak(
        bankId: String,
        questionIds: [Int]?,
        keyword: String?,
        tag: String?,
        isKey: Bool = true,
        unmarkMastered: Bool = true
    ) -> [Int] {
        var qs = loadQuestionsForBank(bankId)
        let idSet = Set(questionIds ?? [])
        let kw = (keyword ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var affected: [Int] = []

        for i in qs.indices {
            let q = qs[i]
            let hitById = !idSet.isEmpty && idSet.contains(q.id)
            let hitByKw = !kw.isEmpty && (
                q.stem.lowercased().contains(kw)
                || q.knowledgePoint.lowercased().contains(kw)
                || q.explanation.lowercased().contains(kw)
                || q.chapterLabel.lowercased().contains(kw)
            )
            if hitById || hitByKw {
                qs[i] = Question(
                    id: q.id,
                    chapterId: q.chapterId,
                    chapterLabel: q.chapterLabel,
                    source: q.source,
                    num: q.num,
                    type: q.type,
                    stem: q.stem,
                    options: q.options,
                    answer: q.answer,
                    explanation: q.explanation,
                    knowledgePoint: q.knowledgePoint,
                    isKey: isKey,
                    tag: (tag?.isEmpty == false) ? (tag ?? q.tag) : q.tag
                )
                affected.append(q.id)
            }
        }

        if !affected.isEmpty {
            if let data = try? JSONEncoder().encode(qs) {
                try? data.write(to: bankQuestionsURL(bankId), options: .atomic)
            }
            if activeBankId == bankId {
                allQuestions = qs
                dataRevision += 1
            }
            if unmarkMastered {
                let ud = UserDefaults.standard
                let masterKey = "mac_mastered_\(bankId)"
                var mSet = Set((ud.array(forKey: masterKey) as? [Int]) ?? [])
                for aid in affected { mSet.remove(aid) }
                ud.set(Array(mSet), forKey: masterKey)
                if activeBankId == bankId {
                    mastered = mSet
                }
            }
        }
        return affected
    }

    /// 精准修改单道题目的题干、选项、答案、解析、章节或标签
    @discardableResult
    func updateQuestion(
        bankId: String,
        questionId: Int,
        stem: String? = nil,
        type: String? = nil,
        chapterId: String? = nil,
        chapterLabel: String? = nil,
        options: [QuestionOption]? = nil,
        answer: String? = nil,
        explanation: String? = nil,
        knowledgePoint: String? = nil,
        isKey: Bool? = nil,
        tag: String? = nil
    ) -> Question? {
        var qs = loadQuestionsForBank(bankId)
        guard let idx = qs.firstIndex(where: { $0.id == questionId }) else { return nil }
        let old = qs[idx]
        let updated = Question(
            id: old.id,
            chapterId: (chapterId?.isEmpty == false) ? chapterId! : old.chapterId,
            chapterLabel: (chapterLabel?.isEmpty == false) ? chapterLabel! : old.chapterLabel,
            source: old.source,
            num: old.num,
            type: (type?.isEmpty == false) ? type! : old.type,
            stem: (stem?.isEmpty == false) ? stem! : old.stem,
            options: options ?? old.options,
            answer: (answer?.isEmpty == false) ? answer! : old.answer,
            explanation: (explanation?.isEmpty == false) ? explanation! : old.explanation,
            knowledgePoint: (knowledgePoint?.isEmpty == false) ? knowledgePoint! : old.knowledgePoint,
            isKey: isKey ?? old.isKey,
            tag: tag ?? old.tag
        )
        qs[idx] = updated
        if let data = try? JSONEncoder().encode(qs) {
            try? data.write(to: bankQuestionsURL(bankId), options: .atomic)
        }
        if activeBankId == bankId {
            allQuestions = qs
            dataRevision += 1
        }
        return updated
    }

    /// 按题号列表删除指定题目（同时清理其历史、收藏与已掌握记录）
    @discardableResult
    func deleteQuestions(bankId: String, questionIds: [Int]) -> (deletedIds: [Int], remainingCount: Int) {
        let idSet = Set(questionIds)
        guard !idSet.isEmpty else { return ([], loadQuestionsForBank(bankId).count) }
        let existing = loadQuestionsForBank(bankId)
        var deleted: [Int] = []
        let kept = existing.filter { q in
            if idSet.contains(q.id) {
                deleted.append(q.id)
                return false
            }
            return true
        }
        guard !deleted.isEmpty else { return ([], existing.count) }

        if let data = try? JSONEncoder().encode(kept) {
            try? data.write(to: bankQuestionsURL(bankId), options: .atomic)
        }
        if let bIdx = banks.firstIndex(where: { $0.id == bankId }) {
            banks[bIdx].questionCount = kept.count
            saveBanksCatalog()
        }
        let ud = UserDefaults.standard
        let delSet = Set(deleted)
        if let hData = ud.data(forKey: "mac_history_\(bankId)"),
           var hist = try? JSONDecoder().decode([Int: StudyRecord].self, from: hData) {
            for d in delSet { hist.removeValue(forKey: d) }
            if let encoded = try? JSONEncoder().encode(hist) {
                ud.set(encoded, forKey: "mac_history_\(bankId)")
            }
            if activeBankId == bankId { history = hist }
        }
        var favs = Set((ud.array(forKey: "mac_favorites_\(bankId)") as? [Int]) ?? [])
        favs.subtract(delSet)
        ud.set(Array(favs), forKey: "mac_favorites_\(bankId)")
        var mast = Set((ud.array(forKey: "mac_mastered_\(bankId)") as? [Int]) ?? [])
        mast.subtract(delSet)
        ud.set(Array(mast), forKey: "mac_mastered_\(bankId)")

        if activeBankId == bankId {
            favorites = favs
            mastered = mast
            allQuestions = kept
            dataRevision += 1
        }
        return (deleted, kept.count)
    }

    /// 读取任意科目的刷题记录、收藏、已掌握与诊断报告（不切换当前 UI 科目）
    func loadStudyState(forBankId bankId: String) -> (history: [Int: StudyRecord], favorites: Set<Int>, mastered: Set<Int>, report: String, reportTime: String) {
        if bankId == activeBankId {
            return (history, favorites, mastered, lastAiReport, lastAiTime)
        }
        let ud = UserDefaults.standard
        let isLegacy = (bankId == CourseBank.builtInAiIntro.id)

        let hist: [Int: StudyRecord]
        if let data = ud.data(forKey: "mac_history_\(bankId)") ?? (isLegacy ? ud.data(forKey: "mac_history_json") : nil),
           let decoded = try? JSONDecoder().decode([Int: StudyRecord].self, from: data) {
            hist = decoded
        } else {
            hist = [:]
        }
        let favs = Set(((ud.array(forKey: "mac_favorites_\(bankId)") ?? (isLegacy ? ud.array(forKey: "mac_favorites") : nil)) as? [Int]) ?? [])
        let mast = Set((ud.array(forKey: "mac_mastered_\(bankId)") as? [Int]) ?? [])
        let rep = ud.string(forKey: "mac_report_\(bankId)") ?? (isLegacy ? (ud.string(forKey: "mac_last_report") ?? "") : "")
        let repTime = ud.string(forKey: "mac_report_time_\(bankId)") ?? (isLegacy ? (ud.string(forKey: "mac_last_report_time") ?? "") : "")
        return (hist, favs, mast, rep, repTime)
    }

    /// 由 Antigravity 直接写入外部深度诊断报告
    func setExternalDiagnosisReport(bankId: String, report: String, markUnread: Bool = true) {
        let df = DateFormatter()
        df.dateFormat = "MM-dd HH:mm"
        let stamp = df.string(from: Date())
        let ud = UserDefaults.standard
        ud.set(report, forKey: "mac_report_\(bankId)")
        ud.set(stamp, forKey: "mac_report_time_\(bankId)")
        if activeBankId == bankId {
            lastAiReport = report
            lastAiTime = stamp
            if markUnread { hasUnreadAiReport = true }
        }
    }

    func deleteBank(_ bankId: String) {
        guard let idx = banks.firstIndex(where: { $0.id == bankId }), !banks[idx].isBuiltIn else { return }
        banks.remove(at: idx)
        saveBanksCatalog()
        try? FileManager.default.removeItem(at: bankQuestionsURL(bankId))
        try? FileManager.default.removeItem(at: examRecordsURL(bankId))
        let ud = UserDefaults.standard
        ud.removeObject(forKey: "mac_history_\(bankId)")
        ud.removeObject(forKey: "mac_favorites_\(bankId)")
        ud.removeObject(forKey: "mac_mastered_\(bankId)")
        ud.removeObject(forKey: "mac_removed_wrong_\(bankId)")
        ud.removeObject(forKey: "mac_notes_\(bankId)")
        ud.removeObject(forKey: "mac_report_\(bankId)")
        ud.removeObject(forKey: "mac_report_time_\(bankId)")
        ud.removeObject(forKey: "mac_bank_updated_\(bankId)")
        ud.removeObject(forKey: "mac_bank_cleared_\(bankId)")
        removePracticeCheckpoints(forBankId: bankId)
        recordBankDeleted(bankId)
        if activeBankId == bankId {
            #if BLANK_EDITION
            selectBank(banks.first?.id ?? "")
            #else
            selectBank(CourseBank.builtInAiIntro.id)
            #endif
        }
        scheduleCloudSyncPush()
    }

    // MARK: - Study Actions

    func isWrongOrKey(_ q: Question) -> Bool {
        if removedFromWrong.contains(q.id) { return false }
        if q.isKey { return true }
        return (history[q.id]?.wrongs ?? 0) > 0
    }

    func loadRemovedFromWrong(forBankId bankId: String) -> Set<Int> {
        if bankId == activeBankId { return removedFromWrong }
        let arr = (UserDefaults.standard.array(forKey: "mac_removed_wrong_\(bankId)") as? [Int]) ?? []
        return Set(arr)
    }

    /// 将单道错题移出错题本（保留题库与历史统计，后续再次答错时会自动重新收录）
    func removeFromWrong(_ qid: Int) {
        guard !activeBankId.isEmpty else { return }
        removedFromWrong.insert(qid)
        UserDefaults.standard.set(Array(removedFromWrong), forKey: "mac_removed_wrong_\(activeBankId)")
        touchBankUpdated(activeBankId)
    }

    /// 重置当前科目的错题本（将当前全部错题/重点移出错题本，保留题库与历史答题次数）
    func resetWrongBook() {
        guard !activeBankId.isEmpty else { return }
        let targetIds = allQuestions
            .filter { $0.isKey || (history[$0.id]?.wrongs ?? 0) > 0 }
            .map(\.id)
        for id in targetIds {
            removedFromWrong.insert(id)
        }
        UserDefaults.standard.set(Array(removedFromWrong), forKey: "mac_removed_wrong_\(activeBankId)")
        clearPracticeCheckpoint(for: "\(activeBankId)|\(activeBank.name) · 错题本")
        touchBankUpdated(activeBankId)
    }

    var notedQuestions: [Question] {
        allQuestions.filter { hasNote(for: $0.id) }
    }

    func note(for qid: Int) -> String {
        notes[qid] ?? ""
    }

    func hasNote(for qid: Int) -> Bool {
        !(notes[qid] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func saveNote(_ text: String, for qid: Int) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            if notes.removeValue(forKey: qid) == nil { return }
        } else {
            if notes[qid] == text { return }
            notes[qid] = text
        }
        if let data = try? JSONEncoder().encode(notes) {
            UserDefaults.standard.set(data, forKey: "mac_notes_\(activeBankId)")
        }
        touchBankUpdated(activeBankId)
    }

    func loadNotes(forBankId bankId: String) -> [Int: String] {
        if bankId == activeBankId { return notes }
        guard let data = UserDefaults.standard.data(forKey: "mac_notes_\(bankId)"),
              let decoded = try? JSONDecoder().decode([Int: String].self, from: data) else {
            return [:]
        }
        return decoded
    }

    func toggleFavorite(_ qid: Int) {
        if favorites.contains(qid) { favorites.remove(qid) } else { favorites.insert(qid) }
        UserDefaults.standard.set(Array(favorites), forKey: "mac_favorites_\(activeBankId)")
        touchBankUpdated(activeBankId)
    }

    func markMastered(_ qid: Int) {
        mastered.insert(qid)
        UserDefaults.standard.set(Array(mastered), forKey: "mac_mastered_\(activeBankId)")
        touchBankUpdated(activeBankId)
    }

    func unmarkMastered(_ qid: Int) {
        mastered.remove(qid)
        UserDefaults.standard.set(Array(mastered), forKey: "mac_mastered_\(activeBankId)")
        touchBankUpdated(activeBankId)
    }

    func recordAttempt(question: Question, isRight: Bool, chosen: String) {
        var rec = history[question.id] ?? StudyRecord()
        rec.attempts += 1
        if !isRight {
            rec.wrongs += 1
            rec.lastWrongChoice = chosen
            wrongsSinceLastAi += 1
            if removedFromWrong.remove(question.id) != nil {
                UserDefaults.standard.set(Array(removedFromWrong), forKey: "mac_removed_wrong_\(activeBankId)")
            }
        }
        history[question.id] = rec
        if let data = try? JSONEncoder().encode(history) {
            UserDefaults.standard.set(data, forKey: "mac_history_\(activeBankId)")
        }
        touchBankUpdated(activeBankId)

        if !isRight && aiProactiveEnabled && hasValidApiKey && wrongsSinceLastAi >= 3 && !isAutoDiagnosing {
            runDiagnosisInBackground(markUnread: true)
        }
    }

    func runDiagnosisInBackground(markUnread: Bool = true) {
        guard !isAutoDiagnosing, hasValidApiKey else { return }
        isAutoDiagnosing = true
        lastAutoAiError = ""
        let targetBankId = activeBankId
        let prompt = buildDiagnosisPrompt()
        let sys = renderedSystemPrompt
        let url = apiUrl
        let key = apiKey
        let model = apiModel

        Task {
            var accumulated = ""
            var lastUiPush = Date.distantPast
            do {
                let finalResult = try await AiService.stream(
                    urlString: url,
                    apiKey: key,
                    model: model,
                    systemPrompt: sys,
                    userPrompt: prompt,
                    maxTokens: 1800
                ) { chunk in
                    accumulated += chunk
                    let now = Date()
                    if now.timeIntervalSince(lastUiPush) >= 0.08 {
                        lastUiPush = now
                        let snapshot = accumulated
                        Task { @MainActor in
                            if self.activeBankId == targetBankId {
                                self.lastAiReport = snapshot
                            }
                        }
                    }
                }
                let fmt = DateFormatter()
                fmt.dateFormat = "yyyy-MM-dd HH:mm"
                let ts = fmt.string(from: Date())
                await MainActor.run {
                    if self.activeBankId == targetBankId {
                        self.lastAiReport = finalResult.isEmpty ? accumulated : finalResult
                        self.lastAiTime = ts
                        self.wrongsSinceLastAi = 0
                        self.hasUnreadAiReport = markUnread
                    } else {
                        UserDefaults.standard.set(finalResult.isEmpty ? accumulated : finalResult, forKey: "mac_report_\(targetBankId)")
                        UserDefaults.standard.set(ts, forKey: "mac_report_time_\(targetBankId)")
                    }
                    self.isAutoDiagnosing = false
                }
            } catch {
                await MainActor.run {
                    self.lastAutoAiError = "AI 诊断失败：\(error.localizedDescription)"
                    self.isAutoDiagnosing = false
                }
            }
        }
    }

    func fetchSingleMistakeCoach(question q: Question, chosen: String) async -> String? {
        if let cached = singleMistakeCache[q.id] { return cached }
        guard aiProactiveEnabled, hasValidApiKey else { return nil }

        let optsText = q.options.map { "\($0.key). \($0.text)" }.joined(separator: " | ")
        let userMsg = """
        题目（\(q.chapterLabel) · \(q.type)）：\(q.stem)
        \(optsText.isEmpty ? "" : "选项：\(optsText)")
        学生误选：\(chosen)
        正确答案：\(q.answer)
        请用2～3句简短中文直接点破：1）为什么会掉进这个错选坑；2）一句话记忆口诀。禁止寒暄和长篇大论。
        """
        do {
            let reply = try await AiService.send(
                urlString: apiUrl,
                apiKey: apiKey,
                model: apiModel,
                systemPrompt: PromptTemplateEngine.renderSingleCoachSystem(bank: activeBank),
                userPrompt: userMsg,
                maxTokens: 240
            )
            let cleaned = reply.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleaned.isEmpty {
                singleMistakeCache[q.id] = cleaned
                return cleaned
            }
        } catch {
            return nil
        }
        return nil
    }

    func clearHistory() {
        history = [:]
        mastered = []
        removedFromWrong = []
        lastAiReport = ""
        lastAiTime = ""
        singleMistakeCache = [:]
        questionChats = [:]
        wrongsSinceLastAi = 0
        let ud = UserDefaults.standard
        ud.removeObject(forKey: "mac_history_\(activeBankId)")
        ud.removeObject(forKey: "mac_mastered_\(activeBankId)")
        ud.removeObject(forKey: "mac_removed_wrong_\(activeBankId)")
        ud.removeObject(forKey: "mac_report_\(activeBankId)")
        ud.removeObject(forKey: "mac_report_time_\(activeBankId)")
        if activeBankId == CourseBank.builtInAiIntro.id {
            ud.removeObject(forKey: "mac_history_json")
            ud.removeObject(forKey: "mac_last_report")
            ud.removeObject(forKey: "mac_last_report_time")
        }
        ud.set(Date().timeIntervalSince1970, forKey: "mac_bank_cleared_\(activeBankId)")
        removePracticeCheckpoints(forBankId: activeBankId)
        touchBankUpdated(activeBankId)
    }

    var totalAttempts: Int { history.values.reduce(0) { $0 + $1.attempts } }
    var activePracticeQuestions: [Question] { allQuestions.filter { !mastered.contains($0.id) } }
    var masteredQuestions: [Question] { allQuestions.filter { mastered.contains($0.id) } }
    var wrongQuestions: [Question] { allQuestions.filter { isWrongOrKey($0) && !mastered.contains($0.id) } }
    var newWrongCount: Int { history.values.filter { $0.wrongs > 0 }.count }

    func wrongTierKey(for questionId: Int) -> String {
        guard let rec = history[questionId], rec.attempts > 0 else { return "0:0" }
        return "\(rec.attempts):\(rec.wrongs)"
    }

    func wrongTierLabel(for key: String) -> String {
        if key == "ALL" || key.isEmpty { return "全部错题" }
        if key == "0:0" { return "重点未刷" }
        let parts = key.split(separator: ":")
        if parts.count == 2 {
            return "做 \(parts[0]) 错 \(parts[1])"
        }
        return key
    }

    func wrongTierSeverity(for questionId: Int) -> Int {
        guard let rec = history[questionId], rec.attempts > 0 else { return 0 }
        if rec.wrongs >= 3 || (rec.wrongs >= 2 && rec.wrongs == rec.attempts) { return 3 }
        if rec.wrongs >= 2 || (rec.attempts == 1 && rec.wrongs == 1) { return 2 }
        return 1
    }

    func matchesWrongTier(_ questionId: Int, tierKey: String) -> Bool {
        if tierKey == "ALL" || tierKey.isEmpty { return true }
        return wrongTierKey(for: questionId) == tierKey
    }

    func wrongTierBuckets(from questions: [Question]) -> [WrongTierBucket] {
        var counts: [String: (attempts: Int, wrongs: Int, count: Int)] = [:]
        for q in questions {
            let rec = history[q.id]
            let a = (rec != nil && rec!.attempts > 0) ? rec!.attempts : 0
            let w = a > 0 ? rec!.wrongs : 0
            let key = "\(a):\(w)"
            if let existing = counts[key] {
                counts[key] = (a, w, existing.count + 1)
            } else {
                counts[key] = (a, w, 1)
            }
        }
        return counts.values
            .map { WrongTierBucket(attempts: $0.attempts, wrongs: $0.wrongs, count: $0.count) }
            .sorted(by: WrongTierBucket.isMoreSevere)
    }

    var wrongTierCount: Int {
        wrongTierBuckets(from: wrongQuestions).count
    }

    func isWrongQuestionMoreSevere(_ a: Question, _ b: Question) -> Bool {
        let ra = history[a.id]
        let rb = history[b.id]
        let aa = (ra != nil && ra!.attempts > 0) ? ra!.attempts : 0
        let aw = aa > 0 ? ra!.wrongs : 0
        let ba = (rb != nil && rb!.attempts > 0) ? rb!.attempts : 0
        let bw = ba > 0 ? rb!.wrongs : 0
        if (aa > 0) != (ba > 0) {
            return aa > 0
        }
        let leftRate = aw * ba
        let rightRate = bw * aa
        if leftRate != rightRate {
            return leftRate > rightRate
        }
        if aw != bw {
            return aw > bw
        }
        if aa != ba {
            return aa > ba
        }
        return a.id < b.id
    }

    func remainingCountForChapter(_ chId: String) -> Int {
        activePracticeQuestions.filter { $0.chapterId == chId }.count
    }

    func countForChapter(_ chId: String) -> Int {
        allQuestions.filter { $0.chapterId == chId }.count
    }

    var hasFrequencyTags: Bool {
        allQuestions.contains { $0.frequencyLevel != nil }
    }

    func totalCountForFrequency(_ freq: String) -> Int {
        allQuestions.filter { $0.matchesFrequency(freq) }.count
    }

    func remainingCountForFrequency(_ freq: String) -> Int {
        activePracticeQuestions.filter { $0.matchesFrequency(freq) }.count
    }

    func practiceQuestionsForFrequency(_ freq: String) -> [Question] {
        activePracticeQuestions.filter { $0.matchesFrequency(freq) }
    }

    func buildDiagnosisPrompt() -> String {
        let bank = activeBank
        let chapters = activeChapters
        let wrongs = wrongQuestions.sorted {
            (history[$0.id]?.wrongs ?? 0) > (history[$1.id]?.wrongs ?? 0)
        }
        var lines: [String] = [
            "【科目与刷题概况】",
            "- 科目名称：《\(bank.name)》",
            "- 题库总题量：\(allQuestions.count) 题",
            "- 本机累计刷题次数：\(totalAttempts) 次",
            "- 当前错题/薄弱标记总数：\(wrongs.count) 题",
            "",
            "【各章节错题分布】"
        ]
        for ch in chapters {
            let chQs = allQuestions.filter { $0.chapterId == ch.id }
            let chWr = chQs.filter { isWrongOrKey($0) }
            let pct = chQs.isEmpty ? 0 : Int(round(Double(chWr.count) * 100.0 / Double(chQs.count)))
            lines.append("- \(ch.label)：错题/重点 \(chWr.count) / \(chQs.count) 题（\(pct)%）")
        }

        var kpCounts: [String: Int] = [:]
        for q in wrongs {
            let kp = q.knowledgePoint.isEmpty ? q.chapterLabel : q.knowledgePoint
            kpCounts[kp, default: 0] += 1
        }
        let topKps = kpCounts.sorted { $0.value > $1.value }.prefix(8)
        if !topKps.isEmpty {
            lines.append("")
            lines.append("【高频错题知识点 Top】")
            for (kp, cnt) in topKps {
                lines.append("- \(kp)：\(cnt) 题")
            }
        }

        let sample = Array((wrongs.isEmpty ? allQuestions : wrongs).prefix(15))
        lines.append("")
        lines.append(wrongs.isEmpty ? "【题库抽样题目（当前尚未产生错题，共 \(sample.count) 题）】" : "【最高频/最新错题样本（精选 \(sample.count) 题）】")
        for (idx, q) in sample.enumerated() {
            let rec = history[q.id]
            let extra = (rec != nil && rec!.wrongs > 0)
                ? "错\(rec!.wrongs)次，错选：\(rec!.lastWrongChoice)"
                : (q.tag.isEmpty ? "抽样重点" : q.tag)
            let shortStem = q.stem.count > 72 ? String(q.stem.prefix(72)) + "…" : q.stem
            lines.append("\(idx + 1). [\(q.chapterLabel)|\(q.knowledgePoint)] \(shortStem) -> 答：\(q.answer)（\(extra)）")
        }
        lines.append("")
        lines.append("请严格按照 Skill 模板的 5 个标签块（[SUMMARY] / [ERROR_PIE] / [CHAPTER_RISK] / [CONFUSION] / [ACTION_PLAN]）流式输出结构化诊断数据，禁止输出 Markdown 表格和多余寒暄。")
        return lines.joined(separator: "\n")
    }
}

// MARK: - Native Async URLSession AI Client

enum AiService {
    struct ChatRequest: Encodable {
        let model: String
        let temperature: Double
        let max_tokens: Int?
        let stream: Bool
        let messages: [Message]
        struct Message: Encodable {
            let role: String
            let content: String
        }
    }

    struct ChatResponse: Decodable {
        let choices: [Choice]
        struct Choice: Decodable {
            let message: Message
            struct Message: Decodable {
                let content: String?
                let reasoning_content: String?
            }
        }
    }

    struct StreamChunk: Decodable {
        let choices: [Choice]
        struct Choice: Decodable {
            let delta: Delta?
            struct Delta: Decodable {
                let content: String?
                let reasoning_content: String?
            }
        }
    }

    static func normalizeEndpoint(_ raw: String) -> String {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        guard !trimmed.isEmpty else { return "" }
        if !trimmed.hasSuffix("/chat/completions") && !trimmed.hasSuffix("/completions") {
            trimmed += "/chat/completions"
        }
        return trimmed
    }

    private static func makeRequest(
        endpoint: String,
        apiKey: String,
        model: String,
        messages: [ChatRequest.Message],
        temperature: Double = 0.4,
        maxTokens: Int?,
        stream: Bool
    ) throws -> URLRequest {
        guard let url = URL(string: endpoint) else {
            throw NSError(domain: "AiService", code: -1, userInfo: [NSLocalizedDescriptionKey: "无效的 API 地址"])
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 180
        req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        if stream {
            req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        }
        if !apiKey.isEmpty {
            req.setValue("Bearer \(apiKey.trimmingCharacters(in: .whitespacesAndNewlines))", forHTTPHeaderField: "Authorization")
        }

        req.httpBody = try JSONEncoder().encode(
            ChatRequest(
                model: model.trimmingCharacters(in: .whitespacesAndNewlines),
                temperature: temperature,
                max_tokens: maxTokens,
                stream: stream,
                messages: messages
            )
        )
        return req
    }

    static func send(
        urlString: String,
        apiKey: String,
        model: String,
        systemPrompt: String,
        userPrompt: String,
        temperature: Double = 0.4,
        maxTokens: Int? = 1200
    ) async throws -> String {
        let endpoint = normalizeEndpoint(urlString)
        var msgs: [ChatRequest.Message] = []
        if !systemPrompt.isEmpty {
            msgs.append(.init(role: "system", content: systemPrompt))
        }
        msgs.append(.init(role: "user", content: userPrompt))

        let req = try makeRequest(
            endpoint: endpoint,
            apiKey: apiKey,
            model: model,
            messages: msgs,
            temperature: temperature,
            maxTokens: maxTokens,
            stream: false
        )

        let (data, response) = try await URLSession.shared.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let raw = String(data: data, encoding: .utf8) ?? ""
            throw NSError(domain: "AiService", code: status, userInfo: [NSLocalizedDescriptionKey: "HTTP \(status) (\(endpoint)): \(raw.prefix(240))"])
        }
        let decoded = try JSONDecoder().decode(ChatResponse.self, from: data)
        guard let msg = decoded.choices.first?.message else {
            throw NSError(domain: "AiService", code: -2, userInfo: [NSLocalizedDescriptionKey: "返回数据中未包含回答内容"])
        }
        let text = (msg.content?.isEmpty == false ? msg.content : msg.reasoning_content) ?? ""
        guard !text.isEmpty else {
            throw NSError(domain: "AiService", code: -2, userInfo: [NSLocalizedDescriptionKey: "返回数据中未包含回答内容"])
        }
        return text
    }

    static func streamChat(
        urlString: String,
        apiKey: String,
        model: String,
        messages: [ChatRequest.Message],
        maxTokens: Int? = 800,
        onChunk: @escaping (String) -> Void
    ) async throws -> String {
        let endpoint = normalizeEndpoint(urlString)
        let req = try makeRequest(
            endpoint: endpoint,
            apiKey: apiKey,
            model: model,
            messages: messages,
            temperature: 0.4,
            maxTokens: maxTokens,
            stream: true
        )

        let (bytes, response) = try await URLSession.shared.bytes(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            var errBody = ""
            for try await line in bytes.lines {
                errBody += line
                if errBody.count > 260 { break }
            }
            throw NSError(domain: "AiService", code: status, userInfo: [NSLocalizedDescriptionKey: "HTTP \(status) (\(endpoint)): \(errBody.prefix(240))"])
        }

        var full = ""
        var rawLines: [String] = []
        let decoder = JSONDecoder()

        for try await line in bytes.lines {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            if trimmed.hasPrefix("data:") {
                let payload = String(trimmed.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                if payload == "[DONE]" { break }
                if let data = payload.data(using: .utf8),
                   let chunk = try? decoder.decode(StreamChunk.self, from: data),
                   let piece = chunk.choices.first?.delta?.content,
                   !piece.isEmpty {
                    full += piece
                    onChunk(piece)
                }
            } else {
                rawLines.append(trimmed)
            }
        }

        if full.isEmpty, !rawLines.isEmpty {
            let joined = rawLines.joined(separator: "\n")
            if let data = joined.data(using: .utf8),
               let decoded = try? decoder.decode(ChatResponse.self, from: data),
               let msg = decoded.choices.first?.message {
                let text = (msg.content?.isEmpty == false ? msg.content : msg.reasoning_content) ?? ""
                if !text.isEmpty {
                    full = text
                    onChunk(text)
                }
            }
        }
        return full
    }

    static func stream(
        urlString: String,
        apiKey: String,
        model: String,
        systemPrompt: String,
        userPrompt: String,
        maxTokens: Int? = 1800,
        onChunk: @escaping (String) -> Void
    ) async throws -> String {
        var msgs: [ChatRequest.Message] = []
        if !systemPrompt.isEmpty {
            msgs.append(.init(role: "system", content: systemPrompt))
        }
        msgs.append(.init(role: "user", content: userPrompt))
        return try await streamChat(
            urlString: urlString,
            apiKey: apiKey,
            model: model,
            messages: msgs,
            maxTokens: maxTokens,
            onChunk: onChunk
        )
    }

    /// 从 AI 返回文本中安全提取 JSON 片段（兼容 Markdown 代码块和前后说明文字）
    static func extractJsonSlice(from text: String, open: Character, close: Character) -> String? {
        guard let start = text.firstIndex(of: open),
              let end = text.lastIndex(of: close),
              start < end else { return nil }
        return String(text[start...end])
    }
}

// MARK: - Subtle Adaptive Palette (macOS HIG Dark / Light / Warm Beige)

struct SurfacePalette {
    let canvas: Color
    let cardFill: Color
    let cardHover: Color
    let cardBorder: Color
    let selectedFill: Color
    let selectedBorder: Color
    let textPrimary: Color
    let textSecondary: Color
    let correctFill: Color
    let correctBorder: Color
    let wrongFill: Color
    let wrongBorder: Color

    private static var darkCanvas: Color {
        #if os(macOS)
        Color(nsColor: .windowBackgroundColor)
        #else
        Color(red: 0.11, green: 0.11, blue: 0.12)
        #endif
    }

    private static var lightCanvas: Color {
        #if os(macOS)
        Color(nsColor: .windowBackgroundColor)
        #else
        Color(uiColor: .systemBackground)
        #endif
    }

    static func forMode(_ mode: AppThemeMode, systemScheme: ColorScheme = .dark) -> SurfacePalette {
        let resolved: AppThemeMode = (mode == .system) ? (systemScheme == .dark ? .dark : .light) : mode
        switch resolved {
        case .system, .dark:
            return SurfacePalette(
                canvas: darkCanvas,
                cardFill: Color.white.opacity(0.055),
                cardHover: Color.white.opacity(0.095),
                cardBorder: Color.white.opacity(0.09),
                selectedFill: Color.accentColor.opacity(0.20),
                selectedBorder: Color.accentColor.opacity(0.55),
                textPrimary: Color.primary,
                textSecondary: Color.secondary,
                correctFill: Color.green.opacity(0.26),
                correctBorder: Color.green.opacity(0.85),
                wrongFill: Color.red.opacity(0.26),
                wrongBorder: Color.red.opacity(0.85)
            )
        case .light:
            return SurfacePalette(
                canvas: lightCanvas,
                cardFill: Color.black.opacity(0.035),
                cardHover: Color.black.opacity(0.065),
                cardBorder: Color.black.opacity(0.09),
                selectedFill: Color.accentColor.opacity(0.14),
                selectedBorder: Color.accentColor.opacity(0.45),
                textPrimary: Color.primary,
                textSecondary: Color.secondary,
                correctFill: Color.green.opacity(0.22),
                correctBorder: Color.green.opacity(0.80),
                wrongFill: Color.red.opacity(0.20),
                wrongBorder: Color.red.opacity(0.80)
            )
        case .beige:
            return SurfacePalette(
                canvas: Color(red: 0.961, green: 0.937, blue: 0.886),
                cardFill: Color(red: 0.925, green: 0.890, blue: 0.820),
                cardHover: Color(red: 0.894, green: 0.851, blue: 0.769),
                cardBorder: Color(red: 0.812, green: 0.757, blue: 0.659),
                selectedFill: Color(red: 0.169, green: 0.357, blue: 0.518).opacity(0.16),
                selectedBorder: Color(red: 0.169, green: 0.357, blue: 0.518).opacity(0.55),
                textPrimary: Color(red: 0.173, green: 0.141, blue: 0.106),
                textSecondary: Color(red: 0.420, green: 0.365, blue: 0.302),
                correctFill: Color(red: 0.10, green: 0.52, blue: 0.25).opacity(0.24),
                correctBorder: Color(red: 0.10, green: 0.52, blue: 0.25).opacity(0.82),
                wrongFill: Color(red: 0.78, green: 0.16, blue: 0.15).opacity(0.22),
                wrongBorder: Color(red: 0.78, green: 0.16, blue: 0.15).opacity(0.82)
            )
        }
    }
}

// MARK: - iPadOS 26/27 & macOS 26/27 Liquid Glass Adaptive Helpers

struct AdaptiveGlassGroup<Content: View>: View {
    let spacing: CGFloat
    @ViewBuilder let content: () -> Content

    init(spacing: CGFloat = 12, @ViewBuilder content: @escaping () -> Content) {
        self.spacing = spacing
        self.content = content
    }

    var body: some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, macOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) {
                content()
            }
        } else {
            content()
        }
        #else
        content()
        #endif
    }
}

extension View {
    @ViewBuilder
    func adaptiveGlassButton(prominent: Bool = false) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, macOS 26.0, *) {
            if prominent {
                self.buttonStyle(.glassProminent)
            } else {
                self.buttonStyle(.glass)
            }
        } else {
            if prominent {
                self.buttonStyle(.borderedProminent)
            } else {
                self.buttonStyle(.bordered)
            }
        }
        #else
        if prominent {
            self.buttonStyle(.borderedProminent)
        } else {
            self.buttonStyle(.bordered)
        }
        #endif
    }

    @ViewBuilder
    func adaptiveGlassSurface(cornerRadius: CGFloat = 16, interactive: Bool = true) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, macOS 26.0, *) {
            self.glassEffect(
                interactive ? .regular.interactive() : .regular,
                in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            )
        } else {
            self.background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(.regularMaterial)
            )
        }
        #else
        self.background(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(.regularMaterial)
        )
        #endif
    }

    @ViewBuilder
    func adaptiveGlassCapsule(tint: Color? = nil) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, macOS 26.0, *) {
            if let tint {
                self.glassEffect(.regular.tint(tint), in: Capsule())
            } else {
                self.glassEffect(.regular, in: Capsule())
            }
        } else {
            self.background(Capsule(style: .continuous).fill(tint ?? Color.accentColor))
        }
        #else
        self.background(Capsule(style: .continuous).fill(tint ?? Color.accentColor))
        #endif
    }

    @ViewBuilder
    func adaptiveSoftScrollEdge() -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, macOS 26.0, *) {
            self.scrollEdgeEffectStyle(.soft, for: .all)
        } else {
            self
        }
        #else
        self
        #endif
    }
}
