import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

@main
struct AIExamMacApp: App {
    @StateObject private var store = ExamStore()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootSplitView()
                .environmentObject(store)
                #if os(macOS)
                .frame(minWidth: 960, minHeight: 650)
                #endif
                .preferredColorScheme(store.themeMode.preferredScheme)
                .onAppear {
                    #if os(macOS)
                    LocalControlServer.shared.start(store: store)
                    #endif
                    if store.isCloudSyncConfigured && store.cloudAutoSyncEnabled {
                        store.startCloudSyncMonitoring()
                        store.syncWithCloudDrive(trigger: "launch")
                    }
                }
                #if os(macOS)
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    if store.isCloudSyncConfigured && store.cloudAutoSyncEnabled {
                        store.startCloudSyncMonitoring()
                        store.syncWithCloudDrive(trigger: "foreground")
                    }
                }
                #else
                .onChange(of: scenePhase) { _, newPhase in
                    if newPhase == .active {
                        if store.isCloudSyncConfigured && store.cloudAutoSyncEnabled {
                            store.startCloudSyncMonitoring()
                            store.syncWithCloudDrive(trigger: "foreground")
                        }
                    } else if newPhase == .background {
                        // iOS/iPadOS 进入后台前必须注销 NSFilePresenter，避免被系统挂起时强杀
                        store.stopCloudSyncMonitoring()
                    }
                }
                #endif
        }
        #if os(macOS)
        .windowToolbarStyle(.unified)
        .defaultSize(width: 1160, height: 780)
        #endif
    }
}

struct RootSplitView: View {
    @EnvironmentObject var store: ExamStore
    @State private var selection: SidebarDestination? = .slashAll
    @State private var showBankSwitcher: Bool = false

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                Section("题库分类") {
                    sidebarRow(title: "全部题目", subtitle: "待刷 \(store.activePracticeQuestions.count) 题", icon: "books.vertical")
                        .tag(SidebarDestination.slashAll)

                    ForEach(store.activeChapters) { ch in
                        let rem = store.remainingCountForChapter(ch.id)
                        sidebarRow(title: ch.label, subtitle: rem == ch.count ? "\(ch.count) 题" : "待刷 \(rem) / \(ch.count) 题", icon: ch.icon)
                            .tag(SidebarDestination.slashChapter(ch.id, ch.label))
                    }
                }

                if store.hasFrequencyTags {
                    Section("按考频刷题") {
                        sidebarRow(
                            title: "高频题",
                            subtitle: "待刷 \(store.remainingCountForFrequency("高频")) / \(store.totalCountForFrequency("高频")) 题",
                            icon: "flame.fill"
                        )
                        .tag(SidebarDestination.slashFrequency("高频"))

                        sidebarRow(
                            title: "中频题",
                            subtitle: "待刷 \(store.remainingCountForFrequency("中频")) / \(store.totalCountForFrequency("中频")) 题",
                            icon: "bolt.fill"
                        )
                        .tag(SidebarDestination.slashFrequency("中频"))

                        sidebarRow(
                            title: "低频题",
                            subtitle: "待刷 \(store.remainingCountForFrequency("低频")) / \(store.totalCountForFrequency("低频")) 题",
                            icon: "leaf.fill"
                        )
                        .tag(SidebarDestination.slashFrequency("低频"))

                        sidebarRow(
                            title: "高+中频冲刺",
                            subtitle: "待刷 \(store.remainingCountForFrequency("高中频")) / \(store.totalCountForFrequency("高中频")) 题",
                            icon: "scope"
                        )
                        .tag(SidebarDestination.slashFrequency("高中频"))
                    }
                }

                Section("错题与掌握") {
                    let wrongCnt = store.wrongQuestions.count
                    let tierCnt = store.wrongTierCount
                    let wrongSub = (wrongCnt > 0 && tierCnt > 1) ? "\(wrongCnt) 题 · \(tierCnt) 级" : "\(wrongCnt) 题"
                    sidebarRow(title: "错题本", subtitle: wrongSub, icon: "exclamationmark.triangle")
                        .tag(SidebarDestination.slashWrong)
                    sidebarRow(title: "已掌握", subtitle: "\(store.masteredQuestions.count) 题", icon: "checkmark.seal.fill")
                        .tag(SidebarDestination.slashMastered)
                    sidebarRow(title: "收藏", subtitle: "\(store.favorites.count) 题", icon: "star")
                        .tag(SidebarDestination.slashFavorites)
                    sidebarRow(title: "笔记", subtitle: "\(store.notedQuestions.count) 条便签", icon: "note.text")
                        .tag(SidebarDestination.slashNoted)
                    sidebarRow(title: "全册检索", subtitle: "关键词查找", icon: "magnifyingglass")
                        .tag(SidebarDestination.bankSearch)
                }

                Section("模拟考试") {
                    sidebarRow(title: "考试模式", subtitle: "随机抽题组卷", icon: "pencil.and.list.clipboard")
                        .tag(SidebarDestination.examMode)
                    sidebarRow(
                        title: "考试记录",
                        subtitle: store.examRecords.isEmpty
                            ? "暂无成绩记录"
                            : String(format: "%d 次 · 均分 %.0f%%", store.examRecords.count, store.averageExamPercentage ?? 0),
                        icon: "chart.xyaxis.line"
                    )
                        .tag(SidebarDestination.examHistory)
                }

                Section("分析与管理") {
                    sidebarRow(title: "刷题记录", subtitle: "累计 \(store.totalAttempts) 次", icon: "chart.bar")
                        .tag(SidebarDestination.stats)
                    sidebarRow(
                        title: "AI 诊断",
                        subtitle: store.isAutoDiagnosing ? "正在自动分析..." : (store.hasUnreadAiReport ? "有新诊断建议 ✨" : "可视化仪表盘"),
                        icon: "wand.and.stars",
                        showDot: store.hasUnreadAiReport
                    )
                        .tag(SidebarDestination.aiDiagnosis)
                    sidebarRow(title: "导入题库", subtitle: "AI 识别全科", icon: "square.and.arrow.down")
                        .tag(SidebarDestination.importBank)
                    sidebarRow(title: "设置", subtitle: "API · 模板 · 科目", icon: "gearshape")
                        .tag(SidebarDestination.settings)
                }
            }
            .listStyle(.sidebar)
            .adaptiveSoftScrollEdge()
            #if !os(macOS)
            .navigationTitle("百题斩")
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .safeAreaInset(edge: .bottom, spacing: 0) {
                Button {
                    showBankSwitcher.toggle()
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: store.activeBank.icon)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                            .frame(width: 30, height: 30)
                            .background(Circle().fill(Color.accentColor.opacity(0.16)))

                        VStack(alignment: .leading, spacing: 1) {
                            Text(store.banks.isEmpty ? "请导入题库" : store.activeBank.name)
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Text(store.banks.isEmpty ? "点击导入第一个科目" : "共 \(store.allQuestions.count) 题 · 切换题库")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity)
                    .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                .buttonStyle(.plain)
                .adaptiveGlassSurface(cornerRadius: 16, interactive: true)
                .padding(.horizontal, 12)
                .padding(.top, 6)
                .padding(.bottom, 10)
                .popover(isPresented: $showBankSwitcher, arrowEdge: .top) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("切换科目题库")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 8)
                                .padding(.top, 4)

                            ForEach(store.banks) { bank in
                                let isCurrent = bank.id == store.activeBankId
                                Button {
                                    store.selectBank(bank.id)
                                    if case .slashChapter = selection {
                                        selection = .slashAll
                                    } else if case .slashFrequency = selection, !store.hasFrequencyTags {
                                        selection = .slashAll
                                    }
                                    showBankSwitcher = false
                                } label: {
                                    HStack(spacing: 10) {
                                        Image(systemName: bank.icon)
                                            .font(.system(size: 14))
                                            .foregroundStyle(isCurrent ? Color.accentColor : Color.secondary)
                                            .frame(width: 20)
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text(bank.name)
                                                .font(.callout.weight(isCurrent ? .semibold : .regular))
                                                .foregroundStyle(.primary)
                                            Text("\(bank.questionCount) 题")
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        if isCurrent {
                                            Image(systemName: "checkmark")
                                                .font(.caption.weight(.bold))
                                                .foregroundStyle(Color.accentColor)
                                        }
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 7)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(isCurrent ? Color.accentColor.opacity(0.12) : Color.clear))
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }

                            Divider()
                                .padding(.vertical, 2)

                            Button {
                                showBankSwitcher = false
                                selection = .importBank
                            } label: {
                                Label("AI 智能导入新科目 / 题库…", systemImage: "plus.circle.fill")
                                    .font(.callout.weight(.medium))
                                    .foregroundStyle(Color.accentColor)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(10)
                        .frame(width: 240)
                    }
            }
            .navigationSplitViewColumnWidth(min: 225, ideal: 248, max: 295)
        } detail: {
            detailContent
                #if !os(macOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
        }
        .onChange(of: selection) { _, newVal in
            if let v = newVal {
                store.currentNavigation = v
            }
        }
        .onChange(of: store.externalNavigationRequest) { _, req in
            if let req {
                selection = req
                store.currentNavigation = req
                store.externalNavigationRequest = nil
            }
        }
    }

    @ViewBuilder
    private var detailContent: some View {
        switch selection ?? .slashAll {
        case .slashAll:
            SlashPracticeView(
                scopeTitle: "\(store.activeBank.name) · 全部题目",
                baseQuestions: store.activePracticeQuestions,
                onGoAi: { selection = .aiDiagnosis },
                onGoImport: { selection = .importBank },
                onGoSettings: { selection = .settings }
            )
        case .slashChapter(let chId, let title):
            SlashPracticeView(
                scopeTitle: "\(store.activeBank.name) · \(title)",
                baseQuestions: store.activePracticeQuestions.filter { $0.chapterId == chId },
                onGoAi: { selection = .aiDiagnosis },
                onGoImport: { selection = .importBank },
                onGoSettings: { selection = .settings }
            )
        case .slashFrequency(let freq):
            let title: String = {
                switch freq {
                case "高频": return "高频题"
                case "中频": return "中频题"
                case "低频": return "低频题"
                case "高中频": return "高+中频冲刺"
                default: return "\(freq)题"
                }
            }()
            SlashPracticeView(
                scopeTitle: "\(store.activeBank.name) · \(title)",
                baseQuestions: store.practiceQuestionsForFrequency(freq),
                lockedFrequency: freq,
                onGoAi: { selection = .aiDiagnosis },
                onGoImport: { selection = .importBank },
                onGoSettings: { selection = .settings }
            )
        case .slashWrong:
            SlashPracticeView(
                scopeTitle: "\(store.activeBank.name) · 错题本",
                baseQuestions: store.wrongQuestions,
                isWrongScope: true,
                onGoAi: { selection = .aiDiagnosis },
                onGoImport: { selection = .importBank },
                onGoSettings: { selection = .settings }
            )
        case .slashMastered:
            SlashPracticeView(
                scopeTitle: "\(store.activeBank.name) · 已掌握",
                baseQuestions: store.masteredQuestions,
                isMasteredScope: true,
                onGoAi: { selection = .aiDiagnosis },
                onGoImport: { selection = .importBank },
                onGoSettings: { selection = .settings }
            )
        case .slashFavorites:
            SlashPracticeView(
                scopeTitle: "\(store.activeBank.name) · 收藏",
                baseQuestions: store.allQuestions.filter { store.favorites.contains($0.id) },
                onGoAi: { selection = .aiDiagnosis },
                onGoImport: { selection = .importBank },
                onGoSettings: { selection = .settings }
            )
        case .slashNoted:
            NotesBoardView()
        case .bankSearch:
            BankSearchView()
        case .examMode:
            ExamModeView(
                onGoImport: { selection = .importBank },
                onGoHistory: { selection = .examHistory }
            )
        case .examHistory:
            ExamHistoryView { selection = .examMode }
        case .stats:
            StatsView { selection = .aiDiagnosis }
        case .aiDiagnosis:
            AiDiagnosisView { selection = .settings }
        case .importBank:
            BankImportView(
                onGoSettings: { selection = .settings },
                onImportedAndSwitch: { selection = .slashAll }
            )
        case .settings:
            SettingsView { selection = .importBank }
        }
    }

    private func sidebarRow(title: String, subtitle: String, icon: String, showDot: Bool = false) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.body)
                .foregroundStyle(showDot ? Color.accentColor : Color.secondary)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.body)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(showDot ? Color.accentColor : Color.secondary)
            }
            if showDot {
                Spacer()
                Circle()
                    .fill(Color.accentColor)
                    .frame(width: 7, height: 7)
            }
        }
        .padding(.vertical, 2)
    }
}
