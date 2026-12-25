import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#endif

// MARK: - 1. 全册题库检索（动态全科适配）

struct BankSearchView: View {
    @EnvironmentObject var store: ExamStore
    @State private var query: String = ""
    @State private var selectedChapter: String = "全部"
    @State private var selectedFrequency: String = "全部"
    @State private var onlyWrong: Bool = false
    @State private var onlyNoted: Bool = false

    @Environment(\.colorScheme) private var colorScheme
    private var palette: SurfacePalette { SurfacePalette.forMode(store.themeMode, systemScheme: colorScheme) }

    private var filtered: [Question] {
        let kw = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return store.allQuestions.filter { q in
            if selectedChapter != "全部" && q.chapterId != selectedChapter { return false }
            if store.hasFrequencyTags && selectedFrequency != "全部" && !q.matchesFrequency(selectedFrequency) { return false }
            if onlyWrong && !store.isWrongOrKey(q) { return false }
            if onlyNoted && !store.hasNote(for: q.id) { return false }
            if !kw.isEmpty {
                let noteText = store.note(for: q.id)
                let hay = "\(q.stem) \(q.answer) \(q.explanation) \(q.knowledgePoint) \(q.source) \(q.chapterLabel) \(noteText)".lowercased()
                if !hay.contains(kw) { return false }
            }
            return true
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Picker("章节", selection: $selectedChapter) {
                    Text("全部章节").tag("全部")
                    ForEach(store.activeChapters) { ch in
                        Text("\(ch.label)（\(ch.count)）").tag(ch.id)
                    }
                }
                .frame(maxWidth: 260)

                if store.hasFrequencyTags {
                    Picker("考频", selection: $selectedFrequency) {
                        Text("全部考频").tag("全部")
                        Text("高频").tag("高频")
                        Text("高+中频").tag("高中频")
                        Text("中频").tag("中频")
                        Text("低频").tag("低频")
                    }
                    .frame(maxWidth: 130)
                }

                Toggle("仅看错题/重点", isOn: $onlyWrong)
                    #if os(macOS)
                    .toggleStyle(.checkbox)
                    #else
                    .toggleStyle(.switch)
                    #endif

                Toggle("仅看有笔记", isOn: $onlyNoted)
                    #if os(macOS)
                    .toggleStyle(.checkbox)
                    #else
                    .toggleStyle(.switch)
                    #endif

                Spacer()

                Text("共 \(filtered.count) / \(store.allQuestions.count) 题")
                    .font(.subheadline)
                    .foregroundStyle(palette.textSecondary)
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 12)

            Divider()

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(filtered) { q in
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Text("\(q.chapterLabel) · \(q.source) · \(q.type) · #\(q.id)")
                                    .font(.caption)
                                    .foregroundStyle(palette.textSecondary)
                                if !q.tag.isEmpty {
                                    let c: Color = q.tag.contains("高频") ? .orange : (q.tag.contains("中频") ? .blue : .teal)
                                    Text(q.tag)
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(c)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Capsule().fill(c.opacity(0.14)))
                                }
                                Spacer()
                                if store.isWrongOrKey(q) {
                                    Text("错题/重点")
                                        .font(.caption2.weight(.medium))
                                        .foregroundStyle(Color.orange)
                                    Button("移出错题") {
                                        store.removeFromWrong(q.id)
                                    }
                                    .font(.caption2)
                                    .buttonStyle(.bordered)
                                    .controlSize(.mini)
                                }
                                Button {
                                    store.toggleFavorite(q.id)
                                } label: {
                                    Image(systemName: store.favorites.contains(q.id) ? "star.fill" : "star")
                                        .foregroundStyle(store.favorites.contains(q.id) ? Color.orange : palette.textSecondary)
                                }
                                .buttonStyle(.plain)
                            }

                            MathTextView(
                                rawText: q.stem,
                                fontSize: 15.5,
                                weight: .semibold,
                                color: palette.textPrimary,
                                lineSpacing: 4,
                                selectable: true
                            )

                            if !q.options.isEmpty {
                                VStack(alignment: .leading, spacing: 4) {
                                    ForEach(q.options) { opt in
                                        let isRight = q.type == "多选题" ? q.answer.contains(opt.key) : opt.key == q.answer
                                        MathTextView(
                                            rawText: q.type == "判断题" ? opt.text : "\(opt.key). \(opt.text)",
                                            fontSize: 13.5,
                                            weight: .regular,
                                            color: isRight ? Color.green : palette.textSecondary,
                                            lineSpacing: 3,
                                            selectable: false
                                        )
                                    }
                                }
                            }

                            VStack(alignment: .leading, spacing: 4) {
                                MathTextView(
                                    rawText: "正确答案：\(q.answer)",
                                    fontSize: 13.5,
                                    weight: .semibold,
                                    color: Color.accentColor,
                                    lineSpacing: 3,
                                    selectable: true
                                )
                                MathTextView(
                                    rawText: q.explanation,
                                    fontSize: 13.5,
                                    weight: .regular,
                                    color: palette.textSecondary,
                                    lineSpacing: 4,
                                    selectable: true
                                )
                            }
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(palette.cardHover))

                            let savedNote = store.note(for: q.id).trimmingCharacters(in: .whitespacesAndNewlines)
                            if !savedNote.isEmpty {
                                VStack(alignment: .leading, spacing: 4) {
                                    Label("我的笔记", systemImage: "note.text")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(Color.orange)
                                    Text(savedNote)
                                        .font(.system(size: 13.5))
                                        .foregroundStyle(palette.textPrimary)
                                        .textSelection(.enabled)
                                }
                                .padding(10)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.orange.opacity(0.08)))
                            }
                        }
                        .padding(16)
                        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(palette.cardFill))
                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(palette.cardBorder, lineWidth: 1))
                    }
                }
                .padding(.horizontal, 28)
                .padding(.vertical, 16)
            }
        }
        .background(palette.canvas)
        .navigationTitle("\(store.activeBank.name) · 全册题库")
        .searchable(text: $query, prompt: "搜索 \(store.allQuestions.count) 道题干、答案、知识点或解析")
        .onChange(of: store.activeBankId) { _, _ in selectedChapter = "全部" }
    }
}

// MARK: - 1.5 便签栏（每题笔记直观展示墙）

struct NotesBoardView: View {
    @EnvironmentObject var store: ExamStore
    @State private var query: String = ""
    @State private var selectedChapter: String = "全部"
    @State private var editingQuestionId: Int? = nil
    @State private var editingDraft: String = ""
    @State private var expandedQuestionIds: Set<Int> = []
    @State private var pendingDeleteNoteId: Int? = nil

    @Environment(\.colorScheme) private var colorScheme
    private var palette: SurfacePalette { SurfacePalette.forMode(store.themeMode, systemScheme: colorScheme) }

    private var isDarkAppearance: Bool {
        switch store.themeMode {
        case .dark: return true
        case .light, .beige: return false
        case .system: return colorScheme == .dark
        }
    }

    private var stickyFill: Color {
        if isDarkAppearance {
            return Color(red: 0.20, green: 0.175, blue: 0.125)
        } else if store.themeMode == .beige {
            return Color(red: 0.985, green: 0.955, blue: 0.855)
        } else {
            return Color(red: 1.0, green: 0.982, blue: 0.905)
        }
    }

    private var stickyBorder: Color {
        isDarkAppearance
            ? Color.orange.opacity(0.28)
            : Color.orange.opacity(0.32)
    }

    private var filteredNoted: [Question] {
        let kw = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return store.notedQuestions.filter { q in
            if selectedChapter != "全部" && q.chapterId != selectedChapter { return false }
            if !kw.isEmpty {
                let noteText = store.note(for: q.id)
                let hay = "\(noteText) \(q.stem) \(q.answer) \(q.knowledgePoint) \(q.chapterLabel)".lowercased()
                if !hay.contains(kw) { return false }
            }
            return true
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Picker("章节", selection: $selectedChapter) {
                    Text("全部章节").tag("全部")
                    ForEach(store.activeChapters) { ch in
                        Text(ch.label).tag(ch.id)
                    }
                }
                .frame(maxWidth: 240)

                Spacer()

                Text("共 \(filteredNoted.count) 条便签")
                    .font(.subheadline)
                    .foregroundStyle(palette.textSecondary)
            }
            .padding(.horizontal, 26)
            .padding(.vertical, 12)

            Divider()

            if filteredNoted.isEmpty {
                ContentUnavailableView(
                    store.notedQuestions.isEmpty ? "便签栏还是空的" : "没有找到匹配的便签",
                    systemImage: "note.text",
                    description: Text(store.notedQuestions.isEmpty
                        ? "刷题时点击右上角「笔记」图标写下要点，就会以彩色便签的形式直接展示在这里"
                        : "请尝试更换搜索关键词或切换章节筛选")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 310, maximum: 460), spacing: 16, alignment: .top)],
                        alignment: .leading,
                        spacing: 16
                    ) {
                        ForEach(filteredNoted) { q in
                            stickyNoteCard(for: q)
                        }
                    }
                    .padding(.horizontal, 26)
                    .padding(.vertical, 20)
                }
                .adaptiveSoftScrollEdge()
            }
        }
        .background(palette.canvas)
        .navigationTitle("\(store.activeBank.name) · 笔记便签栏")
        .searchable(text: $query, prompt: "搜索便签内容、题干或知识点")
        .onChange(of: store.activeBankId) { _, _ in
            selectedChapter = "全部"
            editingQuestionId = nil
        }
        .alert("确认删除这条便签笔记？", isPresented: Binding(
            get: { pendingDeleteNoteId != nil },
            set: { if !$0 { pendingDeleteNoteId = nil } }
        )) {
            Button("取消", role: .cancel) { pendingDeleteNoteId = nil }
            Button("删除", role: .destructive) {
                if let qid = pendingDeleteNoteId {
                    if editingQuestionId == qid { editingQuestionId = nil }
                    store.saveNote("", for: qid)
                }
                pendingDeleteNoteId = nil
            }
        } message: {
            Text("仅删除该题的个人笔记，不会删除原题。")
        }
    }

    @ViewBuilder
    private func stickyNoteCard(for q: Question) -> some View {
        let isEditing = editingQuestionId == q.id
        let isExpanded = expandedQuestionIds.contains(q.id)

        VStack(alignment: .leading, spacing: 0) {
            // 便签顶部暖色装饰边条
            Rectangle()
                .fill(LinearGradient(
                    colors: [Color.orange.opacity(0.85), Color.yellow.opacity(0.75)],
                    startPoint: .leading,
                    endPoint: .trailing
                ))
                .frame(height: 4)

            VStack(alignment: .leading, spacing: 12) {
                // 便签头部：章节标签 + 编辑/删除操作
                HStack(spacing: 8) {
                    Text("\(q.chapterLabel) · \(q.type) · #\(q.id)")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Color.orange)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Color.orange.opacity(0.14)))

                    Spacer()

                    Button {
                        withAnimation(.easeOut(duration: 0.18)) {
                            if isEditing {
                                store.saveNote(editingDraft, for: q.id)
                                editingQuestionId = nil
                            } else {
                                if let prevId = editingQuestionId {
                                    store.saveNote(editingDraft, for: prevId)
                                }
                                editingDraft = store.note(for: q.id)
                                editingQuestionId = q.id
                            }
                        }
                    } label: {
                        Text(isEditing ? "完成" : "编辑")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(isEditing ? Color.accentColor : palette.textSecondary)
                    }
                    .buttonStyle(.plain)

                    Button {
                        pendingDeleteNoteId = q.id
                    } label: {
                        Image(systemName: "trash")
                            .font(.caption)
                            .foregroundStyle(palette.textSecondary.opacity(0.8))
                    }
                    .buttonStyle(.plain)
                    .help("删除便签")
                }

                // 便签正文（直接展示，点击「编辑」或双击可就地修改并自动保存）
                if isEditing {
                    TextEditor(text: $editingDraft)
                        .font(.system(size: 15.5))
                        .foregroundStyle(palette.textPrimary)
                        .scrollContentBackground(.hidden)
                        .frame(minHeight: 110, maxHeight: 220)
                        .padding(8)
                        .onChange(of: editingDraft) { _, newVal in
                            if !newVal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                store.saveNote(newVal, for: q.id)
                            }
                        }
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(palette.canvas.opacity(0.65))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(Color.orange.opacity(0.55), lineWidth: 1.2)
                        )
                } else {
                    MathTextView(
                        rawText: store.note(for: q.id),
                        fontSize: 15.5,
                        weight: .regular,
                        color: palette.textPrimary,
                        lineSpacing: 5,
                        selectable: true
                    )
                    .frame(maxWidth: .infinity, minHeight: 42, alignment: .topLeading)
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) {
                        if let prevId = editingQuestionId {
                            store.saveNote(editingDraft, for: prevId)
                        }
                        editingDraft = store.note(for: q.id)
                        editingQuestionId = q.id
                    }
                }

                Divider()
                    .overlay(Color.orange.opacity(0.18))

                // 关联原题区（默认显示精简题干，一键展开完整原题与标准答案解析）
                VStack(alignment: .leading, spacing: 8) {
                    Button {
                        withAnimation(.easeOut(duration: 0.2)) {
                            if isExpanded {
                                expandedQuestionIds.remove(q.id)
                            } else {
                                expandedQuestionIds.insert(q.id)
                            }
                        }
                    } label: {
                        HStack(alignment: .top, spacing: 6) {
                            Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(palette.textSecondary)
                                .padding(.top, 3)
                            Text(q.stem)
                                .font(.caption)
                                .foregroundStyle(palette.textSecondary)
                                .lineLimit(isExpanded ? nil : 2)
                                .multilineTextAlignment(.leading)
                            Spacer(minLength: 4)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if isExpanded {
                        VStack(alignment: .leading, spacing: 6) {
                            if !q.options.isEmpty {
                                ForEach(q.options) { opt in
                                    let isRight = q.type == "多选题" ? q.answer.contains(opt.key) : opt.key == q.answer
                                    MathTextView(
                                        rawText: q.type == "判断题" ? opt.text : "\(opt.key). \(opt.text)",
                                        fontSize: 12.5,
                                        weight: isRight ? .semibold : .regular,
                                        color: isRight ? Color.green : palette.textSecondary,
                                        lineSpacing: 2,
                                        selectable: false
                                    )
                                }
                            }

                            MathTextView(
                                rawText: "正确答案：\(q.effectiveAnswer(allShortAnswer: store.allShortAnswerMode))",
                                fontSize: 13,
                                weight: .semibold,
                                color: Color.accentColor,
                                lineSpacing: 3,
                                selectable: true
                            )
                            .padding(.top, 2)

                            MathTextView(
                                rawText: q.explanation,
                                fontSize: 12.5,
                                weight: .regular,
                                color: palette.textSecondary,
                                lineSpacing: 3,
                                selectable: true
                            )
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(palette.canvas.opacity(0.60))
                        )
                    }
                }
            }
            .padding(16)
        }
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(stickyFill)
        )
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(stickyBorder, lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(isDarkAppearance ? 0.22 : 0.06), radius: 8, y: 3)
    }
}

// MARK: - 2. 刷题记录与统计（动态全科适配）

struct StatsView: View {
    @EnvironmentObject var store: ExamStore
    let onGoAi: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    private var palette: SurfacePalette { SurfacePalette.forMode(store.themeMode, systemScheme: colorScheme) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(spacing: 14) {
                    statCard(title: "全册总题量", value: "\(store.allQuestions.count)")
                    statCard(title: "错题/重点", value: "\(store.wrongQuestions.count)")
                    statCard(title: "已收藏", value: "\(store.favorites.count)")
                    statCard(title: "本机刷题次数", value: "\(store.totalAttempts)")
                }

                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Text("\(store.activeBank.name) · 章节薄弱度分布")
                            .font(.headline)
                            .foregroundStyle(palette.textPrimary)
                        Spacer()
                        Button {
                            onGoAi()
                        } label: {
                            Label("查看 AI 诊断仪表盘", systemImage: "wand.and.stars")
                        }
                        .buttonStyle(.borderedProminent)
                    }

                    ForEach(store.activeChapters) { ch in
                        let chQs = store.allQuestions.filter { $0.chapterId == ch.id }
                        let chWr = chQs.filter { store.isWrongOrKey($0) }
                        let pct = chQs.isEmpty ? 0.0 : Double(chWr.count) / Double(chQs.count)

                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(ch.label)
                                    .font(.callout.weight(.medium))
                                    .foregroundStyle(palette.textPrimary)
                                Spacer()
                                Text("错题/重点 \(chWr.count) / \(chQs.count) 题（\(Int(round(pct * 100)))%）")
                                    .font(.subheadline)
                                    .foregroundStyle(palette.textSecondary)
                            }
                            ProgressView(value: pct)
                                .tint(.orange)
                        }
                    }
                }
                .padding(20)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(palette.cardFill))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(palette.cardBorder, lineWidth: 1))
            }
            .frame(maxWidth: 780)
            .frame(maxWidth: .infinity)
            .padding(28)
        }
        .background(palette.canvas)
        .navigationTitle("刷题记录")
    }

    private func statCard(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption)
                .foregroundStyle(palette.textSecondary)
            Text(value)
                .font(.title.weight(.semibold).monospacedDigit())
                .foregroundStyle(palette.textPrimary)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(palette.cardFill))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(palette.cardBorder, lineWidth: 1))
    }
}

// MARK: - 3. 设置、科目管理与结构化 Skill 模板

struct SettingsView: View {
    @EnvironmentObject var store: ExamStore
    let onGoImport: () -> Void

    @State private var testStatus: String = ""
    @State private var isTesting: Bool = false
    @State private var showClearConfirm: Bool = false
    @State private var showResetWrongConfirm: Bool = false
    @State private var showRenderedPreview: Bool = false
    @State private var pendingDeleteBank: CourseBank? = nil
    @State private var showSyncFolderPicker: Bool = false

    @Environment(\.colorScheme) private var colorScheme
    private var palette: SurfacePalette { SurfacePalette.forMode(store.themeMode, systemScheme: colorScheme) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                // iCloud 云盘跨端同步（免开发者账号，Mac ↔ iPad 双向自动合并）
                GroupBox("iCloud 云盘跨端同步（Mac ↔ iPad）") {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 10) {
                            Image(systemName: store.isCloudSyncConfigured ? "icloud.and.arrow.up.fill" : "icloud")
                                .font(.title3)
                                .foregroundStyle(store.isCloudSyncConfigured ? Color.accentColor : Color.secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(store.isCloudSyncConfigured ? "已绑定目录：\(store.cloudSyncFolderName)" : "尚未绑定同步目录")
                                        .font(.callout.weight(.semibold))
                                    if store.isCloudSyncing {
                                        ProgressView()
                                            .controlSize(.small)
                                    }
                                }
                                Text(store.isCloudSyncConfigured
                                     ? (store.cloudSyncStatus.isEmpty ? store.cloudSyncFolderPath : store.cloudSyncStatus)
                                     : "在 Mac 与 iPad 上分别选中 iCloud 云盘里的同一个文件夹（如 BaitizhanSync）即可自动双向同步")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                            Spacer()
                        }

                        if !store.cloudSyncError.isEmpty {
                            Text(store.cloudSyncError)
                                .font(.caption)
                                .foregroundStyle(Color.red)
                                .padding(8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(RoundedRectangle(cornerRadius: 8).fill(palette.wrongFill))
                        }

                        if store.isCloudSyncConfigured {
                            Toggle("自动双向同步（启动 / 切回前台自动拉取，答题后自动推送）", isOn: $store.cloudAutoSyncEnabled)
                                .toggleStyle(.switch)
                        }

                        AdaptiveGlassGroup(spacing: 10) {
                            HStack(spacing: 10) {
                                if store.isCloudSyncConfigured {
                                    Button {
                                        store.syncWithCloudDrive(trigger: "manual")
                                    } label: {
                                        Label(store.isCloudSyncing ? "同步中…" : "立即双向同步", systemImage: "arrow.triangle.2.circlepath")
                                    }
                                    .adaptiveGlassButton(prominent: true)
                                    .disabled(store.isCloudSyncing)

                                    Button("更换目录") {
                                        pickSyncFolder()
                                    }
                                    .adaptiveGlassButton(prominent: false)
                                    .disabled(store.isCloudSyncing)

                                    Spacer()

                                    Button("断开同步", role: .destructive) {
                                        store.unbindCloudSyncFolder()
                                    }
                                    .buttonStyle(.bordered)
                                    .disabled(store.isCloudSyncing)
                                } else {
                                    Button {
                                        pickSyncFolder()
                                    } label: {
                                        Label("选择 iCloud 云盘同步文件夹…", systemImage: "folder.badge.plus")
                                    }
                                    .adaptiveGlassButton(prominent: true)
                                    Spacer()
                                }
                            }
                        }

                        Text("同步范围：全部科目题库、刷题记录、错题本、已掌握、收藏夹、AI 诊断报告与刷题断点。为保护隐私，API Key 仅保留在本机，不会上传到云盘。")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .padding(10)
                }

                // 科目与题库管理
                GroupBox("全科题库管理（共 \(store.banks.count) 个科目）") {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(store.banks) { bank in
                            HStack(spacing: 12) {
                                Image(systemName: bank.icon)
                                    .foregroundStyle(bank.id == store.activeBankId ? Color.accentColor : Color.secondary)
                                    .frame(width: 22)
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(bank.name)
                                            .font(.callout.weight(.semibold))
                                        if bank.id == store.activeBankId {
                                            Text("当前")
                                                .font(.caption2.weight(.bold))
                                                .foregroundStyle(Color.accentColor)
                                                .padding(.horizontal, 6).padding(.vertical, 1)
                                                .background(Capsule().fill(Color.accentColor.opacity(0.14)))
                                        }
                                        if bank.isBuiltIn {
                                            Text("内置")
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    Text("\(bank.questionCount) 题 · \(bank.domainDescription)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer()
                                if bank.id != store.activeBankId {
                                    Button("切换") { store.selectBank(bank.id) }
                                        .buttonStyle(.bordered)
                                        .controlSize(.small)
                                }
                                if !bank.isBuiltIn {
                                    Button(role: .destructive) {
                                        pendingDeleteBank = bank
                                    } label: {
                                        Image(systemName: "trash")
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                }
                            }
                            .padding(.vertical, 4)
                        }

                        Divider()

                        HStack {
                            Spacer()
                            Button {
                                onGoImport()
                            } label: {
                                Label("AI 智能导入新科目 / 题库", systemImage: "plus.circle.fill")
                            }
                            .buttonStyle(.borderedProminent)
                        }
                    }
                    .padding(10)
                }

                // 外观与刷题偏好
                GroupBox("外观与刷题偏好") {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack {
                            Text("背景主题")
                            Spacer()
                            Picker("", selection: $store.themeMode) {
                                ForEach(AppThemeMode.allCases) { m in
                                    Text(m.title).tag(m)
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.segmented)
                            .frame(width: 320)
                        }

                        Toggle("答对后自动切下一题", isOn: $store.autoNext)

                        HStack {
                            Text("答对后停留时间")
                            Spacer()
                            Slider(value: $store.delaySeconds, in: 0.5...5.0, step: 0.5)
                                .frame(width: 200)
                                .disabled(!store.autoNext)
                            Text(String(format: "%.1f 秒", store.delaySeconds))
                                .monospacedDigit()
                                .frame(width: 52, alignment: .trailing)
                        }
                    }
                    .padding(10)
                }

                // AI API 配置
                GroupBox("AI 模型 API 配置（OpenAI 兼容格式）") {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(spacing: 8) {
                            Text("快捷预设：")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            ForEach(ApiPreset.all) { p in
                                Button(p.name) {
                                    store.apiUrl = p.url
                                    store.apiModel = p.model
                                    testStatus = "已填入 \(p.name) 预设，请粘贴你的 API Key"
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }

                        VStack(alignment: .leading, spacing: 6) {
                            Text("接口地址（支持直接填 Base URL 如 .../compatible-mode/v1 或完整 /chat/completions）").font(.caption).foregroundStyle(.secondary)
                            TextField("https://dashscope.aliyuncs.com/compatible-mode/v1", text: $store.apiUrl)
                                .textFieldStyle(.roundedBorder)
                        }

                        VStack(alignment: .leading, spacing: 6) {
                            Text("API Key").font(.caption).foregroundStyle(.secondary)
                            SecureField("sk-...", text: $store.apiKey)
                                .textFieldStyle(.roundedBorder)
                        }

                        VStack(alignment: .leading, spacing: 6) {
                            Text("模型名称").font(.caption).foregroundStyle(.secondary)
                            TextField("deepseek-chat", text: $store.apiModel)
                                .textFieldStyle(.roundedBorder)
                        }

                        Toggle("AI 主动伴学（答错即时点拨 + 每错 3 题 / 进诊断页自动分析）", isOn: $store.aiProactiveEnabled)
                            .toggleStyle(.switch)

                        HStack(spacing: 12) {
                            Button {
                                runTest()
                            } label: {
                                if isTesting { ProgressView().controlSize(.small) }
                                else { Label("测试连通性", systemImage: "bolt.horizontal.fill") }
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(isTesting)

                            if !testStatus.isEmpty {
                                Text(testStatus)
                                    .font(.callout)
                                    .foregroundStyle(testStatus.hasPrefix("✅") ? Color.green : Color.secondary)
                            }
                        }
                    }
                    .padding(10)
                }

                // 固定结构 · 变量化 Skill 模板
                GroupBox("全科 AI 诊断 Skill 主模板（固定输出结构 · 自动填充科目变量）") {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("可用变量（切换或导入不同科目时自动替换，5 大仪表盘协议标签保持不变）：")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 155), spacing: 6)], alignment: .leading, spacing: 6) {
                            ForEach(PromptTemplateEngine.availableVariables, id: \.token) { v in
                                HStack(spacing: 4) {
                                    Text(v.token)
                                        .font(.system(.caption2, design: .monospaced).weight(.semibold))
                                        .foregroundStyle(Color.accentColor)
                                    Text(v.desc)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(RoundedRectangle(cornerRadius: 6).fill(Color.accentColor.opacity(0.08)))
                            }
                        }

                        TextEditor(text: $store.systemPrompt)
                            .font(.system(.callout, design: .monospaced))
                            .frame(height: 190)
                            .padding(4)
                            .background(RoundedRectangle(cornerRadius: 8).strokeBorder(palette.cardBorder))

                        DisclosureGroup("预览当前科目《\(store.activeBank.name)》变量填充后的最终系统提示词", isExpanded: $showRenderedPreview) {
                            Text(store.renderedSystemPrompt)
                                .font(.system(.caption, design: .monospaced))
                                .foregroundStyle(palette.textSecondary)
                                .textSelection(.enabled)
                                .padding(12)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(RoundedRectangle(cornerRadius: 8).fill(palette.canvas.opacity(0.65)))
                        }
                        .font(.caption.weight(.medium))

                        HStack {
                            Spacer()
                            Button("恢复默认全科 Skill 模板") {
                                store.systemPrompt = ExamStore.defaultSystemPrompt
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                    .padding(10)
                }

                // 数据管理
                HStack(spacing: 12) {
                    Spacer()
                    Button("重置《\(store.activeBank.name)》错题本（\(store.wrongQuestions.count) 题）", role: .destructive) {
                        showResetWrongConfirm = true
                    }
                    .buttonStyle(.bordered)
                    .disabled(store.wrongQuestions.isEmpty)

                    Button("清空《\(store.activeBank.name)》本机刷题记录", role: .destructive) {
                        showClearConfirm = true
                    }
                    .buttonStyle(.bordered)
                }
            }
            .frame(maxWidth: 780)
            .frame(maxWidth: .infinity)
            .padding(28)
        }
        .background(palette.canvas)
        .navigationTitle("设置")
        #if !os(macOS)
        .fileImporter(
            isPresented: $showSyncFolderPicker,
            allowedContentTypes: [.folder],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                if let url = urls.first {
                    store.bindCloudSyncFolder(url)
                }
            case .failure(let err):
                store.cloudSyncError = "选择同步目录失败：\(err.localizedDescription)"
            }
        }
        #endif
        .alert("确认清空《\(store.activeBank.name)》刷题记录？", isPresented: $showClearConfirm) {
            Button("取消", role: .cancel) {}
            Button("确定清空", role: .destructive) { store.clearHistory() }
        } message: {
            Text("仅清空当前科目的答题记录与 AI 诊断缓存，不会删除题库本身。")
        }
        .alert("确认重置《\(store.activeBank.name)》错题本？", isPresented: $showResetWrongConfirm) {
            Button("取消", role: .cancel) {}
            Button("确定重置", role: .destructive) { store.resetWrongBook() }
        } message: {
            Text("将把当前 \(store.wrongQuestions.count) 道错题全部移出错题本（保留题库与历史答题次数，后续再次答错会自动重新收录）。")
        }
        .alert("确认删除科目《\(pendingDeleteBank?.name ?? "")》？", isPresented: Binding(
            get: { pendingDeleteBank != nil },
            set: { if !$0 { pendingDeleteBank = nil } }
        )) {
            Button("取消", role: .cancel) { pendingDeleteBank = nil }
            Button("删除科目", role: .destructive) {
                if let b = pendingDeleteBank {
                    store.deleteBank(b.id)
                }
                pendingDeleteBank = nil
            }
        } message: {
            Text("删除后该科目的题库与刷题记录将从本机移除，无法恢复。")
        }
    }

    private func pickSyncFolder() {
        #if os(macOS)
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "设为同步目录"
        panel.message = "建议在「iCloud 云盘」中新建或选中一个专用文件夹（例如 BaitizhanSync）"
        let icloudDrive = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs")
        if FileManager.default.fileExists(atPath: icloudDrive.path) {
            panel.directoryURL = icloudDrive
        }
        if panel.runModal() == .OK, let url = panel.url {
            store.bindCloudSyncFolder(url)
        }
        #else
        showSyncFolderPicker = true
        #endif
    }

    private func runTest() {
        guard !store.apiKey.trimmingCharacters(in: .whitespaces).isEmpty else {
            testStatus = "请先填写 API Key"
            return
        }
        isTesting = true
        testStatus = "正在测试连接…"
        Task {
            do {
                let res = try await AiService.send(
                    urlString: store.apiUrl,
                    apiKey: store.apiKey,
                    model: store.apiModel,
                    systemPrompt: "",
                    userPrompt: "请仅回复：连接成功",
                    maxTokens: 32
                )
                testStatus = "✅ 连接成功（\(res.prefix(24))）"
            } catch {
                testStatus = "❌ \(error.localizedDescription)"
            }
            isTesting = false
        }
    }
}
