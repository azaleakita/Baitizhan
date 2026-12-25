import SwiftUI
import Combine
#if os(macOS)
import AppKit
#else
import UIKit
#endif

// MARK: - 1. 模拟考试模式（组卷 → 闭卷作答不显解析 → 成绩与薄弱点分析 → 逐题复盘）

struct ExamModeView: View {
    @EnvironmentObject var store: ExamStore
    let onGoImport: () -> Void
    let onGoHistory: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    private var palette: SurfacePalette { SurfacePalette.forMode(store.themeMode, systemScheme: colorScheme) }

    private enum Phase {
        case setup
        case taking
        case gradingSubjective
        case result(ExamSessionRecord)
    }

    private let allTypeOrder = ["单选题", "多选题", "判断题", "填空题", "简答题"]
    private let defaultScores: [String: Double] = [
        "单选题": 2.0,
        "多选题": 3.0,
        "判断题": 1.0,
        "填空题": 2.0,
        "简答题": 5.0
    ]

    @State private var phase: Phase = .setup
    @State private var selectedChapterId: String = "ALL"
    @State private var selectedFrequency: String = "ALL"
    @State private var enabledTypes: Set<String> = ["单选题", "多选题", "判断题"]
    @State private var typeCounts: [String: Int] = [:]
    @State private var typePoints: [String: Double] = [
        "单选题": 2.0, "多选题": 3.0, "判断题": 1.0, "填空题": 2.0, "简答题": 5.0
    ]
    @State private var autoBalance100: Bool = true
    @State private var timeLimitMinutes: Int = 0 // 0 表示不限时（正计时）
    @State private var recordWrongsToBook: Bool = true

    // 考试作答状态（考试期间严格屏蔽解析与正误反馈）
    @State private var examQuestions: [Question] = []
    @State private var examQuestionScores: [Int: Double] = [:]
    @State private var currentIdx: Int = 0
    @State private var singleAnswers: [Int: String] = [:]
    @State private var multiAnswers: [Int: Set<String>] = [:]
    @State private var textAnswers: [Int: String] = [:]
    @State private var examStartedAt: Date = Date()
    @State private var elapsedSeconds: Int = 0
    @State private var showAnswerSheet: Bool = false
    @State private var showSubmitConfirm: Bool = false
    @State private var showExitConfirm: Bool = false
    @State private var lastSingleTap: (qid: Int, key: String, at: Date)? = nil

    // 主观题核对暂存
    @State private var pendingAnswers: [ExamAnswerRecord] = []
    @State private var pendingFinishDate: Date = Date()
    @State private var pendingTypeConfig: [String: Int] = [:]

    private let clock = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    private var chapterPoolQuestions: [Question] {
        if selectedChapterId == "ALL" { return store.allQuestions }
        return store.allQuestions.filter { $0.chapterId == selectedChapterId }
    }

    private var poolQuestions: [Question] {
        let base = chapterPoolQuestions
        if selectedFrequency == "ALL" || !store.hasFrequencyTags { return base }
        return base.filter { $0.matchesFrequency(selectedFrequency) }
    }

    private func availableCount(for type: String) -> Int {
        poolQuestions.filter { $0.type == type }.count
    }

    private var availableTypes: [String] {
        allTypeOrder.filter { availableCount(for: $0) > 0 }
    }

    private var configuredTotalCount: Int {
        availableTypes.reduce(0) { acc, t in
            guard enabledTypes.contains(t) else { return acc }
            return acc + min(typeCounts[t] ?? 0, availableCount(for: t))
        }
    }

    private var rawWeightTotal: Double {
        availableTypes.reduce(0.0) { acc, t in
            guard enabledTypes.contains(t) else { return acc }
            let cnt = min(typeCounts[t] ?? 0, availableCount(for: t))
            return acc + Double(cnt) * (typePoints[t] ?? defaultScores[t] ?? 2.0)
        }
    }

    private var configuredTotalScore: Double {
        if autoBalance100 {
            return configuredTotalCount > 0 ? 100.0 : 0.0
        }
        return rawWeightTotal
    }

    private func effectiveUnitScore(for type: String) -> Double {
        let baseWeight = typePoints[type] ?? defaultScores[type] ?? 2.0
        if autoBalance100 {
            guard rawWeightTotal > 0 else { return 0 }
            return 100.0 * baseWeight / rawWeightTotal
        }
        return baseWeight
    }

    private func computeBalancedScores(for questions: [Question]) -> [Int: Double] {
        guard !questions.isEmpty else { return [:] }
        if !autoBalance100 {
            var map: [Int: Double] = [:]
            for q in questions {
                map[q.id] = typePoints[q.type] ?? defaultScores[q.type] ?? 2.0
            }
            return map
        }

        let weights = questions.map { typePoints[$0.type] ?? defaultScores[$0.type] ?? 2.0 }
        let sumW = weights.reduce(0.0, +)
        guard sumW > 0 else { return [:] }

        // 先按 0.1 分精度四舍五入，再把极小舍入余数（通常 ±0.1~0.3 分）平滑补齐到精确 100.0 分
        var tenths = weights.map { max(1, Int((1000.0 * $0 / sumW).rounded())) }
        var diff = 1000 - tenths.reduce(0, +)
        // 按权重从大到小（同权重靠后优先）微调 0.1 分，确保总分严格等于 100.0 分
        let order = questions.indices.sorted { a, b in
            if weights[a] != weights[b] { return weights[a] > weights[b] }
            return a > b
        }
        var cursor = 0
        while diff != 0 && !order.isEmpty {
            let idx = order[cursor % order.count]
            if diff > 0 {
                tenths[idx] += 1
                diff -= 1
            } else if tenths[idx] > 1 {
                tenths[idx] -= 1
                diff += 1
            }
            cursor += 1
            if cursor > order.count * 20 { break }
        }

        var map: [Int: Double] = [:]
        for (i, q) in questions.enumerated() {
            map[q.id] = Double(tenths[i]) / 10.0
        }
        return map
    }

    var body: some View {
        Group {
            switch phase {
            case .setup:
                setupView
            case .taking:
                takingView
            case .gradingSubjective:
                subjectiveGradingView
            case .result(let record):
                ExamResultReviewView(
                    record: record,
                    isPostExam: true,
                    onRetake: {
                        phase = .setup
                        syncDefaultConfig()
                    },
                    onGoHistory: onGoHistory
                )
            }
        }
        .background(palette.canvas)
        .onAppear { syncDefaultConfig() }
        .onChange(of: store.activeBankId) { _, _ in
            selectedChapterId = "ALL"
            selectedFrequency = "ALL"
            phase = .setup
            typeCounts = [:]
            enabledTypes = Set(availableTypes)
            syncDefaultConfig()
        }
        .onChange(of: selectedChapterId) { _, _ in
            clampCountsToPool()
        }
        .onChange(of: selectedFrequency) { _, _ in
            typeCounts = [:]
            enabledTypes = Set(availableTypes)
            syncDefaultConfig()
        }
        .onReceive(clock) { _ in
            if case .taking = phase {
                elapsedSeconds = max(0, Int(Date().timeIntervalSince(examStartedAt)))
                if timeLimitMinutes > 0 && elapsedSeconds >= timeLimitMinutes * 60 {
                    finishExamNow()
                }
            }
        }
    }

    // MARK: - Phase 1: 组卷配置

    private var setupView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if store.allQuestions.isEmpty {
                    ContentUnavailableView {
                        Label("当前暂无题库", systemImage: "doc.text.magnifyingglass")
                    } description: {
                        Text("请先导入题库后再开启模拟考试。")
                    } actions: {
                        Button("前往导入题库") { onGoImport() }
                            .buttonStyle(.borderedProminent)
                    }
                    .padding(.top, 80)
                } else {
                    // 头部简介 + 快捷预设
                    HStack(alignment: .center) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("模拟考试组卷")
                                .font(.title2.weight(.semibold))
                                .foregroundStyle(palette.textPrimary)
                            Text("当前科目：《\(store.activeBank.name)》 · 可用题池 \(poolQuestions.count) 题 · 考试期间隐藏答案与解析")
                                .font(.caption)
                                .foregroundStyle(palette.textSecondary)
                        }
                        Spacer()
                        if !store.examRecords.isEmpty {
                            Button {
                                onGoHistory()
                            } label: {
                                Label("考试记录（\(store.examRecords.count)）", systemImage: "chart.xyaxis.line")
                            }
                            .buttonStyle(.bordered)
                        }
                    }

                    // 快捷组卷预设
                    GroupBox("快捷组卷方案") {
                        HStack(spacing: 10) {
                            presetButton("快速测验", subtitle: "20 题", target: 20)
                            presetButton("标准模拟", subtitle: "50 题", target: 50)
                            presetButton("全真大考", subtitle: "100 题", target: 100)
                            presetButton("全题库抽测", subtitle: "\(poolQuestions.count) 题", target: poolQuestions.count)
                        }
                        .padding(8)
                    }

                    // 题型与抽题数量配置
                    GroupBox("自定义题型与分值（随机抽题）") {
                        VStack(spacing: 12) {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("总分自动配平为 100 分（百分制）")
                                        .font(.callout.weight(.semibold))
                                        .foregroundStyle(palette.textPrimary)
                                    Text(autoBalance100
                                         ? "已开启：无论抽取多少题，系统都会按题型权重比例自动折算为精确满分 100 分"
                                         : "已关闭：按下方各题型手动设定的每题分值累加总分")
                                        .font(.caption2)
                                        .foregroundStyle(palette.textSecondary)
                                }
                                Spacer()
                                Toggle("", isOn: $autoBalance100)
                                    .labelsHidden()
                                    .toggleStyle(.switch)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(RoundedRectangle(cornerRadius: 10).fill(Color.accentColor.opacity(0.08)))

                            ForEach(availableTypes, id: \.self) { t in
                                let avail = availableCount(for: t)
                                let isOn = enabledTypes.contains(t)
                                let cnt = min(typeCounts[t] ?? 0, avail)
                                let pts = typePoints[t] ?? defaultScores[t] ?? 2.0
                                let unitScore = effectiveUnitScore(for: t)
                                let subtotal = unitScore * Double(cnt)

                                HStack(spacing: 12) {
                                    // 左侧紧凑开关 + 题型标题（彻底解决 iPad 上开关漂浮到中间的问题）
                                    Toggle("", isOn: Binding(
                                        get: { enabledTypes.contains(t) },
                                        set: { v in
                                            if v {
                                                enabledTypes.insert(t)
                                                if (typeCounts[t] ?? 0) == 0 {
                                                    typeCounts[t] = min(avail, t == "单选题" ? 15 : 5)
                                                }
                                            } else {
                                                enabledTypes.remove(t)
                                            }
                                        }
                                    ))
                                    .labelsHidden()
                                    #if os(macOS)
                                    .toggleStyle(.checkbox)
                                    #else
                                    .toggleStyle(.switch)
                                    #endif

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(t)
                                            .font(.callout.weight(.semibold))
                                            .foregroundStyle(palette.textPrimary)
                                            .lineLimit(1)
                                        Text("题库共 \(avail) 题")
                                            .font(.caption2)
                                            .foregroundStyle(palette.textSecondary)
                                            .lineLimit(1)
                                    }
                                    .frame(minWidth: 82, alignment: .leading)

                                    Spacer(minLength: 8)

                                    // 抽题数量：点击数字可快速选常用数量，Stepper 用 onIncrement/onDecrement 动态读取实时题池上限（彻底修复切换题库后 UIKit UIStepper 上限卡死在旧题库数值的 Bug）
                                    HStack(spacing: 6) {
                                        Text("抽取")
                                            .font(.caption)
                                            .foregroundStyle(palette.textSecondary)
                                            .fixedSize()
                                        Menu {
                                            let presets = [0, 5, 10, 15, 20, 25, 30, 40, 50, 80, 100].filter { $0 <= avail }
                                            ForEach(presets, id: \.self) { n in
                                                Button("\(n) 题") {
                                                    typeCounts[t] = n
                                                    if n > 0 { enabledTypes.insert(t) }
                                                }
                                            }
                                            if !presets.contains(avail) {
                                                Button("全部（\(avail) 题）") {
                                                    typeCounts[t] = avail
                                                    if avail > 0 { enabledTypes.insert(t) }
                                                }
                                            }
                                        } label: {
                                            HStack(spacing: 2) {
                                                Text("\(cnt) 题")
                                                    .font(.callout.weight(.semibold).monospacedDigit())
                                                    .lineLimit(1)
                                                Image(systemName: "chevron.down")
                                                    .font(.system(size: 8, weight: .semibold))
                                                    .opacity(0.6)
                                            }
                                            .foregroundStyle(isOn ? palette.textPrimary : palette.textSecondary)
                                            .frame(minWidth: 54, alignment: .trailing)
                                            .fixedSize()
                                        }
                                        .disabled(!isOn)

                                        Stepper("", onIncrement: {
                                            let maxAvail = availableCount(for: t)
                                            let cur = min(typeCounts[t] ?? 0, maxAvail)
                                            if cur < maxAvail {
                                                typeCounts[t] = cur + 1
                                                enabledTypes.insert(t)
                                            }
                                        }, onDecrement: {
                                            let maxAvail = availableCount(for: t)
                                            let cur = min(typeCounts[t] ?? 0, maxAvail)
                                            if cur > 0 {
                                                typeCounts[t] = cur - 1
                                            }
                                        })
                                        .labelsHidden()
                                        .id("\(store.activeBankId)|\(selectedChapterId)|\(selectedFrequency)|\(t)|\(avail)")
                                        .disabled(!isOn)
                                    }

                                    // 分值显示 / 权重选择（严格单行不换行，修复 iPad 上 "2\n分" 折行问题）
                                    if autoBalance100 {
                                        HStack(spacing: 6) {
                                            VStack(alignment: .trailing, spacing: 1) {
                                                Text(isOn && cnt > 0 ? "约 \(formatScore(unitScore)) 分/题" : "—")
                                                    .font(.caption.weight(.semibold).monospacedDigit())
                                                    .foregroundStyle(isOn && cnt > 0 ? Color.accentColor : palette.textSecondary)
                                                    .lineLimit(1)
                                                    .fixedSize()
                                                Text(isOn && cnt > 0 ? "小计 \(formatScore(subtotal)) 分" : "未抽题")
                                                    .font(.caption2.monospacedDigit())
                                                    .foregroundStyle(palette.textSecondary)
                                                    .lineLimit(1)
                                                    .fixedSize()
                                            }
                                            .frame(minWidth: 78, alignment: .trailing)

                                            Menu {
                                                ForEach([1.0, 2.0, 3.0, 4.0, 5.0], id: \.self) { w in
                                                    Button("权重 \(Int(w))×") { typePoints[t] = w }
                                                }
                                            } label: {
                                                HStack(spacing: 3) {
                                                    Text("权重\(Int(pts))×")
                                                        .font(.caption.weight(.medium))
                                                        .lineLimit(1)
                                                    Image(systemName: "chevron.up.chevron.down")
                                                        .font(.system(size: 9))
                                                }
                                                .foregroundStyle(isOn ? palette.textPrimary : palette.textSecondary)
                                                .padding(.horizontal, 8)
                                                .padding(.vertical, 5)
                                                .background(RoundedRectangle(cornerRadius: 7).fill(palette.cardFill))
                                                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(palette.cardBorder, lineWidth: 1))
                                                .fixedSize()
                                            }
                                            .disabled(!isOn)
                                        }
                                    } else {
                                        Menu {
                                            ForEach([1.0, 2.0, 3.0, 4.0, 5.0, 10.0], id: \.self) { v in
                                                Button("每题 \(Int(v)) 分") { typePoints[t] = v }
                                            }
                                        } label: {
                                            HStack(spacing: 4) {
                                                Text("每题 \(Int(pts)) 分")
                                                    .font(.callout.weight(.medium).monospacedDigit())
                                                    .lineLimit(1)
                                                Image(systemName: "chevron.up.chevron.down")
                                                    .font(.system(size: 10))
                                            }
                                            .foregroundStyle(isOn ? Color.accentColor : palette.textSecondary)
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 5)
                                            .background(RoundedRectangle(cornerRadius: 8).fill(palette.cardFill))
                                            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(palette.cardBorder, lineWidth: 1))
                                            .fixedSize()
                                        }
                                        .disabled(!isOn)
                                    }
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 10)
                                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(palette.canvas.opacity(isOn ? 0.85 : 0.4)))
                            }
                        }
                        .padding(8)
                    }

                    // 范围、限时与偏好
                    GroupBox("考试范围与选项") {
                        VStack(alignment: .leading, spacing: 14) {
                            HStack {
                                Text("抽题章节范围")
                                    .font(.callout)
                                Spacer()
                                Picker("", selection: $selectedChapterId) {
                                    Text("全部章节（\(store.allQuestions.count) 题）").tag("ALL")
                                    ForEach(store.activeChapters) { ch in
                                        Text("\(ch.label)（\(ch.count) 题）").tag(ch.id)
                                    }
                                }
                                .labelsHidden()
                                .fixedSize(horizontal: true, vertical: false)
                            }

                            if store.hasFrequencyTags {
                                HStack {
                                    Text("抽题考频范围")
                                        .font(.callout)
                                    Spacer()
                                    Picker("", selection: $selectedFrequency) {
                                        let base = chapterPoolQuestions
                                        Text("全部考频（\(base.count) 题）").tag("ALL")
                                        Text("仅高频题（\(base.filter { $0.matchesFrequency("高频") }.count) 题）").tag("高频")
                                        Text("高频 + 中频（\(base.filter { $0.matchesFrequency("高中频") }.count) 题）").tag("高中频")
                                        Text("仅中频题（\(base.filter { $0.matchesFrequency("中频") }.count) 题）").tag("中频")
                                        Text("仅低频题（\(base.filter { $0.matchesFrequency("低频") }.count) 题）").tag("低频")
                                    }
                                    .labelsHidden()
                                    .fixedSize(horizontal: true, vertical: false)
                                }
                            }

                            HStack {
                                Text("考试时长限制")
                                    .font(.callout)
                                Spacer()
                                Picker("", selection: $timeLimitMinutes) {
                                    Text("不限时（正计时）").tag(0)
                                    Text("15 分钟").tag(15)
                                    Text("30 分钟").tag(30)
                                    Text("60 分钟").tag(60)
                                    Text("90 分钟").tag(90)
                                }
                                .labelsHidden()
                                .fixedSize(horizontal: true, vertical: false)
                            }

                            Toggle("交卷后自动将答错题目收录进错题本", isOn: $recordWrongsToBook)
                                .toggleStyle(.switch)
                        }
                        .padding(10)
                    }

                    // 底部汇总 & 开始考试按钮
                    HStack(spacing: 16) {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 8) {
                                Text("本次试卷：共 \(configuredTotalCount) 题 · 满分 \(formatScore(configuredTotalScore)) 分")
                                    .font(.headline)
                                    .foregroundStyle(palette.textPrimary)
                                if autoBalance100 && configuredTotalCount > 0 {
                                    Text("百分制已配平")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(Color.accentColor)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 2)
                                        .background(Capsule().fill(Color.accentColor.opacity(0.14)))
                                }
                            }
                            Text("题目将按所选题型从题池中随机抽取；作答期间不显示答案与解析，交卷后自动出分与复盘。")
                                .font(.caption)
                                .foregroundStyle(palette.textSecondary)
                        }
                        Spacer()
                        Button {
                            startExam()
                        } label: {
                            Label("开始考试", systemImage: "play.fill")
                                .font(.headline)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 6)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        .disabled(configuredTotalCount == 0)
                    }
                    .padding(18)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(palette.cardFill))
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(palette.cardBorder, lineWidth: 1))
                }
            }
            .frame(maxWidth: 820)
            .frame(maxWidth: .infinity)
            .padding(28)
        }
        .navigationTitle("模拟考试")
    }

    private func presetButton(_ title: String, subtitle: String, target: Int) -> some View {
        Button {
            applyPreset(targetCount: target)
        } label: {
            VStack(spacing: 3) {
                Text(title)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(palette.textSecondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(palette.canvas.opacity(0.85)))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(palette.cardBorder, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Phase 2: 闭卷考试作答（严格不显示答案与解析）

    private var takingView: some View {
        let total = examQuestions.count
        let answeredCnt = countAnsweredQuestions()
        let q = examQuestions[min(currentIdx, max(0, total - 1))]

        return VStack(spacing: 0) {
            // 顶部进度条
            ProgressView(value: Double(answeredCnt), total: Double(max(1, total)))
                .progressViewStyle(.linear)
                .tint(Color.accentColor)

            // 辅助信息栏（闭卷提示 + 题号 + 计时）
            HStack {
                Text("第 \(currentIdx + 1) / \(total) 题 · \(q.chapterLabel) · \(q.type)（\(formatScore(examQuestionScores[q.id] ?? typePoints[q.type] ?? 2.0)) 分）")
                    .font(.callout)
                    .foregroundStyle(palette.textSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Spacer()
                HStack(spacing: 12) {
                    Label("闭卷中 · 交卷后显示解析", systemImage: "lock.fill")
                        .font(.caption)
                        .foregroundStyle(palette.textSecondary)
                        .lineLimit(1)
                    Text("已答 \(answeredCnt)/\(total)")
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(palette.textSecondary)
                        .fixedSize()
                    Label(timerText, systemImage: "clock")
                        .font(.callout.weight(.semibold).monospacedDigit())
                        .foregroundStyle(isTimeUrgent ? Color.red : Color.accentColor)
                        .fixedSize()
                }
            }
            .padding(.horizontal, 36)
            .padding(.top, 14)
            .padding(.bottom, 8)

            // 题目作答区（无任何对错提示、无解析、无 AI 教练）
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    MathTextView(
                        rawText: q.stem,
                        fontSize: 23,
                        weight: .semibold,
                        color: palette.textPrimary,
                        lineSpacing: 7,
                        selectable: true
                    )

                    if q.type == "单选题" || q.type == "判断题" {
                        let picked = singleAnswers[q.id] ?? ""
                        VStack(spacing: 12) {
                            ForEach(q.options) { opt in
                                let isSelected = (picked == opt.key)
                                Button {
                                    let now = Date()
                                    let isDoubleTap = lastSingleTap.map {
                                        $0.qid == q.id && $0.key == opt.key && now.timeIntervalSince($0.at) <= 0.45
                                    } ?? false
                                    singleAnswers[q.id] = opt.key
                                    if isDoubleTap {
                                        lastSingleTap = nil
                                        if currentIdx < total - 1 {
                                            currentIdx += 1
                                        } else {
                                            showSubmitConfirm = true
                                        }
                                    } else {
                                        lastSingleTap = (q.id, opt.key, now)
                                    }
                                } label: {
                                    HStack(alignment: .top, spacing: 14) {
                                        Text(q.type == "判断题" ? opt.text : "\(opt.key).")
                                            .font(.system(size: 18, weight: .semibold))
                                            .foregroundStyle(isSelected ? Color.accentColor : palette.textSecondary)
                                        if q.type != "判断题" {
                                            MathTextView(
                                                rawText: opt.text,
                                                fontSize: 18,
                                                weight: .regular,
                                                color: palette.textPrimary,
                                                lineSpacing: 5,
                                                selectable: false
                                            )
                                        }
                                        Spacer()
                                        if isSelected {
                                            Image(systemName: "checkmark.circle.fill")
                                                .foregroundStyle(Color.accentColor)
                                        }
                                    }
                                    .padding(.horizontal, 20)
                                    .padding(.vertical, 16)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(
                                        RoundedRectangle(cornerRadius: 13, style: .continuous)
                                            .fill(isSelected ? palette.selectedFill : palette.cardFill)
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 13, style: .continuous)
                                            .strokeBorder(isSelected ? palette.selectedBorder : palette.cardBorder, lineWidth: isSelected ? 1.5 : 1)
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                            Text("提示：双击选项可快速切到下一题")
                                .font(.caption)
                                .foregroundStyle(palette.textSecondary.opacity(0.8))
                                .frame(maxWidth: .infinity, alignment: .trailing)
                                .padding(.top, 2)
                        }
                    } else if q.type == "多选题" {
                        let pickedSet = multiAnswers[q.id] ?? []
                        VStack(spacing: 12) {
                            ForEach(q.options) { opt in
                                let isSelected = pickedSet.contains(opt.key)
                                Button {
                                    var s = multiAnswers[q.id] ?? []
                                    if s.contains(opt.key) { s.remove(opt.key) } else { s.insert(opt.key) }
                                    multiAnswers[q.id] = s
                                } label: {
                                    HStack(alignment: .top, spacing: 14) {
                                        Text("\(opt.key).")
                                            .font(.system(size: 18, weight: .semibold))
                                            .foregroundStyle(isSelected ? Color.accentColor : palette.textSecondary)
                                        MathTextView(
                                            rawText: opt.text,
                                            fontSize: 18,
                                            weight: .regular,
                                            color: palette.textPrimary,
                                            lineSpacing: 5,
                                            selectable: false
                                        )
                                        Spacer()
                                        Image(systemName: isSelected ? "checkmark.square.fill" : "square")
                                            .foregroundStyle(isSelected ? Color.accentColor : palette.textSecondary)
                                    }
                                    .padding(.horizontal, 20)
                                    .padding(.vertical, 16)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(
                                        RoundedRectangle(cornerRadius: 13, style: .continuous)
                                            .fill(isSelected ? palette.selectedFill : palette.cardFill)
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 13, style: .continuous)
                                            .strokeBorder(isSelected ? palette.selectedBorder : palette.cardBorder, lineWidth: isSelected ? 1.5 : 1)
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    } else {
                        // 填空题 / 简答题作答输入框
                        VStack(alignment: .leading, spacing: 8) {
                            Text(q.type == "填空题" ? "请填写答案：" : "请在此作答（交卷后将对照参考答案评分）：")
                                .font(.caption)
                                .foregroundStyle(palette.textSecondary)
                            TextEditor(text: Binding(
                                get: { textAnswers[q.id] ?? "" },
                                set: { textAnswers[q.id] = $0 }
                            ))
                            .font(.system(size: 16))
                            .frame(minHeight: q.type == "简答题" ? 150 : 72)
                            .padding(8)
                            .scrollContentBackground(.hidden)
                            .background(RoundedRectangle(cornerRadius: 12).fill(palette.cardFill))
                            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(palette.cardBorder, lineWidth: 1))
                        }
                    }
                }
                .frame(maxWidth: 820, alignment: .leading)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 36)
                .padding(.vertical, 20)
            }

            Divider()

            // 底部导航栏
            HStack {
                Button {
                    if currentIdx > 0 { currentIdx -= 1 }
                } label: {
                    Label("上一题", systemImage: "chevron.left")
                }
                .buttonStyle(.bordered)
                .disabled(currentIdx == 0)

                Spacer()

                Button {
                    showAnswerSheet.toggle()
                } label: {
                    Label("答题卡（\(answeredCnt)/\(total)）", systemImage: "square.grid.3x3")
                }
                .buttonStyle(.bordered)
                .popover(isPresented: $showAnswerSheet, arrowEdge: .top) {
                    answerSheetPopover
                }

                Spacer()

                if currentIdx < total - 1 {
                    Button {
                        currentIdx += 1
                    } label: {
                        HStack(spacing: 4) {
                            Text("下一题")
                            Image(systemName: "chevron.right")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                } else {
                    Button {
                        showSubmitConfirm = true
                    } label: {
                        Label("提交试卷", systemImage: "paperplane.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.green)
                }
            }
            .padding(.horizontal, 36)
            .padding(.vertical, 14)
        }
        .navigationTitle("模拟考试中")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button("放弃考试") { showExitConfirm = true }
                Button {
                    showSubmitConfirm = true
                } label: {
                    Label("交卷", systemImage: "checkmark.circle.fill")
                }
                .tint(.green)
            }
        }
        .alert("确认提交试卷？", isPresented: $showSubmitConfirm) {
            Button("继续作答", role: .cancel) {}
            Button("确定交卷") { finishExamNow() }
        } message: {
            let unanswered = total - answeredCnt
            if unanswered > 0 {
                Text("还有 \(unanswered) 道题尚未作答，确定现在交卷吗？")
            } else {
                Text("全部 \(total) 道题均已作答，交卷后将立刻生成成绩单与薄弱点分析。")
            }
        }
        .alert("放弃本次考试？", isPresented: $showExitConfirm) {
            Button("继续考试", role: .cancel) {}
            Button("确认放弃", role: .destructive) { phase = .setup }
        } message: {
            Text("放弃后本次作答将不会计入考试记录。")
        }
    }

    private var answerSheetPopover: some View {
        let cols = Array(repeating: GridItem(.fixed(40), spacing: 8), count: 6)
        return VStack(alignment: .leading, spacing: 12) {
            Text("答题卡（点击题号快速跳转）")
                .font(.headline)
            ScrollView {
                LazyVGrid(columns: cols, spacing: 8) {
                    ForEach(Array(examQuestions.enumerated()), id: \.offset) { idx, q in
                        let isAns = isQuestionAnswered(q)
                        let isCur = (idx == currentIdx)
                        Button {
                            currentIdx = idx
                            showAnswerSheet = false
                        } label: {
                            Text("\(idx + 1)")
                                .font(.callout.weight(isCur ? .bold : .medium).monospacedDigit())
                                .frame(width: 38, height: 34)
                                .background(
                                    RoundedRectangle(cornerRadius: 8)
                                        .fill(isCur ? Color.accentColor : (isAns ? Color.accentColor.opacity(0.20) : palette.cardFill))
                                )
                                .foregroundStyle(isCur ? Color.white : (isAns ? Color.accentColor : palette.textSecondary))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8)
                                        .strokeBorder(isCur ? Color.accentColor : palette.cardBorder, lineWidth: 1)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .frame(maxHeight: 280)
        }
        .padding(16)
        .frame(width: 320)
    }

    // MARK: - Phase 2.5: 主观题自评核对（仅在抽中简答题或未完全匹配填空题时出现）

    private var subjectiveGradingView: some View {
        let subjIndices = pendingAnswers.indices.filter {
            let t = pendingAnswers[$0].questionType
            return t == "简答题" || (t == "填空题" && !pendingAnswers[$0].isCorrect)
        }

        return VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("主观题自评核对")
                        .font(.title3.weight(.semibold))
                    Text("客观题已自动判分；请对照参考答案为主观题标记得分，或直接点击右上角出分。")
                        .font(.caption)
                        .foregroundStyle(palette.textSecondary)
                }
                Spacer()
                Button {
                    finalizeGradedExam()
                } label: {
                    Label("完成核对并出分", systemImage: "checkmark.seal.fill")
                }
                .buttonStyle(.borderedProminent)
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 14)

            Divider()

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(subjIndices, id: \.self) { idx in
                        let rec = pendingAnswers[idx]
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Text("\(rec.questionType) · \(rec.chapterLabel) · 满分 \(formatScore(rec.maxScore)) 分")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(palette.textSecondary)
                                Spacer()
                                Picker("", selection: Binding(
                                    get: { rec.scoreEarned },
                                    set: { newScore in
                                        pendingAnswers[idx].scoreEarned = newScore
                                        pendingAnswers[idx].isCorrect = (newScore >= rec.maxScore * 0.99)
                                    }
                                )) {
                                    Text("0 分").tag(0.0)
                                    Text("半分（\(formatScore(rec.maxScore * 0.5))）").tag(rec.maxScore * 0.5)
                                    Text("满分（\(formatScore(rec.maxScore))）").tag(rec.maxScore)
                                }
                                .pickerStyle(.segmented)
                                .frame(minWidth: 260, maxWidth: 310)
                            }

                            MathTextView(rawText: rec.stem, fontSize: 16, weight: .semibold, color: palette.textPrimary, lineSpacing: 4, selectable: true)

                            Text("你的作答：\(rec.userAnswer.isEmpty ? "（未作答）" : rec.userAnswer)")
                                .font(.callout)
                                .foregroundStyle(palette.textPrimary)
                                .padding(10)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(RoundedRectangle(cornerRadius: 8).fill(palette.canvas))

                            VStack(alignment: .leading, spacing: 4) {
                                MathTextView(rawText: "参考答案：\(rec.correctAnswer)", fontSize: 14, weight: .semibold, color: .green, lineSpacing: 3, selectable: true)
                                MathTextView(rawText: rec.explanation, fontSize: 13.5, weight: .regular, color: palette.textSecondary, lineSpacing: 3, selectable: true)
                            }
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: 8).fill(palette.cardHover))
                        }
                        .padding(16)
                        .background(RoundedRectangle(cornerRadius: 12).fill(palette.cardFill))
                        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(palette.cardBorder, lineWidth: 1))
                    }
                }
                .frame(maxWidth: 860)
                .frame(maxWidth: .infinity)
                .padding(24)
            }
        }
        .navigationTitle("主观题核对")
    }

    // MARK: - Helpers

    private var timerText: String {
        let secs: Int
        if timeLimitMinutes > 0 {
            secs = max(0, timeLimitMinutes * 60 - elapsedSeconds)
        } else {
            secs = elapsedSeconds
        }
        let m = secs / 60
        let s = secs % 60
        return String(format: "%02d:%02d", m, s)
    }

    private var isTimeUrgent: Bool {
        timeLimitMinutes > 0 && (timeLimitMinutes * 60 - elapsedSeconds) <= 180
    }

    private func formatScore(_ v: Double) -> String {
        v.truncatingRemainder(dividingBy: 1) == 0 ? "\(Int(v))" : String(format: "%.1f", v)
    }

    private func syncDefaultConfig() {
        let avail = availableTypes
        if avail.isEmpty { return }
        if enabledTypes.intersection(Set(avail)).isEmpty {
            enabledTypes = Set(avail)
        }
        if configuredTotalCount == 0 {
            applyPreset(targetCount: min(30, poolQuestions.count))
        } else {
            clampCountsToPool()
        }
    }

    private func clampCountsToPool() {
        for t in allTypeOrder {
            let maxCnt = availableCount(for: t)
            if let cur = typeCounts[t], cur > maxCnt {
                typeCounts[t] = maxCnt
            }
        }
    }

    private func applyPreset(targetCount: Int) {
        let types = availableTypes
        guard !types.isEmpty else { return }
        let active = types.filter { enabledTypes.contains($0) }
        let chosenTypes = active.isEmpty ? types : active
        enabledTypes = Set(chosenTypes)

        let totalAvail = chosenTypes.reduce(0) { $0 + availableCount(for: $1) }
        guard totalAvail > 0 else { return }
        let goal = min(targetCount, totalAvail)

        var alloc: [String: Int] = [:]
        var assigned = 0
        for t in chosenTypes {
            let avail = availableCount(for: t)
            let share = max(1, Int(round(Double(goal) * Double(avail) / Double(totalAvail))))
            let clamped = min(avail, share)
            alloc[t] = clamped
            assigned += clamped
        }
        // 微调使总题数精确贴近 goal
        while assigned > goal {
            guard let t = chosenTypes.max(by: { (alloc[$0] ?? 0) < (alloc[$1] ?? 0) }), (alloc[t] ?? 0) > 1 else { break }
            alloc[t] = (alloc[t] ?? 1) - 1
            assigned -= 1
        }
        while assigned < goal {
            guard let t = chosenTypes.first(where: { (alloc[$0] ?? 0) < availableCount(for: $0) }) else { break }
            alloc[t] = (alloc[t] ?? 0) + 1
            assigned += 1
        }
        for t in allTypeOrder {
            typeCounts[t] = alloc[t] ?? 0
        }
    }

    private func startExam() {
        var drawn: [Question] = []
        var cfg: [String: Int] = [:]
        for t in availableTypes {
            guard enabledTypes.contains(t) else { continue }
            let want = min(typeCounts[t] ?? 0, availableCount(for: t))
            guard want > 0 else { continue }
            let picked = poolQuestions.filter { $0.type == t }.shuffled().prefix(want)
            drawn.append(contentsOf: picked)
            cfg[t] = picked.count
        }
        guard !drawn.isEmpty else { return }

        examQuestions = drawn
        examQuestionScores = computeBalancedScores(for: drawn)
        pendingTypeConfig = cfg
        currentIdx = 0
        singleAnswers = [:]
        multiAnswers = [:]
        textAnswers = [:]
        examStartedAt = Date()
        elapsedSeconds = 0
        showAnswerSheet = false
        phase = .taking
    }

    private func isQuestionAnswered(_ q: Question) -> Bool {
        if q.type == "单选题" || q.type == "判断题" {
            return !(singleAnswers[q.id] ?? "").isEmpty
        } else if q.type == "多选题" {
            return !(multiAnswers[q.id] ?? []).isEmpty
        } else {
            return !(textAnswers[q.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    private func countAnsweredQuestions() -> Int {
        examQuestions.filter { isQuestionAnswered($0) }.count
    }

    private func normalizeFillAnswer(_ s: String) -> String {
        s.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "　", with: "")
    }

    private func finishExamNow() {
        let now = Date()
        pendingFinishDate = now
        var results: [ExamAnswerRecord] = []
        var needsManualCheck = false

        for q in examQuestions {
            let maxPts = examQuestionScores[q.id] ?? typePoints[q.type] ?? defaultScores[q.type] ?? 2.0
            let userAns: String
            let isRight: Bool

            if q.type == "单选题" || q.type == "判断题" {
                userAns = singleAnswers[q.id] ?? ""
                isRight = !userAns.isEmpty && userAns == q.answer
            } else if q.type == "多选题" {
                userAns = (multiAnswers[q.id] ?? []).sorted().joined()
                isRight = !userAns.isEmpty && userAns == q.answer
            } else if q.type == "填空题" {
                userAns = (textAnswers[q.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                isRight = !userAns.isEmpty && normalizeFillAnswer(userAns) == normalizeFillAnswer(q.answer)
                if !isRight && !userAns.isEmpty { needsManualCheck = true }
            } else {
                userAns = (textAnswers[q.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                isRight = false
                needsManualCheck = true
            }

            results.append(ExamAnswerRecord(
                questionId: q.id,
                questionType: q.type,
                chapterId: q.chapterId,
                chapterLabel: q.chapterLabel,
                knowledgePoint: q.knowledgePoint,
                stem: q.stem,
                options: q.options,
                correctAnswer: q.answer,
                userAnswer: userAns,
                explanation: q.explanation,
                isCorrect: isRight,
                scoreEarned: isRight ? maxPts : 0.0,
                maxScore: maxPts
            ))
        }

        pendingAnswers = results
        if needsManualCheck {
            phase = .gradingSubjective
        } else {
            finalizeGradedExam()
        }
    }

    private func finalizeGradedExam() {
        let totalPts = pendingAnswers.reduce(0.0) { $0 + $1.maxScore }
        let earnedPts = pendingAnswers.reduce(0.0) { $0 + $1.scoreEarned }
        let pct = totalPts > 0 ? (earnedPts / totalPts * 100.0) : 0.0
        let rightCnt = pendingAnswers.filter(\.isCorrect).count
        let wrongCnt = pendingAnswers.count - rightCnt
        let dur = max(1, Int(pendingFinishDate.timeIntervalSince(examStartedAt)))

        let record = ExamSessionRecord(
            id: UUID().uuidString,
            bankId: store.activeBankId,
            bankName: store.activeBank.name,
            startedAt: examStartedAt.timeIntervalSince1970,
            finishedAt: pendingFinishDate.timeIntervalSince1970,
            durationSeconds: dur,
            totalScore: totalPts,
            earnedScore: earnedPts,
            percentage: pct,
            correctCount: rightCnt,
            wrongCount: wrongCnt,
            totalCount: pendingAnswers.count,
            typeConfig: pendingTypeConfig,
            answers: pendingAnswers,
            aiWeaknessAnalysis: nil
        )

        // 可选：把考试中答错的题记入刷题历史与错题本
        if recordWrongsToBook {
            let qById = Dictionary(uniqueKeysWithValues: examQuestions.map { ($0.id, $0) })
            for ans in pendingAnswers {
                if let q = qById[ans.questionId], (!ans.userAnswer.isEmpty || !ans.isCorrect) {
                    store.recordAttempt(question: q, isRight: ans.isCorrect, chosen: ans.userAnswer.isEmpty ? "未作答" : ans.userAnswer)
                }
            }
        }

        store.saveExamRecord(record)
        phase = .result(record)
    }
}

// MARK: - 2. 考试成绩单、薄弱点分析与逐题复盘（复盘时完整显示解析）

struct ExamResultReviewView: View {
    @EnvironmentObject var store: ExamStore
    @State var record: ExamSessionRecord
    var isPostExam: Bool = false
    var onRetake: (() -> Void)? = nil
    var onGoHistory: (() -> Void)? = nil
    var onBack: (() -> Void)? = nil

    @State private var reviewFilter: String = "全部" // 全部 / 错题 / 对题
    @State private var isGeneratingAi: Bool = false
    @State private var aiStreamText: String = ""
    @State private var aiError: String = ""

    @Environment(\.colorScheme) private var colorScheme
    private var palette: SurfacePalette { SurfacePalette.forMode(store.themeMode, systemScheme: colorScheme) }

    private struct ChapterWeakStat: Identifiable {
        let id: String
        let label: String
        let correct: Int
        let total: Int
        let lostScore: Double
        var accuracy: Double { total > 0 ? Double(correct) / Double(total) * 100.0 : 0 }
    }

    private var chapterStats: [ChapterWeakStat] {
        let grouped = Dictionary(grouping: record.answers, by: { $0.chapterLabel.isEmpty ? "综合章节" : $0.chapterLabel })
        return grouped.map { label, items in
            let right = items.filter(\.isCorrect).count
            let lost = items.reduce(0.0) { $0 + max(0, $1.maxScore - $1.scoreEarned) }
            return ChapterWeakStat(id: label, label: label, correct: right, total: items.count, lostScore: lost)
        }
        .sorted { $0.accuracy < $1.accuracy || ($0.accuracy == $1.accuracy && $0.lostScore > $1.lostScore) }
    }

    private var typeStats: [(type: String, correct: Int, total: Int, acc: Double)] {
        let grouped = Dictionary(grouping: record.answers, by: \.questionType)
        return grouped.map { t, items in
            let right = items.filter(\.isCorrect).count
            let acc = items.isEmpty ? 0 : Double(right) / Double(items.count) * 100.0
            return (t, right, items.count, acc)
        }.sorted { $0.acc < $1.acc }
    }

    private var topWeakKnowledgePoints: [(kp: String, wrongs: Int)] {
        let wrongItems = record.answers.filter { !$0.isCorrect }
        let grouped = Dictionary(grouping: wrongItems, by: { $0.knowledgePoint.isEmpty ? $0.chapterLabel : $0.knowledgePoint })
        return grouped.map { (kp: $0.key, wrongs: $0.value.count) }
            .sorted { $0.wrongs > $1.wrongs }
            .prefix(8)
            .map { $0 }
    }

    private var filteredReviewAnswers: [(offset: Int, element: ExamAnswerRecord)] {
        Array(record.answers.enumerated()).filter { _, item in
            switch reviewFilter {
            case "错题": return !item.isCorrect
            case "对题": return item.isCorrect
            default: return true
            }
        }
    }

    private var gradeBadge: (title: String, color: Color) {
        switch record.percentage {
        case 90...: return ("优秀", .green)
        case 75..<90: return ("良好", .blue)
        case 60..<75: return ("及格", .orange)
        default: return ("需加强", .red)
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                // 顶部返回 / 操作行
                HStack {
                    if let onBack {
                        Button {
                            onBack()
                        } label: {
                            Label("返回考试记录", systemImage: "chevron.left")
                        }
                        .buttonStyle(.bordered)
                    }
                    Spacer()
                    if let onGoHistory {
                        Button {
                            onGoHistory()
                        } label: {
                            Label("查看分数折线图", systemImage: "chart.xyaxis.line")
                        }
                        .buttonStyle(.bordered)
                    }
                    if let onRetake {
                        Button {
                            onRetake()
                        } label: {
                            Label("再考一次", systemImage: "arrow.clockwise")
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }

                // 1. 成绩总览卡
                HStack(spacing: 24) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 10) {
                            Text(String(format: "%.1f", record.earnedScore))
                                .font(.system(size: 44, weight: .bold, design: .rounded).monospacedDigit())
                                .foregroundStyle(gradeBadge.color)
                            Text("/ \(formatScore(record.totalScore)) 分")
                                .font(.title3)
                                .foregroundStyle(palette.textSecondary)
                            Text(gradeBadge.title)
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(Capsule().fill(gradeBadge.color))
                        }
                        Text("\(record.bankName) · 交卷时间 \(formatTimestamp(record.finishedAt))")
                            .font(.caption)
                            .foregroundStyle(palette.textSecondary)
                    }

                    Spacer()

                    HStack(spacing: 22) {
                        metricColumn("得分率", String(format: "%.1f%%", record.percentage), gradeBadge.color)
                        metricColumn("答对", "\(record.correctCount) 题", .green)
                        metricColumn("答错", "\(record.wrongCount) 题", record.wrongCount > 0 ? .red : .secondary)
                        metricColumn("用时", formatDuration(record.durationSeconds), palette.textPrimary)
                    }
                }
                .padding(22)
                .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(palette.cardFill))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(palette.cardBorder, lineWidth: 1))

                // 2. 薄弱点分析板块
                GroupBox("本次考试薄弱点分析") {
                    VStack(alignment: .leading, spacing: 16) {
                        // 章节正确率与失分排行
                        VStack(alignment: .leading, spacing: 8) {
                            Text("章节正确率排行（薄弱优先）")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(palette.textPrimary)
                            ForEach(chapterStats) { st in
                                let barColor: Color = st.accuracy < 60 ? .red : (st.accuracy < 80 ? .orange : .green)
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack {
                                        Text(st.label)
                                            .font(.callout.weight(.medium))
                                        Spacer()
                                        Text("\(st.correct)/\(st.total) 题（\(Int(round(st.accuracy)))%）" + (st.lostScore > 0 ? " · 失 \(formatScore(st.lostScore)) 分" : ""))
                                            .font(.caption.monospacedDigit())
                                            .foregroundStyle(barColor)
                                    }
                                    ProgressView(value: st.accuracy, total: 100)
                                        .tint(barColor)
                                }
                            }
                        }

                        Divider()

                        // 题型正确率
                        VStack(alignment: .leading, spacing: 8) {
                            Text("各题型表现")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(palette.textPrimary)
                            HStack(spacing: 10) {
                                ForEach(typeStats, id: \.type) { ts in
                                    let c: Color = ts.acc < 60 ? .red : (ts.acc < 80 ? .orange : .green)
                                    VStack(spacing: 3) {
                                        Text(ts.type).font(.caption.weight(.semibold))
                                        Text("\(ts.correct)/\(ts.total)").font(.callout.weight(.bold).monospacedDigit()).foregroundStyle(c)
                                        Text("\(Int(round(ts.acc)))%").font(.caption2).foregroundStyle(palette.textSecondary)
                                    }
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 8)
                                    .background(RoundedRectangle(cornerRadius: 10).fill(palette.canvas))
                                }
                            }
                        }

                        // 高频失分知识点
                        if !topWeakKnowledgePoints.isEmpty {
                            Divider()
                            VStack(alignment: .leading, spacing: 8) {
                                Text("本场高频失分知识点")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(palette.textPrimary)
                                LazyVGrid(columns: [GridItem(.adaptive(minimum: 180), spacing: 8)], alignment: .leading, spacing: 8) {
                                    ForEach(topWeakKnowledgePoints, id: \.kp) { item in
                                        HStack {
                                            Text(item.kp)
                                                .font(.caption)
                                                .lineLimit(1)
                                            Spacer()
                                            Text("错 \(item.wrongs) 题")
                                                .font(.caption2.weight(.bold))
                                                .foregroundStyle(.red)
                                        }
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 6)
                                        .background(RoundedRectangle(cornerRadius: 8).fill(palette.wrongFill.opacity(0.6)))
                                    }
                                }
                            }
                        }

                        // AI 考后深度薄弱点复盘（可选）
                        Divider()
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Label("AI 考后薄弱点深度诊断", systemImage: "wand.and.stars")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(Color.accentColor)
                                Spacer()
                                Button {
                                    runExamAiAnalysis()
                                } label: {
                                    if isGeneratingAi {
                                        ProgressView().controlSize(.small)
                                    } else {
                                        Text((record.aiWeaknessAnalysis ?? "").isEmpty ? "生成 AI 诊断建议" : "重新生成")
                                    }
                                }
                                .buttonStyle(.bordered)
                                .disabled(isGeneratingAi || !store.hasValidApiKey)
                            }
                            if !aiError.isEmpty {
                                Text(aiError).font(.caption).foregroundStyle(.red)
                            }
                            let displayAi = isGeneratingAi ? aiStreamText : (record.aiWeaknessAnalysis ?? "")
                            if !displayAi.isEmpty {
                                Text(displayAi)
                                    .font(.callout)
                                    .foregroundStyle(palette.textPrimary)
                                    .textSelection(.enabled)
                                    .padding(12)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(RoundedRectangle(cornerRadius: 10).fill(palette.canvas))
                            } else if !store.hasValidApiKey {
                                Text("在「设置」中配置 AI API Key 后，可针对本场错题生成专属提分方案。")
                                    .font(.caption)
                                    .foregroundStyle(palette.textSecondary)
                            }
                        }
                    }
                    .padding(10)
                }

                // 3. 逐题复盘（此时完整展示答案与解析！）
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Text("试卷复盘（含完整答案与解析）")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(palette.textPrimary)
                        Spacer()
                        Picker("", selection: $reviewFilter) {
                            Text("全部（\(record.totalCount)）").tag("全部")
                            Text("只看错题（\(record.wrongCount)）").tag("错题")
                            Text("只看对题（\(record.correctCount)）").tag("对题")
                        }
                        .pickerStyle(.segmented)
                        .frame(minWidth: 300, maxWidth: 360)
                    }

                    ForEach(filteredReviewAnswers, id: \.offset) { idx, ans in
                        reviewCard(index: idx, ans: ans)
                    }
                }
            }
            .frame(maxWidth: 880)
            .frame(maxWidth: .infinity)
            .padding(28)
        }
        .background(palette.canvas)
        .navigationTitle(isPostExam ? "考试成绩与复盘" : "历史试卷复盘")
    }

    private func metricColumn(_ title: String, _ value: String, _ color: Color) -> some View {
        VStack(spacing: 3) {
            Text(title).font(.caption).foregroundStyle(palette.textSecondary)
            Text(value).font(.headline.monospacedDigit()).foregroundStyle(color)
        }
    }

    private func reviewCard(index: Int, ans: ExamAnswerRecord) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("第 \(index + 1) 题 · \(ans.chapterLabel) · \(ans.questionType)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(palette.textSecondary)
                if !ans.knowledgePoint.isEmpty {
                    Text("· \(ans.knowledgePoint)")
                        .font(.caption)
                        .foregroundStyle(palette.textSecondary)
                }
                Spacer()
                Text(ans.isCorrect ? "正确 +\(formatScore(ans.scoreEarned))分" : "错误 \(formatScore(ans.scoreEarned))/\(formatScore(ans.maxScore))分")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(ans.isCorrect ? .green : .red)
                Button {
                    store.toggleFavorite(ans.questionId)
                } label: {
                    Image(systemName: store.favorites.contains(ans.questionId) ? "star.fill" : "star")
                        .foregroundStyle(store.favorites.contains(ans.questionId) ? Color.orange : palette.textSecondary)
                }
                .buttonStyle(.plain)
            }

            MathTextView(rawText: ans.stem, fontSize: 16, weight: .semibold, color: palette.textPrimary, lineSpacing: 4, selectable: true)

            if !ans.options.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(ans.options) { opt in
                        let isRightOpt = ans.questionType == "多选题" ? ans.correctAnswer.contains(opt.key) : opt.key == ans.correctAnswer
                        let isUserWrong = !isRightOpt && (ans.questionType == "多选题" ? ans.userAnswer.contains(opt.key) : opt.key == ans.userAnswer)
                        HStack(spacing: 8) {
                            MathTextView(
                                rawText: ans.questionType == "判断题" ? opt.text : "\(opt.key). \(opt.text)",
                                fontSize: 14,
                                weight: isRightOpt ? .semibold : .regular,
                                color: isRightOpt ? .green : (isUserWrong ? .red : palette.textSecondary),
                                lineSpacing: 3,
                                selectable: false
                            )
                            Spacer()
                            if isRightOpt {
                                Text("正确答案").font(.caption2.weight(.bold)).foregroundStyle(.green)
                            } else if isUserWrong {
                                Text("你的选择").font(.caption2.weight(.bold)).foregroundStyle(.red)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(
                            RoundedRectangle(cornerRadius: 8)
                                .fill(isRightOpt ? palette.correctFill : (isUserWrong ? palette.wrongFill : Color.clear))
                        )
                    }
                }
            }

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 16) {
                    Text("你的作答：\(ans.userAnswer.isEmpty ? "未作答" : ans.userAnswer)")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(ans.isCorrect ? .green : .red)
                    Text("标准答案：\(ans.correctAnswer)")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                }
                MathTextView(
                    rawText: "解析：\(ans.explanation)",
                    fontSize: 14,
                    weight: .regular,
                    color: palette.textSecondary,
                    lineSpacing: 4,
                    selectable: true
                )
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10).fill(palette.cardHover))
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(palette.cardFill))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(ans.isCorrect ? palette.cardBorder : palette.wrongBorder.opacity(0.6), lineWidth: 1)
        )
    }

    private func runExamAiAnalysis() {
        guard store.hasValidApiKey, !isGeneratingAi else { return }
        isGeneratingAi = true
        aiStreamText = ""
        aiError = ""

        let wrongs = record.answers.filter { !$0.isCorrect }
        let chSummary = chapterStats.map { "- \($0.label)：\($0.correct)/\($0.total)（\(Int(round($0.accuracy)))%，失\(formatScore($0.lostScore))分）" }.joined(separator: "\n")
        let wrongSample = wrongs.prefix(15).enumerated().map { idx, a in
            "\(idx + 1). [\(a.chapterLabel)|\(a.knowledgePoint)] \(a.stem.prefix(64)) -> 你的答案：\(a.userAnswer.isEmpty ? "未答" : a.userAnswer)，正确答案：\(a.correctAnswer)"
        }.joined(separator: "\n")

        let prompt = """
        科目：《\(record.bankName)》
        成绩：\(formatScore(record.earnedScore)) / \(formatScore(record.totalScore)) 分（得分率 \(String(format: "%.1f%%", record.percentage))，对 \(record.correctCount) 题 / 错 \(record.wrongCount) 题，用时 \(formatDuration(record.durationSeconds))）

        【各章节得分率】
        \(chSummary)

        【本场错题样本】
        \(wrongSample.isEmpty ? "本场全对！" : wrongSample)

        请用简洁清晰的中文输出：1）本场考试核心薄弱点定位；2）高频易错概念辨析；3）接下来 3 条高性价比复习行动建议。
        """

        let url = store.apiUrl
        let key = store.apiKey
        let model = store.apiModel
        let sys = "你是高效的考试复盘与提分教练，善于根据真实模拟考成绩与错题快速定位知识盲区并给出可执行建议。"

        Task {
            do {
                let final = try await AiService.stream(
                    urlString: url, apiKey: key, model: model,
                    systemPrompt: sys, userPrompt: prompt,
                    maxTokens: 900
                ) { chunk in
                    Task { @MainActor in
                        aiStreamText += chunk
                    }
                }
                await MainActor.run {
                    let resultText = final.isEmpty ? aiStreamText : final
                    record.aiWeaknessAnalysis = resultText
                    store.updateExamAiAnalysis(recordId: record.id, bankId: record.bankId, analysis: resultText)
                    isGeneratingAi = false
                }
            } catch {
                await MainActor.run {
                    aiError = "AI 诊断失败：\(error.localizedDescription)"
                    isGeneratingAi = false
                }
            }
        }
    }

    private func formatScore(_ v: Double) -> String {
        v.truncatingRemainder(dividingBy: 1) == 0 ? "\(Int(v))" : String(format: "%.1f", v)
    }

    private func formatDuration(_ secs: Int) -> String {
        let m = secs / 60
        let s = secs % 60
        return m > 0 ? "\(m)分\(s)秒" : "\(s)秒"
    }

    private func formatTimestamp(_ ts: TimeInterval) -> String {
        let df = DateFormatter()
        df.dateFormat = "MM-dd HH:mm"
        return df.string(from: Date(timeIntervalSince1970: ts))
    }
}

// MARK: - 3. 考试记录与分数趋势折线图页面

struct ExamHistoryView: View {
    @EnvironmentObject var store: ExamStore
    let onGoExam: () -> Void

    @State private var selectedRecordForReview: ExamSessionRecord? = nil
    @State private var highlightedRecordId: String? = nil
    @State private var pendingDeleteId: String? = nil

    @Environment(\.colorScheme) private var colorScheme
    private var palette: SurfacePalette { SurfacePalette.forMode(store.themeMode, systemScheme: colorScheme) }

    private var chronologicalRecords: [ExamSessionRecord] {
        store.examRecords.sorted { $0.finishedAt < $1.finishedAt }
    }

    private var newestFirstRecords: [ExamSessionRecord] {
        chronologicalRecords.reversed()
    }

    private var avgPct: Double {
        guard !chronologicalRecords.isEmpty else { return 0 }
        return chronologicalRecords.reduce(0.0) { $0 + $1.percentage } / Double(chronologicalRecords.count)
    }

    private var bestPct: Double {
        chronologicalRecords.map(\.percentage).max() ?? 0
    }

    private var latestDelta: Double? {
        guard chronologicalRecords.count >= 2 else { return nil }
        return chronologicalRecords.last!.percentage - chronologicalRecords[chronologicalRecords.count - 2].percentage
    }

    private var cumulativeWeakChapters: [(chapter: String, acc: Double, wrong: Int, total: Int)] {
        let allAnswers = chronologicalRecords.flatMap(\.answers)
        let grouped = Dictionary(grouping: allAnswers, by: { $0.chapterLabel.isEmpty ? "综合章节" : $0.chapterLabel })
        return grouped.map { ch, items in
            let right = items.filter(\.isCorrect).count
            let acc = items.isEmpty ? 0 : Double(right) / Double(items.count) * 100.0
            return (ch, acc, items.count - right, items.count)
        }
        .sorted { $0.acc < $1.acc }
        .prefix(5)
        .map { $0 }
    }

    var body: some View {
        if let reviewing = selectedRecordForReview {
            ExamResultReviewView(
                record: reviewing,
                isPostExam: false,
                onBack: { selectedRecordForReview = nil }
            )
        } else {
            historyOverview
        }
    }

    private var historyOverview: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("考试记录与成绩趋势")
                            .font(.title2.weight(.semibold))
                            .foregroundStyle(palette.textPrimary)
                        Text("当前科目：《\(store.activeBank.name)》 · 历次模拟考分数折线图与薄弱点复盘")
                            .font(.caption)
                            .foregroundStyle(palette.textSecondary)
                    }
                    Spacer()
                    Button {
                        onGoExam()
                    } label: {
                        Label("开始新考试", systemImage: "plus.circle.fill")
                    }
                    .buttonStyle(.borderedProminent)
                }

                if chronologicalRecords.isEmpty {
                    ContentUnavailableView {
                        Label("还没有考试记录", systemImage: "chart.xyaxis.line")
                    } description: {
                        Text("完成一次模拟考试后，这里将自动绘制你的分数变化折线图，并支持随时打开任意历史试卷复盘解析。")
                    } actions: {
                        Button("立即开始模拟考试") { onGoExam() }
                            .buttonStyle(.borderedProminent)
                    }
                    .padding(.top, 70)
                } else {
                    // KPI 卡片行
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 155), spacing: 14)], spacing: 14) {
                        kpiCard("累计考试", "\(chronologicalRecords.count) 次", Color.accentColor)
                        kpiCard("平均得分率", String(format: "%.1f%%", avgPct), avgPct >= 75 ? .green : (avgPct >= 60 ? .orange : .red))
                        kpiCard("最高得分率", String(format: "%.1f%%", bestPct), .green)
                        if let d = latestDelta {
                            kpiCard("最近较上次", String(format: "%+.1f%%", d), d >= 0 ? .green : .red)
                        } else {
                            kpiCard("最近得分率", String(format: "%.1f%%", chronologicalRecords.last?.percentage ?? 0), .blue)
                        }
                    }

                    // 考试分数折线图
                    GroupBox("考试分数折线图（得分率 %）") {
                        VStack(alignment: .leading, spacing: 12) {
                            ExamScoreLineChartView(
                                records: chronologicalRecords,
                                highlightedId: $highlightedRecordId,
                                palette: palette
                            )
                            .frame(height: 240)

                            if let selId = highlightedRecordId,
                               let sel = chronologicalRecords.first(where: { $0.id == selId }) {
                                HStack {
                                    Text("选中场次：\(formatDate(sel.finishedAt)) · \(formatScore(sel.earnedScore))/\(formatScore(sel.totalScore)) 分（\(String(format: "%.1f%%", sel.percentage))）· 对 \(sel.correctCount) / 错 \(sel.wrongCount)")
                                        .font(.caption)
                                        .foregroundStyle(palette.textSecondary)
                                    Spacer()
                                    Button("打开该次复盘") {
                                        selectedRecordForReview = sel
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                }
                            } else {
                                Text("点击折线上的任意节点可查看场次详情，或点击下方历史记录直接进入逐题复盘。")
                                    .font(.caption2)
                                    .foregroundStyle(palette.textSecondary)
                            }
                        }
                        .padding(10)
                    }

                    // 跨次考试累计薄弱章节
                    if !cumulativeWeakChapters.isEmpty {
                        GroupBox("历次考试累计薄弱章节 Top") {
                            VStack(spacing: 10) {
                                ForEach(cumulativeWeakChapters, id: \.chapter) { item in
                                    let c: Color = item.acc < 60 ? .red : (item.acc < 80 ? .orange : .green)
                                    VStack(alignment: .leading, spacing: 4) {
                                        HStack {
                                            Text(item.chapter).font(.callout.weight(.medium))
                                            Spacer()
                                            Text("正确率 \(Int(round(item.acc)))% · 累计错 \(item.wrong)/\(item.total) 题")
                                                .font(.caption.monospacedDigit())
                                                .foregroundStyle(c)
                                        }
                                        ProgressView(value: item.acc, total: 100).tint(c)
                                    }
                                }
                            }
                            .padding(10)
                        }
                    }

                    // 历次考试列表
                    GroupBox("历次考试记录（点击查看成绩与复盘）") {
                        VStack(spacing: 10) {
                            ForEach(Array(newestFirstRecords.enumerated()), id: \.element.id) { idx, rec in
                                let examNumber = newestFirstRecords.count - idx
                                let color: Color = rec.percentage >= 85 ? .green : (rec.percentage >= 60 ? .blue : .red)
                                let typeSummary = rec.typeConfig.sorted(by: { $0.key < $1.key }).map { "\($0.key)\($0.value)" }.joined(separator: " · ")

                                HStack(spacing: 14) {
                                    VStack(spacing: 2) {
                                        Text(String(format: "%.0f%%", rec.percentage))
                                            .font(.title3.weight(.bold).monospacedDigit())
                                            .foregroundStyle(color)
                                        Text("\(formatScore(rec.earnedScore))/\(formatScore(rec.totalScore))")
                                            .font(.caption2.monospacedDigit())
                                            .foregroundStyle(palette.textSecondary)
                                    }
                                    .frame(width: 68)

                                    VStack(alignment: .leading, spacing: 4) {
                                        HStack(spacing: 8) {
                                            Text("第 \(examNumber) 次模拟考")
                                                .font(.callout.weight(.semibold))
                                                .foregroundStyle(palette.textPrimary)
                                            Text(formatDate(rec.finishedAt))
                                                .font(.caption)
                                                .foregroundStyle(palette.textSecondary)
                                        }
                                        Text("共 \(rec.totalCount) 题 · 对 \(rec.correctCount) 错 \(rec.wrongCount) · 用时 \(formatDuration(rec.durationSeconds))" + (typeSummary.isEmpty ? "" : " · \(typeSummary)"))
                                            .font(.caption)
                                            .foregroundStyle(palette.textSecondary)
                                            .lineLimit(1)
                                    }

                                    Spacer()

                                    Button("复盘解析") {
                                        selectedRecordForReview = rec
                                    }
                                    .buttonStyle(.bordered)

                                    Button(role: .destructive) {
                                        pendingDeleteId = rec.id
                                    } label: {
                                        Image(systemName: "trash")
                                    }
                                    .buttonStyle(.borderless)
                                }
                                .padding(12)
                                .background(RoundedRectangle(cornerRadius: 11).fill(palette.canvas.opacity(0.7)))
                                .contentShape(Rectangle())
                                .onTapGesture { selectedRecordForReview = rec }
                            }
                        }
                        .padding(8)
                    }
                }
            }
            .frame(maxWidth: 880)
            .frame(maxWidth: .infinity)
            .padding(28)
        }
        .background(palette.canvas)
        .navigationTitle("考试记录")
        .alert("删除这条考试记录？", isPresented: Binding(
            get: { pendingDeleteId != nil },
            set: { if !$0 { pendingDeleteId = nil } }
        )) {
            Button("取消", role: .cancel) { pendingDeleteId = nil }
            Button("删除", role: .destructive) {
                if let id = pendingDeleteId {
                    store.deleteExamRecord(id: id)
                    if highlightedRecordId == id { highlightedRecordId = nil }
                }
                pendingDeleteId = nil
            }
        } message: {
            Text("删除后该次成绩与试卷复盘记录将移除，不会影响题库本身。")
        }
    }

    private func kpiCard(_ title: String, _ value: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption).foregroundStyle(palette.textSecondary)
            Text(value).font(.title2.weight(.bold).monospacedDigit()).foregroundStyle(color)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(palette.cardFill))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(palette.cardBorder, lineWidth: 1))
    }

    private func formatScore(_ v: Double) -> String {
        v.truncatingRemainder(dividingBy: 1) == 0 ? "\(Int(v))" : String(format: "%.1f", v)
    }

    private func formatDuration(_ secs: Int) -> String {
        let m = secs / 60
        let s = secs % 60
        return m > 0 ? "\(m)分\(s)秒" : "\(s)秒"
    }

    private func formatDate(_ ts: TimeInterval) -> String {
        let df = DateFormatter()
        df.dateFormat = "MM-dd HH:mm"
        return df.string(from: Date(timeIntervalSince1970: ts))
    }
}

// MARK: - 4. 原生 SwiftUI 考试分数折线图（Canvas + 可点击节点 + 60% 及格参考线）

private struct ExamScoreLineChartView: View {
    let records: [ExamSessionRecord]
    @Binding var highlightedId: String?
    let palette: SurfacePalette

    private let yTicks: [Double] = [0, 25, 50, 75, 100]

    var body: some View {
        GeometryReader { geo in
            let leftPad: CGFloat = 42
            let rightPad: CGFloat = 22
            let topPad: CGFloat = 24
            let bottomPad: CGFloat = 30
            let plotW = max(10, geo.size.width - leftPad - rightPad)
            let plotH = max(10, geo.size.height - topPad - bottomPad)

            let points: [(record: ExamSessionRecord, pt: CGPoint)] = records.enumerated().map { idx, rec in
                let xRatio: CGFloat = records.count == 1 ? 0.5 : CGFloat(idx) / CGFloat(records.count - 1)
                let yRatio = CGFloat(min(100, max(0, rec.percentage)) / 100.0)
                return (rec, CGPoint(x: leftPad + xRatio * plotW, y: topPad + (1.0 - yRatio) * plotH))
            }

            ZStack(alignment: .topLeading) {
                Canvas { ctx, _ in
                    // 1. 水平参考网格线（0 / 25 / 50 / 75 / 100）
                    for tick in yTicks {
                        let y = topPad + CGFloat(1.0 - tick / 100.0) * plotH
                        var line = Path()
                        line.move(to: CGPoint(x: leftPad, y: y))
                        line.addLine(to: CGPoint(x: leftPad + plotW, y: y))
                        ctx.stroke(
                            line,
                            with: .color(palette.textSecondary.opacity(0.18)),
                            style: StrokeStyle(lineWidth: 1, dash: [4, 4])
                        )
                    }

                    // 2. 60% 及格虚线
                    let passY = topPad + CGFloat(1.0 - 0.60) * plotH
                    var passLine = Path()
                    passLine.move(to: CGPoint(x: leftPad, y: passY))
                    passLine.addLine(to: CGPoint(x: leftPad + plotW, y: passY))
                    ctx.stroke(
                        passLine,
                        with: .color(Color.orange.opacity(0.55)),
                        style: StrokeStyle(lineWidth: 1.2, dash: [5, 4])
                    )

                    guard !points.isEmpty else { return }

                    // 3. 折线下方柔和渐变面积
                    if points.count >= 2 {
                        var area = Path()
                        area.move(to: CGPoint(x: points.first!.pt.x, y: topPad + plotH))
                        for p in points { area.addLine(to: p.pt) }
                        area.addLine(to: CGPoint(x: points.last!.pt.x, y: topPad + plotH))
                        area.closeSubpath()
                        ctx.fill(
                            area,
                            with: .linearGradient(
                                Gradient(colors: [Color.accentColor.opacity(0.26), Color.accentColor.opacity(0.02)]),
                                startPoint: CGPoint(x: 0, y: topPad),
                                endPoint: CGPoint(x: 0, y: topPad + plotH)
                            )
                        )

                        // 4. 分数折线本体
                        var strokePath = Path()
                        strokePath.move(to: points[0].pt)
                        for p in points.dropFirst() { strokePath.addLine(to: p.pt) }
                        ctx.stroke(
                            strokePath,
                            with: .color(Color.accentColor),
                            style: StrokeStyle(lineWidth: 2.6, lineCap: .round, lineJoin: .round)
                        )
                    }
                }

                // Y 轴刻度标签
                ForEach(yTicks, id: \.self) { tick in
                    let y = topPad + CGFloat(1.0 - tick / 100.0) * plotH
                    Text("\(Int(tick))%")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(palette.textSecondary)
                        .frame(width: 36, alignment: .trailing)
                        .position(x: 18, y: y)
                }

                // 及格线标签
                Text("及格线")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(Color.orange.opacity(0.85))
                    .position(x: leftPad + plotW - 18, y: topPad + CGFloat(1.0 - 0.60) * plotH - 8)

                // 可点击数据节点 + 分数标签 + X 轴日期
                ForEach(Array(points.enumerated()), id: \.element.record.id) { idx, item in
                    let isSel = (highlightedId == item.record.id)
                    let dotColor: Color = item.record.percentage >= 60 ? Color.accentColor : Color.red

                    Button {
                        highlightedId = item.record.id
                    } label: {
                        ZStack {
                            Circle()
                                .fill(isSel ? dotColor : palette.cardFill)
                                .frame(width: isSel ? 13 : 10, height: isSel ? 13 : 10)
                            Circle()
                                .strokeBorder(dotColor, lineWidth: 2.5)
                                .frame(width: isSel ? 13 : 10, height: isSel ? 13 : 10)
                        }
                    }
                    .buttonStyle(.plain)
                    .position(item.pt)

                    // 分数数字标签（节点较多时隔点显示，选中必显）
                    if points.count <= 12 || isSel || idx == 0 || idx == points.count - 1 {
                        Text("\(Int(round(item.record.percentage)))")
                            .font(.system(size: 10.5, weight: isSel ? .bold : .semibold).monospacedDigit())
                            .foregroundStyle(isSel ? dotColor : palette.textPrimary)
                            .position(x: item.pt.x, y: max(10, item.pt.y - 14))
                    }

                    // X 轴第 N 次 / 日期标签
                    if points.count <= 8 || idx == 0 || idx == points.count - 1 || idx % max(1, points.count / 6) == 0 {
                        Text(shortDate(item.record.finishedAt))
                            .font(.system(size: 10).monospacedDigit())
                            .foregroundStyle(palette.textSecondary)
                            .position(x: item.pt.x, y: topPad + plotH + 15)
                    }
                }
            }
        }
    }

    private func shortDate(_ ts: TimeInterval) -> String {
        let df = DateFormatter()
        df.dateFormat = "MM/dd"
        return df.string(from: Date(timeIntervalSince1970: ts))
    }
}
