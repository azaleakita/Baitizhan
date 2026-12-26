import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

private enum PlatformHaptic {
    static func triggerAnswer(isRight: Bool) {
        #if os(macOS)
        NSHapticFeedbackManager.defaultPerformer.perform(isRight ? .levelChange : .generic, performanceTime: .now)
        #else
        let gen = UINotificationFeedbackGenerator()
        gen.notificationOccurred(isRight ? .success : .error)
        #endif
    }

    static func triggerLight() {
        #if os(macOS)
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        #else
        let gen = UIImpactFeedbackGenerator(style: .light)
        gen.impactOccurred()
        #endif
    }
}

private struct ShakeEffect: GeometryEffect {
    var amount: CGFloat = 10
    var shakesPerUnit: CGFloat = 3
    var animatableData: CGFloat

    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(
            CGAffineTransform(translationX: amount * sin(animatableData * .pi * shakesPerUnit), y: 0)
        )
    }
}

private struct FeedbackBurstView: View {
    let isRight: Bool
    let triggerDate: Date

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60.0)) { timeline in
            let elapsed = timeline.date.timeIntervalSince(triggerDate)
            if elapsed >= 0 && elapsed < 0.75 {
                Canvas { context, size in
                    let t = elapsed / 0.75
                    let cx = size.width * 0.5
                    let cy = size.height * 0.28

                    // Expanding subtle ring
                    let ringRadius = CGFloat(24 + t * 150)
                    let ringAlpha = max(0, (1.0 - t) * 0.42)
                    let ringRect = CGRect(x: cx - ringRadius, y: cy - ringRadius, width: ringRadius * 2, height: ringRadius * 2)
                    let ringColor = isRight ? Color.green : Color.red
                    context.stroke(Path(ellipseIn: ringRect), with: .color(ringColor.opacity(ringAlpha)), lineWidth: CGFloat(3.5 * (1.0 - t)))

                    // Radial particles for correct answer
                    if isRight {
                        let count = 26
                        for i in 0..<count {
                            let angle = (Double(i) / Double(count)) * .pi * 2.0 + Double(i % 3) * 0.15
                            let speed = 95.0 + Double((i * 37) % 130)
                            let dist = speed * (1.0 - pow(1.0 - t, 2.4))
                            let px = cx + cos(angle) * dist
                            let py = cy + sin(angle) * dist + 36.0 * t * t
                            let radius = CGFloat((3.5 + Double(i % 4)) * (1.0 - t * 0.75))
                            let alpha = max(0, 1.0 - t * 1.05)
                            let pColor: Color = (i % 3 == 0) ? .orange : ((i % 2 == 0) ? .green : .mint)
                            let rect = CGRect(x: px - radius, y: py - radius, width: radius * 2, height: radius * 2)
                            context.fill(Path(ellipseIn: rect), with: .color(pColor.opacity(alpha)))
                        }
                    }
                }
                .allowsHitTesting(false)
            }
        }
        .allowsHitTesting(false)
    }
}

@MainActor
private final class TrackpadSwipeController: ObservableObject {
    @Published var liveOffset: CGFloat = 0
    #if os(macOS)
    private var monitor: Any?
    private var accX: CGFloat = 0
    private var accY: CGFloat = 0
    private var triggered: Bool = false

    func start(isBlocked: @escaping () -> Bool, onNext: @escaping () -> Void, onPrev: @escaping () -> Void) {
        stop()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self else { return event }
            guard !isBlocked(), event.window?.isKeyWindow == true else { return event }
            if event.locationInWindow.x < 240 { return event }
            if !event.momentumPhase.isEmpty { return event }

            if event.phase == .began || event.phase == .mayBegin {
                self.accX = 0
                self.accY = 0
                self.triggered = false
                self.liveOffset = 0
                return event
            }

            if event.phase == .changed {
                self.accX += event.scrollingDeltaX
                self.accY += event.scrollingDeltaY

                if !self.triggered && abs(self.accX) > abs(self.accY) * 1.45 && abs(self.accX) > 10 {
                    let clamped = max(-90, min(90, self.accX * 0.85))
                    self.liveOffset = clamped

                    if abs(self.accX) >= 52 {
                        self.triggered = true
                        PlatformHaptic.triggerLight()
                        let goForward = self.accX < 0
                        self.liveOffset = 0
                        if goForward {
                            onNext()
                        } else {
                            onPrev()
                        }
                        return nil
                    }
                }
            } else if event.phase == .ended || event.phase == .cancelled {
                if self.liveOffset != 0 {
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.8)) {
                        self.liveOffset = 0
                    }
                }
                self.accX = 0
                self.accY = 0
                self.triggered = false
            }

            return event
        }
    }

    func stop() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }

    deinit {
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
    }
    #else
    func start(isBlocked: @escaping () -> Bool, onNext: @escaping () -> Void, onPrev: @escaping () -> Void) {}
    func stop() {}
    #endif
}

struct SlashPracticeView: View {
    @EnvironmentObject var store: ExamStore
    @StateObject private var swipeController = TrackpadSwipeController()
    let scopeTitle: String
    let baseQuestions: [Question]
    var isMasteredScope: Bool = false
    var isWrongScope: Bool = false
    var lockedFrequency: String? = nil
    let onGoAi: () -> Void
    var onGoImport: (() -> Void)? = nil
    var onGoSettings: (() -> Void)? = nil

    @State private var selectedType: String = "全部"
    @State private var selectedFrequency: String = "全部"
    @State private var selectedWrongTier: String = "ALL"
    @State private var queue: [Question] = []
    @State private var currentIndex: Int = 0
    @State private var sessionResult: [Int: Bool] = [:]
    @State private var sessionChosen: [Int: String] = [:]
    @State private var sessionRevealed: Set<Int> = []
    @State private var multiPicked: [Int: Set<String>] = [:]
    @State private var freeInputText: String = ""
    @State private var combo: Int = 0
    @State private var maxCombo: Int = 0
    @State private var slideForward: Bool = true
    @State private var showFilterPopover: Bool = false
    @State private var showAnswerSheet: Bool = false
    @State private var showSummarySheet: Bool = false
    @State private var showResetWrongConfirm: Bool = false
    @State private var hoveredOptionKey: String? = nil
    @State private var autoNextTask: Task<Void, Never>? = nil
    @State private var feedbackTask: Task<Void, Never>? = nil
    @State private var feedbackBannerVisible: Bool = false
    @State private var feedbackIsRight: Bool = true
    @State private var feedbackMessage: String = ""
    @State private var burstTriggerDate: Date = .distantPast
    @State private var burstIsRight: Bool = true
    @State private var wrongShakeCount: CGFloat = 0
    @State private var correctPopKey: String? = nil
    @State private var edgeFlashOpacity: Double = 0
    @State private var edgeFlashColor: Color = .green
    @State private var aiCoachTip: String = ""
    @State private var aiCoachLoading: Bool = false
    @State private var aiCoachTask: Task<Void, Never>? = nil
    @State private var followUpInput: String = ""
    private enum InputFocusField: Hashable {
        case shortAnswer
        case fillBlank
        case followUp
        case note
    }

    @State private var followUpSending: Bool = false
    @State private var followUpTask: Task<Void, Never>? = nil
    @State private var skipNextCountRebuild: Bool = false
    @State private var showNoteEditor: Bool = false
    @State private var noteDraft: String = ""
    @FocusState private var focusedInput: InputFocusField?

    private var isShortAnswerFocused: Bool { focusedInput == .shortAnswer }
    private var isTypingInInput: Bool { focusedInput != nil }

    private let typeFilters = ["全部", "单选题", "多选题", "判断题", "填空题", "简答题"]
    private let frequencyFilters: [(key: String, label: String)] = [
        ("全部", "全部考频"),
        ("高频", "高频"),
        ("高中频", "高+中频"),
        ("中频", "中频"),
        ("低频", "低频"),
    ]

    private var hasFrequencyInScope: Bool {
        lockedFrequency == nil && baseQuestions.contains { $0.frequencyLevel != nil }
    }

    private func frequencyBadgeColor(for tag: String) -> Color {
        if tag.contains("高频") { return Color.orange }
        if tag.contains("中频") { return Color.blue }
        return Color.teal
    }

    private func wrongTierColor(severity: Int) -> Color {
        switch severity {
        case 3: return .red
        case 2: return .orange
        case 1: return .blue
        default: return .purple
        }
    }

    private var navTitleText: String {
        if isMasteredScope { return "已掌握" }
        if isWrongScope { return "错题本" }
        if let freq = lockedFrequency {
            switch freq {
            case "高频": return "高频题"
            case "中频": return "中频题"
            case "低频": return "低频题"
            case "高中频": return "高+中频冲刺"
            default: return "\(freq)题"
            }
        }
        return "百题斩"
    }

    @Environment(\.colorScheme) private var colorScheme
    #if !os(macOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    private var isCompactWidth: Bool { horizontalSizeClass == .compact }
    #else
    private var isCompactWidth: Bool { false }
    #endif
    private var palette: SurfacePalette { SurfacePalette.forMode(store.themeMode, systemScheme: colorScheme) }

    private var currentQuestion: Question? {
        guard !queue.isEmpty, currentIndex >= 0, currentIndex < queue.count else { return nil }
        return queue[currentIndex]
    }

    private var slashedCount: Int {
        sessionResult.values.filter { $0 }.count
    }

    private var isCurrentRevealed: Bool {
        guard let q = currentQuestion else { return false }
        return sessionRevealed.contains(q.id) || sessionResult[q.id] != nil
    }

    var body: some View {
        VStack(spacing: 0) {
            // 顶部细线性进度条
            ProgressView(value: Double(sessionResult.count), total: Double(max(1, queue.count)))
                .progressViewStyle(.linear)
                .tint(.accentColor)
                .padding(.horizontal, 0)

            // 错题本分级快速筛选条（按「做 N 错 M」分层，空分级时仍保持可见方便切换）
            if isWrongScope && !baseQuestions.isEmpty {
                wrongTierBar
            }

            if let q = currentQuestion {
                VStack(spacing: 0) {
                    // 弱化辅助信息行
                    let isConvertedShort = store.allShortAnswerMode && q.isChoiceQuestion
                    let displayType = isConvertedShort ? "简答题（原\(q.type)）" : q.type
                    HStack(spacing: 10) {
                        Text("\(currentIndex + 1) / \(queue.count)  ·  \(q.chapterLabel)  ·  \(displayType)")
                            .font(.subheadline)
                            .foregroundStyle(palette.textSecondary)
                            .lineLimit(1)

                        if !q.tag.isEmpty {
                            let badgeColor = frequencyBadgeColor(for: q.tag)
                            Text(q.tag)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(badgeColor)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(badgeColor.opacity(0.14)))
                        }

                        if lockedFrequency == nil && selectedFrequency != "全部" {
                            Text(selectedFrequency == "高中频" ? "仅看高+中频" : "仅看\(selectedFrequency)")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(palette.textSecondary)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(Color.primary.opacity(0.08)))
                        }

                        if isWrongScope {
                            let tierColor = wrongTierColor(severity: store.wrongTierSeverity(for: q.id))
                            Text(store.wrongTierLabel(for: store.wrongTierKey(for: q.id)))
                                .font(.caption2.weight(.semibold).monospacedDigit())
                                .foregroundStyle(tierColor)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(tierColor.opacity(0.14)))
                        }

                        if store.allShortAnswerMode {
                            Text("全简答")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(Color.accentColor)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(Color.accentColor.opacity(0.14)))
                        }

                        Spacer()

                        Text("已斩 \(slashedCount)")
                            .font(.subheadline)
                            .foregroundStyle(palette.textSecondary)

                        HStack(spacing: 4) {
                            Image(systemName: "flame.fill")
                                .font(.caption)
                                .foregroundStyle(Color.orange.opacity(0.9))
                            Text("\(combo)")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(Color.orange.opacity(0.9))
                        }
                        .scaleEffect(combo >= 2 ? 1.04 : 1.0)
                        .animation(.spring(response: 0.28, dampingFraction: 0.6), value: combo)
                    }
                    .padding(.horizontal, isCompactWidth ? 16 : 36)
                    .padding(.top, isCompactWidth ? 12 : 18)
                    .padding(.bottom, 10)

                    // 主体刷题区（ZStack + clipped 实现真正的左右平滑滑动切题 + Liquid Glass 悬浮底部栏）
                    ZStack {
                        ScrollView {
                            VStack(alignment: .leading, spacing: isCompactWidth ? 20 : 28) {
                                // 题干（最高视觉权重，原生支持 LaTeX 数学公式）
                                MathTextView(
                                    rawText: q.stem,
                                    fontSize: isCompactWidth ? 21 : 26,
                                    weight: .semibold,
                                    color: palette.textPrimary,
                                    lineSpacing: isCompactWidth ? 6 : 8,
                                    selectable: true
                                )

                                // 选项区或填空/简答区（开启全简答题模式时，单选/多选自动转为简答题）
                                if store.allShortAnswerMode && q.isChoiceQuestion {
                                    freeAnswerArea(question: q, isShortAnswer: true)
                                } else if q.type == "单选题" || q.type == "判断题" {
                                    VStack(spacing: 14) {
                                        ForEach(q.options) { opt in
                                            optionRow(opt: opt, question: q, isMulti: false)
                                        }
                                    }
                                } else if q.type == "多选题" {
                                    VStack(spacing: 14) {
                                        ForEach(q.options) { opt in
                                            optionRow(opt: opt, question: q, isMulti: true)
                                        }
                                        if !isCurrentRevealed {
                                            HStack {
                                                Spacer()
                                                Button("确认多选答案") {
                                                    let picked = (multiPicked[q.id] ?? []).sorted().joined()
                                                    guard !picked.isEmpty else { return }
                                                    finalizeAnswer(question: q, isRight: picked == q.answer, chosen: picked)
                                                }
                                                .adaptiveGlassButton(prominent: true)
                                                .disabled((multiPicked[q.id] ?? []).isEmpty)
                                            }
                                            .padding(.top, 4)
                                        }
                                    }
                                } else {
                                    freeAnswerArea(question: q, isShortAnswer: q.type == "简答题")
                                }

                                // 作答后解析区（带明显语义色条）
                                if isCurrentRevealed {
                                    explanationCard(question: q)
                                        .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .top)))
                                }

                                // 每题个人笔记区（点右上角「笔记」随时呼出；若本题已有笔记，作答后自动展示）
                                if showNoteEditor || (isCurrentRevealed && store.hasNote(for: q.id)) {
                                    questionNoteCard(question: q)
                                        .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .top)))
                                }
                            }
                            .frame(maxWidth: 840, alignment: .leading)
                            .frame(maxWidth: .infinity)
                            .padding(.horizontal, isCompactWidth ? 18 : 40)
                            .padding(.top, isCompactWidth ? 14 : 22)
                            .padding(.bottom, 28)
                        }
                        .adaptiveSoftScrollEdge()
                        .id(q.id)
                        .offset(x: swipeController.liveOffset)
                        .transition(.asymmetric(
                            insertion: .move(edge: slideForward ? .trailing : .leading).combined(with: .opacity),
                            removal: .move(edge: slideForward ? .leading : .trailing).combined(with: .opacity)
                        ))

                        // 屏幕边缘语义光晕闪烁（醒目但不刺眼）
                        RoundedRectangle(cornerRadius: 0)
                            .strokeBorder(edgeFlashColor.opacity(edgeFlashOpacity), lineWidth: 6)
                            .blur(radius: 10)
                            .allowsHitTesting(false)

                        // 粒子与扩散波纹反馈
                        FeedbackBurstView(isRight: burstIsRight, triggerDate: burstTriggerDate)

                        // 顶部醒目答题反馈浮标
                        VStack {
                            if feedbackBannerVisible {
                                HStack(spacing: 10) {
                                    Image(systemName: feedbackIsRight ? (combo >= 2 ? "flame.fill" : "checkmark.seal.fill") : "xmark.octagon.fill")
                                        .font(.system(size: 20, weight: .bold))
                                    Text(feedbackMessage)
                                        .font(.system(size: 16, weight: .bold))
                                }
                                .foregroundStyle(.white)
                                .padding(.horizontal, 22)
                                .padding(.vertical, 11)
                                .adaptiveGlassCapsule(tint: feedbackIsRight ? Color.green : Color.red)
                                .shadow(color: (feedbackIsRight ? Color.green : Color.red).opacity(0.35), radius: 14, y: 6)
                                .transition(.move(edge: .top).combined(with: .scale(scale: 0.82)).combined(with: .opacity))
                                .padding(.top, 10)
                            }
                            Spacer()
                        }
                        .allowsHitTesting(false)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
                    .simultaneousGesture(
                        DragGesture(minimumDistance: 40)
                            .onEnded { value in
                                let dx = value.translation.width
                                let dy = value.translation.height
                                guard abs(dx) > 80 && abs(dx) > abs(dy) * 1.6 else { return }
                                if dx < 0 {
                                    goNext()
                                } else {
                                    goPrev()
                                }
                            }
                    )

                    .safeAreaInset(edge: .bottom, spacing: 0) {
                        // 悬浮液态玻璃底部操作栏（iPadOS 27 / macOS 26+ 原生 Liquid Glass 胶囊按钮组）
                        AdaptiveGlassGroup(spacing: 14) {
                            HStack(spacing: 12) {
                                Button {
                                    goPrev()
                                } label: {
                                    Label("上一题", systemImage: "chevron.left")
                                        .frame(minWidth: isCompactWidth ? 76 : 92)
                                }
                                .adaptiveGlassButton(prominent: false)
                                .controlSize(.large)
                                .disabled(currentIndex == 0)
                                .keyboardShortcut(isTypingInInput ? nil : KeyboardShortcut(.leftArrow, modifiers: []))

                                Spacer()

                                let queueAnsweredCount = queue.filter { sessionResult[$0.id] != nil }.count
                                Button {
                                    showAnswerSheet.toggle()
                                } label: {
                                    if isCompactWidth {
                                        Label("答题卡", systemImage: "square.grid.3x3")
                                    } else {
                                        Label("答题卡 \(queueAnsweredCount)/\(queue.count)", systemImage: "square.grid.3x3")
                                            .monospacedDigit()
                                    }
                                }
                                .adaptiveGlassButton(prominent: false)
                                .controlSize(.large)
                                .popover(isPresented: $showAnswerSheet, arrowEdge: .top) {
                                    answerSheetPopover
                                }

                                Spacer()

                                Button {
                                    goNext()
                                } label: {
                                    HStack(spacing: 6) {
                                        Text(currentIndex == queue.count - 1 ? "完成结算" : "下一题")
                                        Image(systemName: "chevron.right")
                                    }
                                    .frame(minWidth: isCompactWidth ? 84 : 98)
                                }
                                .adaptiveGlassButton(prominent: true)
                                .controlSize(.large)
                                .disabled(!isCurrentRevealed)
                                .keyboardShortcut(isTypingInInput ? nil : KeyboardShortcut(.rightArrow, modifiers: []))
                            }
                        }
                        .padding(.horizontal, isCompactWidth ? 16 : 36)
                        .padding(.top, 10)
                        .padding(.bottom, 14)
                    }
                }
            } else if store.allQuestions.isEmpty {
                VStack(spacing: 18) {
                    Image(systemName: "tray.and.arrow.down.fill")
                        .font(.system(size: 48, weight: .light))
                        .foregroundStyle(Color.accentColor.opacity(0.85))
                    Text("请导入题库")
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundStyle(palette.textPrimary)
                    Text("支持 PDF、Word、TXT、Markdown、HTML、JSON 或直接粘贴试卷与笔记，\nAI 自动识别题目并生成专属全科诊断提示词")
                        .font(.callout)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(palette.textSecondary)
                    if let onGoImport {
                        Button {
                            onGoImport()
                        } label: {
                            Label("前往导入题库", systemImage: "plus.circle.fill")
                                .padding(.horizontal, 8)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        .padding(.top, 4)
                    }
                }
                .padding(32)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if isWrongScope && !baseQuestions.isEmpty && selectedWrongTier != "ALL" {
                VStack(spacing: 14) {
                    ContentUnavailableView(
                        "「\(store.wrongTierLabel(for: selectedWrongTier))」分级已刷完",
                        systemImage: "checkmark.circle",
                        description: Text("可以在上方切换到其他错题分级继续攻克，或查看全部错题")
                    )
                    Button("查看全部错题") {
                        selectedWrongTier = "ALL"
                        rebuildQueue()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                }
                .padding(32)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView(
                    isMasteredScope ? "还没有已掌握的题目" : (isWrongScope ? "错题本已清空" : "暂无符合条件的题目"),
                    systemImage: isMasteredScope ? "checkmark.seal" : (isWrongScope ? "checkmark.circle" : "doc.text.magnifyingglass"),
                    description: Text(isMasteredScope
                                      ? "在刷题界面点击右上角「斩杀」，题目就会收纳到这里"
                                      : (isWrongScope ? "当前科目没有待复习的错题，后续答错的题目会自动收录到这里" : "请点击右上角「筛选」切换题型或章节范围"))
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(palette.canvas)
        .navigationTitle(navTitleText)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if let q = currentQuestion {
                    if isMasteredScope {
                        Button {
                            restoreFromMastered(question: q)
                        } label: {
                            Label("放回题库", systemImage: "arrow.uturn.backward.circle")
                        }
                        .help("移出已掌握，重新放回刷题队列")
                    } else {
                        if isWrongScope {
                            Button {
                                removeCurrentFromWrong(question: q)
                            } label: {
                                Label("移出错题", systemImage: "minus.circle")
                            }
                            .tint(.orange)
                            .help("将本题移出错题本（保留在全部题目中，再次答错会自动重新收录）")
                        }

                        Button {
                            slashMasterCurrent(question: q)
                        } label: {
                            Label("斩杀", systemImage: "checkmark.seal.fill")
                        }
                        .tint(.green)
                        .help("标记为已掌握，后续刷题不再出现")
                    }

                    Button {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.8)) {
                            if showNoteEditor {
                                showNoteEditor = false
                                if focusedInput == .note { focusedInput = nil }
                            } else {
                                noteDraft = store.note(for: q.id)
                                showNoteEditor = true
                            }
                        }
                    } label: {
                        let hasN = store.hasNote(for: q.id)
                        Image(systemName: hasN ? "note.text" : "note.text.badge.plus")
                            .foregroundStyle(hasN || showNoteEditor ? Color.accentColor : Color.secondary)
                    }
                    .help(store.hasNote(for: q.id) ? "查看 / 编辑本题笔记" : "给本题做笔记")

                    Button {
                        store.toggleFavorite(q.id)
                    } label: {
                        Image(systemName: store.favorites.contains(q.id) ? "star.fill" : "star")
                            .foregroundStyle(store.favorites.contains(q.id) ? Color.orange : Color.secondary)
                    }
                    .help(store.favorites.contains(q.id) ? "取消收藏" : "收藏本题")
                }

                if isWrongScope && !store.wrongQuestions.isEmpty {
                    Button(role: .destructive) {
                        showResetWrongConfirm = true
                    } label: {
                        Label("重置错题本", systemImage: "trash")
                    }
                    .help("清空当前科目错题本（保留题库与答题统计）")
                }

                Button {
                    showFilterPopover.toggle()
                } label: {
                    Label("筛选", systemImage: "slider.horizontal.3")
                }
                .popover(isPresented: $showFilterPopover, arrowEdge: .bottom) {
                    filterPopoverContent
                }
            }
        }
        .onAppear {
            restoreOrBuildQueue()
            swipeController.start(
                isBlocked: { showFilterPopover || showSummarySheet || showAnswerSheet },
                onNext: { goNext() },
                onPrev: { goPrev() }
            )
        }
        .onDisappear {
            saveCheckpoint()
            swipeController.stop()
        }
        .onChange(of: scopeTitle) { _, _ in restoreOrBuildQueue() }
        .onChange(of: store.activeBankId) { _, _ in restoreOrBuildQueue() }
        .onChange(of: baseQuestions.count) { _, _ in
            if skipNextCountRebuild {
                skipNextCountRebuild = false
            } else {
                restoreOrBuildQueue()
            }
        }
        .onChange(of: store.cloudSyncRevision) { _, _ in
            restoreOrBuildQueue(persistIfRebuilt: false)
        }
        .onChange(of: store.dataRevision) { _, _ in
            let latestById = Dictionary(uniqueKeysWithValues: baseQuestions.map { ($0.id, $0) })
            let updatedQueue = queue.compactMap { latestById[$0.id] }
            if updatedQueue.count == queue.count && !updatedQueue.isEmpty {
                queue = updatedQueue
                syncNoteForCurrentQuestion()
            } else {
                restoreOrBuildQueue(persistIfRebuilt: false)
            }
        }
        .sheet(isPresented: $showSummarySheet) { summarySheet }
        .alert("确认重置《\(store.activeBank.name)》错题本？", isPresented: $showResetWrongConfirm) {
            Button("取消", role: .cancel) {}
            Button("确定重置", role: .destructive) {
                selectedWrongTier = "ALL"
                store.resetWrongBook()
                rebuildQueue()
                feedbackIsRight = true
                feedbackMessage = "已重置错题本"
                withAnimation(.spring(response: 0.28, dampingFraction: 0.7)) {
                    feedbackBannerVisible = true
                }
                feedbackTask?.cancel()
                feedbackTask = Task {
                    try? await Task.sleep(nanoseconds: 1_100_000_000)
                    if !Task.isCancelled {
                        await MainActor.run {
                            withAnimation(.easeOut(duration: 0.22)) {
                                feedbackBannerVisible = false
                            }
                        }
                    }
                }
            }
        } message: {
            Text("将把当前 \(store.wrongQuestions.count) 道错题全部移出错题本（保留题库与历史答题次数，后续再次答错会自动重新收录）。")
        }
    }

    // MARK: - Option Card (Native SwiftUI RoundedRectangle)

    @ViewBuilder
    private func optionRow(opt: QuestionOption, question q: Question, isMulti: Bool) -> some View {
        let isRev = isCurrentRevealed
        let chosen = sessionChosen[q.id]
        let pickedSet = multiPicked[q.id] ?? []
        let isHovered = hoveredOptionKey == opt.key

        let isCorrectOpt = isMulti ? q.answer.contains(opt.key) : (opt.key == q.answer)
        let isUserWrongOpt = isMulti ? (pickedSet.contains(opt.key) && !isCorrectOpt) : (opt.key == chosen && !isCorrectOpt)
        let isSelectedPreSubmit = !isRev && isMulti && pickedSet.contains(opt.key)

        let fillColor: Color = {
            if isRev {
                if isCorrectOpt { return palette.correctFill }
                if isUserWrongOpt { return palette.wrongFill }
                return palette.cardFill.opacity(0.65)
            }
            if isSelectedPreSubmit { return palette.selectedFill }
            return isHovered ? palette.cardHover : palette.cardFill
        }()

        let borderColor: Color = {
            if isRev {
                if isCorrectOpt { return palette.correctBorder }
                if isUserWrongOpt { return palette.wrongBorder }
                return palette.cardBorder.opacity(0.5)
            }
            if isSelectedPreSubmit { return palette.selectedBorder }
            return isHovered ? palette.cardBorder.opacity(1.6) : palette.cardBorder
        }()

        Button {
            guard sessionResult[q.id] == nil else { return }
            if isMulti {
                var set = multiPicked[q.id] ?? []
                if set.contains(opt.key) { set.remove(opt.key) } else { set.insert(opt.key) }
                multiPicked[q.id] = set
            } else {
                finalizeAnswer(question: q, isRight: opt.key == q.answer, chosen: opt.key)
            }
        } label: {
            HStack(spacing: 16) {
                Text(q.type == "判断题" ? opt.text : "\(opt.key).")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(isRev && isCorrectOpt ? Color.green : (isRev && isUserWrongOpt ? Color.red : palette.textSecondary))
                    .frame(minWidth: q.type == "判断题" ? 36 : 28, alignment: .leading)

                if q.type != "判断题" {
                    MathTextView(
                        rawText: opt.text,
                        fontSize: 18,
                        weight: .regular,
                        color: palette.textPrimary,
                        lineSpacing: 4,
                        selectable: false
                    )
                }

                Spacer()

                if isRev && isCorrectOpt {
                    HStack(spacing: 6) {
                        Text("正确")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(Color.green))
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 22))
                            .foregroundStyle(Color.green)
                    }
                    .transition(.scale.combined(with: .opacity))
                } else if isRev && isUserWrongOpt {
                    HStack(spacing: 6) {
                        Text("误选")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(Color.red))
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 22))
                            .foregroundStyle(Color.red)
                    }
                    .transition(.scale.combined(with: .opacity))
                } else if isSelectedPreSubmit {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 20))
                        .foregroundStyle(Color.accentColor)
                }
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(fillColor)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: (isRev && (isCorrectOpt || isUserWrongOpt)) ? 2 : 1)
            )
            .shadow(
                color: (isRev && isCorrectOpt) ? Color.green.opacity(0.28)
                     : ((isRev && isUserWrongOpt) ? Color.red.opacity(0.26) : Color.clear),
                radius: 10,
                y: 3
            )
            .opacity(isRev && !isCorrectOpt && !isUserWrongOpt ? 0.48 : 1.0)
            .scaleEffect(correctPopKey == opt.key ? 1.025 : 1.0)
            .modifier(ShakeEffect(animatableData: (isRev && isUserWrongOpt) ? wrongShakeCount : 0))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            hoveredOptionKey = hovering ? opt.key : (hoveredOptionKey == opt.key ? nil : hoveredOptionKey)
        }
        .animation(.easeOut(duration: 0.16), value: isHovered)
        .animation(.spring(response: 0.28, dampingFraction: 0.65), value: isRev)
        .animation(.spring(response: 0.22, dampingFraction: 0.55), value: correctPopKey)
    }

    // MARK: - Free Answer (Fill-in-the-blank & Short Answer)

    @ViewBuilder
    private func freeAnswerArea(question q: Question, isShortAnswer: Bool) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            if isShortAnswer {
                ZStack(alignment: .topLeading) {
                    TextEditor(text: $freeInputText)
                        .font(.system(size: 16.5))
                        .foregroundStyle(palette.textPrimary)
                        .scrollContentBackground(.hidden)
                        .focused($focusedInput, equals: .shortAnswer)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .frame(minHeight: 118, maxHeight: 200)

                    if freeInputText.isEmpty && !isShortAnswerFocused {
                        Text("在此梳理要点（选填，支持回车 / Shift+回车换行）")
                            .font(.system(size: 16.5))
                            .foregroundStyle(palette.textSecondary.opacity(0.62))
                            .padding(.horizontal, 15)
                            .padding(.vertical, 10)
                            .allowsHitTesting(false)
                    }
                }
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(palette.cardFill)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(isShortAnswerFocused ? Color.accentColor.opacity(0.6) : palette.cardBorder, lineWidth: isShortAnswerFocused ? 1.5 : 1)
                )
            } else {
                TextField("在此默写答案（按回车核对）", text: $freeInputText)
                    .font(.system(size: 17))
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.large)
                    .focused($focusedInput, equals: .fillBlank)
                    .onSubmit {
                        withAnimation(.easeOut(duration: 0.2)) {
                            _ = sessionRevealed.insert(q.id)
                        }
                        saveCheckpoint()
                    }
            }

            if !isCurrentRevealed {
                Button("查看答案与解析") {
                    withAnimation(.easeOut(duration: 0.2)) {
                        _ = sessionRevealed.insert(q.id)
                    }
                    saveCheckpoint()
                }
                .adaptiveGlassButton(prominent: true)
            } else if sessionResult[q.id] == nil {
                let typed = freeInputText.trimmingCharacters(in: .whitespacesAndNewlines)
                AdaptiveGlassGroup(spacing: 12) {
                    HStack(spacing: 12) {
                        Button {
                            finalizeAnswer(question: q, isRight: true, chosen: typed.isEmpty ? "已掌握" : typed)
                        } label: {
                            Label("已掌握", systemImage: "checkmark")
                        }
                        .adaptiveGlassButton(prominent: true)
                        .tint(.green)

                        Button {
                            finalizeAnswer(question: q, isRight: false, chosen: typed.isEmpty ? "未记住" : typed)
                        } label: {
                            Label("未记住（入错题本）", systemImage: "xmark")
                        }
                        .adaptiveGlassButton(prominent: false)
                    }
                }
            }
        }
    }

    // MARK: - Explanation Card

    @ViewBuilder
    private func explanationCard(question q: Question) -> some View {
        let res = sessionResult[q.id]
        let rec = store.history[q.id]
        let attempts = rec?.attempts ?? 0
        let wrongs = rec?.wrongs ?? 0

        VStack(alignment: .leading, spacing: 10) {
            if res != nil || attempts > 0 {
                HStack(spacing: 8) {
                    if let r = res {
                        Image(systemName: r ? "checkmark.circle.fill" : "xmark.circle.fill")
                            .foregroundStyle(r ? Color.green : Color.red)
                        Text(r ? (combo >= 2 ? "回答正确 · \(combo) 连斩" : "回答正确") : "回答错误")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(r ? Color.green : Color.red)
                    }
                    Spacer()
                    if attempts > 0 {
                        HStack(spacing: 5) {
                            Image(systemName: "clock.arrow.circlepath")
                                .font(.system(size: 11.5))
                            Text("本题已答 \(attempts) 次 · 错 \(wrongs) 次")
                                .font(.system(size: 12.5, weight: .medium).monospacedDigit())
                        }
                        .foregroundStyle(wrongs > 0 ? Color.orange : palette.textSecondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(
                            Capsule(style: .continuous)
                                .fill(wrongs > 0 ? Color.orange.opacity(0.14) : palette.cardHover)
                        )
                    }
                }
            }

            MathTextView(
                rawText: "正确答案：\(q.effectiveAnswer(allShortAnswer: store.allShortAnswerMode))",
                fontSize: 16,
                weight: .semibold,
                color: palette.textPrimary,
                lineSpacing: 5,
                selectable: true
            )

            MathTextView(
                rawText: q.explanation,
                fontSize: 15.5,
                weight: .regular,
                color: palette.textSecondary,
                lineSpacing: 5,
                selectable: true
            )

            if !showNoteEditor && !store.hasNote(for: q.id) {
                HStack {
                    Button {
                        noteDraft = store.note(for: q.id)
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.8)) {
                            showNoteEditor = true
                        }
                        focusedInput = .note
                    } label: {
                        Label("添加本题笔记", systemImage: "note.text.badge.plus")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(Color.accentColor)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Capsule().fill(Color.accentColor.opacity(0.12)))
                    }
                    .buttonStyle(.plain)
                    Spacer()
                }
            }

            let chatHistory = store.questionChats[q.id] ?? []

            Divider()
                .padding(.vertical, 2)

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                    Text("AI 教练即时点拨与追问")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                    if aiCoachLoading || followUpSending {
                        ProgressView()
                            .controlSize(.mini)
                    }
                    Spacer()
                    if !chatHistory.isEmpty {
                        Button("清空追问") {
                            store.questionChats[q.id] = []
                        }
                        .buttonStyle(.plain)
                        .font(.caption)
                        .foregroundStyle(palette.textSecondary)
                    }
                }

                if !aiCoachTip.isEmpty {
                    MathTextView(
                        rawText: aiCoachTip,
                        fontSize: 15,
                        weight: .regular,
                        color: palette.textPrimary,
                        lineSpacing: 5,
                        selectable: true
                    )
                } else if aiCoachLoading {
                    Text("正在针对你的错选生成精简纠偏...")
                        .font(.system(size: 13.5))
                        .foregroundStyle(palette.textSecondary)
                }

                // 多轮追问对话区
                if !chatHistory.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(chatHistory) { msg in
                            HStack {
                                if msg.role == "user" { Spacer(minLength: 40) }
                                MathTextView(
                                    rawText: msg.content.isEmpty ? "思考中..." : msg.content,
                                    fontSize: 14.5,
                                    weight: .regular,
                                    color: msg.role == "user" ? Color.white : palette.textPrimary,
                                    lineSpacing: 4,
                                    selectable: true
                                )
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(msg.role == "user" ? Color.accentColor : palette.canvas.opacity(0.75))
                                )
                                if msg.role != "user" { Spacer(minLength: 24) }
                            }
                        }
                    }
                    .padding(.top, 2)
                }

                // 快捷追问胶囊 + 输入框（未配 API 时给出明确引导）
                if store.hasValidApiKey {
                    let presets = (res == false)
                        ? ["为什么我选的错？", "举个通俗例子", "给个必背口诀"]
                        : ["深挖一下这道题考点", "举个通俗例子", "给个必背口诀"]

                    HStack(spacing: 8) {
                        ForEach(presets, id: \.self) { preset in
                            Button(preset) {
                                sendFollowUp(question: q, text: preset)
                            }
                            .buttonStyle(.plain)
                            .font(.caption)
                            .foregroundStyle(Color.accentColor)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(
                                Capsule().fill(Color.accentColor.opacity(0.12))
                            )
                            .disabled(followUpSending)
                        }
                        Spacer()
                    }

                    HStack(spacing: 8) {
                        TextField("追问 AI 这道题的相关知识点（回车发送）...", text: $followUpInput)
                            .font(.system(size: 14.5))
                            .textFieldStyle(.roundedBorder)
                            .focused($focusedInput, equals: .followUp)
                            .onSubmit {
                                sendFollowUp(question: q, text: followUpInput)
                            }

                        Button {
                            sendFollowUp(question: q, text: followUpInput)
                        } label: {
                            Image(systemName: "paperplane.fill")
                                .font(.system(size: 13))
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(followUpSending || followUpInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                } else {
                    HStack(spacing: 10) {
                        Text("尚未在当前版本「设置」中填入 API Key，配置后即可自动点拨并多轮追问。")
                            .font(.system(size: 13))
                            .foregroundStyle(palette.textSecondary)
                        Spacer()
                        if let onGoSettings {
                            Button("去配置 API") {
                                onGoSettings()
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        }
                    }
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.accentColor.opacity(0.08))
            )
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(palette.cardFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(palette.cardBorder, lineWidth: 1)
        )
    }

    // MARK: - Per-Question Personal Note Card

    @ViewBuilder
    private func questionNoteCard(question q: Question) -> some View {
        let isNoteFocused = focusedInput == .note
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "note.text")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(Color.orange)
                Text("我的笔记")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(palette.textPrimary)
                if !noteDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text("已自动保存")
                        .font(.caption2)
                        .foregroundStyle(palette.textSecondary)
                }
                Spacer()
                if !noteDraft.isEmpty {
                    Button("清空") {
                        noteDraft = ""
                        store.saveNote("", for: q.id)
                    }
                    .buttonStyle(.plain)
                    .font(.caption)
                    .foregroundStyle(palette.textSecondary)
                }
                if showNoteEditor {
                    Button("收起") {
                        withAnimation(.easeOut(duration: 0.2)) {
                            showNoteEditor = false
                            if focusedInput == .note { focusedInput = nil }
                        }
                    }
                    .buttonStyle(.plain)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Color.accentColor)
                }
            }

            ZStack(alignment: .topLeading) {
                TextEditor(text: $noteDraft)
                    .font(.system(size: 15))
                    .foregroundStyle(palette.textPrimary)
                    .scrollContentBackground(.hidden)
                    .focused($focusedInput, equals: .note)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .frame(minHeight: 86, maxHeight: 180)
                    .onChange(of: noteDraft) { _, newVal in
                        store.saveNote(newVal, for: q.id)
                    }

                if noteDraft.isEmpty && !isNoteFocused {
                    Text("写下你的理解、易错提醒或记忆口诀（自动保存，支持 iCloud 同步）…")
                        .font(.system(size: 14.5))
                        .foregroundStyle(palette.textSecondary.opacity(0.62))
                        .padding(.horizontal, 13)
                        .padding(.vertical, 9)
                        .allowsHitTesting(false)
                }
            }
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(palette.canvas.opacity(0.65))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(isNoteFocused ? Color.orange.opacity(0.65) : palette.cardBorder, lineWidth: isNoteFocused ? 1.5 : 1)
            )
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.orange.opacity(0.06))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.24), lineWidth: 1)
        )
    }

    // MARK: - Native HIG Filter Popover

    private var filterPopoverContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("筛选与刷题设置")
                .font(.headline)

            VStack(alignment: .leading, spacing: 8) {
                Text("题型筛选")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                    ForEach(typeFilters, id: \.self) { t in
                        let isSelected = selectedType == t
                        Button {
                            selectedType = t
                            rebuildQueue()
                        } label: {
                            Text(t)
                                .font(.subheadline.weight(isSelected ? .semibold : .regular))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                                .background(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(isSelected ? Color.accentColor : Color.primary.opacity(0.08))
                                )
                                .foregroundStyle(isSelected ? Color.white : Color.primary)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            if hasFrequencyInScope {
                VStack(alignment: .leading, spacing: 8) {
                    Text("考频筛选")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                        ForEach(frequencyFilters, id: \.key) { item in
                            let isSelected = selectedFrequency == item.key
                            let cnt = baseQuestions.filter { $0.matchesFrequency(item.key) }.count
                            Button {
                                selectedFrequency = item.key
                                rebuildQueue()
                            } label: {
                                Text("\(item.label) (\(cnt))")
                                    .font(.caption.weight(isSelected ? .semibold : .regular))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.8)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 6)
                                    .background(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .fill(isSelected ? frequencyBadgeColor(for: item.key == "全部" ? "" : item.key) : Color.primary.opacity(0.08))
                                    )
                                    .foregroundStyle(isSelected ? Color.white : Color.primary)
                            }
                            .buttonStyle(.plain)
                            .disabled(cnt == 0 && item.key != "全部")
                        }
                    }
                }
            }

            if isWrongScope && !baseQuestions.isEmpty {
                let buckets = store.wrongTierBuckets(from: baseQuestions)
                VStack(alignment: .leading, spacing: 8) {
                    Text("错题分级（做X错Y）")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                        let isAllSel = (selectedWrongTier == "ALL")
                        Button {
                            selectedWrongTier = "ALL"
                            rebuildQueue()
                        } label: {
                            Text("全部错题 (\(baseQuestions.count))")
                                .font(.caption.weight(isAllSel ? .semibold : .regular).monospacedDigit())
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                                .background(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(isAllSel ? Color.accentColor : Color.primary.opacity(0.08))
                                )
                                .foregroundStyle(isAllSel ? Color.white : Color.primary)
                        }
                        .buttonStyle(.plain)

                        ForEach(buckets) { b in
                            let isSel = (selectedWrongTier == b.id)
                            let tColor = wrongTierColor(severity: b.severity)
                            Button {
                                selectedWrongTier = b.id
                                rebuildQueue()
                            } label: {
                                Text("\(b.label) (\(b.count))")
                                    .font(.caption.weight(isSel ? .semibold : .regular).monospacedDigit())
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.8)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 6)
                                    .background(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .fill(isSel ? tColor : tColor.opacity(0.11))
                                    )
                                    .foregroundStyle(isSel ? Color.white : tColor)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                Text("背景主题")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Picker("", selection: $store.themeMode) {
                    ForEach(AppThemeMode.allCases) { m in
                        Text(m.title).tag(m)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(maxWidth: .infinity)
            }

            Divider()

            VStack(alignment: .leading, spacing: 10) {
                Toggle("全简答题模式（选择题转简答）", isOn: $store.allShortAnswerMode)
                    .toggleStyle(.switch)
                    .onChange(of: store.allShortAnswerMode) { _, _ in
                        freeInputText = ""
                    }

                Toggle("随机乱序出题", isOn: $store.shuffleOrder)
                    .toggleStyle(.switch)
                    .onChange(of: store.shuffleOrder) { _, _ in rebuildQueue() }

                Toggle("答对后自动切下一题", isOn: $store.autoNext)
                    .toggleStyle(.switch)
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("答对停留时间")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(String(format: "%.1f 秒", store.delaySeconds))
                        .font(.subheadline.monospacedDigit())
                }
                Slider(value: $store.delaySeconds, in: 0.5...5.0, step: 0.5)
                    .disabled(!store.autoNext)
            }

            Divider()

            HStack {
                Button("重刷本轮错题") {
                    let wr = queue.filter { sessionResult[$0.id] == false }
                    showFilterPopover = false
                    if !wr.isEmpty { rebuildQueue(custom: wr) }
                }
                .buttonStyle(.bordered)

                Spacer()

                Button("重新开始") {
                    showFilterPopover = false
                    rebuildQueue()
                }
                .buttonStyle(.borderedProminent)
            }

            if isWrongScope && !store.wrongQuestions.isEmpty {
                Button(role: .destructive) {
                    showFilterPopover = false
                    showResetWrongConfirm = true
                } label: {
                    Label("重置错题本（清空 \(store.wrongQuestions.count) 题）", systemImage: "trash")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(20)
        .frame(width: isCompactWidth ? nil : 390)
        .frame(maxWidth: isCompactWidth ? 360 : 390)
    }

    // MARK: - Wrong Book Tiering Bar

    private var wrongTierBar: some View {
        let buckets = store.wrongTierBuckets(from: baseQuestions)
        return VStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    let isAllSel = (selectedWrongTier == "ALL")
                    Button {
                        selectedWrongTier = "ALL"
                        rebuildQueue()
                    } label: {
                        HStack(spacing: 5) {
                            Text("全部错题")
                                .font(.caption.weight(isAllSel ? .semibold : .medium))
                            Text("\(baseQuestions.count)")
                                .font(.caption2.weight(.semibold).monospacedDigit())
                                .opacity(isAllSel ? 0.9 : 0.72)
                        }
                        .foregroundStyle(isAllSel ? Color.white : palette.textPrimary)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(
                            Capsule(style: .continuous)
                                .fill(isAllSel ? Color.accentColor : palette.cardFill)
                        )
                        .overlay(
                            Capsule(style: .continuous)
                                .strokeBorder(isAllSel ? Color.accentColor : palette.cardBorder, lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)

                    ForEach(buckets) { bucket in
                        let isSel = (selectedWrongTier == bucket.id)
                        let tColor = wrongTierColor(severity: bucket.severity)
                        Button {
                            selectedWrongTier = bucket.id
                            rebuildQueue()
                        } label: {
                            HStack(spacing: 5) {
                                Circle()
                                    .fill(isSel ? Color.white : tColor)
                                    .frame(width: 7, height: 7)
                                Text(bucket.label)
                                    .font(.caption.weight(isSel ? .semibold : .medium).monospacedDigit())
                                Text("\(bucket.count)")
                                    .font(.caption2.weight(.semibold).monospacedDigit())
                                    .opacity(isSel ? 0.9 : 0.78)
                            }
                            .foregroundStyle(isSel ? Color.white : tColor)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(isSel ? tColor : tColor.opacity(0.11))
                            )
                            .overlay(
                                Capsule(style: .continuous)
                                    .strokeBorder(isSel ? tColor : tColor.opacity(0.35), lineWidth: 1)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, isCompactWidth ? 16 : 36)
                .padding(.vertical, 9)
            }
            Divider()
        }
    }

    // MARK: - Practice Answer Sheet Popover

    private var answerSheetPopover: some View {
        let rightCount = queue.filter { sessionResult[$0.id] == true }.count
        let wrongCount = queue.filter { sessionResult[$0.id] == false }.count
        let unansweredCount = max(0, queue.count - rightCount - wrongCount)
        let columns = [GridItem(.adaptive(minimum: 42), spacing: 8)]

        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("答题卡")
                        .font(.headline)
                    Text("点击题号快速跳转")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                HStack(spacing: 10) {
                    HStack(spacing: 4) {
                        Circle().fill(Color.green).frame(width: 8, height: 8)
                        Text("对 \(rightCount)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(palette.textSecondary)
                    }
                    HStack(spacing: 4) {
                        Circle().fill(Color.red).frame(width: 8, height: 8)
                        Text("错 \(wrongCount)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(palette.textSecondary)
                    }
                    HStack(spacing: 4) {
                        Circle().fill(palette.textSecondary.opacity(0.45)).frame(width: 8, height: 8)
                        Text("未答 \(unansweredCount)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(palette.textSecondary)
                    }
                }
            }

            Divider()

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 8) {
                        ForEach(Array(queue.enumerated()), id: \.offset) { idx, q in
                            let res = sessionResult[q.id]
                            let isCur = (idx == currentIndex)

                            let fillColor: Color = {
                                if isCur {
                                    if res == true { return Color.green }
                                    if res == false { return Color.red }
                                    return Color.accentColor
                                }
                                if res == true { return palette.correctFill }
                                if res == false { return palette.wrongFill }
                                return palette.cardFill
                            }()

                            let textColor: Color = {
                                if isCur { return .white }
                                if res == true { return Color.green }
                                if res == false { return Color.red }
                                return palette.textSecondary
                            }()

                            let borderColor: Color = {
                                if isCur {
                                    if res == true { return Color.green }
                                    if res == false { return Color.red }
                                    return Color.accentColor
                                }
                                if res == true { return palette.correctBorder }
                                if res == false { return palette.wrongBorder }
                                return palette.cardBorder
                            }()

                            Button {
                                jumpToQuestion(index: idx)
                            } label: {
                                Text("\(idx + 1)")
                                    .font(.callout.weight(isCur ? .bold : (res != nil ? .semibold : .medium)).monospacedDigit())
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 36)
                                    .background(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .fill(fillColor)
                                    )
                                    .foregroundStyle(textColor)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .strokeBorder(borderColor, lineWidth: isCur ? 2 : 1)
                                    )
                            }
                            .buttonStyle(.plain)
                            .id(idx)
                        }
                    }
                    .padding(2)
                }
                .frame(maxHeight: isCompactWidth ? 420 : 340)
                .onAppear {
                    DispatchQueue.main.async {
                        proxy.scrollTo(currentIndex, anchor: .center)
                    }
                }
            }
        }
        .padding(16)
        .frame(width: isCompactWidth ? nil : 396)
    }

    // MARK: - Summary Sheet

    private var summarySheet: some View {
        let total = queue.count
        let right = slashedCount
        let wrong = sessionResult.values.filter { !$0 }.count
        let acc = sessionResult.isEmpty ? 0 : Int(round(Double(right) * 100.0 / Double(sessionResult.count)))

        return VStack(spacing: 18) {
            Image(systemName: "checkmark.seal.fill")
                .font(.system(size: 42))
                .foregroundStyle(Color.accentColor)
            Text("本轮刷题完成")
                .font(.title2.weight(.semibold))
            Text("共 \(total) 题 · 已斩 \(right) 题 · 错题 \(wrong) 题 · 最高连斩 \(maxCombo) · 正确率 \(acc)%")
                .font(.callout)
                .foregroundStyle(.secondary)

            HStack(spacing: 12) {
                if wrong > 0 {
                    Button("重刷这 \(wrong) 道错题") {
                        let wr = queue.filter { sessionResult[$0.id] == false }
                        showSummarySheet = false
                        rebuildQueue(custom: wr)
                    }
                    .buttonStyle(.borderedProminent)
                }
                Button("AI 错题诊断") {
                    showSummarySheet = false
                    onGoAi()
                }
                .buttonStyle(.bordered)
                Button("再来一轮") {
                    showSummarySheet = false
                    rebuildQueue()
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(28)
        .frame(minWidth: isCompactWidth ? 300 : 420)
    }

    // MARK: - Actions & Practice Position Memory

    private var scopeKey: String {
        "\(store.activeBankId)|\(scopeTitle)"
    }

    private func saveCheckpoint() {
        guard !queue.isEmpty else { return }
        let cp = PracticeCheckpoint(
            queueIds: queue.map(\.id),
            currentQuestionId: currentQuestion?.id ?? queue[0].id,
            currentIndex: currentIndex,
            selectedType: selectedType,
            selectedFrequency: selectedFrequency,
            selectedWrongTier: isWrongScope ? selectedWrongTier : nil,
            sessionResult: sessionResult,
            sessionChosen: sessionChosen,
            sessionRevealed: Array(sessionRevealed),
            combo: combo,
            maxCombo: maxCombo
        )
        store.savePracticeCheckpoint(cp, for: scopeKey)
    }

    private func syncNoteForCurrentQuestion() {
        showNoteEditor = false
        if let q = currentQuestion {
            noteDraft = store.note(for: q.id)
        } else {
            noteDraft = ""
        }
    }

    private func restoreOrBuildQueue(persistIfRebuilt: Bool = true) {
        autoNextTask?.cancel()
        aiCoachTask?.cancel()
        followUpTask?.cancel()
        showAnswerSheet = false
        aiCoachTip = ""
        aiCoachLoading = false
        followUpInput = ""
        followUpSending = false
        focusedInput = nil

        if let cp = store.practiceCheckpoint(for: scopeKey) {
            selectedType = cp.selectedType
            if lockedFrequency != nil || !baseQuestions.contains(where: { $0.frequencyLevel != nil }) {
                selectedFrequency = "全部"
            } else {
                selectedFrequency = cp.selectedFrequency ?? "全部"
            }
            selectedWrongTier = isWrongScope ? (cp.selectedWrongTier ?? "ALL") : "ALL"
            let eligible = baseQuestions.filter { q in
                (selectedType == "全部" || q.type == selectedType)
                && (lockedFrequency != nil || q.matchesFrequency(selectedFrequency))
                && (!isWrongScope || selectedWrongTier == "ALL" || store.matchesWrongTier(q.id, tierKey: selectedWrongTier) || cp.sessionResult[q.id] != nil)
            }
            let byId = Dictionary(uniqueKeysWithValues: eligible.map { ($0.id, $0) })
            var restored = cp.queueIds.compactMap { byId[$0] }
            let seen = Set(restored.map(\.id))
            let newlyAdded = eligible.filter { !seen.contains($0.id) }
            restored.append(contentsOf: newlyAdded)

            if !restored.isEmpty {
                queue = restored
                if let idx = restored.firstIndex(where: { $0.id == cp.currentQuestionId }) {
                    currentIndex = idx
                } else {
                    currentIndex = min(max(0, cp.currentIndex), restored.count - 1)
                }
                sessionResult = cp.sessionResult
                sessionChosen = cp.sessionChosen
                sessionRevealed = Set(cp.sessionRevealed)
                multiPicked = [:]
                freeInputText = ""
                combo = cp.combo
                maxCombo = cp.maxCombo
                if let curQ = currentQuestion, let cached = store.singleMistakeCache[curQ.id] {
                    aiCoachTip = cached
                }
                syncNoteForCurrentQuestion()
                return
            }
        }

        selectedType = "全部"
        selectedFrequency = "全部"
        selectedWrongTier = "ALL"
        rebuildQueue(persistCheckpoint: persistIfRebuilt)
    }

    private func rebuildQueue(custom: [Question]? = nil, persistCheckpoint: Bool = true) {
        autoNextTask?.cancel()
        aiCoachTask?.cancel()
        followUpTask?.cancel()
        showAnswerSheet = false
        aiCoachTip = ""
        aiCoachLoading = false
        followUpInput = ""
        followUpSending = false
        focusedInput = nil
        var list = custom ?? baseQuestions.filter { q in
            (selectedType == "全部" || q.type == selectedType)
            && (lockedFrequency != nil || q.matchesFrequency(selectedFrequency))
            && (!isWrongScope || store.matchesWrongTier(q.id, tierKey: selectedWrongTier))
        }
        if store.shuffleOrder {
            list.shuffle()
        } else if custom == nil && isWrongScope {
            list.sort(by: store.isWrongQuestionMoreSevere)
        }
        queue = list
        currentIndex = 0
        sessionResult = [:]
        sessionChosen = [:]
        sessionRevealed = []
        multiPicked = [:]
        freeInputText = ""
        combo = 0
        maxCombo = 0
        if persistCheckpoint {
            if queue.isEmpty {
                store.clearPracticeCheckpoint(for: scopeKey)
            } else {
                saveCheckpoint()
            }
        }
        syncNoteForCurrentQuestion()
    }

    private func finalizeAnswer(question q: Question, isRight: Bool, chosen: String) {
        autoNextTask?.cancel()
        feedbackTask?.cancel()

        // 原生触觉反馈
        PlatformHaptic.triggerAnswer(isRight: isRight)

        withAnimation(.spring(response: 0.28, dampingFraction: 0.72)) {
            sessionChosen[q.id] = chosen
            sessionRevealed.insert(q.id)
            sessionResult[q.id] = isRight
        }
        store.recordAttempt(question: q, isRight: isRight, chosen: chosen)

        if isRight {
            combo += 1
            if combo > maxCombo { maxCombo = combo }
            correctPopKey = chosen
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
                if correctPopKey == chosen { correctPopKey = nil }
            }
        } else {
            combo = 0
            withAnimation(.easeInOut(duration: 0.36)) {
                wrongShakeCount += 1
            }

            // 答错自动触发 AI 教练即时点拨
            aiCoachTask?.cancel()
            if store.aiProactiveEnabled && store.hasValidApiKey {
                if let cached = store.singleMistakeCache[q.id] {
                    aiCoachTip = cached
                    aiCoachLoading = false
                } else {
                    aiCoachTip = ""
                    aiCoachLoading = true
                    aiCoachTask = Task {
                        let effectiveQ = store.allShortAnswerMode ? q.asShortAnswerQuestion() : q
                        let tip = await store.fetchSingleMistakeCoach(question: effectiveQ, chosen: chosen)
                        if !Task.isCancelled {
                            await MainActor.run {
                                withAnimation(.easeOut(duration: 0.2)) {
                                    aiCoachLoading = false
                                    if let tip { aiCoachTip = tip }
                                }
                            }
                        }
                    }
                }
            }
        }

        // 触发粒子/波纹 + 边缘光晕 + 顶部浮标
        burstIsRight = isRight
        burstTriggerDate = Date()
        edgeFlashColor = isRight ? .green : .red
        withAnimation(.easeOut(duration: 0.12)) {
            edgeFlashOpacity = isRight ? 0.55 : 0.65
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
            withAnimation(.easeOut(duration: 0.38)) {
                edgeFlashOpacity = 0
            }
        }

        feedbackIsRight = isRight
        let displayAns = q.effectiveAnswer(allShortAnswer: store.allShortAnswerMode)
        let isLongShortAns = q.effectiveType(allShortAnswer: store.allShortAnswerMode) == "简答题" || displayAns.count > 18
        feedbackMessage = isRight
            ? (combo >= 2 ? "答对了 · \(combo) 连斩！" : "答对了 · 斩！")
            : (isLongShortAns ? "已入错题本 · 请核对下方答案" : "答错了 · 正确答案：\(displayAns)")
        withAnimation(.spring(response: 0.30, dampingFraction: 0.68)) {
            feedbackBannerVisible = true
        }
        feedbackTask = Task {
            try? await Task.sleep(nanoseconds: 1_150_000_000)
            if !Task.isCancelled {
                await MainActor.run {
                    withAnimation(.easeOut(duration: 0.24)) {
                        feedbackBannerVisible = false
                    }
                }
            }
        }

        if isRight && store.autoNext {
            let ns = UInt64(store.delaySeconds * 1_000_000_000)
            autoNextTask = Task {
                try? await Task.sleep(nanoseconds: ns)
                if !Task.isCancelled { goNext() }
            }
        }
        saveCheckpoint()
    }

    private func slashMasterCurrent(question q: Question) {
        autoNextTask?.cancel()
        feedbackTask?.cancel()
        aiCoachTask?.cancel()
        followUpTask?.cancel()
        aiCoachTip = ""
        aiCoachLoading = false
        followUpInput = ""
        followUpSending = false

        PlatformHaptic.triggerAnswer(isRight: true)
        skipNextCountRebuild = true
        store.markMastered(q.id)

        // 触发斩杀粒子与顶部浮标反馈
        burstIsRight = true
        burstTriggerDate = Date()
        edgeFlashColor = .green
        withAnimation(.easeOut(duration: 0.12)) { edgeFlashOpacity = 0.55 }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
            withAnimation(.easeOut(duration: 0.35)) { edgeFlashOpacity = 0 }
        }

        feedbackIsRight = true
        feedbackMessage = "已斩杀 · 收入「已掌握」"
        withAnimation(.spring(response: 0.28, dampingFraction: 0.7)) {
            feedbackBannerVisible = true
        }
        feedbackTask = Task {
            try? await Task.sleep(nanoseconds: 1_050_000_000)
            if !Task.isCancelled {
                await MainActor.run {
                    withAnimation(.easeOut(duration: 0.22)) {
                        feedbackBannerVisible = false
                    }
                }
            }
        }

        slideForward = true
        withAnimation(.spring(response: 0.36, dampingFraction: 0.86)) {
            if let idx = queue.firstIndex(where: { $0.id == q.id }) {
                queue.remove(at: idx)
                if currentIndex >= queue.count {
                    currentIndex = max(0, queue.count - 1)
                }
            }
            freeInputText = ""
        }
        if queue.isEmpty {
            store.clearPracticeCheckpoint(for: scopeKey)
        } else {
            saveCheckpoint()
        }
        syncNoteForCurrentQuestion()
    }

    private func removeCurrentFromWrong(question q: Question) {
        autoNextTask?.cancel()
        feedbackTask?.cancel()
        skipNextCountRebuild = true
        store.removeFromWrong(q.id)

        feedbackIsRight = true
        feedbackMessage = "已移出错题本"
        withAnimation(.spring(response: 0.28, dampingFraction: 0.7)) {
            feedbackBannerVisible = true
        }
        feedbackTask = Task {
            try? await Task.sleep(nanoseconds: 1_050_000_000)
            if !Task.isCancelled {
                await MainActor.run {
                    withAnimation(.easeOut(duration: 0.22)) {
                        feedbackBannerVisible = false
                    }
                }
            }
        }

        slideForward = true
        withAnimation(.spring(response: 0.36, dampingFraction: 0.86)) {
            if let idx = queue.firstIndex(where: { $0.id == q.id }) {
                queue.remove(at: idx)
                if currentIndex >= queue.count {
                    currentIndex = max(0, queue.count - 1)
                }
            }
            freeInputText = ""
        }
        if queue.isEmpty {
            store.clearPracticeCheckpoint(for: scopeKey)
        } else {
            saveCheckpoint()
        }
        syncNoteForCurrentQuestion()
    }

    private func restoreFromMastered(question q: Question) {
        autoNextTask?.cancel()
        feedbackTask?.cancel()
        skipNextCountRebuild = true
        store.unmarkMastered(q.id)

        feedbackIsRight = true
        feedbackMessage = "已移出「已掌握」，恢复到刷题队列"
        withAnimation(.spring(response: 0.28, dampingFraction: 0.7)) {
            feedbackBannerVisible = true
        }
        feedbackTask = Task {
            try? await Task.sleep(nanoseconds: 1_050_000_000)
            if !Task.isCancelled {
                await MainActor.run {
                    withAnimation(.easeOut(duration: 0.22)) {
                        feedbackBannerVisible = false
                    }
                }
            }
        }

        slideForward = true
        withAnimation(.spring(response: 0.36, dampingFraction: 0.86)) {
            if let idx = queue.firstIndex(where: { $0.id == q.id }) {
                queue.remove(at: idx)
                if currentIndex >= queue.count {
                    currentIndex = max(0, queue.count - 1)
                }
            }
            freeInputText = ""
        }
        if queue.isEmpty {
            store.clearPracticeCheckpoint(for: scopeKey)
        } else {
            saveCheckpoint()
        }
        syncNoteForCurrentQuestion()
    }

    private func goNext() {
        autoNextTask?.cancel()
        feedbackTask?.cancel()
        aiCoachTask?.cancel()
        followUpTask?.cancel()
        aiCoachTip = ""
        aiCoachLoading = false
        followUpInput = ""
        followUpSending = false
        guard !queue.isEmpty else { return }
        if currentIndex < queue.count - 1 {
            slideForward = true
            feedbackBannerVisible = false
            focusedInput = nil
            withAnimation(.spring(response: 0.36, dampingFraction: 0.86)) {
                currentIndex += 1
                freeInputText = ""
            }
            if let nextQ = currentQuestion, let cached = store.singleMistakeCache[nextQ.id] {
                aiCoachTip = cached
            }
            syncNoteForCurrentQuestion()
            saveCheckpoint()
        } else {
            showSummarySheet = true
            if sessionResult.values.contains(false) && store.aiProactiveEnabled && store.hasValidApiKey {
                store.runDiagnosisInBackground(markUnread: true)
            }
        }
    }

    private func jumpToQuestion(index: Int) {
        guard index >= 0 && index < queue.count else { return }
        showAnswerSheet = false
        guard index != currentIndex else { return }
        autoNextTask?.cancel()
        feedbackTask?.cancel()
        aiCoachTask?.cancel()
        followUpTask?.cancel()
        aiCoachTip = ""
        aiCoachLoading = false
        followUpInput = ""
        followUpSending = false
        slideForward = index > currentIndex
        feedbackBannerVisible = false
        focusedInput = nil
        withAnimation(.spring(response: 0.36, dampingFraction: 0.86)) {
            currentIndex = index
            freeInputText = ""
        }
        if let targetQ = currentQuestion, let cached = store.singleMistakeCache[targetQ.id] {
            aiCoachTip = cached
        }
        syncNoteForCurrentQuestion()
        saveCheckpoint()
    }

    private func goPrev() {
        autoNextTask?.cancel()
        feedbackTask?.cancel()
        aiCoachTask?.cancel()
        followUpTask?.cancel()
        aiCoachTip = ""
        aiCoachLoading = false
        followUpInput = ""
        followUpSending = false
        guard currentIndex > 0 else { return }
        slideForward = false
        feedbackBannerVisible = false
        focusedInput = nil
        withAnimation(.spring(response: 0.36, dampingFraction: 0.86)) {
            currentIndex -= 1
            freeInputText = ""
        }
        if let prevQ = currentQuestion, let cached = store.singleMistakeCache[prevQ.id] {
            aiCoachTip = cached
        }
        syncNoteForCurrentQuestion()
        saveCheckpoint()
    }

    private func sendFollowUp(question q: Question, text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, store.hasValidApiKey, !followUpSending else { return }

        followUpInput = ""
        followUpSending = true
        followUpTask?.cancel()

        var history = store.questionChats[q.id] ?? []
        history.append(CoachMessage(role: "user", content: trimmed))
        let assistantMsg = CoachMessage(role: "assistant", content: "")
        let assistantId = assistantMsg.id
        history.append(assistantMsg)
        store.questionChats[q.id] = history

        let chosen = sessionChosen[q.id] ?? "未记录"
        let effectiveQ = store.allShortAnswerMode ? q.asShortAnswerQuestion() : q
        let sysPrompt = PromptTemplateEngine.renderFollowUpSystem(bank: store.activeBank, question: effectiveQ, chosen: chosen)

        var apiMsgs: [AiService.ChatRequest.Message] = [
            .init(role: "system", content: sysPrompt)
        ]
        if !aiCoachTip.isEmpty {
            apiMsgs.append(.init(role: "assistant", content: aiCoachTip))
        }
        for m in history where m.id != assistantId {
            apiMsgs.append(.init(role: m.role, content: m.content))
        }

        let url = store.apiUrl
        let key = store.apiKey
        let model = store.apiModel

        followUpTask = Task {
            var acc = ""
            var lastPush = Date.distantPast
            do {
                let finalReply = try await AiService.streamChat(
                    urlString: url,
                    apiKey: key,
                    model: model,
                    messages: apiMsgs,
                    maxTokens: 600
                ) { chunk in
                    acc += chunk
                    let now = Date()
                    if now.timeIntervalSince(lastPush) >= 0.06 {
                        lastPush = now
                        let snap = acc
                        Task { @MainActor in
                            if var list = store.questionChats[q.id],
                               let idx = list.firstIndex(where: { $0.id == assistantId }) {
                                list[idx].content = snap
                                store.questionChats[q.id] = list
                            }
                        }
                    }
                }
                await MainActor.run {
                    if var list = store.questionChats[q.id],
                       let idx = list.firstIndex(where: { $0.id == assistantId }) {
                        list[idx].content = finalReply.isEmpty ? acc : finalReply
                        store.questionChats[q.id] = list
                    }
                    followUpSending = false
                }
            } catch {
                await MainActor.run {
                    if var list = store.questionChats[q.id],
                       let idx = list.firstIndex(where: { $0.id == assistantId }) {
                        list[idx].content = "追问失败：\(error.localizedDescription)"
                        store.questionChats[q.id] = list
                    }
                    followUpSending = false
                }
            }
        }
    }
}
