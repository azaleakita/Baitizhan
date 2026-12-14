import AppKit
import SwiftUI
import Combine
import Foundation
import Network

// MARK: - Data Models

struct TaskStep: Codable, Identifiable, Equatable {
    var id: String
    var timeRange: String
    var text: String
    var done: Bool
}

struct TaskBlock: Codable, Identifiable, Equatable {
    var id: String
    var shortLabel: String
    var dayLabel: String
    var date: String?
    var timeRange: String
    var durationMinutes: Int?
    var title: String
    var steps: [TaskStep]
}

struct TasksConfig: Codable, Equatable {
    var activeBlockId: String
    var blocks: [TaskBlock]
}

struct ProjectEntry: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    var menuBarLabel: String
    var tasksFile: String
}

struct AppState: Codable, Equatable {
    var activeProject: String
    var projects: [ProjectEntry]
}

enum AppPaths {
    static var supportDir: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("TaskSlip", isDirectory: true)
    }

    static var projectsDir: URL {
        supportDir.appendingPathComponent("projects", isDirectory: true)
    }

    static var stateURL: URL {
        supportDir.appendingPathComponent("state.json")
    }

    static var runtimeURL: URL {
        supportDir.appendingPathComponent("runtime.json")
    }

    static var lockURL: URL {
        supportDir.appendingPathComponent("taskslip.lock")
    }

    static func sanitizeSlug(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .unicodeScalars
            .map { allowed.contains($0) ? Character($0) : "-" }
        let str = String(cleaned).replacingOccurrences(of: "--", with: "-").trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return str.isEmpty ? "project" : str
    }
}

enum SlipDisplayMode: String {
    case compact
    case expanded
    case mini
}

// MARK: - Time Helpers

struct TimeUtils {
    static func parseHHMM(_ str: String, on baseDate: Date = Date()) -> Date? {
        let trimmed = str.trimmingCharacters(in: .whitespaces)
        let parts = trimmed.split(separator: ":")
        guard parts.count == 2,
              let h = Int(parts[0]), (0...23).contains(h),
              let m = Int(parts[1]), (0...59).contains(m) else { return nil }
        var cal = Calendar.current
        cal.timeZone = TimeZone.current
        var comps = cal.dateComponents([.year, .month, .day], from: baseDate)
        comps.hour = h
        comps.minute = m
        comps.second = 0
        return cal.date(from: comps)
    }

    static func parseRange(_ range: String, on baseDate: Date = Date()) -> (Date, Date)? {
        let normalized = range
            .replacingOccurrences(of: "—", with: "-")
            .replacingOccurrences(of: "–", with: "-")
            .replacingOccurrences(of: "~", with: "-")
        let parts = normalized.split(separator: "-").map { String($0) }
        guard parts.count == 2,
              let start = parseHHMM(parts[0], on: baseDate),
              let rawEnd = parseHHMM(parts[1], on: baseDate) else { return nil }
        var cal = Calendar.current
        cal.timeZone = TimeZone.current
        let end = rawEnd <= start ? (cal.date(byAdding: .day, value: 1, to: rawEnd) ?? rawEnd) : rawEnd
        return (start, end)
    }

    /// Returns the active (start, end) window containing `now` if `now` falls inside `range`,
    /// supporting cross-midnight ranges (e.g. 23:30–00:30) and optional `yyyy-MM-dd` date lock.
    static func activeWindow(for range: String, dateString: String?, at now: Date) -> (Date, Date)? {
        let today = todayString(now)
        var cal = Calendar.current
        cal.timeZone = TimeZone.current

        if let (start, end) = parseRange(range, on: now) {
            if (dateString == nil || dateString == today) && now >= start && now <= end {
                return (start, end)
            }
        }
        // Check yesterday's window in case it crossed midnight into early morning `now`
        if let yesterday = cal.date(byAdding: .day, value: -1, to: now),
           let (yStart, yEnd) = parseRange(range, on: yesterday) {
            let yStr = todayString(yesterday)
            if (dateString == nil || dateString == yStr) && now >= yStart && now <= yEnd {
                return (yStart, yEnd)
            }
        }
        return nil
    }

    static func todayString(_ date: Date = Date()) -> String {
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd"
        fmt.timeZone = TimeZone.current
        return fmt.string(from: date)
    }

    static func formatCountdown(_ seconds: Int) -> String {
        let clamped = max(0, seconds)
        let mins = clamped / 60
        let secs = clamped % 60
        return String(format: "%02d:%02d", mins, secs)
    }
}

// MARK: - Store

final class TaskSlipStore: ObservableObject {
    @Published var state: AppState
    @Published var config: TasksConfig
    @Published var mode: SlipDisplayMode = .compact
    @Published var now: Date = Date()
    @Published var customFocusEnd: Date? = nil
    @Published var customFocusTotalSeconds: TimeInterval = 3600
    @Published var isPaused: Bool = false
    @Published var pausedRemainingSeconds: Int? = nil
    @Published var hoveredId: String? = nil

    let multiProjectEnabled: Bool
    private(set) var configURL: URL
    private var lastKnownModDate: Date?
    private var lastSelfWriteDate: Date?
    private var lastKnownStateModDate: Date?
    private var lastSelfStateWriteDate: Date?
    private var timer: Timer?

    var onLayoutChanged: (() -> Void)?
    var onMenuNeedsUpdate: (() -> Void)?

    init(configURL: URL? = nil, startTimer: Bool = true) {
        if let fixedURL = configURL {
            self.multiProjectEnabled = false
            self.configURL = fixedURL
            let singleEntry = ProjectEntry(id: "standalone", name: "TaskSlip", menuBarLabel: "纸条", tasksFile: fixedURL.path)
            self.state = AppState(activeProject: "standalone", projects: [singleEntry])
            self.config = TaskSlipStore.loadConfig(from: fixedURL) ?? TaskSlipStore.fallbackConfig()
            self.lastKnownModDate = TaskSlipStore.fileModDate(fixedURL)
        } else {
            self.multiProjectEnabled = true
            let loadedState = TaskSlipStore.bootstrapMultiProjectState()
            self.state = loadedState
            let activeEntry = loadedState.projects.first(where: { $0.id == loadedState.activeProject }) ?? loadedState.projects[0]
            let url = URL(fileURLWithPath: activeEntry.tasksFile)
            self.configURL = url
            self.config = TaskSlipStore.loadConfig(from: url) ?? TaskSlipStore.defaultProjectConfig(title: activeEntry.name)
            self.lastKnownModDate = TaskSlipStore.fileModDate(url)
            self.lastKnownStateModDate = TaskSlipStore.fileModDate(AppPaths.stateURL)
        }

        // Auto-match block matching current date & time on initial launch
        if let matched = findMatchingBlockForCurrentTime(in: self.config) {
            self.config.activeBlockId = matched.id
            saveConfig(markSelfWrite: true)
        }

        if startTimer {
            timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
                self?.tick()
            }
            if let timer = timer {
                RunLoop.main.add(timer, forMode: .common)
            }
        }
    }

    var activeProjectEntry: ProjectEntry {
        state.projects.first(where: { $0.id == state.activeProject })
            ?? state.projects.first
            ?? ProjectEntry(id: "default", name: "日常任务", menuBarLabel: "纸条", tasksFile: configURL.path)
    }

    private static func bootstrapMultiProjectState() -> AppState {
        let fm = FileManager.default
        try? fm.createDirectory(at: AppPaths.supportDir, withIntermediateDirectories: true)
        try? fm.createDirectory(at: AppPaths.projectsDir, withIntermediateDirectories: true)

        if let data = try? Data(contentsOf: AppPaths.stateURL),
           let existing = try? JSONDecoder().decode(AppState.self, from: data),
           !existing.projects.isEmpty {
            return existing
        }

        var projects: [ProjectEntry] = []
        var active = "default"

        // Detect existing anatomy workspace hourly_tasks.json if present
        let bundleSibling = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("hourly_tasks.json")
        let workspaceAnatomy = URL(fileURLWithPath: "/Users/icarus/Documents/antigravity/学习/复习小纸条/hourly_tasks.json")
        let anatomyFile: URL? = fm.fileExists(atPath: bundleSibling.path)
            ? bundleSibling
            : (fm.fileExists(atPath: workspaceAnatomy.path) ? workspaceAnatomy : nil)

        if let anatURL = anatomyFile {
            projects.append(ProjectEntry(
                id: "anatomy",
                name: "系统解剖学",
                menuBarLabel: "解剖",
                tasksFile: anatURL.path
            ))
            active = "anatomy"
        }

        let defaultFile = AppPaths.projectsDir.appendingPathComponent("default.json")
        if !fm.fileExists(atPath: defaultFile.path) {
            let defCfg = defaultProjectConfig(title: "日常专注任务")
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            if let d = try? enc.encode(defCfg) {
                try? d.write(to: defaultFile, options: .atomic)
            }
        }
        projects.append(ProjectEntry(
            id: "default",
            name: "日常任务",
            menuBarLabel: "纸条",
            tasksFile: defaultFile.path
        ))

        let initialState = AppState(activeProject: active, projects: projects)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let d = try? enc.encode(initialState) {
            try? d.write(to: AppPaths.stateURL, options: .atomic)
        }
        return initialState
    }

    private static func defaultProjectConfig(title: String) -> TasksConfig {
        TasksConfig(
            activeBlockId: "H1",
            blocks: [
                TaskBlock(
                    id: "H1",
                    shortLabel: "H1",
                    dayLabel: "当前项目",
                    date: nil,
                    timeRange: "60分钟",
                    title: title,
                    steps: [
                        TaskStep(id: "s1", timeRange: "00–25m", text: "阶段一：核心拆解与推进", done: false),
                        TaskStep(id: "s2", timeRange: "25–50m", text: "阶段二：验证与收尾", done: false),
                        TaskStep(id: "s3", timeRange: "50–60m", text: "阶段三：复盘与休息", done: false)
                    ]
                )
            ]
        )
    }

    private func tick() {
        now = Date()
        if !isPaused, let focusEnd = customFocusEnd, now >= focusEnd {
            customFocusEnd = nil
            onMenuNeedsUpdate?()
        }
        checkExternalConfigChange()
    }

    private func findMatchingBlockForCurrentTime(in cfg: TasksConfig) -> TaskBlock? {
        for block in cfg.blocks {
            if TimeUtils.activeWindow(for: block.timeRange, dateString: block.date, at: now) != nil {
                return block
            }
        }
        return nil
    }

    var activeBlockIndex: Int {
        config.blocks.firstIndex(where: { $0.id == config.activeBlockId }) ?? 0
    }

    var activeBlock: TaskBlock {
        guard !config.blocks.isEmpty else {
            return TaskSlipStore.fallbackConfig().blocks[0]
        }
        return config.blocks[activeBlockIndex]
    }

    var currentStepIndex: Int? {
        let steps = activeBlock.steps
        // 1. Prefer uncompleted step matching current time
        for (idx, step) in steps.enumerated() where !step.done {
            if TimeUtils.activeWindow(for: step.timeRange, dateString: nil, at: now) != nil {
                return idx
            }
        }
        // 2. Otherwise first uncompleted step
        return steps.firstIndex(where: { !$0.done })
    }

    var currentStep: TaskStep? {
        guard let idx = currentStepIndex else { return nil }
        return activeBlock.steps[idx]
    }

    var remainingSeconds: Int? {
        if isPaused, let paused = pausedRemainingSeconds {
            return paused
        }
        if let focusEnd = customFocusEnd {
            let diff = Int(focusEnd.timeIntervalSince(now))
            if diff > 0 {
                return diff
            }
        }
        let block = activeBlock
        if let (_, end) = TimeUtils.activeWindow(for: block.timeRange, dateString: block.date, at: now) {
            return max(0, Int(end.timeIntervalSince(now)))
        }
        return nil
    }

    var countdownText: String {
        if let rem = remainingSeconds {
            return TimeUtils.formatCountdown(rem)
        }
        return activeBlock.timeRange
    }

    var elapsedFraction: Double? {
        if isPaused, let paused = pausedRemainingSeconds {
            let total = max(1.0, customFocusTotalSeconds)
            return min(1.0, max(0.0, 1.0 - Double(paused) / total))
        }
        if let focusEnd = customFocusEnd, focusEnd > now {
            let total = max(1.0, customFocusTotalSeconds)
            let rem = max(0, focusEnd.timeIntervalSince(now))
            return min(1.0, max(0.0, 1.0 - rem / total))
        }
        let block = activeBlock
        if let (start, end) = TimeUtils.activeWindow(for: block.timeRange, dateString: block.date, at: now) {
            let total = end.timeIntervalSince(start)
            guard total > 0 else { return nil }
            return min(1.0, max(0.0, now.timeIntervalSince(start) / total))
        }
        return nil
    }

    var isUrgentCountdown: Bool {
        if let rem = remainingSeconds {
            return rem <= 300
        }
        return false
    }

    var allStepsDone: Bool {
        !activeBlock.steps.isEmpty && activeBlock.steps.allSatisfy { $0.done }
    }

    var completedCount: Int {
        activeBlock.steps.filter { $0.done }.count
    }

    // MARK: - Actions

    func setMode(_ newMode: SlipDisplayMode) {
        guard mode != newMode else { return }
        mode = newMode
        onLayoutChanged?()
    }

    func toggleExpanded() {
        setMode(mode == .expanded ? .compact : .expanded)
    }

    func toggleStep(_ stepId: String) {
        let bIdx = activeBlockIndex
        guard bIdx < config.blocks.count,
              let sIdx = config.blocks[bIdx].steps.firstIndex(where: { $0.id == stepId }) else { return }
        config.blocks[bIdx].steps[sIdx].done.toggle()
        saveConfig(markSelfWrite: true)
    }

    func completeCurrentStep() {
        guard let step = currentStep else { return }
        toggleStep(step.id)
    }

    func selectBlock(id: String) {
        guard config.blocks.contains(where: { $0.id == id }) else { return }
        config.activeBlockId = id
        customFocusEnd = nil
        isPaused = false
        pausedRemainingSeconds = nil
        saveConfig(markSelfWrite: true)
        onLayoutChanged?()
    }

    func previousBlock() {
        guard !config.blocks.isEmpty else { return }
        let idx = max(0, activeBlockIndex - 1)
        selectBlock(id: config.blocks[idx].id)
    }

    func nextBlock() {
        guard !config.blocks.isEmpty else { return }
        let idx = min(config.blocks.count - 1, activeBlockIndex + 1)
        selectBlock(id: config.blocks[idx].id)
    }

    func inferredDurationMinutes(for block: TaskBlock) -> Int {
        if let d = block.durationMinutes, d > 0 {
            return d
        }
        if let (start, end) = TimeUtils.parseRange(block.timeRange, on: now) {
            let mins = Int(round(end.timeIntervalSince(start) / 60.0))
            if mins > 0 { return mins }
        }
        let digits = block.timeRange.filter { $0.isNumber }
        if let num = Int(digits), num > 0, num <= 480 {
            return num
        }
        return 60
    }

    var isTimerRunning: Bool {
        !isPaused && remainingSeconds != nil
    }

    func toggleStartPauseTimer() {
        if isPaused {
            let rem = max(1, pausedRemainingSeconds ?? inferredDurationMinutes(for: activeBlock) * 60)
            isPaused = false
            pausedRemainingSeconds = nil
            customFocusTotalSeconds = max(customFocusTotalSeconds, TimeInterval(rem))
            customFocusEnd = Date().addingTimeInterval(TimeInterval(rem))
            onMenuNeedsUpdate?()
            return
        }
        if let rem = remainingSeconds, rem > 0 {
            if customFocusEnd == nil {
                customFocusTotalSeconds = TimeInterval(max(1, inferredDurationMinutes(for: activeBlock)) * 60)
            }
            isPaused = true
            pausedRemainingSeconds = rem
            onMenuNeedsUpdate?()
            return
        }
        startFocusTimer(minutes: inferredDurationMinutes(for: activeBlock))
    }

    func startFocusTimer(minutes: Int = 60) {
        let clampedMins = max(1, minutes)
        isPaused = false
        pausedRemainingSeconds = nil
        customFocusTotalSeconds = TimeInterval(clampedMins * 60)
        customFocusEnd = Date().addingTimeInterval(customFocusTotalSeconds)
        onMenuNeedsUpdate?()
    }

    func resetTimerToSchedule() {
        customFocusEnd = nil
        isPaused = false
        pausedRemainingSeconds = nil
        onMenuNeedsUpdate?()
    }

    func saveManualBlock(
        isNew: Bool,
        shortLabel: String,
        dayLabel: String,
        title: String,
        useClockRange: Bool,
        startHHMM: String,
        endHHMM: String,
        durationMinutes: Int,
        stepsRaw: String,
        startNow: Bool
    ) {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty else { return }

        let cleanLabel = shortLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? (isNew ? "H\(config.blocks.count + 1)" : activeBlock.shortLabel)
            : shortLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanDay = dayLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "今日"
            : dayLabel.trimmingCharacters(in: .whitespacesAndNewlines)

        let cleanDuration = max(1, min(480, durationMinutes))
        let finalTimeRange: String
        let finalDate: String?
        var effectiveMinutes = cleanDuration

        if useClockRange {
            let s = startHHMM.trimmingCharacters(in: .whitespacesAndNewlines)
            let e = endHHMM.trimmingCharacters(in: .whitespacesAndNewlines)
            if let (st, en) = TimeUtils.parseRange("\(s)-\(e)", on: Date()), en > st {
                finalTimeRange = "\(s)–\(e)"
                finalDate = TimeUtils.todayString()
                effectiveMinutes = max(1, Int(round(en.timeIntervalSince(st) / 60.0)))
            } else {
                finalTimeRange = "\(cleanDuration)分钟"
                finalDate = nil
            }
        } else {
            finalTimeRange = "\(cleanDuration)分钟"
            finalDate = nil
        }

        let blockId = isNew ? "MANUAL-\(Int(Date().timeIntervalSince1970))" : activeBlock.id
        let existingDoneByText: [String: Bool] = isNew ? [:] : Dictionary(
            activeBlock.steps.map { ($0.text, $0.done) },
            uniquingKeysWith: { first, _ in first }
        )

        let rawLines = stepsRaw
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        let stepRegex = try? NSRegularExpression(pattern: #"^(\d{1,2}:\d{2}\s*[-–—~]\s*\d{1,2}:\d{2})\s+(.+)$"#)
        let parsedSteps: [TaskStep] = (rawLines.isEmpty ? [cleanTitle] : rawLines).enumerated().map { idx, line in
            var sRange = finalTimeRange
            var sText = line
            if let re = stepRegex,
               let match = re.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
               let r1 = Range(match.range(at: 1), in: line),
               let r2 = Range(match.range(at: 2), in: line) {
                sRange = String(line[r1]).replacingOccurrences(of: " ", with: "")
                    .replacingOccurrences(of: "-", with: "–")
                sText = String(line[r2]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            return TaskStep(
                id: "\(blockId)-s\(idx + 1)",
                timeRange: sRange,
                text: sText,
                done: existingDoneByText[sText] ?? false
            )
        }

        let updatedBlock = TaskBlock(
            id: blockId,
            shortLabel: cleanLabel,
            dayLabel: cleanDay,
            date: finalDate,
            timeRange: finalTimeRange,
            durationMinutes: effectiveMinutes,
            title: cleanTitle,
            steps: parsedSteps
        )

        if isNew {
            config.blocks.insert(updatedBlock, at: 0)
            config.activeBlockId = blockId
        } else {
            let bIdx = activeBlockIndex
            if bIdx < config.blocks.count {
                config.blocks[bIdx] = updatedBlock
            } else {
                config.blocks.append(updatedBlock)
            }
            config.activeBlockId = updatedBlock.id
        }

        if startNow {
            if useClockRange, TimeUtils.activeWindow(for: finalTimeRange, dateString: finalDate, at: Date()) != nil {
                resetTimerToSchedule()
            } else {
                startFocusTimer(minutes: effectiveMinutes)
            }
        } else {
            resetTimerToSchedule()
        }

        saveConfig(markSelfWrite: true)
        onLayoutChanged?()
    }

    @discardableResult
    func deleteActiveBlock() -> Bool {
        guard config.blocks.count > 1 else { return false }
        let idx = activeBlockIndex
        guard idx < config.blocks.count else { return false }
        config.blocks.remove(at: idx)
        config.activeBlockId = config.blocks[min(idx, config.blocks.count - 1)].id
        resetTimerToSchedule()
        saveConfig(markSelfWrite: true)
        onLayoutChanged?()
        return true
    }

    func selectOrCreateProject(
        id rawId: String,
        name: String? = nil,
        menuBarLabel: String? = nil,
        tasksFile: String? = nil
    ) {
        guard multiProjectEnabled else { return }
        let pid = AppPaths.sanitizeSlug(rawId)
        if let idx = state.projects.firstIndex(where: { $0.id == pid }) {
            if let n = name?.trimmingCharacters(in: .whitespacesAndNewlines), !n.isEmpty {
                state.projects[idx].name = n
            }
            if let ml = menuBarLabel?.trimmingCharacters(in: .whitespacesAndNewlines), !ml.isEmpty {
                state.projects[idx].menuBarLabel = ml
            }
            if let tf = tasksFile?.trimmingCharacters(in: .whitespacesAndNewlines), !tf.isEmpty {
                state.projects[idx].tasksFile = tf
            }
            state.activeProject = pid
        } else {
            let cleanName = (name?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? rawId.trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanLabel = (menuBarLabel?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? "纸条"
            let targetFileURL: URL
            if let tf = tasksFile?.trimmingCharacters(in: .whitespacesAndNewlines), !tf.isEmpty {
                targetFileURL = URL(fileURLWithPath: tf)
            } else {
                targetFileURL = AppPaths.projectsDir.appendingPathComponent("\(pid).json")
            }
            try? FileManager.default.createDirectory(at: targetFileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            if !FileManager.default.fileExists(atPath: targetFileURL.path) {
                let starter = TaskSlipStore.defaultProjectConfig(title: cleanName.isEmpty ? pid : cleanName)
                let enc = JSONEncoder()
                enc.outputFormatting = [.prettyPrinted, .sortedKeys]
                if let d = try? enc.encode(starter) {
                    try? d.write(to: targetFileURL, options: .atomic)
                }
            }
            let entry = ProjectEntry(
                id: pid,
                name: cleanName.isEmpty ? pid : cleanName,
                menuBarLabel: cleanLabel,
                tasksFile: targetFileURL.path
            )
            state.projects.append(entry)
            state.activeProject = pid
        }

        saveState(markSelfWrite: true)
        loadActiveProjectConfig()
        onLayoutChanged?()
    }

    @discardableResult
    func deleteProject(id rawId: String) -> Bool {
        guard multiProjectEnabled, state.projects.count > 1 else { return false }
        let pid = AppPaths.sanitizeSlug(rawId)
        guard let idx = state.projects.firstIndex(where: { $0.id == pid || $0.id == rawId }) else { return false }
        let removed = state.projects.remove(at: idx)
        let wasActive = (state.activeProject == removed.id)
        if wasActive {
            state.activeProject = state.projects[0].id
        }
        saveState(markSelfWrite: true)

        // Clean up internal project JSON only (never delete external files)
        let removedURL = URL(fileURLWithPath: removed.tasksFile).standardizedFileURL
        let projectsRoot = AppPaths.projectsDir.standardizedFileURL.path
        if removedURL.path.hasPrefix(projectsRoot + "/") {
            try? FileManager.default.removeItem(at: removedURL)
        }

        if wasActive {
            loadActiveProjectConfig()
        }
        onLayoutChanged?()
        return true
    }

    private func loadActiveProjectConfig() {
        let entry = activeProjectEntry
        let url = URL(fileURLWithPath: entry.tasksFile)
        self.configURL = url
        self.config = TaskSlipStore.loadConfig(from: url) ?? TaskSlipStore.defaultProjectConfig(title: entry.name)
        self.lastKnownModDate = TaskSlipStore.fileModDate(url)
        self.lastSelfWriteDate = nil
        resetTimerToSchedule()
        if let matched = findMatchingBlockForCurrentTime(in: self.config) {
            self.config.activeBlockId = matched.id
            saveConfig(markSelfWrite: true)
        }
    }

    func pushBlock(
        id: String?,
        shortLabel: String?,
        dayLabel: String?,
        timeRange: String?,
        title: String,
        steps: [String],
        minutes: Int?,
        project: String? = nil,
        projectName: String? = nil,
        menuBarLabel: String? = nil
    ) {
        if let proj = project?.trimmingCharacters(in: .whitespacesAndNewlines), !proj.isEmpty {
            selectOrCreateProject(id: proj, name: projectName, menuBarLabel: menuBarLabel)
        }
        let blockId = (id?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? "AGENT-LIVE"
        let label = (shortLabel?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? "NOW"
        let dLabel = (dayLabel?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? "实时任务"

        let fmt = DateFormatter()
        fmt.dateFormat = "HH:mm"
        fmt.timeZone = TimeZone.current
        let startStr = fmt.string(from: Date())
        let endDate = Date().addingTimeInterval(TimeInterval(max(1, minutes ?? 60) * 60))
        let computedRange = "\(startStr)–\(fmt.string(from: endDate))"
        let tRange = (timeRange?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? computedRange

        let cleanSteps = steps
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let finalSteps: [TaskStep] = (cleanSteps.isEmpty ? [title] : cleanSteps).enumerated().map { idx, txt in
            TaskStep(id: "\(blockId)-s\(idx + 1)", timeRange: tRange, text: txt, done: false)
        }

        let newBlock = TaskBlock(
            id: blockId,
            shortLabel: label,
            dayLabel: dLabel,
            date: TimeUtils.todayString(),
            timeRange: tRange,
            title: title.trimmingCharacters(in: .whitespacesAndNewlines),
            steps: finalSteps
        )

        if let existingIdx = config.blocks.firstIndex(where: { $0.id == blockId }) {
            config.blocks[existingIdx] = newBlock
        } else {
            config.blocks.insert(newBlock, at: 0)
        }
        config.activeBlockId = blockId
        if let mins = minutes, mins > 0 {
            startFocusTimer(minutes: mins)
        } else {
            resetTimerToSchedule()
        }
        saveConfig(markSelfWrite: true)
        onLayoutChanged?()
    }

    func updateActiveBlock(title: String, currentStepText: String?) {
        let bIdx = activeBlockIndex
        guard bIdx < config.blocks.count else { return }
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanTitle.isEmpty {
            config.blocks[bIdx].title = cleanTitle
        }
        if let stepText = currentStepText?.trimmingCharacters(in: .whitespacesAndNewlines),
           !stepText.isEmpty,
           let sIdx = currentStepIndex {
            config.blocks[bIdx].steps[sIdx].text = stepText
        }
        saveConfig(markSelfWrite: true)
    }

    func reloadFromDisk() {
        if let loaded = TaskSlipStore.loadConfig(from: configURL) {
            config = loaded
            lastKnownModDate = TaskSlipStore.fileModDate(configURL)
            onLayoutChanged?()
        }
    }

    private func checkExternalConfigChange() {
        if multiProjectEnabled, let sMod = TaskSlipStore.fileModDate(AppPaths.stateURL) {
            let isSelfState = lastSelfStateWriteDate.map { abs(sMod.timeIntervalSince($0)) < 1.5 } ?? false
            if !isSelfState && (lastKnownStateModDate == nil || sMod > lastKnownStateModDate!) {
                lastKnownStateModDate = sMod
                if let data = try? Data(contentsOf: AppPaths.stateURL),
                   let loadedState = try? JSONDecoder().decode(AppState.self, from: data),
                   !loadedState.projects.isEmpty {
                    let projectSwitched = (loadedState.activeProject != state.activeProject)
                    state = loadedState
                    if projectSwitched {
                        loadActiveProjectConfig()
                        onLayoutChanged?()
                        return
                    }
                }
            }
        }
        guard let mod = TaskSlipStore.fileModDate(configURL) else { return }
        if let selfWrite = lastSelfWriteDate, abs(mod.timeIntervalSince(selfWrite)) < 1.5 {
            lastKnownModDate = mod
            return
        }
        if lastKnownModDate == nil || mod > lastKnownModDate! {
            lastKnownModDate = mod
            if let loaded = TaskSlipStore.loadConfig(from: configURL) {
                config = loaded
                onLayoutChanged?()
            }
        }
    }

    private func saveState(markSelfWrite: Bool) {
        guard multiProjectEnabled else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(state) {
            try? data.write(to: AppPaths.stateURL, options: .atomic)
            let mod = TaskSlipStore.fileModDate(AppPaths.stateURL)
            lastKnownStateModDate = mod
            if markSelfWrite {
                lastSelfStateWriteDate = mod
            }
        }
    }

    private func saveConfig(markSelfWrite: Bool) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(config) {
            try? data.write(to: configURL, options: .atomic)
            let mod = TaskSlipStore.fileModDate(configURL)
            lastKnownModDate = mod
            if markSelfWrite {
                lastSelfWriteDate = mod
            }
        }
    }

    private static func fileModDate(_ url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate]) as? Date
    }

    private static func loadConfig(from url: URL) -> TasksConfig? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(TasksConfig.self, from: data)
    }

    static func fallbackConfig() -> TasksConfig {
        TasksConfig(
            activeBlockId: "D1-H1",
            blocks: [
                TaskBlock(
                    id: "D1-H1",
                    shortLabel: "D1·H1",
                    dayLabel: "Day 1",
                    date: nil,
                    timeRange: "15:15–16:15",
                    title: "一、骨(1–8) + 二、关节(1–4)",
                    steps: [
                        TaskStep(id: "s1", timeRange: "15:15–15:35", text: "一、骨 1–8", done: false)
                    ]
                )
            ]
        )
    }
}

// MARK: - Palette & Styling

enum SlipTheme {
    static let paperBg = Color(red: 0.980, green: 0.973, blue: 0.957).opacity(0.97) // #FAF8F4
    static let paperElevated = Color(red: 0.953, green: 0.937, blue: 0.902) // #F3EFE6
    static let border = Color(red: 0.875, green: 0.855, blue: 0.820) // #DFDAD1
    static let navy = Color(red: 0.118, green: 0.227, blue: 0.373) // #1E3A5F
    static let ink = Color(red: 0.118, green: 0.161, blue: 0.231) // #1E293B
    static let mutedInk = Color(red: 0.392, green: 0.455, blue: 0.545) // #64748B
    static let subtleInk = Color(red: 0.580, green: 0.639, blue: 0.722) // #94A3B8
    static let urgentAmber = Color(red: 0.706, green: 0.325, blue: 0.035) // #B45309
}

// MARK: - SwiftUI Views

struct SlipIconButton: View {
    let id: String
    let symbol: String
    let tooltip: String
    var tint: Color = SlipTheme.mutedInk
    @ObservedObject var store: TaskSlipStore
    let action: () -> Void

    private var isHovering: Bool { store.hoveredId == id }

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(isHovering ? SlipTheme.navy : tint)
                .frame(width: 22, height: 22)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(isHovering ? SlipTheme.paperElevated : Color.clear)
                )
        }
        .buttonStyle(.plain)
        .help(tooltip)
        .onHover { hovering in
            if hovering {
                store.hoveredId = id
            } else if store.hoveredId == id {
                store.hoveredId = nil
            }
        }
    }
}

struct TaskSlipRootView: View {
    @ObservedObject var store: TaskSlipStore
    var onEditRequest: () -> Void
    var onNewTaskRequest: () -> Void
    var onSelectBlockDialog: (NSView?) -> Void
    var onOverviewRequest: () -> Void
    var onCloseRequest: () -> Void

    var body: some View {
        Group {
            switch store.mode {
            case .compact:
                compactView
            case .expanded:
                expandedView
            case .mini:
                miniView
            }
        }
        .background(Color.clear)
    }

    // MARK: Compact Bar (680 x 38)
    private var compactView: some View {
        ZStack(alignment: .bottomLeading) {
            HStack(spacing: 9) {
                // Inset bookmark accent pill
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(SlipTheme.navy)
                    .frame(width: 3.5, height: 20)

                // Clickable time badge (start / pause / resume)
                Button {
                    store.toggleStartPauseTimer()
                } label: {
                    HStack(spacing: 4.5) {
                        Text(store.activeBlock.shortLabel)
                            .font(.system(size: 10.5, weight: .bold))
                            .foregroundColor(SlipTheme.navy)
                        Text("·")
                            .font(.system(size: 10.5, weight: .bold))
                            .foregroundColor(SlipTheme.subtleInk)
                        if !store.isTimerRunning {
                            Image(systemName: store.isPaused ? "pause.fill" : "play.fill")
                                .font(.system(size: 8.5, weight: .bold))
                                .foregroundColor(SlipTheme.navy)
                        }
                        Text(store.countdownText)
                            .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                            .foregroundColor(store.isUrgentCountdown ? SlipTheme.urgentAmber : SlipTheme.ink)
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(SlipTheme.paperElevated)
                    )
                }
                .buttonStyle(.plain)
                .help(store.isTimerRunning ? "点击暂停倒计时" : (store.isPaused ? "点击继续倒计时" : "点击立即开始倒计时"))
                .fixedSize()

                // Main title + active step
                HStack(spacing: 6) {
                    Text(store.activeBlock.title)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(SlipTheme.ink)
                        .lineLimit(1)
                        .layoutPriority(1)

                    if let step = store.currentStep {
                        Text("▸")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundColor(SlipTheme.navy.opacity(0.65))
                            .fixedSize()
                        Text(step.text)
                            .font(.system(size: 11.5, weight: .regular))
                            .foregroundColor(SlipTheme.mutedInk)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    } else if store.allStepsDone {
                        Text("· 本小时已完成 ✓")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundColor(SlipTheme.navy)
                            .lineLimit(1)
                            .fixedSize()
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                // Micro controls
                HStack(spacing: 2) {
                    SlipIconButton(
                        id: "compact-done",
                        symbol: "checkmark",
                        tooltip: "完成当前子步骤",
                        tint: store.allStepsDone ? SlipTheme.navy : SlipTheme.mutedInk,
                        store: store
                    ) {
                        store.completeCurrentStep()
                    }
                    SlipIconButton(
                        id: "compact-expand",
                        symbol: "chevron.down",
                        tooltip: "展开本小时分段清单",
                        store: store
                    ) {
                        store.toggleExpanded()
                    }
                    SlipIconButton(
                        id: "compact-mini",
                        symbol: "minus",
                        tooltip: "收起为右上角迷你胶囊",
                        store: store
                    ) {
                        store.setMode(.mini)
                    }
                    SlipIconButton(
                        id: "compact-close",
                        symbol: "xmark",
                        tooltip: "关闭小纸条（按住 Option 点击彻底退出）",
                        store: store
                    ) {
                        onCloseRequest()
                    }
                }
                .fixedSize()
            }
            .padding(.horizontal, 10)
            .frame(width: 680, height: 38)

            // Ultra-subtle elapsed progress hairline
            if let frac = store.elapsedFraction {
                Rectangle()
                    .fill(SlipTheme.navy.opacity(0.28))
                    .frame(width: max(0, 680 * frac), height: 1.5)
            }
        }
        .frame(width: 680, height: 38)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(SlipTheme.paperBg)
        )
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(SlipTheme.border, lineWidth: 1)
        )
    }

    // MARK: Expanded Card (680 x dynamic height)
    private var expandedView: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Header row (matches compact bar height)
            HStack(spacing: 9) {
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(SlipTheme.navy)
                    .frame(width: 3.5, height: 20)

                Button {
                    store.toggleStartPauseTimer()
                } label: {
                    HStack(spacing: 4.5) {
                        Text(store.activeBlock.shortLabel)
                            .font(.system(size: 10.5, weight: .bold))
                            .foregroundColor(SlipTheme.navy)
                        Text("·")
                            .font(.system(size: 10.5, weight: .bold))
                            .foregroundColor(SlipTheme.subtleInk)
                        if !store.isTimerRunning {
                            Image(systemName: store.isPaused ? "pause.fill" : "play.fill")
                                .font(.system(size: 8.5, weight: .bold))
                                .foregroundColor(SlipTheme.navy)
                        }
                        Text(store.countdownText)
                            .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                            .foregroundColor(store.isUrgentCountdown ? SlipTheme.urgentAmber : SlipTheme.ink)
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(SlipTheme.paperElevated)
                    )
                }
                .buttonStyle(.plain)
                .help(store.isTimerRunning ? "点击暂停倒计时" : (store.isPaused ? "点击继续倒计时" : "点击立即开始倒计时"))

                Text(store.activeBlock.title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundColor(SlipTheme.ink)
                    .lineLimit(1)

                Spacer(minLength: 6)

                Button {
                    onOverviewRequest()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "calendar.day.timeline.left")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(SlipTheme.navy)
                        Text("\(store.activeProjectEntry.name) · \(store.activeBlock.dayLabel) · \(store.completedCount)/\(store.activeBlock.steps.count)")
                            .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                            .foregroundColor(store.hoveredId == "exp-overview" ? SlipTheme.navy : SlipTheme.mutedInk)
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(store.hoveredId == "exp-overview" ? SlipTheme.paperElevated : SlipTheme.paperElevated.opacity(0.65))
                    )
                }
                .buttonStyle(.plain)
                .help("点击查看跨科目·跨日期任务总览")
                .onHover { hovering in
                    if hovering {
                        store.hoveredId = "exp-overview"
                    } else if store.hoveredId == "exp-overview" {
                        store.hoveredId = nil
                    }
                }

                HStack(spacing: 2) {
                    SlipIconButton(id: "exp-collapse", symbol: "chevron.up", tooltip: "收起为顶部纸条", store: store) {
                        store.setMode(.compact)
                    }
                    SlipIconButton(id: "exp-mini", symbol: "minus", tooltip: "缩成迷你胶囊", store: store) {
                        store.setMode(.mini)
                    }
                    SlipIconButton(id: "exp-close", symbol: "xmark", tooltip: "关闭小纸条（按住 Option 点击彻底退出）", store: store) {
                        onCloseRequest()
                    }
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 38)

            Divider()
                .background(SlipTheme.border)

            // Substeps list (scrollable when > 7 steps so panel never overflows screen)
            let stepsContent = VStack(alignment: .leading, spacing: 4) {
                ForEach(store.activeBlock.steps) { step in
                    let isCurrent = (store.currentStep?.id == step.id)
                    Button {
                        store.toggleStep(step.id)
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: step.done ? "checkmark.circle.fill" : (isCurrent ? "circle.inset.filled" : "circle"))
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundColor(step.done ? SlipTheme.navy.opacity(0.65) : (isCurrent ? SlipTheme.navy : SlipTheme.subtleInk))

                            Text(step.timeRange)
                                .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                                .foregroundColor(step.done ? SlipTheme.subtleInk : SlipTheme.mutedInk)
                                .frame(width: 74, alignment: .leading)

                            Text(step.text)
                                .font(.system(size: 11.5, weight: isCurrent && !step.done ? .medium : .regular))
                                .foregroundColor(step.done ? SlipTheme.subtleInk : SlipTheme.ink)
                                .strikethrough(step.done, color: SlipTheme.subtleInk)
                                .lineLimit(1)
                                .truncationMode(.tail)

                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4.5)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(isCurrent && !step.done ? SlipTheme.paperElevated : Color.clear)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)

            if store.activeBlock.steps.count > 7 {
                ScrollView(.vertical, showsIndicators: true) {
                    stepsContent
                }
                .frame(height: 230)
            } else {
                stepsContent
            }

            Divider()
                .background(SlipTheme.border)

            // Bottom toolbar
            HStack(spacing: 5) {
                FooterTextButton(id: "ft-prev", symbol: "chevron.left", title: "上一小时", disabled: store.activeBlockIndex == 0, store: store) {
                    store.previousBlock()
                }
                FooterTextButton(id: "ft-switch", symbol: "list.bullet", title: "切换时段", store: store) {
                    onSelectBlockDialog(nil)
                }
                FooterTextButton(id: "ft-new", symbol: "plus", title: "新建", store: store) {
                    onNewTaskRequest()
                }
                FooterTextButton(id: "ft-edit", symbol: "pencil", title: "编辑", store: store) {
                    onEditRequest()
                }
                FooterTextButton(
                    id: "ft-focus",
                    symbol: store.isTimerRunning ? "pause.fill" : "play.fill",
                    title: store.isTimerRunning ? "暂停" : (store.isPaused ? "继续" : "开始计时"),
                    store: store
                ) {
                    store.toggleStartPauseTimer()
                }
                Spacer()
                FooterTextButton(
                    id: "ft-next",
                    symbol: "chevron.right",
                    symbolTrailing: true,
                    title: "下一小时",
                    disabled: store.activeBlockIndex >= store.config.blocks.count - 1,
                    store: store
                ) {
                    store.nextBlock()
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(SlipTheme.paperElevated.opacity(0.55))
        }
        .frame(width: 680)
        .fixedSize(horizontal: false, vertical: true)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(SlipTheme.paperBg)
        )
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(SlipTheme.border, lineWidth: 1)
        )
    }

    // MARK: Mini Capsule (dynamic width x 28)
    private var miniView: some View {
        Button {
            store.setMode(.compact)
        } label: {
            HStack(spacing: 6) {
                Circle()
                    .fill(store.isUrgentCountdown ? SlipTheme.urgentAmber : SlipTheme.navy)
                    .frame(width: 6, height: 6)
                Text(store.countdownText)
                    .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                    .foregroundColor(store.isUrgentCountdown ? SlipTheme.urgentAmber : SlipTheme.ink)
                    .lineLimit(1)
                Text("·")
                    .foregroundColor(SlipTheme.subtleInk)
                Text(store.activeBlock.shortLabel)
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundColor(SlipTheme.navy)
                    .lineLimit(1)
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundColor(SlipTheme.mutedInk)
            }
            .padding(.horizontal, 11)
            .frame(minWidth: 120, maxWidth: 240, minHeight: 28, maxHeight: 28)
            .fixedSize(horizontal: true, vertical: false)
            .background(
                Capsule()
                    .fill(SlipTheme.paperBg)
            )
            .overlay(
                Capsule()
                    .stroke(SlipTheme.border, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .help("点击展开顶部复习小纸条")
    }
}

struct FooterTextButton: View {
    let id: String
    let symbol: String
    var symbolTrailing: Bool = false
    let title: String
    var disabled: Bool = false
    @ObservedObject var store: TaskSlipStore
    let action: () -> Void

    private var isHovering: Bool { store.hoveredId == id }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 3.5) {
                if !symbolTrailing {
                    Image(systemName: symbol)
                        .font(.system(size: 9.5, weight: .semibold))
                }
                Text(title)
                    .font(.system(size: 10.5, weight: .medium))
                if symbolTrailing {
                    Image(systemName: symbol)
                        .font(.system(size: 9.5, weight: .semibold))
                }
            }
            .foregroundColor(disabled ? SlipTheme.subtleInk : (isHovering ? SlipTheme.navy : SlipTheme.mutedInk))
            .padding(.horizontal, 6.5)
            .padding(.vertical, 3.5)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(isHovering && !disabled ? SlipTheme.paperBg : Color.clear)
            )
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .onHover { hovering in
            if hovering {
                store.hoveredId = id
            } else if store.hoveredId == id {
                store.hoveredId = nil
            }
        }
    }
}

// MARK: - First-Mouse Hosting View & Draggable Non-Activating Panel

final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

final class FloatingSlipPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    var onUserDragged: ((NSPoint) -> Void)?

    private var dragStartScreenPoint: NSPoint?
    private var dragStartWindowOrigin: NSPoint?
    private var isDraggingPanel = false

    private func clampedOrigin(_ raw: NSPoint) -> NSPoint {
        let center = NSPoint(x: raw.x + self.frame.width / 2, y: raw.y + self.frame.height / 2)
        let targetScreen = NSScreen.screens.first(where: { $0.frame.contains(center) })
            ?? self.screen
            ?? NSScreen.main
            ?? NSScreen.screens.first
        guard let screen = targetScreen else {
            return raw
        }
        let vf = screen.visibleFrame
        let maxX = max(vf.minX + 4, vf.maxX - self.frame.width - 4)
        let maxY = max(vf.minY + 4, vf.maxY - self.frame.height - 4)
        let x = min(maxX, max(vf.minX + 4, raw.x))
        let y = min(maxY, max(vf.minY + 4, raw.y))
        return NSPoint(x: round(x), y: round(y))
    }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown:
            dragStartScreenPoint = self.convertPoint(toScreen: event.locationInWindow)
            dragStartWindowOrigin = self.frame.origin
            isDraggingPanel = false
            super.sendEvent(event)

        case .leftMouseDragged:
            if let startScreen = dragStartScreenPoint, let startOrigin = dragStartWindowOrigin {
                let currentScreen = self.convertPoint(toScreen: event.locationInWindow)
                let dx = currentScreen.x - startScreen.x
                let dy = currentScreen.y - startScreen.y
                if !isDraggingPanel && hypot(dx, dy) >= 3.0 {
                    isDraggingPanel = true
                    NSCursor.closedHand.push()
                }
                if isDraggingPanel {
                    let target = clampedOrigin(NSPoint(x: startOrigin.x + dx, y: startOrigin.y + dy))
                    self.setFrameOrigin(target)
                    onUserDragged?(target)
                    return
                }
            }
            super.sendEvent(event)

        case .leftMouseUp:
            dragStartScreenPoint = nil
            dragStartWindowOrigin = nil
            if isDraggingPanel {
                isDraggingPanel = false
                NSCursor.pop()
                if let cancelUp = NSEvent.mouseEvent(
                    with: .leftMouseUp,
                    location: NSPoint(x: -200, y: -200),
                    modifierFlags: event.modifierFlags,
                    timestamp: event.timestamp,
                    windowNumber: self.windowNumber,
                    context: nil,
                    eventNumber: event.eventNumber,
                    clickCount: event.clickCount,
                    pressure: 0
                ) {
                    super.sendEvent(cancelUp)
                }
                return
            }
            super.sendEvent(event)

        default:
            super.sendEvent(event)
        }
    }
}

// MARK: - Local Loopback HTTP Control Server

final class LocalControlServer {
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "local.icarus.taskslip.http")
    private let candidatePorts: [UInt16]
    private var attemptIndex: Int = 0
    private let onRequest: (_ method: String, _ path: String, _ body: Data, _ reply: @escaping (Int, Data) -> Void) -> Void
    private let onReady: (UInt16) -> Void

    init(
        port: UInt16,
        allowFallback: Bool = true,
        onReady: @escaping (UInt16) -> Void,
        onRequest: @escaping (_ method: String, _ path: String, _ body: Data, _ reply: @escaping (Int, Data) -> Void) -> Void
    ) {
        self.candidatePorts = allowFallback ? (0..<5).map { port &+ UInt16($0) } : [port]
        self.onReady = onReady
        self.onRequest = onRequest
    }

    func start() {
        attemptIndex = 0
        tryStartCurrentPort()
    }

    private func tryStartCurrentPort() {
        guard attemptIndex < candidatePorts.count else {
            NSLog("TaskSlip HTTP server exhausted all candidate ports")
            return
        }
        let port = candidatePorts[attemptIndex]
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { return }
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: nwPort)

        do {
            let listener = try NWListener(using: params)
            self.listener = listener
            listener.stateUpdateHandler = { [weak self] state in
                guard let self = self else { return }
                switch state {
                case .ready:
                    DispatchQueue.main.async {
                        self.onReady(port)
                    }
                case .failed:
                    listener.cancel()
                    self.listener = nil
                    self.attemptIndex += 1
                    self.tryStartCurrentPort()
                default:
                    break
                }
            }
            listener.newConnectionHandler = { [weak self] conn in
                self?.handleConnection(conn)
            }
            listener.start(queue: queue)
        } catch {
            NSLog("TaskSlip HTTP server failed on port \(port): \(error)")
            attemptIndex += 1
            tryStartCurrentPort()
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
    }

    private func handleConnection(_ conn: NWConnection) {
        conn.start(queue: queue)
        receiveLoop(conn: conn, buffer: Data())
    }

    private func receiveLoop(conn: NWConnection, buffer: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self = self else {
                conn.cancel()
                return
            }
            var acc = buffer
            if let data = data {
                acc.append(data)
            }

            if let headerRange = acc.range(of: Data("\r\n\r\n".utf8)) {
                let headerData = acc[..<headerRange.lowerBound]
                let bodyStart = headerRange.upperBound
                let headerStr = String(data: headerData, encoding: .utf8) ?? ""
                let lines = headerStr.components(separatedBy: "\r\n")
                let requestLine = lines.first ?? ""
                let parts = requestLine.split(separator: " ", maxSplits: 2)
                let method = parts.count > 0 ? String(parts[0]).uppercased() : "GET"
                let rawPath = parts.count > 1 ? String(parts[1]) : "/"
                let path = rawPath.split(separator: "?").first.map(String.init) ?? "/"

                var contentLength = 0
                for line in lines.dropFirst() {
                    let kv = line.split(separator: ":", maxSplits: 1)
                    if kv.count == 2 && kv[0].trimmingCharacters(in: .whitespaces).lowercased() == "content-length" {
                        contentLength = Int(kv[1].trimmingCharacters(in: .whitespaces)) ?? 0
                    }
                }

                let currentBody = Data(acc[bodyStart...])
                if currentBody.count >= contentLength || isComplete {
                    let bodyData = currentBody.prefix(contentLength)
                    DispatchQueue.main.async {
                        self.onRequest(method, path, Data(bodyData)) { statusCode, respData in
                            self.sendHTTPResponse(conn: conn, statusCode: statusCode, jsonData: respData)
                        }
                    }
                    return
                }
            } else if isComplete || error != nil {
                conn.cancel()
                return
            }

            if acc.count > 1_048_576 {
                conn.cancel()
                return
            }
            self.receiveLoop(conn: conn, buffer: acc)
        }
    }

    private func sendHTTPResponse(conn: NWConnection, statusCode: Int, jsonData: Data) {
        let reason: String
        switch statusCode {
        case 200: reason = "OK"
        case 400: reason = "Bad Request"
        case 404: reason = "Not Found"
        default: reason = "Internal Server Error"
        }
        let header = "HTTP/1.1 \(statusCode) \(reason)\r\n" +
                     "Content-Type: application/json; charset=utf-8\r\n" +
                     "Content-Length: \(jsonData.count)\r\n" +
                     "Connection: close\r\n\r\n"
        var payload = Data(header.utf8)
        payload.append(jsonData)
        conn.send(content: payload, completion: .contentProcessed { _ in
            conn.cancel()
        })
    }
}

// MARK: - Native Manual Task Editor Window

final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

final class TaskEditorWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow!
    private let store: TaskSlipStore
    private var isNewMode: Bool
    private let onDone: () -> Void

    private var modeSegment: NSSegmentedControl!
    private var titleField: NSTextField!
    private var labelField: NSTextField!
    private var dayField: NSTextField!
    private var timingSegment: NSSegmentedControl!
    private var intervalBox: NSView!
    private var clockBox: NSView!
    private var durationField: NSTextField!
    private var startField: NSTextField!
    private var endField: NSTextField!
    private var startNowCheckbox: NSButton!
    private var stepsTextView: NSTextView!
    private var deleteButton: NSButton!
    private var errorLabel: NSTextField!

    init(store: TaskSlipStore, isNew: Bool, onDone: @escaping () -> Void) {
        self.store = store
        self.isNewMode = isNew
        self.onDone = onDone
        super.init()
        buildWindow()
        populateFields(forNew: isNew)
    }

    var editorWindow: NSWindow { window }

    func switchMode(isNew: Bool) {
        populateFields(forNew: isNew)
    }

    func show() {
        NSApp.activate(ignoringOtherApps: true)
        window.center()
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(titleField)
    }

    private func makeLabel(_ text: String, frame: NSRect, muted: Bool = true) -> NSTextField {
        let lbl = NSTextField(labelWithString: text)
        lbl.frame = frame
        lbl.font = NSFont.systemFont(ofSize: 11.5, weight: muted ? .medium : .semibold)
        lbl.textColor = muted ? NSColor(red: 0.392, green: 0.455, blue: 0.545, alpha: 1.0)
                              : NSColor(red: 0.118, green: 0.161, blue: 0.231, alpha: 1.0)
        return lbl
    }

    private func buildWindow() {
        let winRect = NSRect(x: 0, y: 0, width: 460, height: 478)
        window = NSWindow(
            contentRect: winRect,
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "TaskSlip · 手动录入与编辑"
        window.appearance = NSAppearance(named: .aqua)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.level = .floating

        let root = FlippedView(frame: winRect)
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor(red: 0.980, green: 0.973, blue: 0.957, alpha: 1.0).cgColor
        window.contentView = root

        // 1. Mode Switch
        modeSegment = NSSegmentedControl(labels: ["编辑当前任务", "新建任务块"], trackingMode: .selectOne, target: self, action: #selector(modeChanged))
        modeSegment.frame = NSRect(x: 20, y: 16, width: 420, height: 26)
        modeSegment.selectedSegment = isNewMode ? 1 : 0
        root.addSubview(modeSegment)

        // 2. Title
        root.addSubview(makeLabel("目标标题（必填）", frame: NSRect(x: 20, y: 54, width: 160, height: 16)))
        errorLabel = makeLabel("", frame: NSRect(x: 184, y: 54, width: 256, height: 16))
        errorLabel.alignment = .right
        errorLabel.textColor = NSColor(red: 0.706, green: 0.325, blue: 0.035, alpha: 1.0)
        root.addSubview(errorLabel)
        titleField = NSTextField(frame: NSRect(x: 20, y: 72, width: 420, height: 26))
        titleField.placeholderString = "例如：系统解剖学 · 消化系统 / 写完实验报告"
        titleField.font = NSFont.systemFont(ofSize: 12.5)
        root.addSubview(titleField)

        // 3. Short Label + Day Label
        root.addSubview(makeLabel("短标签（如 H1 / NOW）", frame: NSRect(x: 20, y: 108, width: 150, height: 16)))
        root.addSubview(makeLabel("分组 / 日期标签（如 今日 / Day 1）", frame: NSRect(x: 182, y: 108, width: 258, height: 16)))

        labelField = NSTextField(frame: NSRect(x: 20, y: 126, width: 150, height: 26))
        labelField.placeholderString = "H1"
        labelField.font = NSFont.systemFont(ofSize: 12)
        root.addSubview(labelField)

        dayField = NSTextField(frame: NSRect(x: 182, y: 126, width: 258, height: 26))
        dayField.placeholderString = "今日"
        dayField.font = NSFont.systemFont(ofSize: 12)
        root.addSubview(dayField)

        // 4. Timing Mode Switch
        timingSegment = NSSegmentedControl(labels: ["按时间间隔（分钟）", "按起止时刻（HH:mm）"], trackingMode: .selectOne, target: self, action: #selector(timingModeChanged))
        timingSegment.frame = NSRect(x: 20, y: 164, width: 420, height: 26)
        root.addSubview(timingSegment)

        // 4a. Interval box
        intervalBox = FlippedView(frame: NSRect(x: 20, y: 200, width: 420, height: 34))
        intervalBox.addSubview(makeLabel("专注时长(分)", frame: NSRect(x: 0, y: 7, width: 76, height: 16)))
        durationField = NSTextField(frame: NSRect(x: 80, y: 3, width: 64, height: 26))
        durationField.placeholderString = "60"
        durationField.font = NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .medium)
        intervalBox.addSubview(durationField)

        let presets = [25, 45, 60, 90]
        for (i, mins) in presets.enumerated() {
            let btn = NSButton(title: "\(mins)m", target: self, action: #selector(applyDurationPreset(_:)))
            btn.tag = mins
            btn.bezelStyle = .rounded
            btn.font = NSFont.systemFont(ofSize: 11)
            btn.frame = NSRect(x: 156 + i * 54, y: 4, width: 48, height: 24)
            intervalBox.addSubview(btn)
        }
        root.addSubview(intervalBox)

        // 4b. Clock Range box
        clockBox = FlippedView(frame: NSRect(x: 20, y: 200, width: 420, height: 34))
        startField = NSTextField(frame: NSRect(x: 0, y: 3, width: 74, height: 26))
        startField.placeholderString = "16:00"
        startField.font = NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .medium)
        clockBox.addSubview(startField)

        let dash = makeLabel("—", frame: NSRect(x: 78, y: 7, width: 16, height: 16))
        dash.alignment = .center
        clockBox.addSubview(dash)

        endField = NSTextField(frame: NSRect(x: 98, y: 3, width: 74, height: 26))
        endField.placeholderString = "17:00"
        endField.font = NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .medium)
        clockBox.addSubview(endField)

        let clockPresets: [(String, Int, CGFloat, CGFloat)] = [
            ("现在+30m", 30, 184, 78),
            ("+45m", 45, 268, 56),
            ("+60m", 60, 330, 56)
        ]
        for (lbl, mins, xPos, w) in clockPresets {
            let btn = NSButton(title: lbl, target: self, action: #selector(applyClockPreset(_:)))
            btn.tag = mins
            btn.bezelStyle = .rounded
            btn.font = NSFont.systemFont(ofSize: 11)
            btn.frame = NSRect(x: xPos, y: 4, width: w, height: 24)
            clockBox.addSubview(btn)
        }
        root.addSubview(clockBox)

        // 5. Start immediately checkbox
        startNowCheckbox = NSButton(checkboxWithTitle: "保存后立即启动倒计时", target: nil, action: nil)
        startNowCheckbox.frame = NSRect(x: 20, y: 242, width: 220, height: 20)
        startNowCheckbox.state = .on
        startNowCheckbox.font = NSFont.systemFont(ofSize: 12)
        root.addSubview(startNowCheckbox)

        // 6. Steps multiline editor
        root.addSubview(makeLabel("子步骤清单（每行一条，支持 \"16:15-16:35 内容\" 或纯文本，可留空）", frame: NSRect(x: 20, y: 274, width: 420, height: 16)))

        let scroll = NSScrollView(frame: NSRect(x: 20, y: 294, width: 420, height: 124))
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        stepsTextView = NSTextView(frame: NSRect(x: 0, y: 0, width: 404, height: 120))
        stepsTextView.isRichText = false
        stepsTextView.font = NSFont.systemFont(ofSize: 12)
        stepsTextView.textContainerInset = NSSize(width: 6, height: 6)
        stepsTextView.isVerticallyResizable = true
        stepsTextView.isHorizontallyResizable = false
        stepsTextView.autoresizingMask = [.width]
        scroll.documentView = stepsTextView
        root.addSubview(scroll)

        // 7. Bottom buttons
        deleteButton = NSButton(title: "删除当前块", target: self, action: #selector(deleteClicked))
        deleteButton.bezelStyle = .rounded
        deleteButton.frame = NSRect(x: 20, y: 434, width: 96, height: 28)
        root.addSubview(deleteButton)

        let cancelBtn = NSButton(title: "取消", target: self, action: #selector(cancelClicked))
        cancelBtn.bezelStyle = .rounded
        cancelBtn.keyEquivalent = "\u{1b}"
        cancelBtn.frame = NSRect(x: 262, y: 434, width: 72, height: 28)
        root.addSubview(cancelBtn)

        let saveBtn = NSButton(title: "保存并应用", target: self, action: #selector(saveClicked))
        saveBtn.bezelStyle = .rounded
        saveBtn.keyEquivalent = "\r"
        saveBtn.keyEquivalentModifierMask = [.command]
        saveBtn.toolTip = "保存并应用 (⌘↩)"
        saveBtn.frame = NSRect(x: 342, y: 434, width: 98, height: 28)
        root.addSubview(saveBtn)
    }

    private func populateFields(forNew: Bool) {
        isNewMode = forNew
        errorLabel.stringValue = ""
        modeSegment.selectedSegment = forNew ? 1 : 0
        deleteButton.isHidden = forNew
        deleteButton.isEnabled = (!forNew && store.config.blocks.count > 1)

        let fmt = DateFormatter()
        fmt.dateFormat = "HH:mm"
        fmt.timeZone = TimeZone.current
        let nowStr = fmt.string(from: Date())
        let plus60Str = fmt.string(from: Date().addingTimeInterval(3600))

        if forNew {
            titleField.stringValue = ""
            labelField.stringValue = "H\(store.config.blocks.count + 1)"
            dayField.stringValue = "今日"
            durationField.stringValue = "60"
            startField.stringValue = nowStr
            endField.stringValue = plus60Str
            timingSegment.selectedSegment = 0
            startNowCheckbox.state = .on
            stepsTextView.string = ""
        } else {
            let block = store.activeBlock
            titleField.stringValue = block.title
            labelField.stringValue = block.shortLabel
            dayField.stringValue = block.dayLabel
            durationField.stringValue = "\(store.inferredDurationMinutes(for: block))"

            if let (st, en) = TimeUtils.parseRange(block.timeRange, on: Date()) {
                startField.stringValue = fmt.string(from: st)
                endField.stringValue = fmt.string(from: en)
                timingSegment.selectedSegment = 1
            } else {
                startField.stringValue = nowStr
                endField.stringValue = plus60Str
                timingSegment.selectedSegment = 0
            }
            startNowCheckbox.state = .on

            let stepLines = block.steps.map { step -> String in
                if TimeUtils.parseRange(step.timeRange, on: Date()) != nil {
                    return "\(step.timeRange) \(step.text)"
                }
                return step.text
            }
            stepsTextView.string = stepLines.joined(separator: "\n")
        }
        updateTimingVisibility()
    }

    private func updateTimingVisibility() {
        let useClock = (timingSegment.selectedSegment == 1)
        intervalBox.isHidden = useClock
        clockBox.isHidden = !useClock
    }

    @objc private func modeChanged() {
        populateFields(forNew: modeSegment.selectedSegment == 1)
    }

    @objc private func timingModeChanged() {
        updateTimingVisibility()
    }

    @objc private func applyDurationPreset(_ sender: NSButton) {
        durationField.stringValue = "\(sender.tag)"
    }

    @objc private func applyClockPreset(_ sender: NSButton) {
        let fmt = DateFormatter()
        fmt.dateFormat = "HH:mm"
        fmt.timeZone = TimeZone.current
        let now = Date()
        startField.stringValue = fmt.string(from: now)
        endField.stringValue = fmt.string(from: now.addingTimeInterval(TimeInterval(sender.tag * 60)))
    }

    @objc private func deleteClicked() {
        if store.deleteActiveBlock() {
            window.close()
        }
    }

    @objc private func cancelClicked() {
        window.close()
    }

    @objc private func saveClicked() {
        let title = titleField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if title.isEmpty {
            errorLabel.stringValue = "请先填写目标标题"
            window.makeFirstResponder(titleField)
            return
        }
        errorLabel.stringValue = ""
        let mins = Int(durationField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 60
        store.saveManualBlock(
            isNew: isNewMode,
            shortLabel: labelField.stringValue,
            dayLabel: dayField.stringValue,
            title: title,
            useClockRange: timingSegment.selectedSegment == 1,
            startHHMM: startField.stringValue,
            endHHMM: endField.stringValue,
            durationMinutes: mins,
            stepsRaw: stepsTextView.string,
            startNow: startNowCheckbox.state == .on
        )
        window.close()
    }

    func windowWillClose(_ notification: Notification) {
        onDone()
    }
}

// MARK: - Cross-Project & Multi-Date Visual Task Overview

struct OverviewTaskItem: Identifiable {
    let id: String
    let projectId: String
    let projectName: String
    let block: TaskBlock
    let dateKey: String
    let doneSteps: Int
    let totalSteps: Int
    let isActive: Bool

    var isCompleted: Bool {
        totalSteps > 0 && doneSteps == totalSteps
    }

    var progress: Double {
        totalSteps > 0 ? Double(doneSteps) / Double(totalSteps) : 0
    }
}

struct OverviewProjectStat: Identifiable {
    let id: String
    let name: String
    let menuBarLabel: String
    let totalBlocks: Int
    let completedBlocks: Int
    let doneSteps: Int
    let totalSteps: Int
    let isActiveProject: Bool

    var progress: Double {
        totalSteps > 0 ? Double(doneSteps) / Double(totalSteps) : 0
    }
}

enum OverviewGroupMode: String {
    case byDate = "按日期/日程"
    case byProject = "按科目/项目"
}

enum OverviewStatusFilter: String {
    case all = "全部"
    case pending = "进行中/待办"
    case done = "已完成"
}

final class TaskOverviewModel: ObservableObject {
    @Published var selectedProjectId: String = "__all__"
    @Published var groupMode: OverviewGroupMode = .byDate
    @Published var statusFilter: OverviewStatusFilter = .all
    @Published var searchQuery: String = ""
    @Published var projectStats: [OverviewProjectStat] = []
    @Published var items: [OverviewTaskItem] = []

    let store: TaskSlipStore
    var onSelectTask: ((String, String) -> Void)?

    init(store: TaskSlipStore) {
        self.store = store
        reload()
    }

    func reload() {
        var stats: [OverviewProjectStat] = []
        var allItems: [OverviewTaskItem] = []

        for proj in store.state.projects {
            let cfg: TasksConfig
            if proj.id == store.state.activeProject {
                cfg = store.config
            } else {
                let url = URL(fileURLWithPath: proj.tasksFile)
                if let data = try? Data(contentsOf: url),
                   let decoded = try? JSONDecoder().decode(TasksConfig.self, from: data) {
                    cfg = decoded
                } else {
                    continue
                }
            }

            var projDoneSteps = 0
            var projTotalSteps = 0
            var projCompletedBlocks = 0

            for block in cfg.blocks {
                let done = block.steps.filter { $0.done }.count
                let total = block.steps.count
                projDoneSteps += done
                projTotalSteps += total
                if total > 0 && done == total {
                    projCompletedBlocks += 1
                }
                let datePart = (block.date ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let dayPart = block.dayLabel.trimmingCharacters(in: .whitespacesAndNewlines)
                let dateKey: String
                if !datePart.isEmpty && !dayPart.isEmpty && datePart != dayPart {
                    dateKey = "\(datePart) · \(dayPart)"
                } else if !datePart.isEmpty {
                    dateKey = datePart
                } else if !dayPart.isEmpty {
                    dateKey = dayPart
                } else {
                    dateKey = "未指定日期"
                }

                allItems.append(OverviewTaskItem(
                    id: "\(proj.id)::\(block.id)",
                    projectId: proj.id,
                    projectName: proj.name,
                    block: block,
                    dateKey: dateKey,
                    doneSteps: done,
                    totalSteps: total,
                    isActive: (proj.id == store.state.activeProject && block.id == store.config.activeBlockId)
                ))
            }

            stats.append(OverviewProjectStat(
                id: proj.id,
                name: proj.name,
                menuBarLabel: proj.menuBarLabel,
                totalBlocks: cfg.blocks.count,
                completedBlocks: projCompletedBlocks,
                doneSteps: projDoneSteps,
                totalSteps: projTotalSteps,
                isActiveProject: (proj.id == store.state.activeProject)
            ))
        }

        self.projectStats = stats
        self.items = allItems
    }

    var filteredItems: [OverviewTaskItem] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return items.filter { item in
            if selectedProjectId != "__all__" && item.projectId != selectedProjectId {
                return false
            }
            switch statusFilter {
            case .all: break
            case .pending: if item.isCompleted { return false }
            case .done: if !item.isCompleted { return false }
            }
            if !q.isEmpty {
                let hay = "\(item.projectName) \(item.dateKey) \(item.block.shortLabel) \(item.block.title) \(item.block.steps.map { $0.text }.joined(separator: " "))".lowercased()
                if !hay.contains(q) { return false }
            }
            return true
        }
    }

    var groupedSections: [(title: String, items: [OverviewTaskItem])] {
        let list = filteredItems
        var order: [String] = []
        var dict: [String: [OverviewTaskItem]] = [:]
        for item in list {
            let key = (groupMode == .byDate) ? item.dateKey : item.projectName
            if dict[key] == nil {
                order.append(key)
                dict[key] = []
            }
            dict[key]?.append(item)
        }
        if groupMode == .byDate {
            order.sort { a, b in
                let aHasDate = a.first?.isNumber ?? false
                let bHasDate = b.first?.isNumber ?? false
                if aHasDate != bHasDate { return aHasDate }
                return a < b
            }
        }
        return order.map { ($0, dict[$0] ?? []) }
    }

    var totalStepsAll: Int { projectStats.reduce(0) { $0 + $1.totalSteps } }
    var doneStepsAll: Int { projectStats.reduce(0) { $0 + $1.doneSteps } }
    var overallProgress: Double { totalStepsAll > 0 ? Double(doneStepsAll) / Double(totalStepsAll) : 0 }
}

struct TaskOverviewView: View {
    @ObservedObject var model: TaskOverviewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Header summary
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("跨科目 · 跨日期任务总览")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundColor(SlipTheme.ink)
                        Text("整合全部科目与日程节点，点击任意卡片立即切换顶部小纸条")
                            .font(.system(size: 11.5))
                            .foregroundColor(SlipTheme.mutedInk)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 2) {
                        Text("\(model.doneStepsAll) / \(model.totalStepsAll) 步")
                            .font(.system(size: 14, weight: .bold).monospacedDigit())
                            .foregroundColor(SlipTheme.navy)
                        Text("总完成度 \(Int(round(model.overallProgress * 100)))%")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(SlipTheme.mutedInk)
                    }
                }

                // Overall progress bar
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(SlipTheme.border.opacity(0.6))
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(SlipTheme.navy)
                            .frame(width: max(0, geo.size.width * model.overallProgress))
                    }
                }
                .frame(height: 6)

                // Per-project visual progress cards
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        projectFilterChip(
                            id: "__all__",
                            title: "全部科目",
                            subtitle: "\(model.items.count) 个时段 · \(Int(round(model.overallProgress * 100)))%",
                            progress: model.overallProgress
                        )
                        ForEach(model.projectStats) { stat in
                            projectFilterChip(
                                id: stat.id,
                                title: stat.name,
                                subtitle: "\(stat.completedBlocks)/\(stat.totalBlocks) 块 · \(stat.doneSteps)/\(stat.totalSteps) 步",
                                progress: stat.progress
                            )
                        }
                    }
                }
            }
            .padding(16)
            .background(SlipTheme.paperElevated.opacity(0.75))

            Divider().background(SlipTheme.border)

            // Controls bar: group mode + status filter + search
            HStack(spacing: 8) {
                HStack(spacing: 2) {
                    groupButton(.byDate)
                    groupButton(.byProject)
                }
                .padding(2)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(SlipTheme.paperElevated))

                HStack(spacing: 2) {
                    statusButton(.all)
                    statusButton(.pending)
                    statusButton(.done)
                }
                .padding(2)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(SlipTheme.paperElevated))

                Spacer()

                TextField("搜索标题 / 步骤 / 日期…", text: $model.searchQuery)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 11.5))
                    .frame(width: 190)

                Button {
                    model.reload()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundColor(SlipTheme.navy)
                        .frame(width: 26, height: 24)
                        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(SlipTheme.paperElevated))
                }
                .buttonStyle(.plain)
                .help("刷新最新任务进度")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            Divider().background(SlipTheme.border)

            // Main timeline / grouped list
            ScrollView(.vertical, showsIndicators: true) {
                let sections = model.groupedSections
                if sections.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "tray")
                            .font(.system(size: 24))
                            .foregroundColor(SlipTheme.subtleInk)
                        Text("当前筛选条件下暂无任务")
                            .font(.system(size: 12.5))
                            .foregroundColor(SlipTheme.mutedInk)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 60)
                } else {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        ForEach(sections, id: \.title) { section in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text(section.title)
                                        .font(.system(size: 12, weight: .bold))
                                        .foregroundColor(SlipTheme.navy)
                                    let secDone = section.items.filter { $0.isCompleted }.count
                                    Text("\(secDone)/\(section.items.count) 块完成")
                                        .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                                        .foregroundColor(SlipTheme.mutedInk)
                                    Spacer()
                                }
                                .padding(.horizontal, 2)

                                ForEach(section.items) { item in
                                    Button {
                                        model.onSelectTask?(item.projectId, item.block.id)
                                    } label: {
                                        overviewCard(item)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                    .padding(16)
                }
            }
        }
        .frame(width: 720, height: 520)
        .background(SlipTheme.paperBg)
    }

    private func projectFilterChip(id: String, title: String, subtitle: String, progress: Double) -> some View {
        let selected = (model.selectedProjectId == id)
        return Button {
            model.selectedProjectId = id
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(title)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(selected ? Color.white : SlipTheme.ink)
                    Text("\(Int(round(progress * 100)))%")
                        .font(.system(size: 10.5, weight: .bold).monospacedDigit())
                        .foregroundColor(selected ? Color.white.opacity(0.9) : SlipTheme.navy)
                }
                Text(subtitle)
                    .font(.system(size: 10))
                    .foregroundColor(selected ? Color.white.opacity(0.82) : SlipTheme.mutedInk)
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 2).fill(selected ? Color.white.opacity(0.25) : SlipTheme.border)
                        RoundedRectangle(cornerRadius: 2).fill(selected ? Color.white : SlipTheme.navy)
                            .frame(width: max(0, g.size.width * progress))
                    }
                }
                .frame(height: 3.5)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(minWidth: 146, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(selected ? SlipTheme.navy : SlipTheme.paperBg)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(selected ? SlipTheme.navy : SlipTheme.border, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    private func groupButton(_ mode: OverviewGroupMode) -> some View {
        let active = (model.groupMode == mode)
        return Button {
            model.groupMode = mode
        } label: {
            Text(mode.rawValue)
                .font(.system(size: 11, weight: active ? .semibold : .regular))
                .foregroundColor(active ? SlipTheme.navy : SlipTheme.mutedInk)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(active ? SlipTheme.paperBg : Color.clear))
        }
        .buttonStyle(.plain)
    }

    private func statusButton(_ filter: OverviewStatusFilter) -> some View {
        let active = (model.statusFilter == filter)
        return Button {
            model.statusFilter = filter
        } label: {
            Text(filter.rawValue)
                .font(.system(size: 11, weight: active ? .semibold : .regular))
                .foregroundColor(active ? SlipTheme.navy : SlipTheme.mutedInk)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(active ? SlipTheme.paperBg : Color.clear))
        }
        .buttonStyle(.plain)
    }

    private func overviewCard(_ item: OverviewTaskItem) -> some View {
        HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(item.isActive ? SlipTheme.urgentAmber : (item.isCompleted ? SlipTheme.navy.opacity(0.45) : SlipTheme.navy))
                .frame(width: 4, height: 34)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(item.projectName)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(SlipTheme.navy)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(RoundedRectangle(cornerRadius: 4).fill(SlipTheme.paperElevated))

                    Text(item.block.shortLabel)
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundColor(SlipTheme.navy)

                    Text(item.block.timeRange)
                        .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                        .foregroundColor(SlipTheme.mutedInk)

                    if item.isActive {
                        Text("当前展示中")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundColor(SlipTheme.urgentAmber)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(RoundedRectangle(cornerRadius: 4).fill(SlipTheme.urgentAmber.opacity(0.12)))
                    }
                }

                Text(item.block.title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundColor(item.isCompleted ? SlipTheme.mutedInk : SlipTheme.ink)
                    .strikethrough(item.isCompleted, color: SlipTheme.subtleInk)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            VStack(alignment: .trailing, spacing: 4) {
                Text("\(item.doneSteps)/\(item.totalSteps)")
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundColor(item.isCompleted ? SlipTheme.navy : SlipTheme.mutedInk)
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 2).fill(SlipTheme.border)
                        RoundedRectangle(cornerRadius: 2).fill(item.isCompleted ? SlipTheme.navy : SlipTheme.navy.opacity(0.75))
                            .frame(width: max(0, g.size.width * item.progress))
                    }
                }
                .frame(width: 68, height: 4)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(item.isActive ? SlipTheme.paperElevated.opacity(0.85) : Color.white.opacity(0.65))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(item.isActive ? SlipTheme.navy.opacity(0.45) : SlipTheme.border, lineWidth: 1)
        )
    }
}

final class TaskOverviewWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow!
    private let model: TaskOverviewModel
    private let onDone: () -> Void

    init(store: TaskSlipStore, onSelectTask: @escaping (String, String) -> Void, onDone: @escaping () -> Void) {
        self.model = TaskOverviewModel(store: store)
        self.onDone = onDone
        super.init()
        self.model.onSelectTask = { [weak self] projId, blockId in
            onSelectTask(projId, blockId)
            self?.model.reload()
        }
        buildWindow()
    }

    var overviewWindow: NSWindow { window }

    func refreshAndShow() {
        model.reload()
        NSApp.activate(ignoringOtherApps: true)
        window.center()
        window.makeKeyAndOrderFront(nil)
    }

    private func buildWindow() {
        let winRect = NSRect(x: 0, y: 0, width: 720, height: 520)
        window = NSWindow(
            contentRect: winRect,
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "TaskSlip · 跨科目与跨日期任务总览"
        window.appearance = NSAppearance(named: .aqua)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.level = .floating
        window.contentView = NSHostingView(rootView: TaskOverviewView(model: model))
    }

    func windowWillClose(_ notification: Notification) {
        onDone()
    }
}

// MARK: - App Controller

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var panel: FloatingSlipPanel!
    private var hostingView: FirstMouseHostingView<TaskSlipRootView>!
    private var statusItem: NSStatusItem!
    private var store: TaskSlipStore!
    private var httpServer: LocalControlServer?
    private var editorController: TaskEditorWindowController?
    private var overviewController: TaskOverviewWindowController?

    private var userTopLeftAnchor: NSPoint?
    private var userMiniOrigin: NSPoint?
    private var isAdjustingProgrammatically = false
    private var boundPort: UInt16 = 17321
    private var lockFD: Int32 = -1

    var runtimeURL: URL {
        AppPaths.runtimeURL
    }

    private func acquireSingleInstanceLock() -> Bool {
        try? FileManager.default.createDirectory(at: AppPaths.supportDir, withIntermediateDirectories: true)
        let fd = open(AppPaths.lockURL.path, O_CREAT | O_RDWR, 0o644)
        guard fd >= 0 else { return true }
        if flock(fd, LOCK_EX | LOCK_NB) != 0 {
            close(fd)
            return false
        }
        lockFD = fd
        ftruncate(fd, 0)
        let pidStr = "\(ProcessInfo.processInfo.processIdentifier)\n"
        _ = pidStr.withCString { write(fd, $0, strlen($0)) }
        return true
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if !acquireSingleInstanceLock() {
            DistributedNotificationCenter.default().postNotificationName(
                Notification.Name("local.icarus.taskslip.show"),
                object: nil,
                userInfo: nil,
                deliverImmediately: true
            )
            NSApp.terminate(nil)
            return
        }

        NSApp.setActivationPolicy(.accessory)
        setupMainMenu()

        store = TaskSlipStore(configURL: nil, startTimer: true)
        store.onLayoutChanged = { [weak self] in
            DispatchQueue.main.async {
                self?.relayoutPanel(preserveUserAnchor: true)
                if let self = self {
                    self.writeRuntimeFile(port: self.boundPort)
                }
            }
        }
        store.onMenuNeedsUpdate = { [weak self] in
            DispatchQueue.main.async {
                self?.rebuildStatusMenu()
            }
        }

        setupPanel()
        setupStatusItem()
        positionPanelTopCenter()
        panel.orderFrontRegardless()
        startControlServer()

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleScreenParametersChanged),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )
        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(handleWakeShowNotification),
            name: Notification.Name("local.icarus.taskslip.show"),
            object: nil
        )
    }

    private func setupMainMenu() {
        let mainMenu = NSMenu()
        let appMenuItem = NSMenuItem()
        mainMenu.addItem(appMenuItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "退出 TaskSlip", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenuItem.submenu = appMenu

        let editMenuItem = NSMenuItem()
        mainMenu.addItem(editMenuItem)
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "重做", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(NSMenuItem.separator())
        editMenu.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "复制", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu

        NSApp.mainMenu = mainMenu
    }

    @objc private func handleScreenParametersChanged() {
        DispatchQueue.main.async { [weak self] in
            self?.relayoutPanel(preserveUserAnchor: true)
        }
    }

    @objc private func handleWakeShowNotification() {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.panel.orderFrontRegardless()
            self.rebuildStatusMenu()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        panel?.orderFrontRegardless()
        rebuildStatusMenu()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        NotificationCenter.default.removeObserver(self)
        DistributedNotificationCenter.default().removeObserver(self)
        httpServer?.stop()
        if lockFD >= 0 {
            try? FileManager.default.removeItem(at: runtimeURL)
            flock(lockFD, LOCK_UN)
            close(lockFD)
            lockFD = -1
        }
    }

    private func setupPanel() {
        let rootView = TaskSlipRootView(
            store: store,
            onEditRequest: { [weak self] in self?.openTaskEditor(isNew: false) },
            onNewTaskRequest: { [weak self] in self?.openTaskEditor(isNew: true) },
            onSelectBlockDialog: { [weak self] _ in self?.showBlockSelectorMenu() },
            onOverviewRequest: { [weak self] in self?.openTaskOverview() },
            onCloseRequest: { [weak self] in
                if NSApp.currentEvent?.modifierFlags.contains(.option) == true {
                    NSApp.terminate(nil)
                } else {
                    self?.panel.orderOut(nil)
                    self?.rebuildStatusMenu()
                }
            }
        )
        hostingView = FirstMouseHostingView(rootView: rootView)
        hostingView.wantsLayer = true
        hostingView.layer?.backgroundColor = NSColor.clear.cgColor

        let initialRect = NSRect(x: 0, y: 0, width: 680, height: 38)
        panel = FloatingSlipPanel(
            contentRect: initialRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = false
        panel.contentView = hostingView
        panel.onUserDragged = { [weak self] newOrigin in
            self?.recordUserDrag(newOrigin: newOrigin)
        }
    }

    private func recordUserDrag(newOrigin: NSPoint) {
        guard !isAdjustingProgrammatically else { return }
        if store.mode == .mini {
            userMiniOrigin = newOrigin
        } else {
            userTopLeftAnchor = NSPoint(x: newOrigin.x, y: newOrigin.y + panel.frame.height)
        }
    }

    private func startControlServer() {
        let envPort = ProcessInfo.processInfo.environment["TASKSLIP_PORT"].flatMap(UInt16.init)
        let port: UInt16 = envPort ?? 17321
        boundPort = port
        let server = LocalControlServer(
            port: port,
            allowFallback: (envPort == nil),
            onReady: { [weak self] boundPort in
                self?.boundPort = boundPort
                self?.writeRuntimeFile(port: boundPort)
            },
            onRequest: { [weak self] method, path, body, reply in
                self?.handleHTTPRequest(method: method, path: path, body: body, reply: reply)
            }
        )
        httpServer = server
        server.start()
    }

    private func writeRuntimeFile(port: UInt16) {
        try? FileManager.default.createDirectory(at: AppPaths.supportDir, withIntermediateDirectories: true)
        let info: [String: Any] = [
            "pid": Int(ProcessInfo.processInfo.processIdentifier),
            "port": Int(port),
            "url": "http://127.0.0.1:\(port)",
            "activeProject": store.activeProjectEntry.id,
            "tasksFile": store.configURL.path,
            "appPath": Bundle.main.bundlePath,
            "startedAt": ISO8601DateFormatter().string(from: Date())
        ]
        if let data = try? JSONSerialization.data(withJSONObject: info, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: runtimeURL, options: .atomic)
        }
    }

    private func jsonResponse(_ obj: Any) -> Data {
        (try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted])) ?? Data("{}".utf8)
    }

    private func statusPayload() -> [String: Any] {
        let block = store.activeBlock
        let blockDict: [String: Any] = [
            "id": block.id,
            "shortLabel": block.shortLabel,
            "dayLabel": block.dayLabel,
            "date": block.date as Any,
            "timeRange": block.timeRange,
            "title": block.title,
            "steps": block.steps.map { [
                "id": $0.id,
                "timeRange": $0.timeRange,
                "text": $0.text,
                "done": $0.done
            ] }
        ]
        let curStepDict: Any = store.currentStep.map { [
            "id": $0.id,
            "timeRange": $0.timeRange,
            "text": $0.text,
            "done": $0.done
        ] } ?? NSNull()

        let proj = store.activeProjectEntry
        return [
            "ok": true,
            "visible": panel.isVisible,
            "mode": store.mode.rawValue,
            "activeProject": proj.id,
            "projectName": proj.name,
            "menuBarLabel": proj.menuBarLabel,
            "tasksFile": store.configURL.path,
            "projectsCount": store.state.projects.count,
            "frame": [
                "x": Int(round(panel.frame.origin.x)),
                "y": Int(round(panel.frame.origin.y)),
                "width": Int(round(panel.frame.width)),
                "height": Int(round(panel.frame.height))
            ],
            "activeBlockId": store.config.activeBlockId,
            "activeBlock": blockDict,
            "currentStep": curStepDict,
            "completedCount": store.completedCount,
            "totalSteps": block.steps.count,
            "countdownText": store.countdownText,
            "remainingSeconds": store.remainingSeconds as Any,
            "isTimerRunning": store.isTimerRunning,
            "isPaused": store.isPaused
        ]
    }

    private func projectsPayload() -> [String: Any] {
        [
            "ok": true,
            "activeProject": store.state.activeProject,
            "projects": store.state.projects.map { [
                "id": $0.id,
                "name": $0.name,
                "menuBarLabel": $0.menuBarLabel,
                "tasksFile": $0.tasksFile
            ] }
        ]
    }

    private func handleHTTPRequest(method: String, path: String, body: Data, reply: @escaping (Int, Data) -> Void) {
        if method == "GET" && path == "/health" {
            let payload: [String: Any] = [
                "ok": true,
                "app": "TaskSlip",
                "version": "2.4",
                "pid": Int(ProcessInfo.processInfo.processIdentifier),
                "activeProject": store.activeProjectEntry.id
            ]
            reply(200, jsonResponse(payload))
            return
        }

        if method == "GET" && path == "/status" {
            reply(200, jsonResponse(statusPayload()))
            return
        }

        if method == "GET" && path == "/projects" {
            reply(200, jsonResponse(projectsPayload()))
            return
        }

        if method == "GET" && path == "/blocks" {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted]
            if let data = try? encoder.encode(store.config) {
                reply(200, data)
            } else {
                reply(500, jsonResponse(["ok": false, "error": "Failed to encode blocks"]))
            }
            return
        }

        if method == "POST" && path == "/action" {
            guard let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                  let action = json["action"] as? String else {
                reply(400, jsonResponse(["ok": false, "error": "Invalid JSON or missing 'action'"]))
                return
            }

            switch action {
            case "select_project":
                guard let proj = json["project"] as? String, !proj.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    reply(400, jsonResponse(["ok": false, "error": "select_project requires non-empty 'project'"]))
                    return
                }
                store.selectOrCreateProject(
                    id: proj,
                    name: json["name"] as? String,
                    menuBarLabel: json["menuBarLabel"] as? String,
                    tasksFile: json["tasksFile"] as? String
                )
                panel.orderFrontRegardless()

            case "delete_project":
                guard let proj = json["project"] as? String, !proj.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    reply(400, jsonResponse(["ok": false, "error": "delete_project requires non-empty 'project'"]))
                    return
                }
                if !store.deleteProject(id: proj) {
                    reply(400, jsonResponse(["ok": false, "error": "Cannot delete project '\(proj)' (not found or last remaining)"]))
                    return
                }

            case "push":
                guard let title = json["title"] as? String, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    reply(400, jsonResponse(["ok": false, "error": "push requires non-empty 'title'"]))
                    return
                }
                let steps = (json["steps"] as? [String]) ?? []
                let minutes = json["minutes"] as? Int
                let id = json["id"] as? String
                let label = json["label"] as? String
                let dayLabel = json["dayLabel"] as? String
                let timeRange = json["timeRange"] as? String
                let project = json["project"] as? String
                let projectName = json["projectName"] as? String
                let menuBarLabel = json["menuBarLabel"] as? String
                store.pushBlock(
                    id: id,
                    shortLabel: label,
                    dayLabel: dayLabel,
                    timeRange: timeRange,
                    title: title,
                    steps: steps,
                    minutes: minutes,
                    project: project,
                    projectName: projectName,
                    menuBarLabel: menuBarLabel
                )
                panel.orderFrontRegardless()

            case "update":
                let title = json["title"] as? String ?? store.activeBlock.title
                let stepText = json["stepText"] as? String
                store.updateActiveBlock(title: title, currentStepText: stepText)

            case "complete_step":
                store.completeCurrentStep()

            case "toggle_step":
                guard let stepId = json["stepId"] as? String else {
                    reply(400, jsonResponse(["ok": false, "error": "toggle_step requires 'stepId'"]))
                    return
                }
                store.toggleStep(stepId)

            case "select_block":
                guard let id = json["id"] as? String else {
                    reply(400, jsonResponse(["ok": false, "error": "select_block requires 'id'"]))
                    return
                }
                store.selectBlock(id: id)

            case "next_block":
                store.nextBlock()

            case "prev_block":
                store.previousBlock()

            case "timer":
                let minutes = json["minutes"] as? Int ?? 60
                store.startFocusTimer(minutes: minutes)

            case "toggle_timer":
                store.toggleStartPauseTimer()

            case "reset_timer":
                store.resetTimerToSchedule()

            case "mode":
                guard let mStr = json["mode"] as? String, let newMode = SlipDisplayMode(rawValue: mStr) else {
                    reply(400, jsonResponse(["ok": false, "error": "mode must be compact|expanded|mini"]))
                    return
                }
                store.setMode(newMode)
                panel.orderFrontRegardless()

            case "move":
                if let preset = json["preset"] as? String {
                    moveToPreset(preset)
                } else if let xNum = json["x"] as? NSNumber, let yNum = json["y"] as? NSNumber {
                    moveToPoint(NSPoint(x: xNum.doubleValue, y: yNum.doubleValue))
                } else {
                    reply(400, jsonResponse(["ok": false, "error": "move requires 'preset' or ('x','y')"]))
                    return
                }

            case "show":
                panel.orderFrontRegardless()
                rebuildStatusMenu()

            case "hide":
                panel.orderOut(nil)
                rebuildStatusMenu()

            case "reload":
                store.reloadFromDisk()

            default:
                reply(400, jsonResponse(["ok": false, "error": "Unknown action '\(action)'"]))
                return
            }

            reply(200, jsonResponse(statusPayload()))
            return
        }

        reply(404, jsonResponse(["ok": false, "error": "Not found"]))
    }

    private func moveToPreset(_ preset: String) {
        guard let screen = targetScreen() else { return }
        let vf = screen.visibleFrame
        hostingView.needsLayout = true
        hostingView.layoutSubtreeIfNeeded()
        let size = hostingView.fittingSize

        let targetOrigin: NSPoint
        switch preset {
        case "top-left":
            targetOrigin = NSPoint(x: round(vf.minX + 14), y: round(vf.maxY - size.height - 6))
        case "top-right":
            targetOrigin = NSPoint(x: round(vf.maxX - size.width - 14), y: round(vf.maxY - size.height - 6))
        default: // top-center
            targetOrigin = NSPoint(x: round(vf.midX - size.width / 2), y: round(vf.maxY - size.height - 6))
        }

        isAdjustingProgrammatically = true
        panel.setFrame(NSRect(origin: targetOrigin, size: size), display: true, animate: false)
        isAdjustingProgrammatically = false

        if store.mode == .mini {
            userMiniOrigin = (preset == "top-right") ? nil : targetOrigin
        } else {
            userTopLeftAnchor = (preset == "top-center") ? nil : NSPoint(x: targetOrigin.x, y: targetOrigin.y + size.height)
        }
        panel.orderFrontRegardless()
    }

    private func moveToPoint(_ point: NSPoint) {
        guard let screen = targetScreen() else { return }
        let vf = screen.visibleFrame
        hostingView.needsLayout = true
        hostingView.layoutSubtreeIfNeeded()
        let size = hostingView.fittingSize

        let maxX = max(vf.minX + 4, vf.maxX - size.width - 4)
        let maxY = max(vf.minY + 4, vf.maxY - size.height - 4)
        let clamped = NSPoint(
            x: round(min(maxX, max(vf.minX + 4, point.x))),
            y: round(min(maxY, max(vf.minY + 4, point.y)))
        )

        isAdjustingProgrammatically = true
        panel.setFrame(NSRect(origin: clamped, size: size), display: true, animate: false)
        isAdjustingProgrammatically = false

        if store.mode == .mini {
            userMiniOrigin = clamped
        } else {
            userTopLeftAnchor = NSPoint(x: clamped.x, y: clamped.y + size.height)
        }
        panel.orderFrontRegardless()
    }

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.title = store.activeProjectEntry.menuBarLabel
            button.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        }
        rebuildStatusMenu()
    }

    private func rebuildStatusMenu() {
        statusItem.button?.title = store.activeProjectEntry.menuBarLabel
        let menu = NSMenu()

        let toggleItem = NSMenuItem(
            title: panel.isVisible ? "隐藏顶部小纸条" : "显示顶部小纸条",
            action: #selector(togglePanelVisibility),
            keyEquivalent: ""
        )
        toggleItem.target = self
        menu.addItem(toggleItem)

        let centerItem = NSMenuItem(title: "归位到屏幕顶部居中", action: #selector(resetToTopCenter), keyEquivalent: "")
        centerItem.target = self
        menu.addItem(centerItem)

        menu.addItem(NSMenuItem.separator())

        let projectsSubmenu = NSMenu()
        for proj in store.state.projects {
            let item = NSMenuItem(
                title: "\(proj.name) (\(proj.id))",
                action: #selector(selectProjectFromMenu(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = proj.id
            if proj.id == store.state.activeProject {
                item.state = .on
            }
            projectsSubmenu.addItem(item)
        }
        projectsSubmenu.addItem(NSMenuItem.separator())
        let newProjItem = NSMenuItem(title: "新建项目…", action: #selector(menuCreateProject), keyEquivalent: "")
        newProjItem.target = self
        projectsSubmenu.addItem(newProjItem)

        let switchProjItem = NSMenuItem(title: "切换项目", action: nil, keyEquivalent: "")
        switchProjItem.submenu = projectsSubmenu
        menu.addItem(switchProjItem)

        let blocksSubmenu = NSMenu()
        for block in store.config.blocks {
            let item = NSMenuItem(
                title: "\(block.shortLabel) (\(block.timeRange))  \(block.title)",
                action: #selector(selectBlockFromMenu(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = block.id
            if block.id == store.config.activeBlockId {
                item.state = .on
            }
            blocksSubmenu.addItem(item)
        }
        let switchItem = NSMenuItem(title: "切换小时任务", action: nil, keyEquivalent: "")
        switchItem.submenu = blocksSubmenu
        menu.addItem(switchItem)

        let newTaskItem = NSMenuItem(title: "新建 / 手动录入任务…", action: #selector(menuNewTask), keyEquivalent: "n")
        newTaskItem.target = self
        menu.addItem(newTaskItem)

        let editItem = NSMenuItem(title: "编辑当前任务（目标/时刻/间隔）…", action: #selector(menuEditCurrent), keyEquivalent: "e")
        editItem.target = self
        menu.addItem(editItem)

        let overviewItem = NSMenuItem(title: "跨科目·日期任务总览…", action: #selector(menuOpenOverview), keyEquivalent: "o")
        overviewItem.target = self
        menu.addItem(overviewItem)

        let toggleTimerItem = NSMenuItem(
            title: store.isTimerRunning ? "暂停倒计时" : (store.isPaused ? "继续倒计时" : "开始倒计时"),
            action: #selector(menuToggleTimer),
            keyEquivalent: ""
        )
        toggleTimerItem.target = self
        menu.addItem(toggleTimerItem)

        let reloadItem = NSMenuItem(title: "重新读取当前任务文件", action: #selector(menuReloadConfig), keyEquivalent: "")
        reloadItem.target = self
        menu.addItem(reloadItem)

        menu.addItem(NSMenuItem.separator())

        let installCliItem = NSMenuItem(title: "安装/更新 CLI 命令 (~/.local/bin/taskslip)", action: #selector(menuInstallCLI), keyEquivalent: "")
        installCliItem.target = self
        menu.addItem(installCliItem)

        let quitItem = NSMenuItem(title: "退出 TaskSlip", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
    }

    private func targetScreen() -> NSScreen? {
        panel.screen ?? NSScreen.main ?? NSScreen.screens.first
    }

    private func positionPanelTopCenter() {
        guard let screen = targetScreen() else { return }
        let vf = screen.visibleFrame
        let size = hostingView.fittingSize
        let x = round(vf.midX - size.width / 2)
        let y = round(vf.maxY - size.height - 6)
        isAdjustingProgrammatically = true
        panel.setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: true)
        userTopLeftAnchor = nil
        isAdjustingProgrammatically = false
    }

    private func relayoutPanel(preserveUserAnchor: Bool) {
        rebuildStatusMenu()
        hostingView.needsLayout = true
        hostingView.layoutSubtreeIfNeeded()
        let size = hostingView.fittingSize
        guard let screen = targetScreen() else { return }
        let vf = screen.visibleFrame

        var newX: CGFloat
        var newY: CGFloat

        if store.mode == .mini {
            if preserveUserAnchor, let savedMini = userMiniOrigin {
                newX = savedMini.x
                newY = savedMini.y
            } else {
                newX = round(vf.maxX - size.width - 14)
                newY = round(vf.maxY - size.height - 6)
            }
            newX = min(vf.maxX - size.width - 4, max(vf.minX + 4, newX))
            newY = min(vf.maxY - size.height - 4, max(vf.minY + 4, newY))
        } else {
            if preserveUserAnchor, let anchor = userTopLeftAnchor {
                newX = anchor.x
                newY = anchor.y - size.height
            } else {
                newX = round(vf.midX - size.width / 2)
                newY = round(vf.maxY - size.height - 6)
            }
            newX = min(vf.maxX - size.width - 4, max(vf.minX + 4, newX))
            newY = min(vf.maxY - size.height - 4, max(vf.minY + 4, newY))
        }

        isAdjustingProgrammatically = true
        panel.setFrame(NSRect(x: round(newX), y: round(newY), width: size.width, height: size.height), display: true, animate: false)
        isAdjustingProgrammatically = false
    }

    // MARK: - Menu & Dialog Actions

    @objc private func togglePanelVisibility() {
        if panel.isVisible {
            panel.orderOut(nil)
        } else {
            panel.orderFrontRegardless()
        }
        rebuildStatusMenu()
    }

    @objc private func resetToTopCenter() {
        userTopLeftAnchor = nil
        userMiniOrigin = nil
        if store.mode == .mini {
            store.setMode(.compact)
        }
        positionPanelTopCenter()
        panel.orderFrontRegardless()
    }

    @objc private func selectBlockFromMenu(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        store.selectBlock(id: id)
    }

    @objc private func selectProjectFromMenu(_ sender: NSMenuItem) {
        guard let pid = sender.representedObject as? String else { return }
        store.selectOrCreateProject(id: pid)
    }

    @objc private func menuCreateProject() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "新建小纸条项目"
        alert.informativeText = "每个项目拥有独立任务清单，可通过 CLI/HTTP/MCP 随时切换。"
        alert.addButton(withTitle: "创建并切换")
        alert.addButton(withTitle: "取消")

        let stack = NSStackView(frame: NSRect(x: 0, y: 0, width: 320, height: 108))
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8

        let idField = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        idField.placeholderString = "项目标识 slug（如 thesis / chem）"

        let nameField = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        nameField.placeholderString = "项目显示名（如 毕业论文）"

        let labelField = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        labelField.placeholderString = "菜单栏短标（默认：纸条）"

        stack.addArrangedSubview(idField)
        stack.addArrangedSubview(nameField)
        stack.addArrangedSubview(labelField)
        alert.accessoryView = stack

        if alert.runModal() == .alertFirstButtonReturn {
            let rawId = idField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if !rawId.isEmpty {
                store.selectOrCreateProject(
                    id: rawId,
                    name: nameField.stringValue,
                    menuBarLabel: labelField.stringValue
                )
            }
        }
    }

    @objc private func menuInstallCLI() {
        let fm = FileManager.default
        let localBin = fm.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin", isDirectory: true)
        try? fm.createDirectory(at: localBin, withIntermediateDirectories: true)

        guard let binDir = Bundle.main.resourceURL?.appendingPathComponent("bin", isDirectory: true) else { return }
        let srcCli = binDir.appendingPathComponent("taskslip")
        let srcMcp = binDir.appendingPathComponent("taskslip_mcp.py")
        let dstCli = localBin.appendingPathComponent("taskslip")
        let dstMcp = localBin.appendingPathComponent("taskslip-mcp")

        var messages: [String] = []
        for (src, dst) in [(srcCli, dstCli), (srcMcp, dstMcp)] {
            if fm.fileExists(atPath: src.path) {
                try? fm.removeItem(at: dst)
                do {
                    try fm.createSymbolicLink(at: dst, withDestinationURL: src)
                    messages.append("✓ \(dst.path)")
                } catch {
                    messages.append("✗ \(dst.path): \(error.localizedDescription)")
                }
            } else {
                messages.append("✗ 未找到内置文件: \(src.path)")
            }
        }

        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "CLI 与 MCP 命令安装结果"
        alert.informativeText = messages.joined(separator: "\n")
        alert.addButton(withTitle: "好")
        alert.runModal()
    }

    @objc private func menuNewTask() {
        openTaskEditor(isNew: true)
    }

    @objc private func menuEditCurrent() {
        openTaskEditor(isNew: false)
    }

    @objc private func menuOpenOverview() {
        openTaskOverview()
    }

    @objc private func menuToggleTimer() {
        store.toggleStartPauseTimer()
        rebuildStatusMenu()
    }

    @objc private func menuReloadConfig() {
        store.reloadFromDisk()
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }

    private func showBlockSelectorMenu() {
        let menu = NSMenu()
        for block in store.config.blocks {
            let item = NSMenuItem(
                title: "\(block.shortLabel)  \(block.timeRange)  ·  \(block.title)",
                action: #selector(selectBlockFromMenu(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = block.id
            if block.id == store.config.activeBlockId {
                item.state = .on
            }
            menu.addItem(item)
        }
        let loc = NSPoint(x: 150, y: 12)
        menu.popUp(positioning: nil, at: loc, in: panel.contentView)
    }

    private func openTaskEditor(isNew: Bool) {
        if let existing = editorController {
            existing.switchMode(isNew: isNew)
            existing.show()
            return
        }
        let ctrl = TaskEditorWindowController(store: store, isNew: isNew) { [weak self] in
            self?.editorController = nil
            self?.panel.orderFrontRegardless()
            self?.rebuildStatusMenu()
        }
        editorController = ctrl
        ctrl.show()
    }

    private func openTaskOverview() {
        if let existing = overviewController {
            existing.refreshAndShow()
            return
        }
        let ctrl = TaskOverviewWindowController(
            store: store,
            onSelectTask: { [weak self] projId, blockId in
                guard let self = self else { return }
                if self.store.state.activeProject != projId {
                    self.store.selectOrCreateProject(id: projId)
                }
                self.store.selectBlock(id: blockId)
                self.panel.orderFrontRegardless()
                self.rebuildStatusMenu()
            },
            onDone: { [weak self] in
                self?.overviewController = nil
                self?.panel.orderFrontRegardless()
                self?.rebuildStatusMenu()
            }
        )
        overviewController = ctrl
        ctrl.refreshAndShow()
    }
}

// MARK: - Drag Regression Self-Test

enum DragRegressionTest {
    static func run() {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)

        let tempConfig = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("taskslip_drag_test.json")
        if let data = try? JSONEncoder().encode(TaskSlipStore.fallbackConfig()) {
            try? data.write(to: tempConfig)
        }
        let store = TaskSlipStore(configURL: tempConfig, startTimer: false)
        let rootView = TaskSlipRootView(store: store, onEditRequest: {}, onNewTaskRequest: {}, onSelectBlockDialog: { _ in }, onOverviewRequest: {}, onCloseRequest: {})
        let hosting = FirstMouseHostingView(rootView: rootView)
        hosting.layoutSubtreeIfNeeded()

        assert(hosting.acceptsFirstMouse(for: nil) == true, "FirstMouseHostingView must accept first mouse")

        let panel = FloatingSlipPanel(
            contentRect: NSRect(x: 200, y: 700, width: 680, height: 38),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.contentView = hosting
        panel.isMovableByWindowBackground = false

        var callbackOrigin: NSPoint?
        panel.onUserDragged = { pt in callbackOrigin = pt }

        // 1. Test synthetic drag: down(60, 18) -> drag(+120, -45) -> up
        guard let down = NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: NSPoint(x: 60, y: 18),
            modifierFlags: [],
            timestamp: 1.0,
            windowNumber: panel.windowNumber,
            context: nil,
            eventNumber: 1,
            clickCount: 1,
            pressure: 1.0
        ),
        let drag = NSEvent.mouseEvent(
            with: .leftMouseDragged,
            location: NSPoint(x: 180, y: -27),
            modifierFlags: [],
            timestamp: 1.05,
            windowNumber: panel.windowNumber,
            context: nil,
            eventNumber: 2,
            clickCount: 1,
            pressure: 1.0
        ),
        let up = NSEvent.mouseEvent(
            with: .leftMouseUp,
            location: NSPoint(x: 180, y: -27),
            modifierFlags: [],
            timestamp: 1.1,
            windowNumber: panel.windowNumber,
            context: nil,
            eventNumber: 3,
            clickCount: 1,
            pressure: 0.0
        ) else {
            fputs("FAIL: Could not construct synthetic NSEvent\n", stderr)
            exit(1)
        }

        panel.sendEvent(down)
        panel.sendEvent(drag)
        panel.sendEvent(up)

        let moved = panel.frame.origin
        if abs(moved.x - 320) > 1.0 || abs(moved.y - 655) > 1.0 {
            fputs("FAIL: Expected moved origin (320, 655), got \(moved)\n", stderr)
            exit(1)
        }
        guard let cb = callbackOrigin, abs(cb.x - 320) <= 1.0 && abs(cb.y - 655) <= 1.0 else {
            fputs("FAIL: onUserDragged callback mismatch: \(String(describing: callbackOrigin))\n", stderr)
            exit(1)
        }

        // 2. Test in-place click (< 3pt): window origin must stay unchanged
        let beforeClick = panel.frame.origin
        if let cDown = NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: NSPoint(x: 30, y: 18),
            modifierFlags: [],
            timestamp: 2.0,
            windowNumber: panel.windowNumber,
            context: nil,
            eventNumber: 4,
            clickCount: 1,
            pressure: 1.0
        ),
        let cDrag = NSEvent.mouseEvent(
            with: .leftMouseDragged,
            location: NSPoint(x: 30.5, y: 18.5),
            modifierFlags: [],
            timestamp: 2.02,
            windowNumber: panel.windowNumber,
            context: nil,
            eventNumber: 5,
            clickCount: 1,
            pressure: 1.0
        ),
        let cUp = NSEvent.mouseEvent(
            with: .leftMouseUp,
            location: NSPoint(x: 30.5, y: 18.5),
            modifierFlags: [],
            timestamp: 2.05,
            windowNumber: panel.windowNumber,
            context: nil,
            eventNumber: 6,
            clickCount: 1,
            pressure: 0.0
        ) {
            panel.sendEvent(cDown)
            panel.sendEvent(cDrag)
            panel.sendEvent(cUp)
        }

        if panel.frame.origin != beforeClick {
            fputs("FAIL: In-place click moved panel from \(beforeClick) to \(panel.frame.origin)\n", stderr)
            exit(1)
        }

        try? FileManager.default.removeItem(at: tempConfig)
        print("DRAG_TEST_PASS: moved=\(moved) click_stable=\(panel.frame.origin)")
    }
}

// MARK: - Snapshot Mode for Visual Self-Iteration

enum SnapshotRunner {
    static func run(outputDir: String, configURL: URL) {
        let outURL = URL(fileURLWithPath: outputDir, isDirectory: true)
        try? FileManager.default.createDirectory(at: outURL, withIntermediateDirectories: true)

        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)

        let tempConfig = outURL.appendingPathComponent("snapshot_tasks.json")
        if let data = try? Data(contentsOf: configURL) {
            try? data.write(to: tempConfig)
        }
        let store = TaskSlipStore(configURL: tempConfig, startTimer: false)
        // Mark step 1 done so snapshot shows both completed & active styling
        if let firstId = store.activeBlock.steps.first?.id {
            store.toggleStep(firstId)
        }

        capture(store: store, mode: .compact, to: outURL.appendingPathComponent("compact.png"))
        capture(store: store, mode: .expanded, to: outURL.appendingPathComponent("expanded.png"))
        capture(store: store, mode: .mini, to: outURL.appendingPathComponent("mini.png"))
        captureEditor(store: store, to: outURL.appendingPathComponent("editor.png"))
        captureOverview(store: store, to: outURL.appendingPathComponent("overview.png"))
    }

    private static func captureOverview(store: TaskSlipStore, to fileURL: URL) {
        let ctrl = TaskOverviewWindowController(store: store, onSelectTask: { _, _ in }) {}
        let win = ctrl.overviewWindow
        guard let content = win.contentView else { return }
        content.layoutSubtreeIfNeeded()
        guard let rep = content.bitmapImageRepForCachingDisplay(in: content.bounds) else { return }
        content.cacheDisplay(in: content.bounds, to: rep)
        if let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: fileURL)
        }
        win.close()
    }

    private static func captureEditor(store: TaskSlipStore, to fileURL: URL) {
        let ctrl = TaskEditorWindowController(store: store, isNew: false) {}
        let win = ctrl.editorWindow
        guard let content = win.contentView else { return }
        content.layoutSubtreeIfNeeded()
        guard let rep = content.bitmapImageRepForCachingDisplay(in: content.bounds) else { return }
        content.cacheDisplay(in: content.bounds, to: rep)
        if let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: fileURL)
        }
        win.close()
    }

    private static func capture(store: TaskSlipStore, mode: SlipDisplayMode, to fileURL: URL) {
        store.mode = mode
        let rootView = TaskSlipRootView(
            store: store,
            onEditRequest: {},
            onNewTaskRequest: {},
            onSelectBlockDialog: { _ in },
            onOverviewRequest: {},
            onCloseRequest: {}
        )
        let hosting = FirstMouseHostingView(rootView: rootView)
        hosting.wantsLayer = true
        hosting.layoutSubtreeIfNeeded()
        let contentSize = hosting.fittingSize

        let pad: CGFloat = 14
        let totalSize = NSSize(width: contentSize.width + pad * 2, height: contentSize.height + pad * 2)

        let container = NSView(frame: NSRect(origin: .zero, size: totalSize))
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor(white: 0.92, alpha: 1.0).cgColor

        hosting.frame = NSRect(origin: NSPoint(x: pad, y: pad), size: contentSize)
        hosting.layer?.shadowColor = NSColor.black.cgColor
        hosting.layer?.shadowOpacity = 0.14
        hosting.layer?.shadowRadius = 6
        hosting.layer?.shadowOffset = NSSize(width: 0, height: -2)
        container.addSubview(hosting)

        let win = NSWindow(
            contentRect: NSRect(origin: NSPoint(x: -4000, y: -4000), size: totalSize),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        win.contentView = container
        win.layoutIfNeeded()
        container.layoutSubtreeIfNeeded()
        hosting.layoutSubtreeIfNeeded()

        guard let rep = container.bitmapImageRepForCachingDisplay(in: container.bounds) else { return }
        container.cacheDisplay(in: container.bounds, to: rep)
        if let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: fileURL)
        }
        win.close()
    }
}

// MARK: - Entry Point

let args = CommandLine.arguments
if args.contains("--test-drag") {
    DragRegressionTest.run()
    exit(0)
}
if let snapIdx = args.firstIndex(of: "--snapshot"), snapIdx + 1 < args.count {
    let dir = args[snapIdx + 1]
    let defaultConfig = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        .appendingPathComponent("hourly_tasks.json")
    let cfgURL = Bundle.main.bundlePath.hasSuffix(".app")
        ? Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("hourly_tasks.json")
        : defaultConfig
    SnapshotRunner.run(outputDir: dir, configURL: cfgURL)
    exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
