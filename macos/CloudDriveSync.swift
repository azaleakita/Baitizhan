import Foundation
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

// MARK: - Cloud Drive Sync Models (iCloud Drive Folder Bidirectional Sync)

struct CloudBankState: Codable, Equatable {
    var history: [Int: StudyRecord]
    var favorites: [Int]
    var mastered: [Int]
    var removedFromWrong: [Int]? = nil
    var notes: [Int: String]? = nil
    var lastAiReport: String
    var lastAiTime: String
    var updatedAt: TimeInterval
    var clearedAt: TimeInterval? = nil
}

struct CloudSyncSnapshot: Codable {
    var schemaVersion: Int = 1
    var updatedAt: TimeInterval
    var deviceName: String
    var banks: [CourseBank]
    var bankQuestions: [String: [Question]]
    var bankStates: [String: CloudBankState]
    var checkpoints: [String: PracticeCheckpoint]
    var examRecords: [String: [ExamSessionRecord]]? = nil
    var deletedBanks: [String: TimeInterval]? = nil
    var allShortAnswerMode: Bool?
    var shuffleOrder: Bool?
}

extension StudyRecord: Equatable {
    static func == (lhs: StudyRecord, rhs: StudyRecord) -> Bool {
        lhs.attempts == rhs.attempts &&
        lhs.wrongs == rhs.wrongs &&
        lhs.lastWrongChoice == rhs.lastWrongChoice
    }
}

extension PracticeCheckpoint: Equatable {
    static func == (lhs: PracticeCheckpoint, rhs: PracticeCheckpoint) -> Bool {
        lhs.queueIds == rhs.queueIds &&
        lhs.currentQuestionId == rhs.currentQuestionId &&
        lhs.currentIndex == rhs.currentIndex &&
        lhs.selectedType == rhs.selectedType &&
        (lhs.selectedFrequency ?? "全部") == (rhs.selectedFrequency ?? "全部") &&
        (lhs.selectedWrongTier ?? "ALL") == (rhs.selectedWrongTier ?? "ALL") &&
        lhs.sessionResult == rhs.sessionResult &&
        lhs.sessionChosen == rhs.sessionChosen &&
        lhs.sessionRevealed == rhs.sessionRevealed &&
        lhs.combo == rhs.combo &&
        lhs.maxCombo == rhs.maxCombo &&
        lhs.updatedAt == rhs.updatedAt
    }
}

// MARK: - NSFilePresenter for Live External iCloud Change Detection

final class CloudSyncFilePresenter: NSObject, NSFilePresenter {
    let presentedItemURL: URL?
    let presentedItemOperationQueue: OperationQueue
    private let targetFileName: String
    private let onExternalChange: () -> Void
    private var scopedFolderURL: URL?
    private var didStartScope: Bool = false

    init(folderURL: URL, fileName: String, onExternalChange: @escaping () -> Void) {
        self.presentedItemURL = folderURL
        self.targetFileName = fileName
        self.onExternalChange = onExternalChange
        let q = OperationQueue()
        q.name = "com.baitizhan.cloudsync.presenter"
        q.maxConcurrentOperationCount = 1
        self.presentedItemOperationQueue = q
        super.init()
        self.scopedFolderURL = folderURL
        self.didStartScope = folderURL.startAccessingSecurityScopedResource()
        NSFileCoordinator.addFilePresenter(self)
    }

    func stop() {
        NSFileCoordinator.removeFilePresenter(self)
        if didStartScope, let url = scopedFolderURL {
            url.stopAccessingSecurityScopedResource()
            didStartScope = false
        }
        scopedFolderURL = nil
    }

    deinit {
        stop()
    }

    func presentedItemDidChange() {
        onExternalChange()
    }

    func presentedSubitemDidChange(at url: URL) {
        let name = url.lastPathComponent
        if name == targetFileName || name == ".\(targetFileName).icloud" {
            onExternalChange()
        }
    }

    func presentedSubitemDidAppear(at url: URL) {
        let name = url.lastPathComponent
        if name == targetFileName || name == ".\(targetFileName).icloud" {
            onExternalChange()
        }
    }
}

// MARK: - Cloud Sync Errors

enum CloudSyncIOError: LocalizedError {
    case cloudFileNotDownloaded
    case unreadableRemoteFile(String)
    case corruptedRemoteJSON(String)

    var errorDescription: String? {
        switch self {
        case .cloudFileNotDownloaded:
            return "iCloud 云端同步文件仍在下载中，已中止写入以防覆盖数据，请稍候几秒再试。"
        case .unreadableRemoteFile(let msg):
            return "无法读取云端同步文件（为防覆盖已中止写入）：\(msg)"
        case .corruptedRemoteJSON(let msg):
            return "云端同步文件格式异常（为防覆盖已中止写入）：\(msg)"
        }
    }
}

// MARK: - ExamStore iCloud Drive Sync Extension

extension ExamStore {
    static let cloudSyncFileName = "baitizhan_sync_v1.json"

    private static var currentDeviceName: String {
        #if os(macOS)
        return Host.current().localizedName ?? "Mac"
        #else
        return UIDevice.current.name
        #endif
    }

    var isCloudSyncConfigured: Bool {
        !cloudSyncFolderName.isEmpty
    }

    /// 绑定用户选择的 iCloud 云盘（或本地共享）目录，持久化安全书签并立刻执行一次双向同步
    func bindCloudSyncFolder(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer {
            if scoped { url.stopAccessingSecurityScopedResource() }
        }

        do {
            // 注意：iOS/iPadOS 上对于 fileImporter 选中的 iCloud Drive 文件夹，
            // 必须使用标准书签 options: []（不要用 .minimalBookmark），否则冷启动后安全作用域极易失效。
            let bookmark = try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
            let ud = UserDefaults.standard
            ud.set(bookmark, forKey: "cloud_sync_folder_bookmark")
            ud.set(url.lastPathComponent, forKey: "cloud_sync_folder_name")
            ud.set(url.path, forKey: "cloud_sync_folder_path")

            cloudSyncFolderName = url.lastPathComponent
            cloudSyncFolderPath = url.path
            cloudSyncError = ""
            lastObservedCloudModDate = nil
            cloudSyncStatus = "已绑定目录「\(url.lastPathComponent)」，正在首次双向同步…"
            startCloudSyncMonitoring()
            syncWithCloudDrive(trigger: "bind")
        } catch {
            cloudSyncError = "无法保存同步目录访问权限：\(error.localizedDescription)"
        }
    }

    /// 断开 iCloud 云盘目录绑定（不删除本机或云盘中的任何数据）
    func unbindCloudSyncFolder() {
        stopCloudSyncMonitoring()
        cloudSyncTask?.cancel()
        cloudPushDebounceTask?.cancel()
        let ud = UserDefaults.standard
        ud.removeObject(forKey: "cloud_sync_folder_bookmark")
        ud.removeObject(forKey: "cloud_sync_folder_name")
        ud.removeObject(forKey: "cloud_sync_folder_path")
        cloudSyncFolderName = ""
        cloudSyncFolderPath = ""
        cloudSyncStatus = ""
        cloudSyncError = ""
        lastObservedCloudModDate = nil
    }

    /// 启动 iCloud 目录实时监听（NSFilePresenter + 低频前台变更检测，发现对端更新即自动拉取）
    func startCloudSyncMonitoring() {
        stopCloudSyncMonitoring()
        guard isCloudSyncConfigured, cloudAutoSyncEnabled else { return }
        guard let folderURL = resolveCloudSyncFolderURL() else { return }

        cloudFilePresenter = CloudSyncFilePresenter(
            folderURL: folderURL,
            fileName: Self.cloudSyncFileName
        ) { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                // 忽略自己刚刚写入触发的本机回声（2.5 秒内）
                if Date().timeIntervalSince(self.lastSelfWriteAt) < 2.5 { return }
                guard self.isCloudSyncConfigured, self.cloudAutoSyncEnabled, !self.isCloudSyncing else { return }
                self.syncWithCloudDrive(trigger: "cloud-change")
            }
        }

        // 低频兜底检查（每 18 秒仅检查云端文件 mtime / 占位状态，无变化时不读写，零开销）
        cloudPollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 18_000_000_000)
                guard !Task.isCancelled else { break }
                await self?.checkRemoteModificationAndPullIfNeeded()
            }
        }
    }

    func stopCloudSyncMonitoring() {
        cloudFilePresenter?.stop()
        cloudFilePresenter = nil
        cloudPollTask?.cancel()
        cloudPollTask = nil
    }

    private func checkRemoteModificationAndPullIfNeeded() async {
        guard isCloudSyncConfigured, cloudAutoSyncEnabled, !isCloudSyncing else { return }
        guard Date().timeIntervalSince(lastSelfWriteAt) >= 3.0 else { return }
        guard let folderURL = resolveCloudSyncFolderURL() else { return }

        let fileName = Self.cloudSyncFileName
        let lastKnown = lastObservedCloudModDate

        let shouldPull: Bool = await Task.detached(priority: .utility) {
            let scoped = folderURL.startAccessingSecurityScopedResource()
            defer { if scoped { folderURL.stopAccessingSecurityScopedResource() } }
            let fm = FileManager.default
            let fileURL = folderURL.appendingPathComponent(fileName)
            let placeholderURL = folderURL.appendingPathComponent(".\(fileName).icloud")

            if fm.fileExists(atPath: placeholderURL.path) {
                try? fm.startDownloadingUbiquitousItem(at: fileURL)
                return true
            }
            if let attrs = try? fm.attributesOfItem(atPath: fileURL.path),
               let mdate = attrs[.modificationDate] as? Date {
                if let lastKnown {
                    return mdate.timeIntervalSince(lastKnown) > 0.5
                }
                return true
            }
            return false
        }.value

        if shouldPull && !isCloudSyncing {
            syncWithCloudDrive(trigger: "poll")
        }
    }

    /// 刷题/收藏/斩杀/导入/笔记后防抖自动推送（2.0 秒合并写入，避免频繁触发 iCloud 冲突）
    func scheduleCloudSyncPush() {
        guard isCloudSyncConfigured, cloudAutoSyncEnabled, !isApplyingCloudSync else { return }
        cloudPushDebounceTask?.cancel()
        cloudPushDebounceTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                self?.syncWithCloudDrive(trigger: "auto-push")
            }
        }
    }

    /// 执行一次完整的「安全等待下载 → 读取云端 → 确定性双向合并 → 仅变更时写回 → 刷新 UI」同步
    func syncWithCloudDrive(trigger: String = "manual") {
        guard isCloudSyncConfigured else { return }
        if isCloudSyncing {
            pendingCloudResync = true
            return
        }

        guard let folderURL = resolveCloudSyncFolderURL() else {
            cloudSyncError = "同步目录权限已失效，请重新点击「更换目录」选中 iCloud 云盘文件夹。"
            return
        }

        if cloudFilePresenter == nil && cloudAutoSyncEnabled {
            startCloudSyncMonitoring()
        }

        isCloudSyncing = true
        cloudSyncError = ""
        if trigger == "manual" {
            cloudSyncStatus = "正在与 iCloud 云盘同步…"
        }

        let localSnapshot = buildLocalCloudSnapshot()
        let fileName = Self.cloudSyncFileName

        cloudSyncTask = Task { [weak self] in
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    try Self.performCoordinatedSync(folderURL: folderURL, fileName: fileName, local: localSnapshot)
                }.value

                await MainActor.run {
                    guard let self else { return }
                    if result.didWriteCloud {
                        self.lastSelfWriteAt = Date()
                    }
                    if let modDate = result.finalFileModDate {
                        self.lastObservedCloudModDate = modDate
                    }
                    self.applyMergedCloudSnapshot(
                        result.merged,
                        localIdRemap: result.localIdRemap,
                        remoteUpdated: result.hadRemoteChanges
                    )
                    self.isCloudSyncing = false

                    let df = DateFormatter()
                    df.dateFormat = "HH:mm:ss"
                    let nowStr = df.string(from: Date())
                    if let remoteDev = result.remoteDevice, !remoteDev.isEmpty, remoteDev != Self.currentDeviceName {
                        self.cloudSyncStatus = "同步完成 · \(nowStr)（已与 \(remoteDev) 合并，共 \(result.merged.banks.count) 个科目）"
                    } else {
                        self.cloudSyncStatus = "同步完成 · \(nowStr)（共 \(result.merged.banks.count) 个科目）"
                    }

                    if self.pendingCloudResync {
                        self.pendingCloudResync = false
                        self.syncWithCloudDrive(trigger: "pending")
                    }
                }
            } catch {
                await MainActor.run {
                    guard let self else { return }
                    self.isCloudSyncing = false
                    self.pendingCloudResync = false
                    self.cloudSyncError = "同步失败：\(error.localizedDescription)"
                }
            }
        }
    }

    // MARK: - Bookmark Resolution

    private func resolveCloudSyncFolderURL() -> URL? {
        let ud = UserDefaults.standard
        if let data = ud.data(forKey: "cloud_sync_folder_bookmark") {
            var isStale = false
            if let url = try? URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &isStale) {
                if isStale {
                    let scoped = url.startAccessingSecurityScopedResource()
                    if let refreshed = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) {
                        ud.set(refreshed, forKey: "cloud_sync_folder_bookmark")
                    }
                    if scoped { url.stopAccessingSecurityScopedResource() }
                }
                return url
            }
        }
        #if os(macOS)
        if let path = ud.string(forKey: "cloud_sync_folder_path"), !path.isEmpty,
           FileManager.default.fileExists(atPath: path) {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        #endif
        return nil
    }

    // MARK: - Build Local Snapshot

    private func buildLocalCloudSnapshot() -> CloudSyncSnapshot {
        var qsMap: [String: [Question]] = [:]
        var stateMap: [String: CloudBankState] = [:]
        var examMap: [String: [ExamSessionRecord]] = [:]
        let ud = UserDefaults.standard

        for bank in banks {
            let qs = (bank.id == activeBankId && !allQuestions.isEmpty) ? allQuestions : loadQuestionsForBank(bank.id)
            qsMap[bank.id] = qs
            let recs = (bank.id == activeBankId) ? examRecords : loadExamRecords(forBankId: bank.id)
            if !recs.isEmpty { examMap[bank.id] = recs }
            let st = loadStudyState(forBankId: bank.id)
            let updatedAt = ud.double(forKey: "mac_bank_updated_\(bank.id)")
            let clearedRaw = ud.double(forKey: "mac_bank_cleared_\(bank.id)")
            stateMap[bank.id] = CloudBankState(
                history: st.history,
                favorites: Array(st.favorites).sorted(),
                mastered: Array(st.mastered).sorted(),
                removedFromWrong: Array(loadRemovedFromWrong(forBankId: bank.id)).sorted(),
                notes: loadNotes(forBankId: bank.id),
                lastAiReport: st.report,
                lastAiTime: st.reportTime,
                updatedAt: updatedAt,
                clearedAt: clearedRaw > 0 ? clearedRaw : nil
            )
        }

        let deleted = loadDeletedBanks()
        return CloudSyncSnapshot(
            schemaVersion: 1,
            updatedAt: Date().timeIntervalSince1970,
            deviceName: Self.currentDeviceName,
            banks: banks,
            bankQuestions: qsMap,
            bankStates: stateMap,
            checkpoints: allPracticeCheckpoints(),
            examRecords: examMap.isEmpty ? nil : examMap,
            deletedBanks: deleted.isEmpty ? nil : deleted,
            allShortAnswerMode: allShortAnswerMode,
            shuffleOrder: shuffleOrder
        )
    }

    // MARK: - Coordinated File I/O + Deterministic Bidirectional Merge

    struct MergeOutcome: Sendable {
        let merged: CloudSyncSnapshot
        let localIdRemap: [String: String]
        let needsCloudWrite: Bool
        let localChanged: Bool
    }

    private struct SyncIOOutcome: Sendable {
        let merged: CloudSyncSnapshot
        let localIdRemap: [String: String]
        let hadRemoteChanges: Bool
        let didWriteCloud: Bool
        let remoteDevice: String?
        let finalFileModDate: Date?
    }

    private nonisolated static func performCoordinatedSync(
        folderURL: URL,
        fileName: String,
        local: CloudSyncSnapshot
    ) throws -> SyncIOOutcome {
        let scoped = folderURL.startAccessingSecurityScopedResource()
        defer {
            if scoped { folderURL.stopAccessingSecurityScopedResource() }
        }

        let fileURL = folderURL.appendingPathComponent(fileName)
        let placeholderURL = folderURL.appendingPathComponent(".\(fileName).icloud")
        let fm = FileManager.default

        // 触发目录列举以让 iPadOS FileProvider 刷新远程目录项
        let dirNames = (try? fm.contentsOfDirectory(atPath: folderURL.path)) ?? []
        let hasRegular = fm.fileExists(atPath: fileURL.path) || dirNames.contains(fileName)
        let hasPlaceholder = fm.fileExists(atPath: placeholderURL.path) || dirNames.contains(".\(fileName).icloud")

        // 若存在 iCloud 占位文件或尚未下载，主动触发下载并等待下载完成（最多 8 秒）
        if hasPlaceholder || hasRegular {
            try? fm.startDownloadingUbiquitousItem(at: fileURL)
            if hasPlaceholder && !fm.fileExists(atPath: fileURL.path) {
                let deadline = Date().addingTimeInterval(8.0)
                while Date() < deadline {
                    if fm.fileExists(atPath: fileURL.path) {
                        if let vals = try? fileURL.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]),
                           vals.ubiquitousItemDownloadingStatus == .current || vals.ubiquitousItemDownloadingStatus == .downloaded {
                            break
                        }
                        if !fm.fileExists(atPath: placeholderURL.path) {
                            break
                        }
                    }
                    Thread.sleep(forTimeInterval: 0.2)
                }
            }
        }

        let coordinator = NSFileCoordinator(filePresenter: nil)
        var remoteSnapshot: CloudSyncSnapshot? = nil

        if hasRegular || hasPlaceholder {
            var readCoordError: NSError?
            var readInnerError: Error?
            coordinator.coordinate(readingItemAt: fileURL, options: [], error: &readCoordError) { readURL in
                do {
                    let data = try Data(contentsOf: readURL)
                    do {
                        remoteSnapshot = try JSONDecoder().decode(CloudSyncSnapshot.self, from: data)
                    } catch {
                        readInnerError = CloudSyncIOError.corruptedRemoteJSON(error.localizedDescription)
                    }
                } catch let err as NSError {
                    let isMissing = (err.domain == NSCocoaErrorDomain && err.code == NSFileReadNoSuchFileError) ||
                                    (err.domain == NSPOSIXErrorDomain && err.code == ENOENT)
                    if isMissing && !fm.fileExists(atPath: placeholderURL.path) {
                        remoteSnapshot = nil
                    } else if isMissing {
                        readInnerError = CloudSyncIOError.cloudFileNotDownloaded
                    } else {
                        readInnerError = CloudSyncIOError.unreadableRemoteFile(err.localizedDescription)
                    }
                }
            }
            if let readCoordError { throw readCoordError }
            if let readInnerError { throw readInnerError }
        }

        let mergeOutcome: MergeOutcome
        let remoteDevice: String?

        if let remote = remoteSnapshot {
            mergeOutcome = mergeSnapshots(local: local, remote: remote)
            remoteDevice = remote.deviceName
        } else {
            mergeOutcome = MergeOutcome(
                merged: local,
                localIdRemap: [:],
                needsCloudWrite: true,
                localChanged: false
            )
            remoteDevice = nil
        }

        var didWriteCloud = false
        if mergeOutcome.needsCloudWrite {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let payloadData = try encoder.encode(mergeOutcome.merged)

            var writeCoordError: NSError?
            var writeInnerError: Error?
            coordinator.coordinate(writingItemAt: fileURL, options: .forReplacing, error: &writeCoordError) { writeURL in
                do {
                    try payloadData.write(to: writeURL, options: .atomic)
                } catch {
                    writeInnerError = error
                }
            }
            if let writeCoordError { throw writeCoordError }
            if let writeInnerError { throw writeInnerError }
            didWriteCloud = true
        }

        let finalModDate = (try? fm.attributesOfItem(atPath: fileURL.path))?[.modificationDate] as? Date

        return SyncIOOutcome(
            merged: mergeOutcome.merged,
            localIdRemap: mergeOutcome.localIdRemap,
            hadRemoteChanges: mergeOutcome.localChanged,
            didWriteCloud: didWriteCloud,
            remoteDevice: remoteDevice,
            finalFileModDate: finalModDate
        )
    }

    private nonisolated static func normalizeBankKey(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// 确定性选择同名科目的规范 ID（保证 Mac 与 iPad 双方算出完全相同的 ID，不再来回翻转）
    private nonisolated static func chooseCanonicalBankId(_ idA: String, _ idB: String) -> String {
        if idA == CourseBank.builtInAiIntro.id { return idA }
        if idB == CourseBank.builtInAiIntro.id { return idB }
        return idA <= idB ? idA : idB
    }

    nonisolated static func mergeSnapshots(local: CloudSyncSnapshot, remote: CloudSyncSnapshot) -> MergeOutcome {
        // 0. 合并删除墓碑（按各 ID 取最新删除时间）
        var mergedDeleted: [String: TimeInterval] = local.deletedBanks ?? [:]
        for (bid, ts) in (remote.deletedBanks ?? [:]) {
            mergedDeleted[bid] = max(mergedDeleted[bid] ?? 0, ts)
        }

        // 1. 建立双端统一的规范科目 ID 映射（按 ID 匹配；若 ID 不同但科目名一致，按确定性规则归一到同一 ID）
        var localIdRemap: [String: String] = [:]
        var remoteIdRemap: [String: String] = [:]
        var canonicalByName: [String: String] = [:]
        var allCanonicalIds: [String] = []
        var bankMetaByCanonical: [String: (bank: CourseBank, updatedAt: TimeInterval)] = [:]

        func registerBank(_ bank: CourseBank, updatedAt: TimeInterval, isRemote: Bool) {
            let nameKey = normalizeBankKey(bank.name)
            var canonicalId = bank.id

            if let existingId = canonicalByName[nameKey], existingId != bank.id {
                let chosen = chooseCanonicalBankId(existingId, bank.id)
                if chosen != existingId {
                    // 把旧 canonicalId 迁移到更小的 chosen
                    canonicalByName[nameKey] = chosen
                    for (k, v) in localIdRemap where v == existingId { localIdRemap[k] = chosen }
                    for (k, v) in remoteIdRemap where v == existingId { remoteIdRemap[k] = chosen }
                    if let prev = bankMetaByCanonical.removeValue(forKey: existingId) {
                        let movedBank = CourseBank(
                            id: chosen, name: prev.bank.name, icon: prev.bank.icon,
                            domainDescription: prev.bank.domainDescription,
                            errorTaxonomy: prev.bank.errorTaxonomy,
                            focusDimensions: prev.bank.focusDimensions,
                            isBuiltIn: prev.bank.isBuiltIn,
                            questionCount: prev.bank.questionCount
                        )
                        bankMetaByCanonical[chosen] = (movedBank, prev.updatedAt)
                    }
                    if let idx = allCanonicalIds.firstIndex(of: existingId) {
                        allCanonicalIds[idx] = chosen
                    }
                }
                canonicalId = chosen
            } else {
                canonicalByName[nameKey] = canonicalId
            }

            if isRemote {
                remoteIdRemap[bank.id] = canonicalId
            } else {
                localIdRemap[bank.id] = canonicalId
            }

            let normalizedBank = CourseBank(
                id: canonicalId,
                name: bank.name,
                icon: bank.icon,
                domainDescription: bank.domainDescription,
                errorTaxonomy: bank.errorTaxonomy,
                focusDimensions: bank.focusDimensions,
                isBuiltIn: bank.isBuiltIn || (canonicalId == CourseBank.builtInAiIntro.id),
                questionCount: bank.questionCount
            )

            if let existing = bankMetaByCanonical[canonicalId] {
                if updatedAt > existing.updatedAt {
                    bankMetaByCanonical[canonicalId] = (normalizedBank, updatedAt)
                }
            } else {
                bankMetaByCanonical[canonicalId] = (normalizedBank, updatedAt)
                if !allCanonicalIds.contains(canonicalId) {
                    allCanonicalIds.append(canonicalId)
                }
            }
        }

        for lb in local.banks {
            let ts = local.bankStates[lb.id]?.updatedAt ?? 0
            registerBank(lb, updatedAt: ts, isRemote: false)
        }
        for rb in remote.banks {
            let ts = remote.bankStates[rb.id]?.updatedAt ?? 0
            registerBank(rb, updatedAt: ts, isRemote: true)
        }

        // 过滤已被删除墓碑标记的科目（前提：删除时间严格晚于该科目最后更新时间，且非内置科目）
        var mergedBanks: [CourseBank] = []
        for cid in allCanonicalIds {
            guard let meta = bankMetaByCanonical[cid] else { continue }
            let localIds = localIdRemap.filter { $0.value == cid }.map(\.key)
            let remoteIds = remoteIdRemap.filter { $0.value == cid }.map(\.key)
            let relatedIds = Set(localIds + remoteIds + [cid])
            let latestDelete = relatedIds.compactMap { mergedDeleted[$0] }.max() ?? 0
            let latestUpdate = max(
                localIds.compactMap { local.bankStates[$0]?.updatedAt }.max() ?? 0,
                remoteIds.compactMap { remote.bankStates[$0]?.updatedAt }.max() ?? 0
            )
            if !meta.bank.isBuiltIn && latestDelete > 0 && latestDelete > latestUpdate {
                continue
            }
            mergedBanks.append(meta.bank)
        }

        // 2. 合并每个科目的题目（并集去重，保证新增题目不丢失）
        var mergedQuestions: [String: [Question]] = [:]
        for b in mergedBanks {
            let localIds = localIdRemap.filter { $0.value == b.id }.map(\.key)
            let remoteIds = remoteIdRemap.filter { $0.value == b.id }.map(\.key)

            var localQs: [Question] = []
            for lid in localIds { localQs.append(contentsOf: local.bankQuestions[lid] ?? []) }
            var remoteQs: [Question] = []
            for rid in remoteIds { remoteQs.append(contentsOf: remote.bankQuestions[rid] ?? []) }

            if localQs.isEmpty {
                mergedQuestions[b.id] = remoteQs
            } else if remoteQs.isEmpty {
                mergedQuestions[b.id] = localQs
            } else {
                var result = localQs
                var seenIds = Set(localQs.map(\.id))
                var seenStems = Set(localQs.map { $0.stem.trimmingCharacters(in: .whitespacesAndNewlines) })
                var maxId = localQs.map(\.id).max() ?? 0

                for rq in remoteQs {
                    let st = rq.stem.trimmingCharacters(in: .whitespacesAndNewlines)
                    if seenStems.contains(st) { continue }
                    let assignedId = seenIds.contains(rq.id) ? (maxId + 1) : rq.id
                    maxId = max(maxId, assignedId)
                    seenIds.insert(assignedId)
                    seenStems.insert(st)
                    result.append(Question(
                        id: assignedId,
                        chapterId: rq.chapterId,
                        chapterLabel: rq.chapterLabel,
                        source: rq.source,
                        num: assignedId,
                        type: rq.type,
                        stem: rq.stem,
                        options: rq.options,
                        answer: rq.answer,
                        explanation: rq.explanation,
                        knowledgePoint: rq.knowledgePoint,
                        isKey: rq.isKey,
                        tag: rq.tag
                    ))
                }
                mergedQuestions[b.id] = result
            }
        }

        for i in mergedBanks.indices {
            mergedBanks[i].questionCount = mergedQuestions[mergedBanks[i].id]?.count ?? mergedBanks[i].questionCount
        }

        // 3. 合并每个科目的刷题记录、收藏、已掌握、便签笔记与 AI 诊断报告
        var mergedStates: [String: CloudBankState] = [:]
        for b in mergedBanks {
            let localIds = localIdRemap.filter { $0.value == b.id }.map(\.key)
            let remoteIds = remoteIdRemap.filter { $0.value == b.id }.map(\.key)

            let lState = localIds.compactMap { local.bankStates[$0] }.max(by: { $0.updatedAt < $1.updatedAt })
            let rState = remoteIds.compactMap { remote.bankStates[$0] }.max(by: { $0.updatedAt < $1.updatedAt })

            switch (lState, rState) {
            case (let l?, let r?):
                let lCleared = l.clearedAt ?? 0
                let rCleared = r.clearedAt ?? 0

                // 如果某一端在另一端最后更新之后执行了「清空记录」，以清空后的状态为准
                if rCleared > l.updatedAt && rCleared >= lCleared {
                    var preserved = r
                    if preserved.notes == nil, let ln = l.notes, !ln.isEmpty {
                        preserved.notes = ln
                    }
                    mergedStates[b.id] = preserved
                    continue
                }
                if lCleared > r.updatedAt && lCleared > rCleared {
                    var preserved = l
                    if (preserved.notes ?? [:]).isEmpty, let rn = r.notes, !rn.isEmpty {
                        preserved.notes = rn
                    }
                    mergedStates[b.id] = preserved
                    continue
                }

                // 刷题历史：每题取更大的 attempts 和 wrongs（单调递增不倒退）
                var hist = l.history
                for (qid, rRec) in r.history {
                    if var lRec = hist[qid] {
                        lRec.attempts = max(lRec.attempts, rRec.attempts)
                        lRec.wrongs = max(lRec.wrongs, rRec.wrongs)
                        if r.updatedAt >= l.updatedAt && !rRec.lastWrongChoice.isEmpty {
                            lRec.lastWrongChoice = rRec.lastWrongChoice
                        }
                        hist[qid] = lRec
                    } else {
                        hist[qid] = rRec
                    }
                }

                // 收藏 / 已掌握：
                // - 若两端时间戳都为 0（历史遗留无时间戳状态），做并集避免空端覆盖有数据端；
                // - 否则取较新时间戳一侧，保证取消收藏、斩杀、放回题库都能准确同步。
                let remoteNewer = r.updatedAt > l.updatedAt
                let favs: [Int]
                let mast: [Int]
                if l.updatedAt == 0 && r.updatedAt == 0 {
                    favs = Array(Set(l.favorites).union(r.favorites)).sorted()
                    mast = Array(Set(l.mastered).union(r.mastered)).sorted()
                } else {
                    favs = remoteNewer ? r.favorites : l.favorites
                    mast = remoteNewer ? r.mastered : l.mastered
                }

                // 每题笔记：
                // 若远端是旧版本（r.notes == nil），保留本地全部笔记，绝不抹掉！
                // 若双端均支持笔记，取非空并集；同题双端都有时取较新时间戳一侧。
                var mergedNotes = l.notes ?? [:]
                if let rNotes = r.notes {
                    for (qid, rNote) in rNotes {
                        let rTrim = rNote.trimmingCharacters(in: .whitespacesAndNewlines)
                        if mergedNotes[qid] == nil {
                            if !rTrim.isEmpty { mergedNotes[qid] = rNote }
                        } else if remoteNewer {
                            if rTrim.isEmpty {
                                mergedNotes.removeValue(forKey: qid)
                            } else {
                                mergedNotes[qid] = rNote
                            }
                        }
                    }
                }

                // AI 诊断报告：优先保留较新且非空的报告
                let rep: String
                let repTime: String
                if remoteNewer && !r.lastAiReport.isEmpty {
                    rep = r.lastAiReport
                    repTime = r.lastAiTime
                } else if !l.lastAiReport.isEmpty {
                    rep = l.lastAiReport
                    repTime = l.lastAiTime
                } else {
                    rep = r.lastAiReport
                    repTime = r.lastAiTime
                }

                let mergedRemovedWrong: [Int]?
                if let rRem = r.removedFromWrong {
                    let lRem = l.removedFromWrong ?? []
                    if l.updatedAt == 0 && r.updatedAt == 0 {
                        mergedRemovedWrong = Array(Set(lRem).union(rRem)).sorted()
                    } else {
                        mergedRemovedWrong = remoteNewer ? rRem : lRem
                    }
                } else {
                    mergedRemovedWrong = l.removedFromWrong
                }

                let mergedCleared = max(lCleared, rCleared)
                mergedStates[b.id] = CloudBankState(
                    history: hist,
                    favorites: favs,
                    mastered: mast,
                    removedFromWrong: mergedRemovedWrong,
                    notes: mergedNotes,
                    lastAiReport: rep,
                    lastAiTime: repTime,
                    updatedAt: max(l.updatedAt, r.updatedAt),
                    clearedAt: mergedCleared > 0 ? mergedCleared : nil
                )
            case (let l?, nil):
                mergedStates[b.id] = l
            case (nil, let r?):
                var st = r
                if st.notes == nil { st.notes = [:] }
                mergedStates[b.id] = st
            case (nil, nil):
                break
            }
        }

        // 4. 合并刷题断点记忆（每个 scopeKey 映射到规范 bankId，取 updatedAt 较新的进度）
        let validBankIds = Set(mergedBanks.map(\.id))
        var mergedCheckpoints: [String: PracticeCheckpoint] = [:]

        func ingestCheckpoints(_ source: [String: PracticeCheckpoint], remap: [String: String]) {
            for (rawKey, cp) in source {
                var mappedKey = rawKey
                var targetBankId = ""
                if let sep = rawKey.firstIndex(of: "|") {
                    let rawBid = String(rawKey[..<sep])
                    let canonical = remap[rawBid] ?? rawBid
                    targetBankId = canonical
                    mappedKey = canonical + String(rawKey[sep...])
                }
                if !targetBankId.isEmpty && !validBankIds.contains(targetBankId) {
                    continue
                }
                if let existing = mergedCheckpoints[mappedKey] {
                    if (cp.updatedAt ?? 0) > (existing.updatedAt ?? 0) {
                        mergedCheckpoints[mappedKey] = cp
                    }
                } else {
                    mergedCheckpoints[mappedKey] = cp
                }
            }
        }
        ingestCheckpoints(local.checkpoints, remap: localIdRemap)
        ingestCheckpoints(remote.checkpoints, remap: remoteIdRemap)

        // 5. 合并历次模拟考试记录（按 record.id 并集去重，按交卷时间升序）
        var mergedExamRecords: [String: [ExamSessionRecord]] = [:]
        for b in mergedBanks {
            let localIds = localIdRemap.filter { $0.value == b.id }.map(\.key)
            let remoteIds = remoteIdRemap.filter { $0.value == b.id }.map(\.key)
            var byRecId: [String: ExamSessionRecord] = [:]

            for lid in localIds {
                for r in (local.examRecords?[lid] ?? []) {
                    let normalized = ExamSessionRecord(
                        id: r.id, bankId: b.id, bankName: b.name,
                        startedAt: r.startedAt, finishedAt: r.finishedAt, durationSeconds: r.durationSeconds,
                        totalScore: r.totalScore, earnedScore: r.earnedScore, percentage: r.percentage,
                        correctCount: r.correctCount, wrongCount: r.wrongCount, totalCount: r.totalCount,
                        typeConfig: r.typeConfig, answers: r.answers, aiWeaknessAnalysis: r.aiWeaknessAnalysis
                    )
                    byRecId[r.id] = normalized
                }
            }
            for rid in remoteIds {
                for r in (remote.examRecords?[rid] ?? []) {
                    let normalized = ExamSessionRecord(
                        id: r.id, bankId: b.id, bankName: b.name,
                        startedAt: r.startedAt, finishedAt: r.finishedAt, durationSeconds: r.durationSeconds,
                        totalScore: r.totalScore, earnedScore: r.earnedScore, percentage: r.percentage,
                        correctCount: r.correctCount, wrongCount: r.wrongCount, totalCount: r.totalCount,
                        typeConfig: r.typeConfig, answers: r.answers, aiWeaknessAnalysis: r.aiWeaknessAnalysis
                    )
                    if let existing = byRecId[r.id] {
                        if (existing.aiWeaknessAnalysis ?? "").isEmpty && !(normalized.aiWeaknessAnalysis ?? "").isEmpty {
                            byRecId[r.id] = normalized
                        }
                    } else {
                        byRecId[r.id] = normalized
                    }
                }
            }
            let sorted = byRecId.values.sorted { $0.finishedAt < $1.finishedAt }
            if !sorted.isEmpty {
                mergedExamRecords[b.id] = sorted
            }
        }

        let remoteNewerGlobal = remote.updatedAt > local.updatedAt
        let merged = CloudSyncSnapshot(
            schemaVersion: 1,
            updatedAt: max(local.updatedAt, remote.updatedAt),
            deviceName: local.deviceName,
            banks: mergedBanks,
            bankQuestions: mergedQuestions,
            bankStates: mergedStates,
            checkpoints: mergedCheckpoints,
            examRecords: mergedExamRecords.isEmpty ? nil : mergedExamRecords,
            deletedBanks: mergedDeleted.isEmpty ? nil : mergedDeleted,
            allShortAnswerMode: remoteNewerGlobal ? (remote.allShortAnswerMode ?? local.allShortAnswerMode) : local.allShortAnswerMode,
            shuffleOrder: remoteNewerGlobal ? (remote.shuffleOrder ?? local.shuffleOrder) : local.shuffleOrder
        )

        // 判断是否真的需要写回云端（若合并结果与 remote 语义完全一致则仅做本地拉取，避免双端无意义互写）
        let needsCloudWrite = !snapshotsSemanticallyEqual(merged, remote)
        let localChanged = !snapshotsSemanticallyEqual(merged, local)

        return MergeOutcome(
            merged: merged,
            localIdRemap: localIdRemap,
            needsCloudWrite: needsCloudWrite,
            localChanged: localChanged
        )
    }

    private nonisolated static func snapshotsSemanticallyEqual(_ a: CloudSyncSnapshot, _ b: CloudSyncSnapshot) -> Bool {
        if a.banks != b.banks { return false }
        if a.bankStates != b.bankStates { return false }
        if a.checkpoints != b.checkpoints { return false }
        if (a.examRecords ?? [:]) != (b.examRecords ?? [:]) { return false }
        if (a.deletedBanks ?? [:]) != (b.deletedBanks ?? [:]) { return false }
        if a.bankQuestions.keys != b.bankQuestions.keys { return false }
        for (bid, aQs) in a.bankQuestions {
            guard let bQs = b.bankQuestions[bid], aQs.count == bQs.count else { return false }
            if aQs != bQs { return false }
        }
        return true
    }

    // MARK: - Apply Merged Snapshot Back to Local Storage & Live UI

    private func applyMergedCloudSnapshot(
        _ merged: CloudSyncSnapshot,
        localIdRemap: [String: String],
        remoteUpdated: Bool
    ) {
        guard remoteUpdated else { return }
        isApplyingCloudSync = true
        defer { isApplyingCloudSync = false }

        let ud = UserDefaults.standard
        let oldBankIds = Set(banks.map(\.id))
        let newBankIds = Set(merged.banks.map(\.id))

        // 0. 同步删除墓碑并清理已被移除/合并重映射的旧本地科目文件
        if let delMap = merged.deletedBanks {
            saveDeletedBanks(delMap)
        }
        for obsoleteId in oldBankIds.subtracting(newBankIds) {
            try? FileManager.default.removeItem(at: bankQuestionsURL(obsoleteId))
            try? FileManager.default.removeItem(at: examRecordsURL(obsoleteId))
            ud.removeObject(forKey: "mac_history_\(obsoleteId)")
            ud.removeObject(forKey: "mac_favorites_\(obsoleteId)")
            ud.removeObject(forKey: "mac_mastered_\(obsoleteId)")
            ud.removeObject(forKey: "mac_removed_wrong_\(obsoleteId)")
            ud.removeObject(forKey: "mac_notes_\(obsoleteId)")
            ud.removeObject(forKey: "mac_report_\(obsoleteId)")
            ud.removeObject(forKey: "mac_report_time_\(obsoleteId)")
            ud.removeObject(forKey: "mac_bank_updated_\(obsoleteId)")
            ud.removeObject(forKey: "mac_bank_cleared_\(obsoleteId)")
        }

        // 1. 写入题库目录与各科题目文件
        banks = merged.banks
        saveBanksCatalogPublic()

        for (bid, qs) in merged.bankQuestions {
            if let data = try? JSONEncoder().encode(qs) {
                try? data.write(to: bankQuestionsURL(bid), options: .atomic)
            }
        }

        // 2. 写入各科学习记录、收藏、已掌握、便签、诊断报告
        for (bid, st) in merged.bankStates {
            if let encoded = try? JSONEncoder().encode(st.history) {
                ud.set(encoded, forKey: "mac_history_\(bid)")
            }
            ud.set(st.favorites, forKey: "mac_favorites_\(bid)")
            ud.set(st.mastered, forKey: "mac_mastered_\(bid)")
            if let remWrong = st.removedFromWrong {
                ud.set(remWrong, forKey: "mac_removed_wrong_\(bid)")
            }
            if let notesDict = st.notes, let encodedNotes = try? JSONEncoder().encode(notesDict) {
                ud.set(encodedNotes, forKey: "mac_notes_\(bid)")
            }
            ud.set(st.lastAiReport, forKey: "mac_report_\(bid)")
            ud.set(st.lastAiTime, forKey: "mac_report_time_\(bid)")
            ud.set(st.updatedAt, forKey: "mac_bank_updated_\(bid)")
            if let cleared = st.clearedAt, cleared > 0 {
                ud.set(cleared, forKey: "mac_bank_cleared_\(bid)")
            } else {
                ud.removeObject(forKey: "mac_bank_cleared_\(bid)")
            }
        }

        // 3. 写回合并后的刷题断点与考试记录
        replacePracticeCheckpoints(merged.checkpoints)
        for b in merged.banks {
            let recs = merged.examRecords?[b.id] ?? []
            if !recs.isEmpty, let data = try? JSONEncoder().encode(recs) {
                try? data.write(to: examRecordsURL(b.id), options: .atomic)
            }
        }

        // 4. 刷新当前活跃科目视图（若当前科目 ID 被规范映射，平滑跟随到新规范 ID）
        let remappedActive = localIdRemap[activeBankId] ?? activeBankId
        let targetBank = banks.contains(where: { $0.id == remappedActive }) ? remappedActive : (banks.first?.id ?? "")
        selectBank(targetBank)
        dataRevision += 1
        cloudSyncRevision += 1
    }
}
