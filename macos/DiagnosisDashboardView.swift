import SwiftUI

// MARK: - Streaming Skill Protocol Parser

struct ParsedDiagnosisReport {
    struct PieSlice: Identifiable {
        let id = UUID()
        let name: String
        let percent: Double
        let detail: String
    }

    struct ChapterRisk: Identifiable {
        let id = UUID()
        let chapter: String
        let level: String // 高危 / 中危 / 低危
        let detail: String
    }

    struct ConfusionPair: Identifiable {
        let id = UUID()
        let left: String
        let right: String
        let tip: String
    }

    struct ActionStep: Identifiable {
        let id = UUID()
        let priority: String // P0 / P1 / P2
        let title: String
        let detail: String
    }

    var summaryLine: String = ""
    var ratingBadge: String = ""
    var pieSlices: [PieSlice] = []
    var chapterRisks: [ChapterRisk] = []
    var confusions: [ConfusionPair] = []
    var actions: [ActionStep] = []

    var hasStructuredData: Bool {
        !summaryLine.isEmpty || !pieSlices.isEmpty || !chapterRisks.isEmpty || !confusions.isEmpty || !actions.isEmpty
    }

    static func parse(_ raw: String) -> ParsedDiagnosisReport {
        var report = ParsedDiagnosisReport()
        var currentSection = ""
        let lines = raw.components(separatedBy: .newlines)

        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("```") || line.hasPrefix("---") { continue }

            let upper = line.uppercased()
            if upper.contains("[SUMMARY]") { currentSection = "SUMMARY"; continue }
            if upper.contains("[ERROR_PIE]") { currentSection = "ERROR_PIE"; continue }
            if upper.contains("[CHAPTER_RISK]") { currentSection = "CHAPTER_RISK"; continue }
            if upper.contains("[CONFUSION]") { currentSection = "CONFUSION"; continue }
            if upper.contains("[ACTION_PLAN]") { currentSection = "ACTION_PLAN"; continue }

            // 清理前导列表符号
            var clean = line
            if clean.hasPrefix("- ") || clean.hasPrefix("* ") || clean.hasPrefix("• ") {
                clean = String(clean.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            }

            switch currentSection {
            case "SUMMARY":
                if report.summaryLine.isEmpty {
                    report.summaryLine = clean.replacingOccurrences(of: "一句话总体诊断：", with: "")
                        .replacingOccurrences(of: "总体诊断：", with: "")
                } else if report.ratingBadge.isEmpty {
                    report.ratingBadge = clean.replacingOccurrences(of: "备考阶段评级：", with: "")
                        .replacingOccurrences(of: "备考评级：", with: "")
                }

            case "ERROR_PIE":
                let parts = splitColumns(clean)
                if parts.count >= 2 {
                    let digits = parts[1].filter { $0.isNumber || $0 == "." }
                    if let val = Double(digits), val > 0 {
                        let detail = parts.count >= 3 ? parts[2] : ""
                        report.pieSlices.append(PieSlice(name: parts[0], percent: val, detail: detail))
                    }
                }

            case "CHAPTER_RISK":
                let parts = splitColumns(clean)
                if parts.count >= 3 {
                    report.chapterRisks.append(ChapterRisk(chapter: parts[0], level: parts[1], detail: parts[2]))
                } else if parts.count == 2 {
                    report.chapterRisks.append(ChapterRisk(chapter: parts[0], level: "中危", detail: parts[1]))
                }

            case "CONFUSION":
                let parts = splitColumns(clean)
                if parts.count >= 3 {
                    report.confusions.append(ConfusionPair(left: parts[0], right: parts[1], tip: parts[2]))
                }

            case "ACTION_PLAN":
                let parts = splitColumns(clean)
                if parts.count >= 3 {
                    report.actions.append(ActionStep(priority: parts[0], title: parts[1], detail: parts[2]))
                } else if parts.count == 2 {
                    report.actions.append(ActionStep(priority: "P1", title: parts[0], detail: parts[1]))
                }

            default:
                break
            }
        }
        return report
    }

    private static func splitColumns(_ line: String) -> [String] {
        var s = line
        if s.hasPrefix("|") { s.removeFirst() }
        if s.hasSuffix("|") { s.removeLast() }
        return s
            .replacingOccurrences(of: "｜", with: "|")
            .split(separator: "|", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }
}

// MARK: - Native SwiftUI Donut Pie Chart

private struct DonutPieChartView: View {
    let slices: [ParsedDiagnosisReport.PieSlice]
    let palette: SurfacePalette
    let colors: [Color] = [
        Color(red: 0.35, green: 0.56, blue: 0.98), // Indigo Blue
        Color(red: 0.96, green: 0.58, blue: 0.22), // Warm Amber
        Color(red: 0.22, green: 0.76, blue: 0.62), // Mint Teal
        Color(red: 0.92, green: 0.38, blue: 0.48), // Soft Coral
        Color(red: 0.68, green: 0.46, blue: 0.94)  // Lavender
    ]

    var body: some View {
        let total = max(1.0, slices.reduce(0) { $0 + $1.percent })

        HStack(alignment: .center, spacing: 24) {
            ZStack {
                Canvas { context, size in
                    let center = CGPoint(x: size.width / 2, y: size.height / 2)
                    let outerRadius = min(size.width, size.height) / 2 - 4
                    let lineWidth: CGFloat = 24
                    let radius = outerRadius - lineWidth / 2
                    var startAngle = Angle.degrees(-90)

                    for (idx, slice) in slices.enumerated() {
                        let sweep = Angle.degrees(360.0 * (slice.percent / total))
                        let gap = slices.count > 1 ? Angle.degrees(2.2) : .zero
                        let endAngle = startAngle + sweep - gap
                        if endAngle.degrees > startAngle.degrees {
                            var path = Path()
                            path.addArc(center: center, radius: radius, startAngle: startAngle, endAngle: endAngle, clockwise: false)
                            context.stroke(
                                path,
                                with: .color(colors[idx % colors.count]),
                                style: StrokeStyle(lineWidth: lineWidth, lineCap: .butt)
                            )
                        }
                        startAngle += sweep
                    }
                }
                .frame(width: 156, height: 156)

                VStack(spacing: 2) {
                    Text("错因分布")
                        .font(.caption)
                        .foregroundStyle(palette.textSecondary)
                    Text("\(slices.count) 类")
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(palette.textPrimary)
                }
            }

            VStack(alignment: .leading, spacing: 11) {
                ForEach(Array(slices.enumerated()), id: \.element.id) { idx, slice in
                    let pct = Int(round((slice.percent / total) * 100))
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 8) {
                            Circle()
                                .fill(colors[idx % colors.count])
                                .frame(width: 9, height: 9)
                            Text(slice.name)
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(palette.textPrimary)
                            Spacer()
                            Text("\(pct)%")
                                .font(.system(size: 13.5, weight: .bold).monospacedDigit())
                                .foregroundStyle(colors[idx % colors.count])
                        }
                        if !slice.detail.isEmpty {
                            Text(slice.detail)
                                .font(.caption)
                                .foregroundStyle(palette.textSecondary)
                                .lineLimit(2)
                                .padding(.leading, 17)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - Bento KPI Card (Inspired by Clean Dark Dashboard Style)

private struct BentoKpiCard: View {
    let title: String
    let value: String
    let icon: String
    let accent: Color?
    let palette: SurfacePalette

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            // 右下角柔和图标水印
            Image(systemName: icon)
                .font(.system(size: 46, weight: .light))
                .foregroundStyle((accent ?? palette.textSecondary).opacity(0.11))
                .offset(x: 8, y: 10)

            VStack(alignment: .leading, spacing: 10) {
                Text(title)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(palette.textSecondary)
                    .lineLimit(1)

                Text(value)
                    .font(.system(size: 24, weight: .bold))
                    .foregroundStyle(accent ?? palette.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)

                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
        }
        .frame(height: 104)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(palette.cardFill)
        )
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(palette.cardBorder, lineWidth: 1)
        )
    }
}

// MARK: - Main AI Diagnosis Bento Dashboard View

struct AiDiagnosisView: View {
    @EnvironmentObject var store: ExamStore
    @Environment(\.colorScheme) private var colorScheme
    #if !os(macOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    private var isCompactWidth: Bool { horizontalSizeClass == .compact }
    #else
    private var isCompactWidth: Bool { false }
    #endif
    let onGoSettings: () -> Void

    private var palette: SurfacePalette { SurfacePalette.forMode(store.themeMode, systemScheme: colorScheme) }

    private var parsed: ParsedDiagnosisReport {
        ParsedDiagnosisReport.parse(store.lastAiReport)
    }

    private var masteryRate: String {
        guard !store.allQuestions.isEmpty else { return "—" }
        let ok = max(0, store.allQuestions.count - store.wrongQuestions.count)
        let pct = Double(ok) * 100.0 / Double(store.allQuestions.count)
        return String(format: "%.1f%%", pct)
    }

    private var chapterStats: [(id: String, name: String, wrongs: Int, total: Int, rate: Double)] {
        store.activeChapters.map { ch in
            let qs = store.allQuestions.filter { $0.chapterId == ch.id }
            let wr = qs.filter { store.isWrongOrKey($0) }.count
            let rate = qs.isEmpty ? 0 : Double(wr) / Double(qs.count)
            return (ch.id, ch.label, wr, qs.count, rate)
        }
    }

    private var highestRiskChapter: String {
        chapterStats.max(by: { $0.rate < $1.rate })?.name ?? "—"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                // 顶部标题与操作栏
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text("\(store.activeBank.name) · AI 诊断仪表盘")
                                .font(.title2.weight(.semibold))
                                .foregroundStyle(palette.textPrimary)
                            if store.isAutoDiagnosing {
                                HStack(spacing: 5) {
                                    ProgressView().controlSize(.mini)
                                    Text("流式分析中")
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(Color.accentColor)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 3)
                                .background(Capsule().fill(Color.accentColor.opacity(0.14)))
                            }
                        }
                        Text(store.apiKey.isEmpty
                             ? "尚未配置 API Key，请先前往「设置」填入模型密钥"
                             : "模型：\(store.apiModel)  ·  已接入结构化 Skill 模板\(store.lastAiTime.isEmpty ? "" : "  ·  更新于 \(store.lastAiTime)")")
                            .font(.subheadline)
                            .foregroundStyle(palette.textSecondary)
                    }
                    Spacer()
                    AdaptiveGlassGroup(spacing: 10) {
                        HStack(spacing: 10) {
                            Button("配置 API") { onGoSettings() }
                                .adaptiveGlassButton(prominent: false)
                            Button {
                                runDiagnosis()
                            } label: {
                                Label(store.isAutoDiagnosing ? "分析中..." : "刷新诊断", systemImage: "wand.and.stars")
                            }
                            .adaptiveGlassButton(prominent: true)
                            .disabled(store.isAutoDiagnosing)
                        }
                    }
                }

                // 顶部 KPI 卡片（macOS 固定 6 列，iPad 自适应横竖屏 3–6 列）
                #if os(macOS)
                let kpiColumns = Array(repeating: GridItem(.flexible(), spacing: 14), count: 6)
                #else
                let kpiColumns = [GridItem(.adaptive(minimum: 140), spacing: 14)]
                #endif
                LazyVGrid(columns: kpiColumns, spacing: 14) {
                    BentoKpiCard(title: "错题 / 重点", value: "\(store.wrongQuestions.count)", icon: "exclamationmark.triangle", accent: .orange, palette: palette)
                    BentoKpiCard(title: "题库掌握率", value: masteryRate, icon: "checkmark.seal", accent: .green, palette: palette)
                    BentoKpiCard(title: "最高危章节", value: highestRiskChapter, icon: "flame", accent: .red, palette: palette)
                    BentoKpiCard(title: "累计刷题", value: "\(store.totalAttempts)", icon: "bolt", accent: nil, palette: palette)
                    BentoKpiCard(title: "收藏夹", value: "\(store.favorites.count)", icon: "star", accent: nil, palette: palette)
                    BentoKpiCard(
                        title: "AI 备考评级",
                        value: parsed.ratingBadge.isEmpty ? (store.isAutoDiagnosing ? "评估中" : "待诊断") : parsed.ratingBadge,
                        icon: "sparkles",
                        accent: .accentColor,
                        palette: palette
                    )
                }

                if !store.lastAutoAiError.isEmpty {
                    Text(store.lastAutoAiError)
                        .font(.callout)
                        .foregroundStyle(Color.red)
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(palette.wrongFill))
                }

                // AI 一句话核心总评横幅
                if !parsed.summaryLine.isEmpty {
                    HStack(spacing: 12) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                        Text(parsed.summaryLine)
                            .font(.system(size: 15.5, weight: .medium))
                            .foregroundStyle(palette.textPrimary)
                            .textSelection(.enabled)
                        Spacer()
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 14)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(Color.accentColor.opacity(0.10))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(Color.accentColor.opacity(0.28), lineWidth: 1)
                    )
                }

                // 中间行：左 错因饼状图 + 右 章节失分风险排行（强制左右等高对齐）
                HStack(alignment: .top, spacing: 14) {
                    // 左卡：错因占比饼状图
                    bentoSectionCard(title: "错因类型分布", subtitle: "AI 按真实错题归因") {
                        if !parsed.pieSlices.isEmpty {
                            DonutPieChartView(slices: parsed.pieSlices, palette: palette)
                                .padding(.top, 4)
                        } else if store.isAutoDiagnosing {
                            loadingPlaceholder("正在流式生成错因分布饼图...")
                        } else {
                            emptyPlaceholder("点击右上角「刷新诊断」生成可视化错因饼图")
                        }
                    }

                    // 右卡：章节失分率与风险排行
                    bentoSectionCard(title: "章节风险排行", subtitle: "本地错题率 × AI 风险定级") {
                        VStack(spacing: 14) {
                            ForEach(chapterStats.sorted(by: { $0.rate > $1.rate }), id: \.id) { ch in
                                let aiRisk = parsed.chapterRisks.first { $0.chapter.contains(ch.name.prefix(3)) || ch.name.contains($0.chapter.prefix(3)) }
                                let pct = Int(round(ch.rate * 100))
                                let riskLevel = aiRisk?.level ?? (pct >= 15 ? "高危" : (pct >= 8 ? "中危" : "低危"))
                                let riskColor: Color = riskLevel.contains("高") ? .red : (riskLevel.contains("中") ? .orange : .green)

                                VStack(alignment: .leading, spacing: 6) {
                                    HStack {
                                        Text(ch.name)
                                            .font(.system(size: 14, weight: .semibold))
                                            .foregroundStyle(palette.textPrimary)
                                        Text(riskLevel)
                                            .font(.system(size: 11, weight: .bold))
                                            .foregroundStyle(riskColor)
                                            .padding(.horizontal, 7)
                                            .padding(.vertical, 2)
                                            .background(Capsule().fill(riskColor.opacity(0.16)))
                                        Spacer()
                                        Text("\(ch.wrongs)/\(ch.total) 题 · \(pct)%")
                                            .font(.caption.monospacedDigit())
                                            .foregroundStyle(palette.textSecondary)
                                    }

                                    GeometryReader { geo in
                                        ZStack(alignment: .leading) {
                                            Capsule().fill(palette.cardBorder.opacity(0.6))
                                            Capsule()
                                                .fill(riskColor.opacity(0.85))
                                                .frame(width: max(6, geo.size.width * min(1.0, ch.rate * 2.8)))
                                        }
                                    }
                                    .frame(height: 6)

                                    if let detail = aiRisk?.detail, !detail.isEmpty {
                                        Text(detail)
                                            .font(.caption)
                                            .foregroundStyle(palette.textSecondary)
                                            .lineLimit(2)
                                    }
                                }
                            }
                        }
                    }
                }
                .fixedSize(horizontal: false, vertical: true)

                // 下半行：左 易混概念对比卡 + 右 考前冲刺行动清单（强制左右等高对齐）
                HStack(alignment: .top, spacing: 14) {
                    bentoSectionCard(title: "易混概念秒杀卡", subtitle: "高频丢分概念对照") {
                        if !parsed.confusions.isEmpty {
                            VStack(spacing: 12) {
                                ForEach(parsed.confusions) { pair in
                                    VStack(alignment: .leading, spacing: 8) {
                                        HStack(spacing: 8) {
                                            Text(pair.left)
                                                .font(.system(size: 13.5, weight: .semibold))
                                                .foregroundStyle(palette.textPrimary)
                                                .padding(.horizontal, 10)
                                                .padding(.vertical, 4)
                                                .background(RoundedRectangle(cornerRadius: 7).fill(Color.accentColor.opacity(0.14)))
                                            Text("vs")
                                                .font(.caption.weight(.bold))
                                                .foregroundStyle(palette.textSecondary)
                                            Text(pair.right)
                                                .font(.system(size: 13.5, weight: .semibold))
                                                .foregroundStyle(palette.textPrimary)
                                                .padding(.horizontal, 10)
                                                .padding(.vertical, 4)
                                                .background(RoundedRectangle(cornerRadius: 7).fill(Color.orange.opacity(0.14)))
                                            Spacer()
                                        }
                                        Text("口诀：\(pair.tip)")
                                            .font(.system(size: 13))
                                            .foregroundStyle(palette.textSecondary)
                                            .textSelection(.enabled)
                                    }
                                    .padding(12)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(RoundedRectangle(cornerRadius: 10).fill(palette.canvas.opacity(0.55)))
                                }
                            }
                        } else if store.isAutoDiagnosing {
                            loadingPlaceholder("正在提炼易混概念对照卡...")
                        } else {
                            emptyPlaceholder("诊断完成后将自动提取你的高频易混概念")
                        }
                    }

                    bentoSectionCard(title: "考前冲刺行动清单", subtitle: "按提分优先级排序") {
                        if !parsed.actions.isEmpty {
                            VStack(spacing: 12) {
                                ForEach(parsed.actions) { act in
                                    let pColor: Color = act.priority.contains("0") ? .red : (act.priority.contains("1") ? .orange : .accentColor)
                                    HStack(alignment: .top, spacing: 10) {
                                        Text(act.priority)
                                            .font(.system(size: 11.5, weight: .bold).monospaced())
                                            .foregroundStyle(.white)
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 4)
                                            .background(RoundedRectangle(cornerRadius: 6).fill(pColor))

                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(act.title)
                                                .font(.system(size: 14, weight: .semibold))
                                                .foregroundStyle(palette.textPrimary)
                                            Text(act.detail)
                                                .font(.system(size: 13))
                                                .foregroundStyle(palette.textSecondary)
                                                .fixedSize(horizontal: false, vertical: true)
                                                .textSelection(.enabled)
                                        }
                                        Spacer(minLength: 0)
                                    }
                                    .padding(12)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(RoundedRectangle(cornerRadius: 10).fill(palette.canvas.opacity(0.55)))
                                }
                            }
                        } else if store.isAutoDiagnosing {
                            loadingPlaceholder("正在生成考前冲刺清单...")
                        } else {
                            emptyPlaceholder("诊断完成后将给出分优先级复习步骤")
                        }
                    }
                }
                .fixedSize(horizontal: false, vertical: true)

                // 兼容旧版纯文本报告的兜底提示
                if !store.lastAiReport.isEmpty && !parsed.hasStructuredData && !store.isAutoDiagnosing {
                    bentoSectionCard(title: "旧版文本报告", subtitle: "点击右上角「刷新诊断」切换为可视化仪表盘") {
                        Text(store.lastAiReport)
                            .font(.callout)
                            .foregroundStyle(palette.textSecondary)
                            .textSelection(.enabled)
                    }
                }
            }
            .frame(maxWidth: 1040)
            .frame(maxWidth: .infinity)
            .padding(isCompactWidth ? 16 : 26)
        }
        .adaptiveSoftScrollEdge()
        .background(palette.canvas)
        .navigationTitle("AI 诊断")
        .onAppear {
            store.hasUnreadAiReport = false
            if store.aiProactiveEnabled && store.hasValidApiKey && !store.isAutoDiagnosing {
                if !parsed.hasStructuredData || store.wrongsSinceLastAi > 0 {
                    store.runDiagnosisInBackground(markUnread: false)
                }
            }
        }
    }

    @ViewBuilder
    private func bentoSectionCard<Content: View>(title: String, subtitle: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text(title)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(palette.textPrimary)
                Spacer()
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(palette.textSecondary)
            }
            content()
        }
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(palette.cardFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(palette.cardBorder, lineWidth: 1)
        )
    }

    private func loadingPlaceholder(_ text: String) -> some View {
        HStack(spacing: 10) {
            ProgressView().controlSize(.small)
            Text(text)
                .font(.callout)
                .foregroundStyle(palette.textSecondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        .frame(minHeight: 130)
    }

    private func emptyPlaceholder(_ text: String) -> some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(palette.textSecondary.opacity(0.85))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            .frame(minHeight: 130)
    }

    private func runDiagnosis() {
        guard store.hasValidApiKey else {
            store.lastAutoAiError = "请先在「设置」中填入 API Key。"
            return
        }
        store.runDiagnosisInBackground(markUnread: false)
    }
}
