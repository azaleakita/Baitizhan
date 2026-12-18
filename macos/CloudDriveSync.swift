import Foundation
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

// MARK: - Cloud Drive Sync Models (iCloud Drive Folder Bidirectional Sync)

struct CloudBankState: Codable {
    var history: [Int: StudyRecord]
    var favorites: [Int]
    var mastered: [Int]
    var notes: [Int: String]? = nil
    var lastAiReport: String
    var lastAiTime: String
    var updatedAt: TimeInterval
}

struct CloudSyncSnapshot: Codable {
    var schemaVersion: Int = 1
    var updatedAt: TimeInterval
    var deviceName: String
    var banks: [CourseBank]
    var bankQuestions: [String: [Question]]
    var bankStates: [String: CloudBankState]
    var checkpoints: [String: PracticeCheckpoint]
    var allShortAnswerMode: Bool?
    var shuffleOrder: Bool?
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
            #if os(macOS)
            let bookmark = try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
            #else
            let bookmark = try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
            #endif
            let ud = UserDefaults.standard
            ud.set(bookmark, forKey: "cloud_sync_folder_bookmark")
            ud.set(url.lastPathComponent, forKey: "cloud_sync_folder_name")
            ud.set(url.path, forKey: "cloud_sync_folder_path")

            cloudSyncFolderName = url.lastPathComponent
            cloudSyncFolderPath = url.path
            cloudSyncError = ""
            cloudSyncStatus = "已绑定目录「\(url.lastPathComponent)」，正在首次双向同步…"
            syncWithCloudDrive(trigger: "bind")
        } catch {
            cloudSyncError = "无法保存同步目录访问权限：\(error.localizedDescription)"
        }
    }

    /// 断开 iCloud 云盘目录绑定（不删除本机或云盘中的任何数据）
    func unbindCloudSyncFolder() {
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
    }

    /// 刷题/收藏/斩杀/导入后防抖自动推送（2.5 秒合并写入，避免频繁触发 iCloud 冲突）
    func scheduleCloudSyncPush() {
        guard isCloudSyncConfigured, cloudAutoSyncEnabled, !isApplyingCloudSync else { return }
        cloudPushDebounceTask?.cancel()
        cloudPushDebounceTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                self?.syncWithCloudDrive(trigger: "auto-push")
            }
        }
    }

    /// 执行一次完整的「拉取 iCloud → 双向合并 → 应用本机 → 写回 iCloud」协调同步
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
                    self.applyMergedCloudSnapshot(result.merged, remoteUpdated: result.hadRemoteChanges)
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
                    #if os(macOS)
                    if let refreshed = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) {
                        ud.set(refreshed, forKey: "cloud_sync_folder_bookmark")
                    }
                    #else
                    if let refreshed = try? url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil) {
                        ud.set(refreshed, forKey: "cloud_sync_folder_bookmark")
                    }
                    #endif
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
        let ud = UserDefaults.standard

        for bank in banks {
            let qs = (bank.id == activeBankId && !allQuestions.isEmpty) ? allQuestions : loadQuestionsForBank(bank.id)
            qsMap[bank.id] = qs
            let st = loadStudyState(forBankId: bank.id)
            let updatedAt = ud.double(forKey: "mac_bank_updated_\(bank.id)")
            stateMap[bank.id] = CloudBankState(
                history: st.history,
                favorites: Array(st.favorites).sorted(),
                mastered: Array(st.mastered).sorted(),
                notes: loadNotes(forBankId: bank.id),
                lastAiReport: st.report,
                lastAiTime: st.reportTime,
                updatedAt: updatedAt
            )
        }

        return CloudSyncSnapshot(
            schemaVersion: 1,
            updatedAt: Date().timeIntervalSince1970,
            deviceName: Self.currentDeviceName,
            banks: banks,
            bankQuestions: qsMap,
            bankStates: stateMap,
            checkpoints: allPracticeCheckpoints(),
            allShortAnswerMode: allShortAnswerMode,
            shuffleOrder: shuffleOrder
        )
    }

    // MARK: - Coordinated File I/O + Bidirectional Merge

    private struct SyncIOOutcome: Sendable {
        let merged: CloudSyncSnapshot
        let hadRemoteChanges: Bool
        let remoteDevice: String?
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
        let fm = FileManager.default

        // 如果 iCloud Drive 上有云端占位文件，主动触发下载
        try? fm.startDownloadingUbiquitousItem(at: fileURL)

        let coordinator = NSFileCoordinator(filePresenter: nil)
        var readCoordError: NSError?
        var remoteSnapshot: CloudSyncSnapshot? = nil

        if fm.fileExists(atPath: fileURL.path) {
            coordinator.coordinate(readingItemAt: fileURL, options: [], error: &readCoordError) { readURL in
                if let data = try? Data(contentsOf: readURL),
                   let decoded = try? JSONDecoder().decode(CloudSyncSnapshot.self, from: data) {
                    remoteSnapshot = decoded
                }
            }
            if let readCoordError {
                throw readCoordError
            }
        }

        let merged: CloudSyncSnapshot
        let hadRemoteChanges: Bool
        let remoteDevice: String?

        if let remote = remoteSnapshot {
            merged = mergeSnapshots(local: local, remote: remote)
            hadRemoteChanges = true
            remoteDevice = remote.deviceName
        } else {
            merged = local
            hadRemoteChanges = false
            remoteDevice = nil
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let payloadData = try encoder.encode(merged)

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

        return SyncIOOutcome(merged: merged, hadRemoteChanges: hadRemoteChanges, remoteDevice: remoteDevice)
    }

    private nonisolated static func normalizeBankKey(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private nonisolated static func mergeSnapshots(local: CloudSyncSnapshot, remote: CloudSyncSnapshot) -> CloudSyncSnapshot {
        // 1. 合并科目清单（按 id 匹配，若 id 不同但科目名完全一致则归一到主 id，避免 Mac/iPad 重复建同名科目）
        var mergedBanks: [CourseBank] = []
        var bankById: [String: CourseBank] = [:]
        var nameToCanonicalId: [String: String] = [:]
        var remoteIdRemap: [String: String] = [:]

        for b in local.banks {
            bankById[b.id] = b
            nameToCanonicalId[normalizeBankKey(b.name)] = b.id
            mergedBanks.append(b)
        }

        for rb in remote.banks {
            if let existing = bankById[rb.id] {
                remoteIdRemap[rb.id] = existing.id
                let lTs = local.bankStates[existing.id]?.updatedAt ?? 0
                let rTs = remote.bankStates[rb.id]?.updatedAt ?? 0
                if rTs > lTs {
                    bankById[existing.id] = rb
                    if let idx = mergedBanks.firstIndex(where: { $0.id == existing.id }) {
                        mergedBanks[idx] = rb
                    }
                }
            } else if let canonicalId = nameToCanonicalId[normalizeBankKey(rb.name)] {
                remoteIdRemap[rb.id] = canonicalId
            } else {
                remoteIdRemap[rb.id] = rb.id
                bankById[rb.id] = rb
                nameToCanonicalId[normalizeBankKey(rb.name)] = rb.id
                mergedBanks.append(rb)
            }
        }

        // 2. 合并每个科目的题目（按题号 + 规范化题干做并集去重，保证新增题目不丢失）
        var mergedQuestions: [String: [Question]] = [:]
        for b in mergedBanks {
            let localQs = local.bankQuestions[b.id] ?? []
            let matchingRemoteIds = remoteIdRemap.filter { $0.value == b.id }.map(\.key)
            var remoteQs: [Question] = []
            for rid in matchingRemoteIds {
                remoteQs.append(contentsOf: remote.bankQuestions[rid] ?? [])
            }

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

        // 3. 合并每个科目的刷题记录、收藏、已掌握与 AI 诊断报告
        var mergedStates: [String: CloudBankState] = [:]
        for b in mergedBanks {
            let lState = local.bankStates[b.id]
            let matchingRemoteIds = remoteIdRemap.filter { $0.value == b.id }.map(\.key)
            let rState = matchingRemoteIds.compactMap { remote.bankStates[$0] }.max(by: { $0.updatedAt < $1.updatedAt })

            switch (lState, rState) {
            case (let l?, let r?):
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
                // 收藏 / 已掌握：以较新时间戳一侧为准（保证取消收藏、斩杀、放回题库都能准确同步）
                let remoteNewer = r.updatedAt > l.updatedAt
                let favs = remoteNewer ? r.favorites : l.favorites
                let mast = remoteNewer ? r.mastered : l.mastered

                // 每题笔记：双端并集保留，若同题双端都有笔记则取较新时间戳一侧
                var mergedNotes = l.notes ?? [:]
                for (qid, rNote) in (r.notes ?? [:]) {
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

                mergedStates[b.id] = CloudBankState(
                    history: hist,
                    favorites: favs,
                    mastered: mast,
                    notes: mergedNotes,
                    lastAiReport: rep,
                    lastAiTime: repTime,
                    updatedAt: max(l.updatedAt, r.updatedAt)
                )
            case (let l?, nil):
                mergedStates[b.id] = l
            case (nil, let r?):
                mergedStates[b.id] = r
            case (nil, nil):
                break
            }
        }

        // 4. 合并刷题断点记忆（每个 scopeKey 取 updatedAt 较新的进度！）
        var mergedCheckpoints = local.checkpoints
        for (rawKey, rCp) in remote.checkpoints {
            var mappedKey = rawKey
            if let sep = rawKey.firstIndex(of: "|") {
                let rBid = String(rawKey[..<sep])
                if let canonical = remoteIdRemap[rBid] {
                    mappedKey = canonical + String(rawKey[sep...])
                }
            }
            if let lCp = mergedCheckpoints[mappedKey] {
                if (rCp.updatedAt ?? 0) > (lCp.updatedAt ?? 0) {
                    mergedCheckpoints[mappedKey] = rCp
                }
            } else {
                mergedCheckpoints[mappedKey] = rCp
            }
        }

        let remoteNewerGlobal = remote.updatedAt > local.updatedAt
        return CloudSyncSnapshot(
            schemaVersion: 1,
            updatedAt: max(local.updatedAt, remote.updatedAt, Date().timeIntervalSince1970),
            deviceName: local.deviceName,
            banks: mergedBanks,
            bankQuestions: mergedQuestions,
            bankStates: mergedStates,
            checkpoints: mergedCheckpoints,
            allShortAnswerMode: remoteNewerGlobal ? (remote.allShortAnswerMode ?? local.allShortAnswerMode) : local.allShortAnswerMode,
            shuffleOrder: remoteNewerGlobal ? (remote.shuffleOrder ?? local.shuffleOrder) : local.shuffleOrder
        )
    }

    // MARK: - Apply Merged Snapshot Back to Local Storage & Live UI

    private func applyMergedCloudSnapshot(_ merged: CloudSyncSnapshot, remoteUpdated: Bool) {
        guard remoteUpdated else { return }
        isApplyingCloudSync = true
        defer { isApplyingCloudSync = false }

        let ud = UserDefaults.standard

        // 1. 写入题库目录与各科题目文件
        banks = merged.banks
        saveBanksCatalogPublic()

        for (bid, qs) in merged.bankQuestions {
            if let data = try? JSONEncoder().encode(qs) {
                try? data.write(to: bankQuestionsURL(bid), options: .atomic)
            }
        }

        // 2. 写入各科学习记录、收藏、已掌握、诊断报告
        for (bid, st) in merged.bankStates {
            if let encoded = try? JSONEncoder().encode(st.history) {
                ud.set(encoded, forKey: "mac_history_\(bid)")
            }
            ud.set(st.favorites, forKey: "mac_favorites_\(bid)")
            ud.set(st.mastered, forKey: "mac_mastered_\(bid)")
            if let notesDict = st.notes, let encodedNotes = try? JSONEncoder().encode(notesDict) {
                ud.set(encodedNotes, forKey: "mac_notes_\(bid)")
            }
            ud.set(st.lastAiReport, forKey: "mac_report_\(bid)")
            ud.set(st.lastAiTime, forKey: "mac_report_time_\(bid)")
            ud.set(st.updatedAt, forKey: "mac_bank_updated_\(bid)")
        }

        // 3. 写回合并后的刷题断点
        replacePracticeCheckpoints(merged.checkpoints)

        // 4. 刷新当前活跃科目视图（如果本机之前是空的，自动切到第一个同步来的科目）
        let targetBank = banks.contains(where: { $0.id == activeBankId }) ? activeBankId : (banks.first?.id ?? "")
        if !targetBank.isEmpty {
            selectBank(targetBank)
            dataRevision += 1
        }
    }
}
