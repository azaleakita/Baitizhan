import SwiftUI

// MARK: - Public Native SwiftUI Math-Aware Text View

/// 零 WebView、离线极速的原生 SwiftUI LaTeX 数学公式渲染视图。
/// 支持行内 `$...$` / `\(...\)`、块级 `$$...$$` / `\[...\]` 以及未加定界符的常见 LaTeX 命令，
/// 自动适配深色 / 浅色 / 护眼米色主题与任意字号。
struct MathTextView: View {
    let rawText: String
    var fontSize: CGFloat = 16
    var weight: Font.Weight = .regular
    var color: Color = .primary
    var lineSpacing: CGFloat = 5
    var selectable: Bool = false

    private var paragraphs: [MathParagraph] {
        LatexSegmenter.parseParagraphs(rawText)
    }

    var body: some View {
        if !LatexSegmenter.containsMath(rawText) {
            plainText(rawText)
        } else {
            VStack(alignment: .leading, spacing: max(6, lineSpacing + 2)) {
                ForEach(Array(paragraphs.enumerated()), id: \.offset) { _, para in
                    switch para {
                    case .displayMath(let latex):
                        let nodes = LatexParser.parse(latex)
                        ScrollView(.horizontal, showsIndicators: false) {
                            MathNodesRow(nodes: nodes, fontSize: fontSize * 1.08, color: color, isDisplay: true)
                                .padding(.vertical, 6)
                                .padding(.horizontal, 4)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)

                    case .inlineTokens(let tokens):
                        if tokens.allSatisfy({ $0.canRenderAsRichText }) {
                            richText(for: tokens)
                        } else {
                            MathFlowLayout(spacing: 2, lineSpacing: max(4, lineSpacing)) {
                                ForEach(Array(splitFlowItems(tokens).enumerated()), id: \.offset) { _, item in
                                    switch item {
                                    case .plain(let s):
                                        Text(s)
                                            .font(.system(size: fontSize, weight: weight))
                                            .foregroundStyle(color)
                                    case .inlineMath(let nodes):
                                        MathNodesRow(nodes: nodes, fontSize: fontSize, color: color, isDisplay: false)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private func plainText(_ s: String) -> some View {
        let base = Text(s)
            .font(.system(size: fontSize, weight: weight))
            .lineSpacing(lineSpacing)
            .foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
        if selectable {
            base.textSelection(.enabled)
        } else {
            base
        }
    }

    @ViewBuilder
    private func richText(for tokens: [InlineToken]) -> some View {
        let combined = tokens.reduce(Text("")) { acc, tok in
            acc + tok.toSwiftUIText(fontSize: fontSize, weight: weight, color: color)
        }
        let base = combined
            .lineSpacing(lineSpacing)
            .fixedSize(horizontal: false, vertical: true)
        if selectable {
            base.textSelection(.enabled)
        } else {
            base
        }
    }

    private enum FlowPiece {
        case plain(String)
        case inlineMath([MathNode])
    }

    private func splitFlowItems(_ tokens: [InlineToken]) -> [FlowPiece] {
        var out: [FlowPiece] = []
        for tok in tokens {
            switch tok {
            case .text(let s):
                // 按中文字符或英文词切分，让含分数/根号的行内段落也能自然换行
                var buf = ""
                for ch in s {
                    if ch == " " {
                        if !buf.isEmpty { out.append(.plain(buf)); buf = "" }
                        out.append(.plain(" "))
                    } else if ch.unicodeScalars.first.map({ $0.value >= 0x4E00 }) == true {
                        if !buf.isEmpty { out.append(.plain(buf)); buf = "" }
                        out.append(.plain(String(ch)))
                    } else {
                        buf.append(ch)
                    }
                }
                if !buf.isEmpty { out.append(.plain(buf)) }
            case .math(let nodes):
                out.append(.inlineMath(nodes))
            }
        }
        return out
    }
}

// MARK: - Native SwiftUI Flow Layout (macOS 14+ Layout Protocol)

private struct MathFlowLayout: Layout {
    var spacing: CGFloat = 2
    var lineSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? 760
        let lines = computeLines(maxWidth: maxWidth, subviews: subviews)
        let totalHeight = lines.enumerated().reduce(CGFloat(0)) { acc, pair in
            acc + pair.element.height + (pair.offset > 0 ? lineSpacing : 0)
        }
        let maxLineW = lines.map { $0.width }.max() ?? 0
        return CGSize(width: min(maxWidth, maxLineW), height: totalHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let lines = computeLines(maxWidth: bounds.width, subviews: subviews)
        var y = bounds.minY
        for line in lines {
            var x = bounds.minX
            for item in line.items {
                let sz = item.size
                // 垂直居中对齐文本与分式/根式
                let itemY = y + (line.height - sz.height) * 0.5
                item.subview.place(at: CGPoint(x: x, y: itemY), proposal: ProposedViewSize(sz))
                x += sz.width + spacing
            }
            y += line.height + lineSpacing
        }
    }

    private struct Line {
        var items: [(subview: LayoutSubview, size: CGSize)] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func computeLines(maxWidth: CGFloat, subviews: Subviews) -> [Line] {
        var lines: [Line] = []
        var current = Line()
        for sv in subviews {
            let sz = sv.sizeThatFits(.unspecified)
            let addW = current.items.isEmpty ? sz.width : (spacing + sz.width)
            if !current.items.isEmpty && current.width + addW > maxWidth {
                lines.append(current)
                current = Line()
            }
            current.items.append((sv, sz))
            current.width += (current.items.count == 1 ? sz.width : spacing + sz.width)
            current.height = max(current.height, sz.height)
        }
        if !current.items.isEmpty { lines.append(current) }
        return lines
    }
}

// MARK: - Math AST & Segmenter

private enum MathParagraph {
    case displayMath(String)
    case inlineTokens([InlineToken])
}

private enum InlineToken {
    case text(String)
    case math([MathNode])

    var canRenderAsRichText: Bool {
        switch self {
        case .text: return true
        case .math(let nodes): return nodes.allSatisfy { $0.isFlatInline }
        }
    }

    func toSwiftUIText(fontSize: CGFloat, weight: Font.Weight, color: Color) -> Text {
        switch self {
        case .text(let s):
            return Text(s)
                .font(.system(size: fontSize, weight: weight))
                .foregroundStyle(color)
        case .math(let nodes):
            return nodes.reduce(Text("")) { acc, node in
                acc + node.toInlineText(fontSize: fontSize, color: color)
            }
        }
    }
}

private enum MathStyle {
    case bold, roman, blackboard, calligraphic
}

private indirect enum MathNode {
    case text(String)
    case variable(String)
    case symbol(String)
    case styled(MathStyle, [MathNode])
    case accent(String, [MathNode])
    case script(base: [MathNode], sup: [MathNode]?, sub: [MathNode]?)
    case fraction(num: [MathNode], den: [MathNode])
    case sqrt(index: [MathNode]?, radicand: [MathNode])
    case bigOp(symbol: String, sub: [MathNode]?, sup: [MathNode]?)
    case delimited(left: String, right: String, body: [MathNode])
    case matrix(kind: String, rows: [[[MathNode]]])

    var isFlatInline: Bool {
        switch self {
        case .text, .variable, .symbol:
            return true
        case .styled(_, let inner), .accent(_, let inner):
            return inner.allSatisfy { $0.isFlatInline }
        case .script(let base, let sup, let sub):
            // 如果同时有上下标且都较长，交给 2D 排版；单个上下标或短上下标可流畅内联
            let baseOk = base.allSatisfy { $0.isFlatInline }
            let supOk = sup?.allSatisfy { $0.isFlatInline } ?? true
            let subOk = sub?.allSatisfy { $0.isFlatInline } ?? true
            return baseOk && supOk && subOk && !(sup != nil && sub != nil)
        case .delimited(_, _, let body):
            return body.allSatisfy { $0.isFlatInline }
        case .fraction, .sqrt, .bigOp, .matrix:
            return false
        }
    }

    func toInlineText(fontSize: CGFloat, color: Color) -> Text {
        switch self {
        case .text(let s):
            return Text(s)
                .font(.system(size: fontSize, design: .serif))
                .foregroundStyle(color)
        case .variable(let s):
            return Text(s)
                .font(.system(size: fontSize, design: .serif).italic())
                .foregroundStyle(color)
        case .symbol(let s):
            return Text(s)
                .font(.system(size: fontSize, design: .serif))
                .foregroundStyle(color)
        case .styled(let style, let inner):
            let raw = inner.map { $0.plainString }.joined()
            switch style {
            case .bold:
                return Text(raw).font(.system(size: fontSize, weight: .bold, design: .serif)).foregroundStyle(color)
            case .roman:
                return Text(raw).font(.system(size: fontSize, design: .serif)).foregroundStyle(color)
            case .blackboard:
                return Text(LatexSymbols.toBlackboard(raw)).font(.system(size: fontSize, design: .serif)).foregroundStyle(color)
            case .calligraphic:
                return Text(raw).font(.system(size: fontSize, design: .serif).italic()).foregroundStyle(color)
            }
        case .accent(let mark, let inner):
            let baseStr = inner.map { $0.plainString }.joined()
            let decorated = baseStr.isEmpty ? mark : (baseStr + mark)
            return Text(decorated)
                .font(.system(size: fontSize, design: .serif).italic())
                .foregroundStyle(color)
        case .script(let base, let sup, let sub):
            var t = base.reduce(Text("")) { $0 + $1.toInlineText(fontSize: fontSize, color: color) }
            let subSize = max(9, fontSize * 0.72)
            if let sup {
                let st = sup.reduce(Text("")) { $0 + $1.toInlineText(fontSize: subSize, color: color) }
                t = t + st.baselineOffset(fontSize * 0.34)
            }
            if let sub {
                let st = sub.reduce(Text("")) { $0 + $1.toInlineText(fontSize: subSize, color: color) }
                t = t + st.baselineOffset(-fontSize * 0.20)
            }
            return t
        case .delimited(let l, let r, let body):
            let mid = body.reduce(Text("")) { $0 + $1.toInlineText(fontSize: fontSize, color: color) }
            return Text(l).font(.system(size: fontSize, design: .serif)).foregroundStyle(color)
                + mid
                + Text(r).font(.system(size: fontSize, design: .serif)).foregroundStyle(color)
        default:
            return Text(plainString).font(.system(size: fontSize, design: .serif)).foregroundStyle(color)
        }
    }

    var plainString: String {
        switch self {
        case .text(let s), .variable(let s), .symbol(let s): return s
        case .styled(_, let inner), .accent(_, let inner): return inner.map { $0.plainString }.joined()
        case .script(let b, let sup, let sub):
            return b.map { $0.plainString }.joined()
                + (sup.map { "^\($0.map { $0.plainString }.joined())" } ?? "")
                + (sub.map { "_\($0.map { $0.plainString }.joined())" } ?? "")
        case .fraction(let n, let d):
            return "(\(n.map { $0.plainString }.joined())/\(d.map { $0.plainString }.joined()))"
        case .sqrt(_, let r):
            return "√(\(r.map { $0.plainString }.joined()))"
        case .bigOp(let s, _, _): return s
        case .delimited(let l, let r, let body):
            return l + body.map { $0.plainString }.joined() + r
        case .matrix(_, let rows):
            return rows.map { $0.map { $0.map { $0.plainString }.joined() }.joined(separator: ", ") }.joined(separator: "; ")
        }
    }
}

// MARK: - 2D SwiftUI Math Node Renderer

private struct MathNodesRow: View {
    let nodes: [MathNode]
    let fontSize: CGFloat
    let color: Color
    let isDisplay: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 1.5) {
            ForEach(Array(nodes.enumerated()), id: \.offset) { _, node in
                MathNodeView(node: node, fontSize: fontSize, color: color, isDisplay: isDisplay)
            }
        }
    }
}

private struct MathNodeView: View {
    let node: MathNode
    let fontSize: CGFloat
    let color: Color
    let isDisplay: Bool

    var body: some View {
        switch node {
        case .text(let s):
            Text(s)
                .font(.system(size: fontSize, design: .serif))
                .foregroundStyle(color)
        case .variable(let s):
            Text(s)
                .font(.system(size: fontSize, design: .serif).italic())
                .foregroundStyle(color)
        case .symbol(let s):
            Text(s)
                .font(.system(size: fontSize, design: .serif))
                .foregroundStyle(color)
        case .styled(let style, let inner):
            let raw = inner.map { $0.plainString }.joined()
            switch style {
            case .bold:
                Text(raw).font(.system(size: fontSize, weight: .bold, design: .serif)).foregroundStyle(color)
            case .roman:
                Text(raw).font(.system(size: fontSize, design: .serif)).foregroundStyle(color)
            case .blackboard:
                Text(LatexSymbols.toBlackboard(raw)).font(.system(size: fontSize, design: .serif)).foregroundStyle(color)
            case .calligraphic:
                Text(raw).font(.system(size: fontSize, design: .serif).italic()).foregroundStyle(color)
            }
        case .accent(let mark, let inner):
            if mark == "\u{0304}" && inner.count > 1 {
                // 长表达式上划线 \overline{...}
                VStack(spacing: 1) {
                    Rectangle().fill(color).frame(height: max(1, fontSize * 0.06))
                    MathNodesRow(nodes: inner, fontSize: fontSize, color: color, isDisplay: false)
                }
                .fixedSize()
            } else {
                Text(inner.map { $0.plainString }.joined() + mark)
                    .font(.system(size: fontSize, design: .serif).italic())
                    .foregroundStyle(color)
            }
        case .script(let base, let sup, let sub):
            HStack(alignment: .center, spacing: 0.5) {
                MathNodesRow(nodes: base, fontSize: fontSize, color: color, isDisplay: false)
                let scriptSize = max(9, fontSize * 0.68)
                if let sup, let sub {
                    VStack(alignment: .leading, spacing: 0) {
                        MathNodesRow(nodes: sup, fontSize: scriptSize, color: color, isDisplay: false)
                        MathNodesRow(nodes: sub, fontSize: scriptSize, color: color, isDisplay: false)
                    }
                } else if let sup {
                    MathNodesRow(nodes: sup, fontSize: scriptSize, color: color, isDisplay: false)
                        .offset(y: -fontSize * 0.32)
                } else if let sub {
                    MathNodesRow(nodes: sub, fontSize: scriptSize, color: color, isDisplay: false)
                        .offset(y: fontSize * 0.24)
                }
            }
        case .fraction(let num, let den):
            let subSize = max(10, fontSize * (isDisplay ? 0.88 : 0.78))
            VStack(spacing: 2) {
                MathNodesRow(nodes: num, fontSize: subSize, color: color, isDisplay: false)
                    .padding(.horizontal, 3)
                Rectangle()
                    .fill(color.opacity(0.85))
                    .frame(height: max(1, fontSize * 0.065))
                MathNodesRow(nodes: den, fontSize: subSize, color: color, isDisplay: false)
                    .padding(.horizontal, 3)
            }
            .fixedSize()
            .padding(.horizontal, 2)
        case .sqrt(let index, let radicand):
            HStack(alignment: .center, spacing: 0) {
                if let index {
                    MathNodesRow(nodes: index, fontSize: max(8.5, fontSize * 0.56), color: color, isDisplay: false)
                        .offset(x: 3, y: -fontSize * 0.28)
                }
                Text("√")
                    .font(.system(size: fontSize * 1.12, weight: .regular))
                    .foregroundStyle(color)
                    .fixedSize()
                VStack(spacing: 1.5) {
                    Rectangle()
                        .fill(color.opacity(0.85))
                        .frame(height: max(1, fontSize * 0.06))
                    MathNodesRow(nodes: radicand, fontSize: fontSize * 0.94, color: color, isDisplay: false)
                        .padding(.horizontal, 2)
                }
                .fixedSize()
            }
            .padding(.horizontal, 1)
        case .bigOp(let sym, let sub, let sup):
            let opSize = fontSize * (isDisplay ? 1.45 : 1.18)
            let limSize = max(9, fontSize * 0.64)
            if isDisplay || sym == "lim" {
                VStack(spacing: 1) {
                    if let sup {
                        MathNodesRow(nodes: sup, fontSize: limSize, color: color, isDisplay: false)
                    }
                    Text(sym)
                        .font(.system(size: opSize, design: .serif))
                        .foregroundStyle(color)
                    if let sub {
                        MathNodesRow(nodes: sub, fontSize: limSize, color: color, isDisplay: false)
                    }
                }
                .padding(.horizontal, 2)
            } else {
                HStack(alignment: .center, spacing: 1) {
                    Text(sym)
                        .font(.system(size: opSize, design: .serif))
                        .foregroundStyle(color)
                    if sup != nil || sub != nil {
                        VStack(alignment: .leading, spacing: 0) {
                            if let sup { MathNodesRow(nodes: sup, fontSize: limSize, color: color, isDisplay: false) }
                            if let sub { MathNodesRow(nodes: sub, fontSize: limSize, color: color, isDisplay: false) }
                        }
                    }
                }
            }
        case .delimited(let l, let r, let body):
            HStack(alignment: .center, spacing: 2) {
                if !l.isEmpty {
                    Text(l).font(.system(size: fontSize * 1.15, weight: .light, design: .serif)).foregroundStyle(color)
                }
                MathNodesRow(nodes: body, fontSize: fontSize, color: color, isDisplay: isDisplay)
                if !r.isEmpty {
                    Text(r).font(.system(size: fontSize * 1.15, weight: .light, design: .serif)).foregroundStyle(color)
                }
            }
        case .matrix(let kind, let rows):
            let leftBracket: String = {
                switch kind {
                case "pmatrix": return "("
                case "bmatrix": return "["
                case "Bmatrix", "cases": return "{"
                case "vmatrix": return "|"
                case "Vmatrix": return "‖"
                default: return ""
                }
            }()
            let rightBracket: String = {
                switch kind {
                case "pmatrix": return ")"
                case "bmatrix": return "]"
                case "Bmatrix": return "}"
                case "vmatrix": return "|"
                case "Vmatrix": return "‖"
                default: return ""
                }
            }()
            let bracketScale = max(1.3, CGFloat(rows.count) * 0.95)
            HStack(alignment: .center, spacing: 4) {
                if !leftBracket.isEmpty {
                    Text(leftBracket)
                        .font(.system(size: fontSize * bracketScale, weight: .ultraLight, design: .serif))
                        .foregroundStyle(color)
                }
                VStack(alignment: kind == "cases" ? .leading : .center, spacing: 5) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                        HStack(spacing: 12) {
                            ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                                MathNodesRow(nodes: cell, fontSize: fontSize * 0.92, color: color, isDisplay: false)
                            }
                        }
                    }
                }
                if !rightBracket.isEmpty {
                    Text(rightBracket)
                        .font(.system(size: fontSize * bracketScale, weight: .ultraLight, design: .serif))
                        .foregroundStyle(color)
                }
            }
            .padding(.horizontal, 2)
        }
    }
}

// MARK: - Segmenter (Delimited $ / $$ / \( / \[ + Bare LaTeX Detection)

private enum LatexSegmenter {
    static let bareCommandHints = [
        "\\frac", "\\dfrac", "\\tfrac", "\\sqrt", "\\sum", "\\prod", "\\int",
        "\\alpha", "\\beta", "\\gamma", "\\delta", "\\theta", "\\lambda", "\\sigma",
        "\\mu", "\\pi", "\\omega", "\\infty", "\\times", "\\cdot", "\\leq", "\\geq",
        "\\neq", "\\approx", "\\rightarrow", "\\Rightarrow", "\\partial", "\\nabla",
        "\\mathbb", "\\mathbf", "\\mathrm", "\\hat", "\\bar", "\\vec", "\\begin{"
    ]

    static func containsMath(_ text: String) -> Bool {
        if text.contains("$") || text.contains("\\(") || text.contains("\\[") {
            return true
        }
        for hint in bareCommandHints where text.contains(hint) {
            return true
        }
        return false
    }

    static func parseParagraphs(_ input: String) -> [MathParagraph] {
        // 先按 $$...$$ 与 \[...\] 拆出块级公式
        let blocks = splitDisplayBlocks(input)
        var result: [MathParagraph] = []
        for block in blocks {
            switch block {
            case .display(let latex):
                result.append(.displayMath(latex))
            case .text(let segment):
                let lines = segment.components(separatedBy: "\n")
                for line in lines {
                    if line.isEmpty { continue }
                    let tokens = parseInlineTokens(line)
                    if !tokens.isEmpty {
                        result.append(.inlineTokens(tokens))
                    }
                }
            }
        }
        return result.isEmpty ? [.inlineTokens([.text(input)])] : result
    }

    private enum BlockChunk {
        case text(String)
        case display(String)
    }

    private static func splitDisplayBlocks(_ s: String) -> [BlockChunk] {
        var chunks: [BlockChunk] = []
        let chars = Array(s)
        let n = chars.count
        var i = 0
        var buf = ""

        while i < n {
            if i + 1 < n && chars[i] == "$" && chars[i + 1] == "$" {
                var j = i + 2
                while j + 1 < n && !(chars[j] == "$" && chars[j + 1] == "$") { j += 1 }
                if j + 1 < n {
                    if !buf.isEmpty { chunks.append(.text(buf)); buf = "" }
                    chunks.append(.display(String(chars[(i + 2)..<j]).trimmingCharacters(in: .whitespacesAndNewlines)))
                    i = j + 2
                    continue
                }
            } else if i + 1 < n && chars[i] == "\\" && chars[i + 1] == "[" {
                var j = i + 2
                while j + 1 < n && !(chars[j] == "\\" && chars[j + 1] == "]") { j += 1 }
                if j + 1 < n {
                    if !buf.isEmpty { chunks.append(.text(buf)); buf = "" }
                    chunks.append(.display(String(chars[(i + 2)..<j]).trimmingCharacters(in: .whitespacesAndNewlines)))
                    i = j + 2
                    continue
                }
            }
            buf.append(chars[i])
            i += 1
        }
        if !buf.isEmpty { chunks.append(.text(buf)) }
        return chunks
    }

    private static func parseInlineTokens(_ s: String) -> [InlineToken] {
        var tokens: [InlineToken] = []
        let chars = Array(s)
        let n = chars.count
        var i = 0
        var buf = ""

        func flushPlain() {
            guard !buf.isEmpty else { return }
            if hasBareLatex(buf) {
                tokens.append(contentsOf: parseBareLatexRuns(buf))
            } else {
                tokens.append(.text(buf))
            }
            buf = ""
        }

        while i < n {
            // \( ... \)
            if i + 1 < n && chars[i] == "\\" && chars[i + 1] == "(" {
                var j = i + 2
                while j + 1 < n && !(chars[j] == "\\" && chars[j + 1] == ")") { j += 1 }
                if j + 1 < n {
                    flushPlain()
                    let expr = String(chars[(i + 2)..<j])
                    tokens.append(.math(LatexParser.parse(expr)))
                    i = j + 2
                    continue
                }
            }
            // $ ... $（排除转义 \$ 以及明显是价格如 "$100 " 且无闭合）
            if chars[i] == "$" && (i == 0 || chars[i - 1] != "\\") {
                var j = i + 1
                while j < n {
                    if chars[j] == "$" && chars[j - 1] != "\\" { break }
                    j += 1
                }
                if j < n && j > i + 1 {
                    let expr = String(chars[(i + 1)..<j])
                    if !expr.trimmingCharacters(in: .whitespaces).isEmpty {
                        flushPlain()
                        tokens.append(.math(LatexParser.parse(expr)))
                        i = j + 1
                        continue
                    }
                }
            }
            buf.append(chars[i])
            i += 1
        }
        flushPlain()
        return tokens
    }

    private static func hasBareLatex(_ s: String) -> Bool {
        for h in bareCommandHints where s.contains(h) { return true }
        return false
    }

    /// 处理未用 `$...$` 包裹的裸 LaTeX 命令（例如 `\frac{TP}{TP+FP}`、`\alpha`）
    private static func parseBareLatexRuns(_ s: String) -> [InlineToken] {
        var tokens: [InlineToken] = []
        let chars = Array(s)
        let n = chars.count
        var i = 0
        var buf = ""

        while i < n {
            if chars[i] == "\\" && i + 1 < n && chars[i + 1].isLetter {
                if !buf.isEmpty { tokens.append(.text(buf)); buf = "" }
                let start = i
                i += 1
                while i < n && chars[i].isLetter { i += 1 }
                // 连同紧跟的花括号参数与上下标一并截取
                while i < n {
                    if chars[i] == "{" {
                        var depth = 0
                        while i < n {
                            if chars[i] == "{" { depth += 1 }
                            else if chars[i] == "}" { depth -= 1; if depth == 0 { i += 1; break } }
                            i += 1
                        }
                    } else if chars[i] == "[" && String(chars[start..<min(start + 5, n)]) == "\\sqrt" {
                        while i < n && chars[i] != "]" { i += 1 }
                        if i < n { i += 1 }
                    } else if chars[i] == "_" || chars[i] == "^" {
                        i += 1
                        if i < n && chars[i] == "{" {
                            var depth = 0
                            while i < n {
                                if chars[i] == "{" { depth += 1 }
                                else if chars[i] == "}" { depth -= 1; if depth == 0 { i += 1; break } }
                                i += 1
                            }
                        } else if i < n {
                            i += 1
                        }
                    } else {
                        break
                    }
                }
                let expr = String(chars[start..<i])
                tokens.append(.math(LatexParser.parse(expr)))
            } else {
                buf.append(chars[i])
                i += 1
            }
        }
        if !buf.isEmpty { tokens.append(.text(buf)) }
        return tokens
    }
}

// MARK: - Recursive LaTeX Parser

private struct LatexParser {
    private let chars: [Character]
    private var idx: Int = 0

    static func parse(_ latex: String) -> [MathNode] {
        var parser = LatexParser(chars: Array(latex))
        return parser.parseSequence(stopAt: nil)
    }

    private mutating func skipSpaces() {
        while idx < chars.count && chars[idx].isWhitespace { idx += 1 }
    }

    private mutating func parseSequence(stopAt: Character?) -> [MathNode] {
        var nodes: [MathNode] = []
        while idx < chars.count {
            let c = chars[idx]
            if let stop = stopAt, c == stop {
                idx += 1
                break
            }
            if c.isWhitespace {
                idx += 1
                continue
            }
            if c == "^" || c == "_" {
                let base: [MathNode] = nodes.isEmpty ? [] : [nodes.removeLast()]
                let (sup, sub) = parseScripts()
                nodes.append(.script(base: base, sup: sup, sub: sub))
                continue
            }
            if let atom = parseAtom() {
                // 检查紧随其后的上下标
                skipSpaces()
                if idx < chars.count && (chars[idx] == "^" || chars[idx] == "_") {
                    let (sup, sub) = parseScripts()
                    if case .bigOp(let sym, let oldSub, let oldSup) = atom {
                        nodes.append(.bigOp(symbol: sym, sub: sub ?? oldSub, sup: sup ?? oldSup))
                    } else {
                        nodes.append(.script(base: [atom], sup: sup, sub: sub))
                    }
                } else {
                    nodes.append(atom)
                }
            }
        }
        return nodes
    }

    private mutating func parseScripts() -> (sup: [MathNode]?, sub: [MathNode]?) {
        var sup: [MathNode]? = nil
        var sub: [MathNode]? = nil
        while idx < chars.count {
            skipSpaces()
            guard idx < chars.count else { break }
            if chars[idx] == "^" {
                idx += 1
                sup = parseGroupOrSingle()
            } else if chars[idx] == "_" {
                idx += 1
                sub = parseGroupOrSingle()
            } else {
                break
            }
        }
        return (sup, sub)
    }

    private mutating func parseGroupOrSingle() -> [MathNode] {
        skipSpaces()
        guard idx < chars.count else { return [] }
        if chars[idx] == "{" {
            idx += 1
            return parseSequence(stopAt: "}")
        }
        if let atom = parseAtom() {
            return [atom]
        }
        return []
    }

    private mutating func parseBracketOptional() -> [MathNode]? {
        skipSpaces()
        guard idx < chars.count && chars[idx] == "[" else { return nil }
        idx += 1
        return parseSequence(stopAt: "]")
    }

    private mutating func parseAtom() -> MathNode? {
        guard idx < chars.count else { return nil }
        let c = chars[idx]

        if c == "{" {
            idx += 1
            let inner = parseSequence(stopAt: "}")
            return inner.count == 1 ? inner[0] : .styled(.roman, inner)
        }
        if c == "}" {
            idx += 1
            return nil
        }
        if c == "\\" {
            return parseCommand()
        }
        if c.isLetter {
            idx += 1
            return .variable(String(c))
        }
        if c.isNumber {
            let start = idx
            while idx < chars.count && (chars[idx].isNumber || chars[idx] == ".") { idx += 1 }
            return .text(String(chars[start..<idx]))
        }
        // 二元运算符加适当空格
        idx += 1
        switch c {
        case "+", "=", "<", ">": return .symbol(" \(c) ")
        case "-": return .symbol(" − ")
        case ",": return .text(", ")
        default: return .text(String(c))
        }
    }

    private mutating func parseCommand() -> MathNode? {
        idx += 1 // skip '\'
        guard idx < chars.count else { return nil }

        // 单字符转义符号如 \{ \} \| \, \; \! \\ \%
        if !chars[idx].isLetter {
            let sym = chars[idx]
            idx += 1
            switch sym {
            case "{": return .text("{")
            case "}": return .text("}")
            case "|": return .symbol("‖")
            case ",", ";", ":", " ": return .text(" ")
            case "!": return .text("")
            case "%", "$", "_", "&", "#": return .text(String(sym))
            default: return .text(String(sym))
            }
        }

        let start = idx
        while idx < chars.count && chars[idx].isLetter { idx += 1 }
        let cmd = String(chars[start..<idx])

        switch cmd {
        case "frac", "dfrac", "tfrac", "cfrac":
            let num = parseGroupOrSingle()
            let den = parseGroupOrSingle()
            return .fraction(num: num, den: den)

        case "binom":
            let top = parseGroupOrSingle()
            let bot = parseGroupOrSingle()
            return .matrix(kind: "pmatrix", rows: [[top], [bot]])

        case "sqrt":
            let opt = parseBracketOptional()
            let rad = parseGroupOrSingle()
            return .sqrt(index: opt, radicand: rad)

        case "sum": return .bigOp(symbol: "∑", sub: nil, sup: nil)
        case "prod": return .bigOp(symbol: "∏", sub: nil, sup: nil)
        case "int": return .bigOp(symbol: "∫", sub: nil, sup: nil)
        case "iint": return .bigOp(symbol: "∬", sub: nil, sup: nil)
        case "iiint": return .bigOp(symbol: "∭", sub: nil, sup: nil)
        case "oint": return .bigOp(symbol: "∮", sub: nil, sup: nil)
        case "bigcup": return .bigOp(symbol: "⋃", sub: nil, sup: nil)
        case "bigcap": return .bigOp(symbol: "⋂", sub: nil, sup: nil)
        case "lim": return .bigOp(symbol: "lim", sub: nil, sup: nil)
        case "argmax": return .bigOp(symbol: "arg max", sub: nil, sup: nil)
        case "argmin": return .bigOp(symbol: "arg min", sub: nil, sup: nil)

        case "text", "textrm", "mathrm", "operatorname", "mbox":
            let grp = parseGroupOrSingle()
            return .text(grp.map { $0.plainString }.joined())

        case "mathbf", "boldsymbol", "bf":
            return .styled(.bold, parseGroupOrSingle())

        case "mathbb":
            return .styled(.blackboard, parseGroupOrSingle())

        case "mathcal", "mathscr":
            return .styled(.calligraphic, parseGroupOrSingle())

        case "hat", "widehat":
            return .accent("\u{0302}", parseGroupOrSingle())
        case "bar", "overline":
            return .accent("\u{0304}", parseGroupOrSingle())
        case "tilde", "widetilde":
            return .accent("\u{0303}", parseGroupOrSingle())
        case "vec", "overrightarrow":
            return .accent("\u{20D7}", parseGroupOrSingle())
        case "dot":
            return .accent("\u{0307}", parseGroupOrSingle())
        case "ddot":
            return .accent("\u{0308}", parseGroupOrSingle())

        case "left":
            let l = parseDelimiterToken()
            var body: [MathNode] = []
            while idx < chars.count {
                if hasPrefixAtCursor("\\right") {
                    idx += 6
                    let r = parseDelimiterToken()
                    return .delimited(left: l, right: r, body: body)
                }
                if chars[idx].isWhitespace { idx += 1; continue }
                if let a = parseAtom() {
                    skipSpaces()
                    if idx < chars.count && (chars[idx] == "^" || chars[idx] == "_") {
                        let (sup, sub) = parseScripts()
                        body.append(.script(base: [a], sup: sup, sub: sub))
                    } else {
                        body.append(a)
                    }
                }
            }
            return .delimited(left: l, right: "", body: body)

        case "right":
            let d = parseDelimiterToken()
            return d.isEmpty ? nil : .text(d)

        case "begin":
            let envName = parseGroupOrSingle().map { $0.plainString }.joined()
            return parseEnvironment(envName)

        case "quad": return .text("  ")
        case "qquad": return .text("    ")
        case "displaystyle", "textstyle", "scriptstyle", "limits", "nolimits":
            return nil

        default:
            if let mapped = LatexSymbols.map[cmd] {
                return .symbol(mapped)
            }
            // 常见函数名直立显示
            if LatexSymbols.uprightFunctions.contains(cmd) {
                return .text(cmd)
            }
            return .text(cmd)
        }
    }

    private mutating func parseDelimiterToken() -> String {
        skipSpaces()
        guard idx < chars.count else { return "" }
        if chars[idx] == "." { idx += 1; return "" }
        if chars[idx] == "\\" {
            idx += 1
            guard idx < chars.count else { return "" }
            if !chars[idx].isLetter {
                let c = chars[idx]; idx += 1
                if c == "|" { return "‖" }
                return String(c)
            }
            let s = idx
            while idx < chars.count && chars[idx].isLetter { idx += 1 }
            let name = String(chars[s..<idx])
            switch name {
            case "lfloor": return "⌊"
            case "rfloor": return "⌋"
            case "lceil": return "⌈"
            case "rceil": return "⌉"
            case "langle": return "⟨"
            case "rangle": return "⟩"
            case "lvert", "rvert": return "|"
            case "lVert", "rVert": return "‖"
            default: return ""
            }
        }
        let c = chars[idx]; idx += 1
        return String(c)
    }

    private func hasPrefixAtCursor(_ prefix: String) -> Bool {
        let p = Array(prefix)
        guard idx + p.count <= chars.count else { return false }
        for k in 0..<p.count where chars[idx + k] != p[k] { return false }
        return true
    }

    private mutating func parseEnvironment(_ env: String) -> MathNode {
        let endMarker = "\\end{\(env)}"
        let start = idx
        while idx < chars.count && !hasPrefixAtCursor(endMarker) { idx += 1 }
        let rawBody = String(chars[start..<idx])
        if hasPrefixAtCursor(endMarker) { idx += endMarker.count }

        let rowStrings = rawBody.components(separatedBy: "\\\\")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let rows: [[[MathNode]]] = rowStrings.map { rowStr in
            rowStr.components(separatedBy: "&").map { cellStr in
                LatexParser.parse(cellStr.trimmingCharacters(in: .whitespacesAndNewlines))
            }
        }
        return .matrix(kind: env, rows: rows)
    }
}

// MARK: - LaTeX Symbol Dictionary

private enum LatexSymbols {
    static let uprightFunctions: Set<String> = [
        "sin", "cos", "tan", "cot", "sec", "csc", "arcsin", "arccos", "arctan",
        "sinh", "cosh", "tanh", "log", "ln", "lg", "exp", "max", "min", "sup", "inf",
        "det", "dim", "ker", "deg", "gcd", "Pr", "softmax", "sigmoid", "ReLU", "MSE", "RMSE", "MAE", "IoU"
    ]

    static let map: [String: String] = [
        // 希腊字母（小写）
        "alpha": "α", "beta": "β", "gamma": "γ", "delta": "δ",
        "epsilon": "ϵ", "varepsilon": "ε", "zeta": "ζ", "eta": "η",
        "theta": "θ", "vartheta": "ϑ", "iota": "ι", "kappa": "κ",
        "lambda": "λ", "mu": "μ", "nu": "ν", "xi": "ξ",
        "pi": "π", "varpi": "ϖ", "rho": "ρ", "varrho": "ϱ",
        "sigma": "σ", "varsigma": "ς", "tau": "τ", "upsilon": "υ",
        "phi": "ϕ", "varphi": "φ", "chi": "χ", "psi": "ψ", "omega": "ω",
        // 希腊字母（大写）
        "Gamma": "Γ", "Delta": "Δ", "Theta": "Θ", "Lambda": "Λ",
        "Xi": "Ξ", "Pi": "Π", "Sigma": "Σ", "Upsilon": "Υ",
        "Phi": "Φ", "Psi": "Ψ", "Omega": "Ω",
        // 运算与关系
        "times": " × ", "cdot": "·", "div": " ÷ ", "pm": " ± ", "mp": " ∓ ",
        "leq": " ≤ ", "le": " ≤ ", "geq": " ≥ ", "ge": " ≥ ",
        "neq": " ≠ ", "ne": " ≠ ", "approx": " ≈ ", "equiv": " ≡ ",
        "sim": " ∼ ", "simeq": " ≃ ", "cong": " ≅ ", "propto": " ∝ ",
        "ll": " ≪ ", "gg": " ≫ ", "perp": " ⊥ ", "parallel": " ∥ ",
        "in": " ∈ ", "notin": " ∉ ", "ni": " ∋ ",
        "subset": " ⊂ ", "subseteq": " ⊆ ", "supset": " ⊃ ", "supseteq": " ⊇ ",
        "cup": " ∪ ", "cap": " ∩ ", "setminus": " ∖ ", "emptyset": "∅", "varnothing": "∅",
        "forall": "∀", "exists": "∃", "neg": "¬", "lnot": "¬", "land": " ∧ ", "lor": " ∨ ",
        "to": " → ", "rightarrow": " → ", "leftarrow": " ← ", "leftrightarrow": " ↔ ",
        "Rightarrow": " ⇒ ", "Leftarrow": " ⇐ ", "Leftrightarrow": " ⇔ ", "iff": " ⇔ ",
        "mapsto": " ↦ ", "implies": " ⇒ ",
        "infty": "∞", "partial": "∂", "nabla": "∇", "triangle": "△", "angle": "∠",
        "circ": "∘", "bullet": "•", "star": "⋆", "ast": "∗", "oplus": " ⊕ ", "otimes": " ⊗ ", "odot": " ⊙ ",
        "dots": "…", "ldots": "…", "cdots": "⋯", "vdots": "⋮", "ddots": "⋱",
        "prime": "′", "deg": "°", "because": "∵", "therefore": "∴",
        "ell": "ℓ", "hbar": "ℏ", "Re": "ℜ", "Im": "ℑ", "aleph": "ℵ"
    ]

    static func toBlackboard(_ s: String) -> String {
        let tbl: [Character: String] = [
            "R": "ℝ", "N": "ℕ", "Z": "ℤ", "Q": "ℚ", "C": "ℂ", "E": "𝔼", "P": "ℙ", "I": "𝕀", "F": "𝔽"
        ]
        return s.map { tbl[$0] ?? String($0) }.joined()
    }
}
