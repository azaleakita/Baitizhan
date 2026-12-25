import Foundation
import Network
import AppKit

/// 本机 127.0.0.1 轻量 HTTP 控制服务（供 Antigravity CLI 与 TaskSlip 联动使用）
final class LocalControlServer: @unchecked Sendable {
    static let shared = LocalControlServer()

    private let queue = DispatchQueue(label: "com.aiexam.localcontrol", qos: .userInitiated)
    private var listener: NWListener?
    private weak var store: ExamStore?
    private(set) var activePort: UInt16 = 0
    private var started = false
    private var runtimeFileURL: URL?

    private init() {}

    @MainActor
    func start(store: ExamStore) {
        self.store = store
        guard !started else { return }
        started = true
        let runtimeDir = store.appSupportDir
        self.runtimeFileURL = runtimeDir.appendingPathComponent("runtime.json")
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            if let url = self?.runtimeFileURL {
                try? FileManager.default.removeItem(at: url)
            }
            self?.listener?.cancel()
        }
        queue.async { [weak self] in
            self?.tryStartListening(port: 17322, maxPort: 17339, runtimeDir: runtimeDir)
        }
    }

    private func tryStartListening(port: UInt16, maxPort: UInt16, runtimeDir: URL) {
        guard port <= maxPort else { return }
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        params.requiredLocalEndpoint = NWEndpoint.hostPort(
            host: NWEndpoint.Host("127.0.0.1"),
            port: NWEndpoint.Port(rawValue: port)!
        )

        do {
            let l = try NWListener(using: params)
            l.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    self.activePort = port
                    self.writeRuntimeFile(dir: runtimeDir, port: port)
                case .failed:
                    l.cancel()
                    self.tryStartListening(port: port + 1, maxPort: maxPort, runtimeDir: runtimeDir)
                default:
                    break
                }
            }
            l.newConnectionHandler = { [weak self] conn in
                self?.handleConnection(conn)
            }
            self.listener = l
            l.start(queue: queue)
        } catch {
            tryStartListening(port: port + 1, maxPort: maxPort, runtimeDir: runtimeDir)
        }
    }

    private func writeRuntimeFile(dir: URL, port: UInt16) {
        let info: [String: Any] = [
            "ok": true,
            "app": "百题斩",
            "host": "127.0.0.1",
            "port": Int(port),
            "pid": Int(ProcessInfo.processInfo.processIdentifier),
            "version": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "4.2",
            "startedAt": ISO8601DateFormatter().string(from: Date())
        ]
        if let data = try? JSONSerialization.data(withJSONObject: info, options: [.prettyPrinted]) {
            try? data.write(to: dir.appendingPathComponent("runtime.json"), options: .atomic)
        }
    }

    // MARK: - HTTP Connection Handling

    private func handleConnection(_ conn: NWConnection) {
        conn.start(queue: queue)
        receiveHTTPRequest(conn: conn, buffer: Data())
    }

    private func receiveHTTPRequest(conn: NWConnection, buffer: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 262_144) { [weak self] data, _, isComplete, error in
            guard let self else { conn.cancel(); return }
            if error != nil {
                conn.cancel()
                return
            }
            var acc = buffer
            if let data { acc.append(data) }

            let headerSep = Data([0x0D, 0x0A, 0x0D, 0x0A]) // \r\n\r\n
            if let sepRange = acc.range(of: headerSep) {
                let headerData = acc[..<sepRange.lowerBound]
                let bodyStart = sepRange.upperBound
                let headerStr = String(data: headerData, encoding: .utf8) ?? ""
                let contentLength = self.parseContentLength(from: headerStr)
                let receivedBodyLen = acc.count - bodyStart

                if receivedBodyLen >= contentLength || isComplete {
                    let bodyData = acc.subdata(in: bodyStart..<min(acc.count, bodyStart + max(0, contentLength)))
                    self.dispatchRequest(headerStr: headerStr, body: bodyData, conn: conn)
                    return
                }
            } else if isComplete {
                conn.cancel()
                return
            }

            if !isComplete && acc.count < 16 * 1024 * 1024 {
                self.receiveHTTPRequest(conn: conn, buffer: acc)
            } else {
                self.sendJSON(conn: conn, status: 413, payload: ["ok": false, "error": "Payload too large"])
            }
        }
    }

    private func parseContentLength(from headerStr: String) -> Int {
        for line in headerStr.components(separatedBy: "\r\n") {
            let lower = line.lowercased()
            if lower.hasPrefix("content-length:") {
                let val = line.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)
                return Int(val) ?? 0
            }
        }
        return 0
    }

    private func dispatchRequest(headerStr: String, body: Data, conn: NWConnection) {
        let firstLine = headerStr.components(separatedBy: "\r\n").first ?? ""
        let parts = firstLine.split(separator: " ")
        guard parts.count >= 2 else {
            sendJSON(conn: conn, status: 400, payload: ["ok": false, "error": "Malformed HTTP request"])
            return
        }
        let method = String(parts[0]).uppercased()
        let rawTarget = String(parts[1])
        let comps = URLComponents(string: "http://127.0.0.1" + rawTarget)
        let path = comps?.path ?? rawTarget
        var query: [String: String] = [:]
        for item in comps?.queryItems ?? [] {
            query[item.name] = item.value ?? ""
        }

        Task { @MainActor [weak self] in
            guard let self, let store = self.store else {
                self?.sendJSON(conn: conn, status: 503, payload: ["ok": false, "error": "ExamStore not ready"])
                return
            }
            let (status, payload) = self.route(method: method, path: path, query: query, body: body, store: store)
            self.sendJSON(conn: conn, status: status, payload: payload)
        }
    }

    private func sendJSON(conn: NWConnection, status: Int, payload: [String: Any]) {
        let jsonData = (try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]))
            ?? Data("{\"ok\":false}".utf8)
        let statusText: String
        switch status {
        case 200: statusText = "OK"
        case 400: statusText = "Bad Request"
        case 404: statusText = "Not Found"
        case 413: statusText = "Payload Too Large"
        default: statusText = "Error"
        }
        let header = "HTTP/1.1 \(status) \(statusText)\r\n"
            + "Content-Type: application/json; charset=utf-8\r\n"
            + "Content-Length: \(jsonData.count)\r\n"
            + "Connection: close\r\n\r\n"
        var response = Data(header.utf8)
        response.append(jsonData)
        conn.send(content: response, completion: .contentProcessed { _ in
            conn.cancel()
        })
    }

    // MARK: - API Routes (@MainActor)

    @MainActor
    private func route(
        method: String,
        path: String,
        query: [String: String],
        body: Data,
        store: ExamStore
    ) -> (Int, [String: Any]) {
        if method == "GET" && path == "/health" {
            return (200, [
                "ok": true,
                "app": "百题斩",
                "port": Int(activePort),
                "pid": Int(ProcessInfo.processInfo.processIdentifier),
                "banksCount": store.banks.count
            ])
        }

        if method == "GET" && path == "/status" {
            let chapters: [[String: Any]] = store.activeChapters.map { ch in
                [
                    "id": ch.id,
                    "label": ch.label,
                    "count": ch.count,
                    "remaining": store.remainingCountForChapter(ch.id)
                ]
            }
            return (200, [
                "ok": true,
                "activeBankId": store.activeBankId,
                "activeBankName": store.activeBank.name,
                "banksCount": store.banks.count,
                "totalQuestions": store.allQuestions.count,
                "activePracticeCount": store.activePracticeQuestions.count,
                "wrongCount": store.wrongQuestions.count,
                "masteredCount": store.masteredQuestions.count,
                "favoritesCount": store.favorites.count,
                "totalAttempts": store.totalAttempts,
                "hasUnreadAiReport": store.hasUnreadAiReport,
                "lastAiTime": store.lastAiTime,
                "navigation": describeNavigation(store.currentNavigation),
                "chapters": chapters
            ])
        }

        if method == "GET" && path == "/banks" {
            let list: [[String: Any]] = store.banks.map { b in
                let qs = store.loadQuestionsForBank(b.id)
                let st = store.loadStudyState(forBankId: b.id)
                let wrongCnt = qs.filter { $0.isKey || (st.history[$0.id]?.wrongs ?? 0) > 0 }.count
                var chOrder: [String] = []
                var chLabels: [String: String] = [:]
                var chCounts: [String: Int] = [:]
                for q in qs {
                    let cid = q.chapterId.isEmpty ? "default" : q.chapterId
                    if chCounts[cid] == nil {
                        chOrder.append(cid)
                        chLabels[cid] = q.chapterLabel
                    }
                    chCounts[cid, default: 0] += 1
                }
                let chList: [[String: Any]] = chOrder.map { cid in
                    ["id": cid, "label": chLabels[cid] ?? cid, "count": chCounts[cid] ?? 0]
                }
                return [
                    "id": b.id,
                    "name": b.name,
                    "icon": b.icon,
                    "domainDescription": b.domainDescription,
                    "errorTaxonomy": b.errorTaxonomy,
                    "focusDimensions": b.focusDimensions,
                    "questionCount": qs.count,
                    "wrongCount": wrongCnt,
                    "masteredCount": st.mastered.count,
                    "favoritesCount": st.favorites.count,
                    "chapters": chList
                ]
            }
            return (200, [
                "ok": true,
                "activeBankId": store.activeBankId,
                "banks": list
            ])
        }

        if method == "GET" && (path == "/questions" || path == "/wrongs") {
            let bankId = (query["bankId"]?.isEmpty == false) ? query["bankId"]! : store.activeBankId
            let chapterId = query["chapterId"] ?? ""
            let scope = path == "/wrongs" ? "wrong" : (query["scope"]?.isEmpty == false ? query["scope"]! : "all")
            let kw = (query["q"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let limit = Int(query["limit"] ?? "") ?? 200

            let qs = store.loadQuestionsForBank(bankId)
            let st = store.loadStudyState(forBankId: bankId)

            var filtered = qs.filter { q in
                if !chapterId.isEmpty && q.chapterId != chapterId { return false }
                switch scope {
                case "wrong":
                    return q.isKey || (st.history[q.id]?.wrongs ?? 0) > 0
                case "key":
                    return q.isKey
                case "mastered":
                    return st.mastered.contains(q.id)
                case "favorites":
                    return st.favorites.contains(q.id)
                case "unmastered":
                    return !st.mastered.contains(q.id)
                default:
                    return true
                }
            }

            if !kw.isEmpty {
                filtered = filtered.filter { q in
                    q.stem.lowercased().contains(kw)
                    || q.knowledgePoint.lowercased().contains(kw)
                    || q.explanation.lowercased().contains(kw)
                    || q.chapterLabel.lowercased().contains(kw)
                    || q.tag.lowercased().contains(kw)
                }
            }

            // 错题按错次降序，重点优先
            if scope == "wrong" {
                filtered.sort { a, b in
                    let wa = st.history[a.id]?.wrongs ?? 0
                    let wb = st.history[b.id]?.wrongs ?? 0
                    if wa != wb { return wa > wb }
                    if a.isKey != b.isKey { return a.isKey && !b.isKey }
                    return a.id < b.id
                }
            }

            let items: [[String: Any]] = filtered.prefix(max(1, limit)).map { q in
                let rec = st.history[q.id] ?? StudyRecord()
                return [
                    "id": q.id,
                    "chapterId": q.chapterId,
                    "chapterLabel": q.chapterLabel,
                    "source": q.source,
                    "type": q.type,
                    "stem": q.stem,
                    "options": q.options.map { ["key": $0.key, "text": $0.text] },
                    "answer": q.answer,
                    "explanation": q.explanation,
                    "knowledgePoint": q.knowledgePoint,
                    "isKey": q.isKey,
                    "tag": q.tag,
                    "isMastered": st.mastered.contains(q.id),
                    "isFavorite": st.favorites.contains(q.id),
                    "attempts": rec.attempts,
                    "wrongs": rec.wrongs,
                    "lastWrongChoice": rec.lastWrongChoice
                ]
            }

            var resp: [String: Any] = [
                "ok": true,
                "bankId": bankId,
                "chapterId": chapterId,
                "scope": scope,
                "totalMatched": filtered.count,
                "returned": items.count,
                "questions": items
            ]
            if path == "/wrongs" {
                resp["lastAiReport"] = st.report
                resp["lastAiTime"] = st.reportTime
            }
            return (200, resp)
        }

        if method == "POST" && path == "/action" {
            guard let obj = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
                  let action = obj["action"] as? String else {
                return (400, ["ok": false, "error": "Invalid JSON body or missing 'action'"])
            }
            return handleAction(action: action, obj: obj, store: store)
        }

        return (404, ["ok": false, "error": "Route not found: \(method) \(path)"])
    }

    @MainActor
    private func handleAction(action: String, obj: [String: Any], store: ExamStore) -> (Int, [String: Any]) {
        switch action {
        case "upsert_bank":
            let rawId = (obj["bankId"] as? String ?? obj["id"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let name = (obj["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let bankId = rawId.isEmpty ? "custom_\(UUID().uuidString.prefix(8).lowercased())" : rawId
            let icon = (obj["icon"] as? String)?.isEmpty == false ? (obj["icon"] as! String) : "book.closed"
            let domain = (obj["domainDescription"] as? String)?.isEmpty == false
                ? (obj["domainDescription"] as! String)
                : "与 Antigravity / TaskSlip 联动的专项题库"
            let taxonomy = (obj["errorTaxonomy"] as? [String])?.isEmpty == false
                ? (obj["errorTaxonomy"] as! [String])
                : ["概念理解偏差", "细节与条件遗漏", "公式/方法误用", "审题与表达疏漏"]
            let focus = (obj["focusDimensions"] as? String)?.isEmpty == false
                ? (obj["focusDimensions"] as! String)
                : "优先攻克高频错题与薄弱知识点"
            let switchTo = obj["switchTo"] as? Bool ?? false

            let bank = CourseBank(
                id: bankId,
                name: name.isEmpty ? bankId : name,
                icon: icon,
                domainDescription: domain,
                errorTaxonomy: taxonomy,
                focusDimensions: focus,
                isBuiltIn: false,
                questionCount: 0
            )
            let saved = store.upsertBank(bank, switchToIt: switchTo)
            return (200, [
                "ok": true,
                "bankId": saved.id,
                "name": saved.name,
                "questionCount": saved.questionCount
            ])

        case "push_questions":
            let rawBankId = (obj["bankId"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let bankId = rawBankId.isEmpty ? store.activeBankId : rawBankId
            guard !bankId.isEmpty else {
                return (400, ["ok": false, "error": "Missing bankId and no active bank"])
            }
            // 若目标题库不存在，自动创建
            if !store.banks.contains(where: { $0.id == bankId }) {
                let bankName = (obj["bankName"] as? String)?.isEmpty == false ? (obj["bankName"] as! String) : bankId
                let icon = (obj["icon"] as? String)?.isEmpty == false ? (obj["icon"] as! String) : "sparkles"
                store.upsertBank(CourseBank(
                    id: bankId,
                    name: bankName,
                    icon: icon,
                    domainDescription: (obj["domainDescription"] as? String) ?? "由 Antigravity 定向推送的薄弱点专项题库",
                    errorTaxonomy: (obj["errorTaxonomy"] as? [String]) ?? ["概念理解偏差", "细节与条件遗漏", "公式/方法误用", "审题与表达疏漏"],
                    focusDimensions: (obj["focusDimensions"] as? String) ?? "精准攻克薄弱知识点与高频易错点",
                    isBuiltIn: false,
                    questionCount: 0
                ), switchToIt: false)
            }

            let defaultChapterId = (obj["chapterId"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "ag_weak"
            let defaultChapterLabel = (obj["chapterLabel"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "薄弱点专项"
            let defaultSource = (obj["source"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "Antigravity"
            let defaultIsKey = obj["isKey"] as? Bool ?? true
            let defaultTag = (obj["tag"] as? String) ?? "薄弱点"

            guard let rawItems = obj["questions"] as? [[String: Any]], !rawItems.isEmpty else {
                return (400, ["ok": false, "error": "Missing non-empty 'questions' array"])
            }

            var parsed: [Question] = []
            for (idx, item) in rawItems.enumerated() {
                let stem = (item["stem"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !stem.isEmpty else { continue }

                let rawType = (item["type"] as? String ?? "单选题").trimmingCharacters(in: .whitespacesAndNewlines)
                let validTypes = ["单选题", "多选题", "判断题", "填空题", "简答题"]
                let qType = validTypes.contains(rawType) ? rawType : "单选题"

                let chId = (item["chapterId"] as? String)?.isEmpty == false ? (item["chapterId"] as! String) : defaultChapterId
                let chLabel = (item["chapterLabel"] as? String)?.isEmpty == false ? (item["chapterLabel"] as! String) : defaultChapterLabel
                let source = (item["source"] as? String)?.isEmpty == false ? (item["source"] as! String) : defaultSource
                let kp = (item["knowledgePoint"] as? String)?.isEmpty == false ? (item["knowledgePoint"] as! String) : chLabel
                let answer = (item["answer"] as? String)?.isEmpty == false ? (item["answer"] as! String) : "见解析"
                let explanation = (item["explanation"] as? String)?.isEmpty == false ? (item["explanation"] as! String) : "请结合「\(kp)」重点复盘。"
                let isKey = item["isKey"] as? Bool ?? defaultIsKey
                let tag = (item["tag"] as? String) ?? defaultTag

                var opts: [QuestionOption] = []
                if let rawOpts = item["options"] as? [[String: Any]] {
                    for o in rawOpts {
                        let k = (o["key"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                        let t = (o["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                        if !k.isEmpty {
                            opts.append(QuestionOption(key: k, text: t.isEmpty ? k : t))
                        }
                    }
                }
                if qType == "判断题" && opts.isEmpty {
                    opts = [QuestionOption(key: "对", text: "正确"), QuestionOption(key: "错", text: "错误")]
                }

                parsed.append(Question(
                    id: idx + 1,
                    chapterId: chId,
                    chapterLabel: chLabel,
                    source: source,
                    num: idx + 1,
                    type: qType,
                    stem: stem,
                    options: opts,
                    answer: answer,
                    explanation: explanation,
                    knowledgePoint: kp,
                    isKey: isKey,
                    tag: tag
                ))
            }

            let report = store.appendQuestionsWithReport(toBankId: bankId, newQuestions: parsed)

            if obj["switchTo"] as? Bool == true {
                store.selectBank(bankId)
                if let targetCh = parsed.first?.chapterId, !targetCh.isEmpty {
                    let label = parsed.first?.chapterLabel ?? defaultChapterLabel
                    store.externalNavigationRequest = .slashChapter(targetCh, label)
                } else {
                    store.externalNavigationRequest = .slashAll
                }
            }

            return (200, [
                "ok": true,
                "bankId": bankId,
                "addedCount": report.addedCount,
                "skippedCount": report.skippedCount,
                "addedIds": report.addedIds,
                "totalCount": report.totalCount
            ])

        case "mark_weak":
            let bankId = (obj["bankId"] as? String)?.isEmpty == false ? (obj["bankId"] as! String) : store.activeBankId
            let qids = obj["questionIds"] as? [Int]
            let keyword = obj["keyword"] as? String
            let tag = obj["tag"] as? String
            let isKey = obj["isKey"] as? Bool ?? true
            let unmarkMastered = obj["unmarkMastered"] as? Bool ?? true
            let affected = store.markQuestionsWeak(
                bankId: bankId,
                questionIds: qids,
                keyword: keyword,
                tag: tag,
                isKey: isKey,
                unmarkMastered: unmarkMastered
            )
            return (200, [
                "ok": true,
                "bankId": bankId,
                "affectedCount": affected.count,
                "affectedIds": affected
            ])

        case "select_bank", "navigate":
            if let bankId = obj["bankId"] as? String, !bankId.isEmpty {
                store.selectBank(bankId)
            }
            let view = (obj["view"] as? String ?? "").lowercased()
            let chapterId = (obj["chapterId"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !chapterId.isEmpty {
                let label = store.activeChapters.first(where: { $0.id == chapterId })?.label
                    ?? (obj["chapterLabel"] as? String)
                    ?? chapterId
                store.externalNavigationRequest = .slashChapter(chapterId, label)
            } else {
                switch view {
                case "all": store.externalNavigationRequest = .slashAll
                case "wrong": store.externalNavigationRequest = .slashWrong
                case "mastered": store.externalNavigationRequest = .slashMastered
                case "favorites": store.externalNavigationRequest = .slashFavorites
                case "notes", "noted": store.externalNavigationRequest = .slashNoted
                case "exam", "exam_mode": store.externalNavigationRequest = .examMode
                case "exam_history": store.externalNavigationRequest = .examHistory
                case "search": store.externalNavigationRequest = .bankSearch
                case "stats": store.externalNavigationRequest = .stats
                case "diagnosis", "aidiagnosis": store.externalNavigationRequest = .aiDiagnosis
                case "import": store.externalNavigationRequest = .importBank
                case "settings": store.externalNavigationRequest = .settings
                default:
                    if action == "select_bank" {
                        store.externalNavigationRequest = .slashAll
                    }
                }
            }
            if obj["activate"] as? Bool == true {
                NSApp.activate(ignoringOtherApps: true)
                let visibleWindows = NSApp.windows.filter { $0.isVisible && $0.canBecomeMain }
                if let win = visibleWindows.first ?? NSApp.windows.first(where: { $0.canBecomeMain }) {
                    win.deminiaturize(nil)
                    win.makeKeyAndOrderFront(nil)
                } else {
                    NSApp.sendAction(Selector(("newDocument:")), to: nil, from: nil)
                }
            }
            return (200, [
                "ok": true,
                "activeBankId": store.activeBankId,
                "activeBankName": store.activeBank.name
            ])

        case "update_question":
            let bankId = (obj["bankId"] as? String)?.isEmpty == false ? (obj["bankId"] as! String) : store.activeBankId
            guard let qid = obj["questionId"] as? Int ?? obj["id"] as? Int else {
                return (400, ["ok": false, "error": "Missing integer 'questionId'"])
            }
            var parsedOpts: [QuestionOption]? = nil
            if let rawOpts = obj["options"] as? [[String: Any]] {
                parsedOpts = rawOpts.compactMap { o in
                    let k = (o["key"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    let t = (o["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    return k.isEmpty ? nil : QuestionOption(key: k, text: t.isEmpty ? k : t)
                }
            }
            guard let updated = store.updateQuestion(
                bankId: bankId,
                questionId: qid,
                stem: obj["stem"] as? String,
                type: obj["type"] as? String,
                chapterId: obj["chapterId"] as? String,
                chapterLabel: obj["chapterLabel"] as? String,
                options: parsedOpts,
                answer: obj["answer"] as? String,
                explanation: obj["explanation"] as? String,
                knowledgePoint: obj["knowledgePoint"] as? String,
                isKey: obj["isKey"] as? Bool,
                tag: obj["tag"] as? String
            ) else {
                return (404, ["ok": false, "error": "Question \(qid) not found in bank \(bankId)"])
            }
            return (200, [
                "ok": true,
                "bankId": bankId,
                "questionId": updated.id,
                "stem": updated.stem,
                "answer": updated.answer,
                "isKey": updated.isKey,
                "tag": updated.tag
            ])

        case "delete_questions":
            let bankId = (obj["bankId"] as? String)?.isEmpty == false ? (obj["bankId"] as! String) : store.activeBankId
            guard let qids = obj["questionIds"] as? [Int], !qids.isEmpty else {
                return (400, ["ok": false, "error": "Missing non-empty integer array 'questionIds'"])
            }
            let res = store.deleteQuestions(bankId: bankId, questionIds: qids)
            return (200, [
                "ok": true,
                "bankId": bankId,
                "deletedIds": res.deletedIds,
                "deletedCount": res.deletedIds.count,
                "remainingCount": res.remainingCount
            ])

        case "set_diagnosis":
            let bankId = (obj["bankId"] as? String)?.isEmpty == false ? (obj["bankId"] as! String) : store.activeBankId
            guard let report = obj["report"] as? String, !report.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return (400, ["ok": false, "error": "Missing non-empty 'report'"])
            }
            store.setExternalDiagnosisReport(bankId: bankId, report: report, markUnread: obj["markUnread"] as? Bool ?? true)
            return (200, ["ok": true, "bankId": bankId])

        case "delete_bank":
            guard let bankId = obj["bankId"] as? String, !bankId.isEmpty else {
                return (400, ["ok": false, "error": "Missing bankId"])
            }
            store.deleteBank(bankId)
            return (200, ["ok": true, "deletedBankId": bankId, "activeBankId": store.activeBankId])

        default:
            return (400, ["ok": false, "error": "Unknown action: \(action)"])
        }
    }

    private func describeNavigation(_ nav: SidebarDestination) -> String {
        switch nav {
        case .slashAll: return "all"
        case .slashChapter(let id, _): return "chapter:\(id)"
        case .slashFrequency(let freq): return "frequency:\(freq)"
        case .slashWrong: return "wrong"
        case .slashMastered: return "mastered"
        case .slashFavorites: return "favorites"
        case .slashNoted: return "notes"
        case .examMode: return "exam_mode"
        case .examHistory: return "exam_history"
        case .bankSearch: return "search"
        case .stats: return "stats"
        case .aiDiagnosis: return "diagnosis"
        case .importBank: return "import"
        case .settings: return "settings"
        }
    }
}
