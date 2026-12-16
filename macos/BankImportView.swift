import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
import PhotosUI
#endif
import PDFKit
import Vision
import UniformTypeIdentifiers

// MARK: - AI Bank Recognition Engine

private enum BankRecognitionEngine {
    struct AiProfileDTO: Decodable {
        let name: String?
        let icon: String?
        let domainDescription: String?
        let errorTaxonomy: [String]?
        let focusDimensions: String?
    }

    struct AiOptionDTO: Decodable {
        let key: String?
        let text: String?
    }

    struct AiQuestionDTO: Decodable {
        let type: String?
        let chapterLabel: String?
        let stem: String?
        let options: [AiOptionDTO]?
        let answer: String?
        let explanation: String?
        let knowledgePoint: String?
    }

    static let allowedIcons: Set<String> = [
        "brain.head.profile", "book.closed", "function", "atom", "network",
        "cpu", "globe.asia.australia", "scale.3d", "stethoscope", "chart.xyaxis.line",
        "terminal", "doc.text", "graduationcap", "lightbulb", "sparkles"
    ]

    struct ExtractionResult: Sendable {
        let text: String
        let prebuiltQuestions: [Question]?
        let ocrPageCount: Int
        let totalPdfPages: Int
    }

    /// 判断单页文本层是否足够完整（过滤仅含页码、水印或乱码的扫描页）
    private static func hasUsableTextLayer(_ text: String) -> Bool {
        var meaningfulCount = 0
        for scalar in text.unicodeScalars {
            let v = scalar.value
            if (0x4E00...0x9FFF).contains(v) || (0x3400...0x4DBF).contains(v)
                || (0x30...0x39).contains(v) || (0x41...0x5A).contains(v) || (0x61...0x7A).contains(v) {
                meaningfulCount += 1
            }
        }
        return meaningfulCount >= 25
    }

    /// 将 PDFPage 渲染为高分辨率白底 CGImage，供 Vision OCR 使用（优先使用 cropBox 避开扫描件多余白边）
    private static func renderPDFPageToCGImage(_ page: PDFPage, maxDimension: CGFloat = 2400) -> CGImage? {
        let cropBox = page.bounds(for: .cropBox)
        let boxType: PDFDisplayBox = (cropBox.width > 0 && cropBox.height > 0) ? .cropBox : .mediaBox
        let box = page.bounds(for: boxType)
        guard box.width > 0, box.height > 0 else { return nil }

        let rotation = ((page.rotation % 360) + 360) % 360
        let rotatedSize = (rotation == 90 || rotation == 270)
            ? CGSize(width: box.height, height: box.width)
            : box.size

        let targetScale = min(2.5, maxDimension / max(rotatedSize.width, rotatedSize.height))
        let pixelWidth = max(1, Int((rotatedSize.width * targetScale).rounded()))
        let pixelHeight = max(1, Int((rotatedSize.height * targetScale).rounded()))

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: pixelWidth,
            height: pixelHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight))

        ctx.saveGState()
        ctx.scaleBy(x: targetScale, y: targetScale)
        let transform = page.transform(for: boxType)
        ctx.concatenate(transform)
        page.draw(with: boxType, to: ctx)
        ctx.restoreGState()

        return ctx.makeImage()
    }

    /// 使用 macOS 原生 Apple Vision 进行高精度中英文离线 OCR（按自然阅读顺序排版）
    private static func recognizeText(from cgImage: CGImage) throws -> String {
        try recognizeText(using: VNImageRequestHandler(cgImage: cgImage, options: [:]))
    }

    /// 直接从图片数据识别（供 iPadOS 相册 PhotosPicker OCR 使用，自动保留 EXIF 方向）
    static func recognizeText(fromImageData data: Data) throws -> String {
        try recognizeText(using: VNImageRequestHandler(data: data, options: [:]))
    }

    /// 直接从图片 URL 识别（自动保留 iPhone/相机的 EXIF 旋转方向）
    private static func recognizeText(fromImageURL url: URL) throws -> String {
        try recognizeText(using: VNImageRequestHandler(url: url, options: [:]))
    }

    private static func recognizeText(using handler: VNImageRequestHandler) throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
        if #available(macOS 13.0, iOS 16.0, *) {
            request.automaticallyDetectsLanguage = true
        }

        try handler.perform([request])

        guard let observations = request.results, !observations.isEmpty else {
            return ""
        }

        struct TextBox {
            let text: String
            let minX: CGFloat
            let midY: CGFloat
            let height: CGFloat
        }

        let boxes: [TextBox] = observations.compactMap { obs in
            guard let candidate = obs.topCandidates(1).first else { return nil }
            let trimmed = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            let bb = obs.boundingBox
            return TextBox(text: trimmed, minX: bb.minX, midY: bb.midY, height: bb.height)
        }
        guard !boxes.isEmpty else { return "" }

        // Vision 坐标系原点在左下角：先按 Y 从上到下排序，再把同一水平行按 X 从左到右合并
        let sortedByY = boxes.sorted { $0.midY > $1.midY }
        var lines: [[TextBox]] = []
        for box in sortedByY {
            if var lastLine = lines.last, let anchor = lastLine.first {
                let tolerance = max(0.012, min(anchor.height, box.height) * 0.55)
                if abs(box.midY - anchor.midY) <= tolerance {
                    lastLine.append(box)
                    lines[lines.count - 1] = lastLine
                    continue
                }
            }
            lines.append([box])
        }

        return lines
            .map { line in
                line.sorted { $0.minX < $1.minX }
                    .map(\.text)
                    .joined(separator: "  ")
            }
            .joined(separator: "\n")
    }

    /// 原生提取多种文档格式纯文本（PDF 含扫描件 OCR / 图片 OCR / DOCX / RTF / HTML / MHTML / TXT / MD / CSV / JSON）
    static func extractText(
        from url: URL,
        onProgress: @escaping @Sendable (Double, String) -> Void
    ) async throws -> ExtractionResult {
        let hasSecurityScope = url.startAccessingSecurityScopedResource()
        defer {
            if hasSecurityScope {
                url.stopAccessingSecurityScopedResource()
            }
        }
        let ext = url.pathExtension.lowercased()

        // HTML / DOCX / RTF 使用 NSAttributedString，在主线程安全解析
        if ["docx", "doc", "rtf", "html", "htm"].contains(ext) {
            onProgress(0.3, "正在解析文档内容...")
            let attrText: String? = await MainActor.run {
                guard let attr = try? NSAttributedString(url: url, options: [:], documentAttributes: nil) else {
                    return nil
                }
                let str = attr.string.trimmingCharacters(in: .whitespacesAndNewlines)
                return str.isEmpty ? nil : str
            }
            if let attrText {
                onProgress(1.0, "文档解析完成")
                return ExtractionResult(text: attrText, prebuiltQuestions: nil, ocrPageCount: 0, totalPdfPages: 0)
            }
        }

        let worker = Task.detached(priority: .userInitiated) { () throws -> ExtractionResult in
            if ext == "json" {
                let data = try Data(contentsOf: url)
                if let qs = try? JSONDecoder().decode([Question].self, from: data), !qs.isEmpty {
                    let sample = qs.prefix(20).map { "[\($0.chapterLabel)|\($0.type)] \($0.stem) 答：\($0.answer)" }.joined(separator: "\n")
                    onProgress(1.0, "已解析标准 JSON 题库")
                    return ExtractionResult(text: sample, prebuiltQuestions: qs, ocrPageCount: 0, totalPdfPages: 0)
                }
                if let raw = String(data: data, encoding: .utf8) {
                    onProgress(1.0, "已读取 JSON 文本")
                    return ExtractionResult(text: raw, prebuiltQuestions: nil, ocrPageCount: 0, totalPdfPages: 0)
                }
            }

            if ext == "pdf" {
                guard let doc = PDFDocument(url: url) else {
                    throw NSError(domain: "BankImport", code: -1, userInfo: [NSLocalizedDescriptionKey: "无法打开该 PDF 文件（文件可能已损坏或不受支持）"])
                }
                if doc.isLocked {
                    throw NSError(domain: "BankImport", code: -3, userInfo: [NSLocalizedDescriptionKey: "该 PDF 已加密，请先解除密码保护后再导入"])
                }
                let pageCount = doc.pageCount
                guard pageCount > 0 else {
                    throw NSError(domain: "BankImport", code: -4, userInfo: [NSLocalizedDescriptionKey: "该 PDF 不包含任何页面"])
                }

                var pageTexts: [String] = []
                var ocrPages = 0

                for idx in 0..<pageCount {
                    try Task.checkCancellation()
                    guard let page = doc.page(at: idx) else { continue }
                    let rawPageText = (page.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

                    if hasUsableTextLayer(rawPageText) {
                        onProgress(Double(idx + 1) / Double(pageCount), "正在提取 PDF 第 \(idx + 1) / \(pageCount) 页文本...")
                        pageTexts.append(rawPageText)
                    } else {
                        onProgress(Double(idx) / Double(pageCount), "第 \(idx + 1) / \(pageCount) 页无完整文本层，正在本地 Vision OCR 识别...")
                        let ocrText: String = autoreleasepool {
                            guard let cgImg = renderPDFPageToCGImage(page) else { return "" }
                            return (try? recognizeText(from: cgImg)) ?? ""
                        }
                        let trimmedOcr = ocrText.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmedOcr.isEmpty {
                            ocrPages += 1
                            pageTexts.append(trimmedOcr)
                        } else if !rawPageText.isEmpty {
                            pageTexts.append(rawPageText)
                        }
                        onProgress(Double(idx + 1) / Double(pageCount), "已完成 PDF 第 \(idx + 1) / \(pageCount) 页识别（已 OCR \(ocrPages) 页）")
                    }
                }

                let merged = pageTexts.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !merged.isEmpty else {
                    throw NSError(domain: "BankImport", code: -1, userInfo: [NSLocalizedDescriptionKey: "未能从该 PDF 中提取或 OCR 识别出文字，请检查页面清晰度"])
                }
                return ExtractionResult(text: merged, prebuiltQuestions: nil, ocrPageCount: ocrPages, totalPdfPages: pageCount)
            }

            if ["png", "jpg", "jpeg", "heic", "webp", "tiff", "tif", "bmp"].contains(ext) {
                try Task.checkCancellation()
                onProgress(0.2, "正在通过本地 Vision OCR 识别图片文字（自动校正方向）...")
                let ocrText = try recognizeText(fromImageURL: url).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !ocrText.isEmpty else {
                    throw NSError(domain: "BankImport", code: -6, userInfo: [NSLocalizedDescriptionKey: "图片中未识别到可读文字"])
                }
                onProgress(1.0, "图片 OCR 识别完成")
                return ExtractionResult(text: ocrText, prebuiltQuestions: nil, ocrPageCount: 1, totalPdfPages: 1)
            }

            if ext == "mhtml" || ext == "mht" {
                let raw = try String(contentsOf: url, encoding: .utf8)
                let stripped = raw
                    .replacingOccurrences(of: "=\r\n", with: "")
                    .replacingOccurrences(of: "=\n", with: "")
                    .replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
                    .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
                onProgress(1.0, "读取完成")
                return ExtractionResult(text: stripped, prebuiltQuestions: nil, ocrPageCount: 0, totalPdfPages: 0)
            }

            let data = try Data(contentsOf: url)
            if let utf8 = String(data: data, encoding: .utf8) {
                onProgress(1.0, "读取完成")
                return ExtractionResult(text: utf8, prebuiltQuestions: nil, ocrPageCount: 0, totalPdfPages: 0)
            }
            // GB18030 中文编码兜底
            let cfEnc = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))
            if let gbk = String(data: data, encoding: String.Encoding(rawValue: cfEnc)) {
                onProgress(1.0, "读取完成")
                return ExtractionResult(text: gbk, prebuiltQuestions: nil, ocrPageCount: 0, totalPdfPages: 0)
            }
            throw NSError(domain: "BankImport", code: -2, userInfo: [NSLocalizedDescriptionKey: "文件编码无法识别，请另存为 UTF-8 文本或直接粘贴内容"])
        }

        return try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            worker.cancel()
        }
    }

    /// 阶段 1：让 AI 识别学科信息并生成结构化 Skill 变量
    static func recognizeProfile(
        sampleText: String,
        hintName: String,
        urlString: String,
        apiKey: String,
        model: String
    ) async throws -> CourseBank {
        let clipped = String(sampleText.prefix(2400))
        let sys = """
        你是教育学科结构化建模专家。根据用户提供的题库样本文本，推断这门学科的信息，并严格只输出一个 JSON 对象（禁止任何解释或 Markdown 围栏）：
        {
          "name": "简洁标准的科目名称（2-12字，如：高等数学、计算机网络、大学物理、中国近代史纲要）",
          "icon": "从以下 SF Symbol 中选最贴切的一个：brain.head.profile / book.closed / function / atom / network / cpu / globe.asia.australia / scale.3d / stethoscope / chart.xyaxis.line / terminal / graduationcap / lightbulb",
          "domainDescription": "一句话概括该题库涵盖的核心知识模块（20-45字）",
          "errorTaxonomy": ["错因维度1（4-8字）", "错因维度2（4-8字）", "错因维度3（4-8字）", "错因维度4（4-8字）"],
          "focusDimensions": "一句话总结该学科考试最关键的提分侧重点与评分要点（20-45字）"
        }
        """
        let user = """
        用户参考科目名（可能为空）：\(hintName)
        题库样本文本：
        \(clipped)
        """
        let reply = try await AiService.send(
            urlString: urlString,
            apiKey: apiKey,
            model: model,
            systemPrompt: sys,
            userPrompt: user,
            temperature: 0.2,
            maxTokens: 500
        )

        var name = hintName.trimmingCharacters(in: .whitespacesAndNewlines)
        var icon = "book.closed"
        var scope = "全册综合知识点与核心考点"
        var taxonomy = ["概念理解偏差", "细节与条件遗漏", "公式/方法误用", "审题与表达疏漏"]
        var focus = "精准掌握核心定义、高频易混点与典型题解法"

        if let slice = AiService.extractJsonSlice(from: reply, open: "{", close: "}"),
           let data = slice.data(using: .utf8),
           let dto = try? JSONDecoder().decode(AiProfileDTO.self, from: data) {
            if let n = dto.name?.trimmingCharacters(in: .whitespacesAndNewlines), !n.isEmpty {
                name = hintName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? n : hintName
            }
            if let ic = dto.icon, allowedIcons.contains(ic) { icon = ic }
            if let d = dto.domainDescription, !d.isEmpty { scope = d }
            if let t = dto.errorTaxonomy, t.count >= 3 { taxonomy = Array(t.prefix(4)) }
            if let f = dto.focusDimensions, !f.isEmpty { focus = f }
        }

        if name.isEmpty { name = "自定义题库" }
        let bankId = "custom_\(UUID().uuidString.prefix(8).lowercased())"
        return CourseBank(
            id: bankId,
            name: name,
            icon: icon,
            domainDescription: scope,
            errorTaxonomy: taxonomy,
            focusDimensions: focus,
            isBuiltIn: false,
            questionCount: 0
        )
    }

    /// 将长文本按行切分为适合大模型精准抽取的块（同时切分超长单行，避免 OCR/PDF 文本过密导致 JSON 截断）
    static func splitIntoChunks(_ text: String, maxChars: Int = 2600) -> [String] {
        let lines = text.components(separatedBy: .newlines)
        var chunks: [String] = []
        var current = ""

        for line in lines {
            if line.count > maxChars {
                if !current.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    chunks.append(current)
                    current = ""
                }
                var startIdx = line.startIndex
                while startIdx < line.endIndex {
                    let endIdx = line.index(startIdx, offsetBy: maxChars, limitedBy: line.endIndex) ?? line.endIndex
                    chunks.append(String(line[startIdx..<endIdx]))
                    startIdx = endIdx
                }
                continue
            }
            if current.count + line.count + 1 > maxChars && !current.isEmpty {
                chunks.append(current)
                current = line
            } else {
                current += (current.isEmpty ? "" : "\n") + line
            }
        }
        if !current.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            chunks.append(current)
        }
        return chunks
    }

    /// 阶段 2：用 AI 抽取单块文本中的所有题目为标准 Question 结构
    static func extractQuestionsFromChunk(
        chunk: String,
        subjectName: String,
        urlString: String,
        apiKey: String,
        model: String
    ) async throws -> [AiQuestionDTO] {
        let sys = """
        你是高精度题库结构化抽取引擎（科目：《\(subjectName)》）。
        请从用户提供的原始文本中识别并提取所有题目，严格只输出一个 JSON 数组（禁止任何解释或代码块标记），每道题格式如下：
        [
          {
            "type": "单选题/多选题/判断题/填空题/简答题（五选一）",
            "chapterLabel": "所属章节或主题名（如：第1章、第一章 绪论、综合练习，尽量简短统一）",
            "stem": "完整清晰的题干（去掉前导题号如 1.）",
            "options": [{"key":"A","text":"选项内容"},{"key":"B","text":"选项内容"}],
            "answer": "标准答案（单选填A-D；多选填如ABC；判断填对或错；填空/简答填标准答案；若原文未给答案请根据学科知识推算准确答案）",
            "explanation": "简明准确的答案解析（20-80字）",
            "knowledgePoint": "该题考查的核心知识点（4-12字）"
          }
        ]
        注意：
        1. 判断题 options 固定为 [{"key":"对","text":"正确"},{"key":"错","text":"错误"}]，answer 填 "对" 或 "错"。
        2. 填空题和简答题 options 为 []。
        3. 若文本不是题目而是笔记/知识点，请自动将其转化为高质量复习自测题（单选题/判断题/简答题）。
        """
        let reply = try await AiService.send(
            urlString: urlString,
            apiKey: apiKey,
            model: model,
            systemPrompt: sys,
            userPrompt: chunk,
            temperature: 0.15,
            maxTokens: 4096
        )

        return decodeQuestionArray(from: reply)
    }

    /// 容错解析 AI 返回的题目 JSON 数组（支持在模型输出被截断时抢救已完成的题目对象）
    private static func decodeQuestionArray(from reply: String) -> [AiQuestionDTO] {
        if let slice = AiService.extractJsonSlice(from: reply, open: "[", close: "]"),
           let data = slice.data(using: .utf8),
           let decoded = try? JSONDecoder().decode([AiQuestionDTO].self, from: data) {
            return decoded
        }

        // 兜底：逐个提取顶层完整 JSON 对象 {...}
        guard let arrayStart = reply.firstIndex(of: "[") else { return [] }
        var recovered: [AiQuestionDTO] = []
        var depth = 0
        var inString = false
        var escaped = false
        var objStart: String.Index? = nil
        var idx = reply.index(after: arrayStart)

        while idx < reply.endIndex {
            let ch = reply[idx]
            if inString {
                if escaped {
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else if ch == "\"" {
                    inString = false
                }
            } else {
                if ch == "\"" {
                    inString = true
                } else if ch == "{" {
                    if depth == 0 { objStart = idx }
                    depth += 1
                } else if ch == "}" {
                    depth -= 1
                    if depth == 0, let start = objStart {
                        let objStr = String(reply[start...idx])
                        if let data = objStr.data(using: .utf8),
                           let dto = try? JSONDecoder().decode(AiQuestionDTO.self, from: data) {
                            recovered.append(dto)
                        }
                        objStart = nil
                    }
                }
            }
            idx = reply.index(after: idx)
        }
        return recovered
    }

    static func convertToQuestions(_ dtos: [AiQuestionDTO], sourceLabel: String) -> [Question] {
        var chapterIdMap: [String: String] = [:]
        var nextChapterIdx = 1
        var seenStems = Set<String>()
        var result: [Question] = []

        for dto in dtos {
            let stem = (dto.stem ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !stem.isEmpty, !seenStems.contains(stem) else { continue }
            seenStems.insert(stem)

            let rawType = (dto.type ?? "单选题").trimmingCharacters(in: .whitespacesAndNewlines)
            let validTypes = ["单选题", "多选题", "判断题", "填空题", "简答题"]
            let qType = validTypes.contains(rawType) ? rawType : "单选题"

            let chLabel = (dto.chapterLabel ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let finalChLabel = chLabel.isEmpty ? "综合章节" : chLabel
            let chId: String
            if let existing = chapterIdMap[finalChLabel] {
                chId = existing
            } else {
                chId = "ch_\(nextChapterIdx)"
                chapterIdMap[finalChLabel] = chId
                nextChapterIdx += 1
            }

            var opts: [QuestionOption] = (dto.options ?? []).compactMap { o in
                let k = (o.key ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let t = (o.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !k.isEmpty else { return nil }
                return QuestionOption(key: k, text: t.isEmpty ? k : t)
            }
            var ans = (dto.answer ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if qType == "判断题" {
                if opts.isEmpty {
                    opts = [QuestionOption(key: "对", text: "正确"), QuestionOption(key: "错", text: "错误")]
                }
                if ans.lowercased() == "true" || ans == "正确" || ans == "√" || ans == "T" { ans = "对" }
                if ans.lowercased() == "false" || ans == "错误" || ans == "×" || ans == "F" { ans = "错" }
            }

            let exp = (dto.explanation ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let kp = (dto.knowledgePoint ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let idx = result.count + 1

            result.append(Question(
                id: idx,
                chapterId: chId,
                chapterLabel: finalChLabel,
                source: sourceLabel,
                num: idx,
                type: qType,
                stem: stem,
                options: opts,
                answer: ans.isEmpty ? "见解析" : ans,
                explanation: exp.isEmpty ? "请结合「\(kp.isEmpty ? finalChLabel : kp)」核心知识点巩固。" : exp,
                knowledgePoint: kp.isEmpty ? finalChLabel : kp,
                isKey: false,
                tag: ""
            ))
        }
        return result
    }
}

// MARK: - Bank Import View (Apple HIG)

struct BankImportView: View {
    @EnvironmentObject var store: ExamStore
    let onGoSettings: () -> Void
    let onImportedAndSwitch: () -> Void

    @State private var rawText: String = ""
    @State private var selectedFileName: String = ""
    @State private var prebuiltJsonQuestions: [Question]? = nil

    @State private var isExtractingFile: Bool = false
    @State private var extractProgressText: String = ""
    @State private var extractProgressFraction: Double = 0
    @State private var extractNotice: String = ""
    @State private var extractTask: Task<Void, Never>? = nil
    @State private var showFileImporter: Bool = false
    #if !os(macOS)
    @State private var selectedPhotoItem: PhotosPickerItem? = nil
    #endif

    @State private var importAsNewBank: Bool = true
    @State private var appendTargetBankId: String = CourseBank.builtInAiIntro.id
    @State private var hintSubjectName: String = ""

    @State private var isRecognizing: Bool = false
    @State private var progressText: String = ""
    @State private var progressFraction: Double = 0
    @State private var errorMsg: String = ""

    // 识别结果预览
    @State private var draftBank: CourseBank? = nil
    @State private var draftQuestions: [Question] = []
    @State private var showPromptPreview: Bool = false
    @FocusState private var isImportEditorFocused: Bool

    @Environment(\.colorScheme) private var colorScheme
    private var palette: SurfacePalette { SurfacePalette.forMode(store.themeMode, systemScheme: colorScheme) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                // 标题栏
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("AI 智能导入题库（全科支持）")
                            .font(.title2.weight(.semibold))
                            .foregroundStyle(palette.textPrimary)
                        Text("导入任意学科的试卷、题库或复习笔记，AI 自动识别题目并生成专属结构化诊断提示词")
                            .font(.subheadline)
                            .foregroundStyle(palette.textSecondary)
                    }
                    Spacer()
                    if !store.hasValidApiKey {
                        Button("先去配置 API Key") { onGoSettings() }
                            .buttonStyle(.borderedProminent)
                    }
                }

                // 步骤 1：导入方式与目标设置
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 12) {
                        if !store.banks.isEmpty {
                            Picker("导入方式", selection: $importAsNewBank) {
                                Text("创建为新科目题库").tag(true)
                                Text("追加到已有科目").tag(false)
                            }
                            .pickerStyle(.segmented)
                            .frame(maxWidth: 320)
                        }

                        if importAsNewBank {
                            TextField("科目名称（留空则由 AI 自动识别）", text: $hintSubjectName)
                                .textFieldStyle(.roundedBorder)
                        } else {
                            Picker("目标科目", selection: $appendTargetBankId) {
                                ForEach(store.banks) { b in
                                    Text("\(b.name)（\(b.questionCount) 题）").tag(b.id)
                                }
                            }
                            .frame(maxWidth: 280)
                        }
                    }

                    HStack(spacing: 12) {
                        AdaptiveGlassGroup(spacing: 10) {
                            HStack(spacing: 10) {
                                Button {
                                    pickLocalFile()
                                } label: {
                                    #if os(macOS)
                                    Label("选择本地文件（PDF 含扫描件 / 图片 / DOCX / MD / TXT / JSON）", systemImage: "doc.badge.plus")
                                    #else
                                    Label("从「文件」导入", systemImage: "doc.badge.plus")
                                    #endif
                                }
                                .adaptiveGlassButton(prominent: false)
                                .disabled(isExtractingFile || isRecognizing)

                                #if !os(macOS)
                                PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
                                    Label("相册识图 OCR", systemImage: "photo.on.rectangle.angled")
                                }
                                .adaptiveGlassButton(prominent: false)
                                .disabled(isExtractingFile || isRecognizing)
                                #endif
                            }
                        }

                        if !selectedFileName.isEmpty {
                            HStack(spacing: 6) {
                                Image(systemName: "paperclip")
                                Text(selectedFileName)
                                    .lineLimit(1)
                                if let pre = prebuiltJsonQuestions {
                                    Text("· 标准 JSON（\(pre.count) 题）")
                                        .foregroundStyle(Color.green)
                                } else if !extractNotice.isEmpty {
                                    Text("· \(extractNotice)")
                                        .foregroundStyle(Color.accentColor)
                                }
                            }
                            .font(.caption)
                            .foregroundStyle(palette.textSecondary)
                        }

                        Spacer()

                        if !rawText.isEmpty {
                            Text("约 \(rawText.count) 字")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(palette.textSecondary)
                            Button("清空") {
                                extractTask?.cancel()
                                isExtractingFile = false
                                extractProgressText = ""
                                extractProgressFraction = 0
                                extractNotice = ""
                                rawText = ""
                                selectedFileName = ""
                                prebuiltJsonQuestions = nil
                                draftBank = nil
                                draftQuestions = []
                                errorMsg = ""
                            }
                            .buttonStyle(.plain)
                            .font(.caption)
                            .foregroundStyle(palette.textSecondary)
                        }
                    }

                    if isExtractingFile {
                        HStack(spacing: 12) {
                            ProgressView().controlSize(.small)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(extractProgressText.isEmpty ? "正在读取文件..." : extractProgressText)
                                    .font(.caption)
                                    .foregroundStyle(palette.textSecondary)
                                ProgressView(value: extractProgressFraction)
                                    .progressViewStyle(.linear)
                                    .frame(maxWidth: 320)
                            }
                            Spacer()
                            Button("取消") {
                                extractTask?.cancel()
                                isExtractingFile = false
                                extractProgressText = ""
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                        .padding(10)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color.accentColor.opacity(0.08)))
                    }

                    ZStack(alignment: .topLeading) {
                        TextEditor(text: $rawText)
                            .font(.callout)
                            .scrollContentBackground(.hidden)
                            .focused($isImportEditorFocused)
                            .frame(minHeight: 170, maxHeight: 240)
                            .padding(6)

                        if rawText.isEmpty && !isImportEditorFocused {
                            Text("可直接粘贴任何学科的题目、试卷、超星/雨课堂复制内容，或复习笔记（AI 会自动整理成标准单选/多选/判断/填空/简答题）…")
                                .font(.callout)
                                .foregroundStyle(palette.textSecondary.opacity(0.62))
                                .padding(12)
                                .allowsHitTesting(false)
                        }
                    }
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(palette.canvas.opacity(0.65)))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(palette.cardBorder, lineWidth: 1))

                    HStack(spacing: 12) {
                        Button {
                            startAiRecognition()
                        } label: {
                            if isRecognizing {
                                HStack(spacing: 6) {
                                    ProgressView().controlSize(.small)
                                    Text("AI 识别中...")
                                }
                            } else {
                                Label("开始 AI 识别并生成学科模板", systemImage: "sparkles")
                            }
                        }
                        .adaptiveGlassButton(prominent: true)
                        .controlSize(.large)
                        .disabled(isExtractingFile || isRecognizing || (rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && prebuiltJsonQuestions == nil))

                        if isRecognizing {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(progressText)
                                    .font(.caption)
                                    .foregroundStyle(palette.textSecondary)
                                ProgressView(value: progressFraction)
                                    .progressViewStyle(.linear)
                                    .frame(width: 240)
                            }
                        }
                        Spacer()
                    }
                }
                .padding(20)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(palette.cardFill))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(palette.cardBorder, lineWidth: 1))

                if !errorMsg.isEmpty {
                    Text(errorMsg)
                        .font(.callout)
                        .foregroundStyle(Color.red)
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(palette.wrongFill))
                }

                // 步骤 2：AI 识别结果与结构化提示词预览
                if !draftQuestions.isEmpty {
                    VStack(alignment: .leading, spacing: 16) {
                        HStack {
                            Label("识别完成：共 \(draftQuestions.count) 道结构化题目", systemImage: "checkmark.seal.fill")
                                .font(.headline)
                                .foregroundStyle(Color.green)
                            Spacer()
                            Button {
                                confirmSaveBank()
                            } label: {
                                Label(importAsNewBank ? "保存新科目并开始刷题" : "追加到选中科目", systemImage: "tray.and.arrow.down.fill")
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.large)
                        }

                        if importAsNewBank, let bank = draftBank {
                            VStack(alignment: .leading, spacing: 12) {
                                Text("AI 自动生成的学科画像（已自动填充进不可变 Skill 模板变量）")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(palette.textPrimary)

                                HStack(spacing: 12) {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text("科目名称 {{SUBJECT_NAME}}").font(.caption).foregroundStyle(palette.textSecondary)
                                        TextField("科目名称", text: Binding(
                                            get: { draftBank?.name ?? "" },
                                            set: { draftBank?.name = $0 }
                                        ))
                                        .textFieldStyle(.roundedBorder)
                                    }
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text("错因维度 {{ERROR_TAXONOMY}}").font(.caption).foregroundStyle(palette.textSecondary)
                                        Text(bank.errorTaxonomy.joined(separator: " · "))
                                            .font(.callout)
                                            .foregroundStyle(Color.accentColor)
                                            .padding(.vertical, 5)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                }

                                VStack(alignment: .leading, spacing: 4) {
                                    Text("学科范围 {{SUBJECT_SCOPE}}").font(.caption).foregroundStyle(palette.textSecondary)
                                    TextField("学科范围", text: Binding(
                                        get: { draftBank?.domainDescription ?? "" },
                                        set: { draftBank?.domainDescription = $0 }
                                    ))
                                    .textFieldStyle(.roundedBorder)
                                }

                                VStack(alignment: .leading, spacing: 4) {
                                    Text("考查提分重点 {{REVIEW_FOCUS}}").font(.caption).foregroundStyle(palette.textSecondary)
                                    TextField("提分重点", text: Binding(
                                        get: { draftBank?.focusDimensions ?? "" },
                                        set: { draftBank?.focusDimensions = $0 }
                                    ))
                                    .textFieldStyle(.roundedBorder)
                                }

                                DisclosureGroup("预览该科目自动生成的最终 AI 系统提示词（结构锁定）", isExpanded: $showPromptPreview) {
                                    let previewChapters = Array(Set(draftQuestions.map { $0.chapterLabel }))
                                        .enumerated()
                                        .map { ChapterMeta(id: "p_\($0.offset)", label: $0.element, count: 0, icon: "book.closed") }
                                    Text(PromptTemplateEngine.render(template: store.systemPrompt, bank: bank, chapters: previewChapters))
                                        .font(.system(.caption, design: .monospaced))
                                        .foregroundStyle(palette.textSecondary)
                                        .textSelection(.enabled)
                                        .padding(12)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .background(RoundedRectangle(cornerRadius: 8).fill(palette.canvas.opacity(0.65)))
                                }
                                .font(.caption.weight(.medium))
                            }
                            .padding(14)
                            .background(RoundedRectangle(cornerRadius: 12).fill(Color.accentColor.opacity(0.06)))
                        }

                        // 题目预览列表（展示前 10 题）
                        VStack(alignment: .leading, spacing: 8) {
                            Text("题目抽样预览（前 \(min(10, draftQuestions.count)) 题）")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(palette.textSecondary)

                            ForEach(draftQuestions.prefix(10)) { q in
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 6) {
                                        Text(q.chapterLabel)
                                            .font(.caption2.weight(.semibold))
                                            .padding(.horizontal, 7).padding(.vertical, 2)
                                            .background(Capsule().fill(Color.accentColor.opacity(0.14)))
                                        Text(q.type)
                                            .font(.caption2)
                                            .foregroundStyle(palette.textSecondary)
                                        Spacer()
                                        Text("答案：\(q.answer)")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(Color.green)
                                    }
                                    Text(q.stem)
                                        .font(.callout)
                                        .foregroundStyle(palette.textPrimary)
                                        .lineLimit(2)
                                }
                                .padding(10)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(RoundedRectangle(cornerRadius: 9).fill(palette.canvas.opacity(0.55)))
                            }
                        }
                    }
                    .padding(20)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(palette.cardFill))
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(palette.cardBorder, lineWidth: 1))
                }
            }
            .frame(maxWidth: 960)
            .frame(maxWidth: .infinity)
            .padding(26)
        }
        .adaptiveSoftScrollEdge()
        .background(palette.canvas)
        .navigationTitle("导入题库")
        .onAppear {
            appendTargetBankId = store.activeBankId
        }
        #if !os(macOS)
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: Self.supportedImportTypes,
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                if let url = urls.first {
                    handlePickedFileURL(url)
                }
            case .failure(let err):
                errorMsg = "选择文件失败：\(err.localizedDescription)"
            }
        }
        .onChange(of: selectedPhotoItem) { _, newItem in
            guard let item = newItem else { return }
            selectedPhotoItem = nil
            handlePickedPhotoItem(item)
        }
        #endif
    }

    private static var supportedImportTypes: [UTType] {
        [
            .plainText, .pdf, .json, .html, .rtf, .commaSeparatedText,
            .png, .jpeg, .heic, .tiff,
            UTType(filenameExtension: "md") ?? .plainText,
            UTType(filenameExtension: "docx") ?? .data,
            UTType(filenameExtension: "mhtml") ?? .html
        ]
    }

    private func pickLocalFile() {
        #if os(macOS)
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = "导入文档"
        panel.allowedContentTypes = Self.supportedImportTypes

        if panel.runModal() == .OK, let url = panel.url {
            handlePickedFileURL(url)
        }
        #else
        showFileImporter = true
        #endif
    }

    private func handlePickedFileURL(_ url: URL) {
        extractTask?.cancel()
        errorMsg = ""
        extractNotice = ""
        selectedFileName = url.lastPathComponent
        isExtractingFile = true
        extractProgressFraction = 0.05
        extractProgressText = "正在读取 \(url.lastPathComponent)..."

        extractTask = Task {
            do {
                let extracted = try await BankRecognitionEngine.extractText(from: url) { fraction, status in
                    Task { @MainActor in
                        extractProgressFraction = fraction
                        extractProgressText = status
                    }
                }
                await MainActor.run {
                    isExtractingFile = false
                    extractProgressFraction = 1.0
                    rawText = extracted.text
                    prebuiltJsonQuestions = extracted.prebuiltQuestions
                    if extracted.ocrPageCount > 0 {
                        if extracted.totalPdfPages > 1 {
                            extractNotice = "本地 Vision OCR 已识别 \(extracted.ocrPageCount)/\(extracted.totalPdfPages) 页"
                        } else {
                            extractNotice = "本地 Vision OCR 识别成功"
                        }
                    } else if extracted.totalPdfPages > 0 {
                        extractNotice = "PDF 文本层提取（\(extracted.totalPdfPages) 页）"
                    }
                    if hintSubjectName.isEmpty {
                        hintSubjectName = url.deletingPathExtension().lastPathComponent
                    }
                }
            } catch is CancellationError {
                await MainActor.run {
                    isExtractingFile = false
                    extractProgressText = ""
                }
            } catch {
                await MainActor.run {
                    isExtractingFile = false
                    errorMsg = "读取文件失败：\(error.localizedDescription)"
                }
            }
        }
    }

    #if !os(macOS)
    private func handlePickedPhotoItem(_ item: PhotosPickerItem) {
        extractTask?.cancel()
        errorMsg = ""
        extractNotice = ""
        selectedFileName = "相册图片"
        isExtractingFile = true
        extractProgressFraction = 0.15
        extractProgressText = "正在读取相册图片并进行本地 Vision OCR 识别..."

        extractTask = Task {
            do {
                guard let data = try await item.loadTransferable(type: Data.self) else {
                    throw NSError(domain: "BankImport", code: -7, userInfo: [NSLocalizedDescriptionKey: "无法读取所选图片数据"])
                }
                try Task.checkCancellation()
                let ocrText = try await Task.detached(priority: .userInitiated) {
                    try BankRecognitionEngine.recognizeText(fromImageData: data).trimmingCharacters(in: .whitespacesAndNewlines)
                }.value
                guard !ocrText.isEmpty else {
                    throw NSError(domain: "BankImport", code: -6, userInfo: [NSLocalizedDescriptionKey: "图片中未识别到可读文字"])
                }
                await MainActor.run {
                    isExtractingFile = false
                    extractProgressFraction = 1.0
                    rawText = ocrText
                    prebuiltJsonQuestions = nil
                    extractNotice = "相册本地 Vision OCR 识别成功"
                }
            } catch is CancellationError {
                await MainActor.run {
                    isExtractingFile = false
                    extractProgressText = ""
                }
            } catch {
                await MainActor.run {
                    isExtractingFile = false
                    errorMsg = "相册识图失败：\(error.localizedDescription)"
                }
            }
        }
    }
    #endif

    private func startAiRecognition() {
        errorMsg = ""
        draftBank = nil
        draftQuestions = []

        // 如果是标准 JSON 且未配置 API Key，也允许直接本地入库
        if let prebuilt = prebuiltJsonQuestions, !prebuilt.isEmpty, !store.hasValidApiKey {
            let name = hintSubjectName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "导入题库" : hintSubjectName
            draftBank = CourseBank(
                id: "custom_\(UUID().uuidString.prefix(8).lowercased())",
                name: name,
                icon: "book.closed",
                domainDescription: "本地导入 JSON 题库（\(prebuilt.count) 题）",
                errorTaxonomy: ["概念混淆", "细节失误", "方法错误", "审题遗漏"],
                focusDimensions: "针对性复习高频错题与核心考点",
                isBuiltIn: false,
                questionCount: prebuilt.count
            )
            draftQuestions = prebuilt
            return
        }

        guard store.hasValidApiKey else {
            errorMsg = "请先在「设置」中填入 API Key，再使用 AI 智能识别功能。"
            return
        }

        isRecognizing = true
        progressFraction = 0.08
        progressText = "步骤 1/2：AI 正在分析学科特征并生成结构化提示词变量..."

        let textSnapshot = rawText
        let hint = hintSubjectName
        let fileLabel = selectedFileName.isEmpty ? "粘贴导入" : selectedFileName
        let prebuilt = prebuiltJsonQuestions
        let url = store.apiUrl
        let key = store.apiKey
        let model = store.apiModel
        let createNew = importAsNewBank
        let targetName = store.banks.first(where: { $0.id == appendTargetBankId })?.name ?? store.activeBank.name

        Task {
            do {
                var recognizedBank: CourseBank? = nil
                var subjName = targetName
                if createNew {
                    let b = try await BankRecognitionEngine.recognizeProfile(
                        sampleText: textSnapshot,
                        hintName: hint,
                        urlString: url,
                        apiKey: key,
                        model: model
                    )
                    recognizedBank = b
                    subjName = b.name
                }

                let finalQs: [Question]
                if let prebuilt, !prebuilt.isEmpty {
                    await MainActor.run {
                        progressFraction = 0.95
                        progressText = "已加载标准 JSON 题库（\(prebuilt.count) 题）"
                    }
                    finalQs = prebuilt
                } else {
                    let chunks = BankRecognitionEngine.splitIntoChunks(textSnapshot)
                    var allDtos: [BankRecognitionEngine.AiQuestionDTO] = []
                    for (idx, chunk) in chunks.enumerated() {
                        await MainActor.run {
                            progressFraction = 0.15 + 0.80 * (Double(idx) / Double(max(1, chunks.count)))
                            progressText = "步骤 2/2：AI 正在识别第 \(idx + 1) / \(chunks.count) 段（已提取 \(allDtos.count) 题）..."
                        }
                        let part = try await BankRecognitionEngine.extractQuestionsFromChunk(
                            chunk: chunk,
                            subjectName: subjName,
                            urlString: url,
                            apiKey: key,
                            model: model
                        )
                        allDtos.append(contentsOf: part)
                    }
                    finalQs = BankRecognitionEngine.convertToQuestions(allDtos, sourceLabel: fileLabel)
                }

                await MainActor.run {
                    progressFraction = 1.0
                    isRecognizing = false
                    if finalQs.isEmpty {
                        errorMsg = "未能识别出有效题目，请检查文本内容是否完整或更换能力更强的模型。"
                    } else {
                        if var b = recognizedBank {
                            b.questionCount = finalQs.count
                            draftBank = b
                        }
                        draftQuestions = finalQs
                    }
                }
            } catch {
                await MainActor.run {
                    isRecognizing = false
                    errorMsg = "AI 识别失败：\(error.localizedDescription)"
                }
            }
        }
    }

    private func confirmSaveBank() {
        guard !draftQuestions.isEmpty else { return }
        if importAsNewBank, let bank = draftBank {
            store.addImportedBank(bank, questions: draftQuestions, switchToIt: true)
        } else {
            store.appendQuestions(toBankId: appendTargetBankId, newQuestions: draftQuestions)
            store.selectBank(appendTargetBankId)
        }
        onImportedAndSwitch()
    }
}
