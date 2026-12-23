using System.Text;
using System.Text.RegularExpressions;

namespace AIExamSlash.Services;

/// <summary>
/// 轻量纯 C# LaTeX 数学公式美化引擎：
/// 将常见行内（$...$ / \(...\)）与块级（$$...$$ / \[...\]）LaTeX 公式转为清晰易读的 Unicode 数学排版。
/// </summary>
public static class MathTextFormatter
{
    private static readonly Dictionary<char, char> Superscripts = new()
    {
        ['0'] = '⁰', ['1'] = '¹', ['2'] = '²', ['3'] = '³', ['4'] = '⁴',
        ['5'] = '⁵', ['6'] = '⁶', ['7'] = '⁷', ['8'] = '⁸', ['9'] = '⁹',
        ['+'] = '⁺', ['-'] = '⁻', ['='] = '⁼', ['('] = '⁽', [')'] = '⁾',
        ['n'] = 'ⁿ', ['i'] = 'ⁱ', ['T'] = 'ᵀ', ['t'] = 'ᵗ', ['k'] = 'ᵏ', ['m'] = 'ᵐ'
    };

    private static readonly Dictionary<char, char> Subscripts = new()
    {
        ['0'] = '₀', ['1'] = '₁', ['2'] = '₂', ['3'] = '₃', ['4'] = '₄',
        ['5'] = '₅', ['6'] = '₆', ['7'] = '₇', ['8'] = '₈', ['9'] = '₉',
        ['+'] = '₊', ['-'] = '₋', ['='] = '₌', ['('] = '₍', [')'] = '₎',
        ['a'] = 'ₐ', ['e'] = 'ₑ', ['i'] = 'ᵢ', ['j'] = 'ⱼ', ['k'] = 'ₖ',
        ['l'] = 'ₗ', ['m'] = 'ₘ', ['n'] = 'ₙ', ['o'] = 'ₒ', ['p'] = 'ₚ',
        ['r'] = 'ᵣ', ['s'] = 'ₛ', ['t'] = 'ₜ', ['u'] = 'ᵤ', ['v'] = 'ᵥ', ['x'] = 'ₓ'
    };

    private static readonly (string Cmd, string Glyph)[] Commands =
    {
        (@"\leftrightarrow", "↔"), (@"\Leftrightarrow", "⇔"),
        (@"\rightarrow", "→"), (@"\leftarrow", "←"), (@"\Rightarrow", "⇒"), (@"\Leftarrow", "⇐"),
        (@"\mapsto", "↦"), (@"\to", "→"),
        (@"\subseteq", "⊆"), (@"\supseteq", "⊇"), (@"\subset", "⊂"), (@"\supset", "⊃"),
        (@"\notin", "∉"), (@"\in", "∈"), (@"\cup", "∪"), (@"\cap", "∩"), (@"\emptyset", "∅"),
        (@"\leqslant", "≤"), (@"\geqslant", "≥"), (@"\leq", "≤"), (@"\geq", "≥"),
        (@"\le", "≤"), (@"\ge", "≥"), (@"\neq", "≠"), (@"\ne", "≠"),
        (@"\approx", "≈"), (@"\equiv", "≡"), (@"\sim", "∼"), (@"\propto", "∝"),
        (@"\times", "×"), (@"\cdot", "·"), (@"\div", "÷"), (@"\pm", "±"), (@"\mp", "∓"),
        (@"\circ", "∘"), (@"\oplus", "⊕"), (@"\otimes", "⊗"),
        (@"\infty", "∞"), (@"\partial", "∂"), (@"\nabla", "∇"),
        (@"\forall", "∀"), (@"\exists", "∃"), (@"\neg", "¬"), (@"\land", "∧"), (@"\lor", "∨"),
        (@"\sum", "∑"), (@"\prod", "∏"), (@"\int", "∫"),
        (@"\cdots", "⋯"), (@"\ldots", "…"), (@"\dots", "…"),
        (@"\alpha", "α"), (@"\beta", "β"), (@"\gamma", "γ"), (@"\delta", "δ"),
        (@"\varepsilon", "ε"), (@"\epsilon", "ε"), (@"\zeta", "ζ"), (@"\eta", "η"),
        (@"\theta", "θ"), (@"\vartheta", "ϑ"), (@"\iota", "ι"), (@"\kappa", "κ"),
        (@"\lambda", "λ"), (@"\mu", "μ"), (@"\nu", "ν"), (@"\xi", "ξ"),
        (@"\pi", "π"), (@"\rho", "ρ"), (@"\sigma", "σ"), (@"\tau", "τ"),
        (@"\upsilon", "υ"), (@"\varphi", "φ"), (@"\phi", "φ"), (@"\chi", "χ"),
        (@"\psi", "ψ"), (@"\omega", "ω"),
        (@"\Gamma", "Γ"), (@"\Delta", "Δ"), (@"\Theta", "Θ"), (@"\Lambda", "Λ"),
        (@"\Xi", "Ξ"), (@"\Pi", "Π"), (@"\Sigma", "Σ"), (@"\Phi", "Φ"),
        (@"\Psi", "Ψ"), (@"\Omega", "Ω"),
        (@"\log", "log"), (@"\ln", "ln"), (@"\exp", "exp"), (@"\sin", "sin"),
        (@"\cos", "cos"), (@"\tan", "tan"), (@"\max", "max"), (@"\min", "min"),
        (@"\arg", "arg"), (@"\lim", "lim"), (@"\softmax", "softmax"), (@"\sigmoid", "sigmoid"),
        (@"\quad", "  "), (@"\qquad", "    "), (@"\,", " "), (@"\;", " "), (@"\:", " "), (@"\!", ""),
        (@"\{", "{"), (@"\}", "}"), (@"\%", "%"), (@"\_", "_"), (@"\|", "‖")
    };

    private static readonly Regex BlockDollarRx = new(@"\$\$([\s\S]+?)\$\$", RegexOptions.Compiled);
    private static readonly Regex BlockBracketRx = new(@"\\\[([\s\S]+?)\\\]", RegexOptions.Compiled);
    private static readonly Regex InlineParenRx = new(@"\\\(([\s\S]+?)\\\)", RegexOptions.Compiled);
    private static readonly Regex InlineDollarRx = new(@"(?<!\\)\$(?!\s)([^\$\n]+?)(?<!\s)\$", RegexOptions.Compiled);

    public static string Format(string? raw)
    {
        if (string.IsNullOrEmpty(raw)) return "";
        if (!raw.Contains('$') && !raw.Contains('\\')) return raw;

        var s = raw;
        s = BlockDollarRx.Replace(s, m => RenderMath(m.Groups[1].Value));
        s = BlockBracketRx.Replace(s, m => RenderMath(m.Groups[1].Value));
        s = InlineParenRx.Replace(s, m => RenderMath(m.Groups[1].Value));
        s = InlineDollarRx.Replace(s, m => RenderMath(m.Groups[1].Value));
        return s;
    }

    private static string RenderMath(string expr)
    {
        var s = expr.Trim();
        s = s.Replace(@"\left", "").Replace(@"\right", "");

        // 常见字体/文本宏展开
        s = UnwrapSingleArgCommand(s, @"\text");
        s = UnwrapSingleArgCommand(s, @"\mathrm");
        s = UnwrapSingleArgCommand(s, @"\mathbf");
        s = UnwrapSingleArgCommand(s, @"\boldsymbol");
        s = UnwrapSingleArgCommand(s, @"\mathit");
        s = UnwrapSingleArgCommand(s, @"\operatorname");
        s = ReplaceMathbb(s);

        // 常见装饰符
        s = Regex.Replace(s, @"\\hat\{([^{}]+)\}", m => m.Groups[1].Value.Length == 1 ? m.Groups[1].Value + "\u0302" : $"hat({m.Groups[1].Value})");
        s = Regex.Replace(s, @"\\bar\{([^{}]+)\}", m => m.Groups[1].Value.Length == 1 ? m.Groups[1].Value + "\u0304" : $"bar({m.Groups[1].Value})");
        s = Regex.Replace(s, @"\\vec\{([^{}]+)\}", m => m.Groups[1].Value.Length == 1 ? m.Groups[1].Value + "\u20D7" : $"vec({m.Groups[1].Value})");
        s = Regex.Replace(s, @"\\tilde\{([^{}]+)\}", m => m.Groups[1].Value.Length == 1 ? m.Groups[1].Value + "\u0303" : $"~{m.Groups[1].Value}");

        // 分数 \frac{a}{b} 与 \dfrac{a}{b}
        s = ReplaceFractions(s);

        // 根号 \sqrt[n]{x} 与 \sqrt{x}
        s = ReplaceRoots(s);

        // 命令符号替换（按长到短顺序）
        foreach (var (cmd, glyph) in Commands)
        {
            if (!s.Contains(cmd, StringComparison.Ordinal)) continue;
            if (cmd.Length >= 2 && char.IsLetter(cmd[^1]))
                s = Regex.Replace(s, Regex.Escape(cmd) + @"(?![A-Za-z])", glyph);
            else
                s = s.Replace(cmd, glyph);
        }

        // 上标与下标
        s = ReplaceScripts(s);

        // 清理多余花括号与多余空格
        s = s.Replace("{", "").Replace("}", "");
        s = Regex.Replace(s, @"[ \t]{2,}", " ");
        return s.Trim();
    }

    private static string ReplaceMathbb(string s)
    {
        return Regex.Replace(s, @"\\mathbb\{([A-Z])\}", m => m.Groups[1].Value switch
        {
            "R" => "ℝ",
            "N" => "ℕ",
            "Z" => "ℤ",
            "Q" => "ℚ",
            "C" => "ℂ",
            "E" => "𝔼",
            "P" => "ℙ",
            _ => m.Groups[1].Value
        });
    }

    private static string UnwrapSingleArgCommand(string s, string cmd)
    {
        var idx = 0;
        while ((idx = s.IndexOf(cmd + "{", idx, StringComparison.Ordinal)) >= 0)
        {
            var open = idx + cmd.Length;
            var close = FindMatchingBrace(s, open);
            if (close < 0) break;
            var inner = s.Substring(open + 1, close - open - 1);
            s = s[..idx] + inner + s[(close + 1)..];
            idx += inner.Length;
        }
        return s;
    }

    private static string ReplaceFractions(string s)
    {
        foreach (var cmd in new[] { @"\dfrac", @"\tfrac", @"\frac" })
        {
            var guard = 0;
            int idx;
            while (guard++ < 32 && (idx = s.IndexOf(cmd, StringComparison.Ordinal)) >= 0)
            {
                var p = idx + cmd.Length;
                while (p < s.Length && s[p] == ' ') p++;
                if (p >= s.Length || s[p] != '{') break;
                var endNum = FindMatchingBrace(s, p);
                if (endNum < 0) break;
                var num = s.Substring(p + 1, endNum - p - 1).Trim();

                var p2 = endNum + 1;
                while (p2 < s.Length && s[p2] == ' ') p2++;
                if (p2 >= s.Length || s[p2] != '{') break;
                var endDen = FindMatchingBrace(s, p2);
                if (endDen < 0) break;
                var den = s.Substring(p2 + 1, endDen - p2 - 1).Trim();

                var numFmt = NeedsParen(num) ? $"({num})" : num;
                var denFmt = NeedsParen(den) ? $"({den})" : den;
                var rep = (num, den) switch
                {
                    ("1", "2") => "½",
                    ("1", "3") => "⅓",
                    ("1", "4") => "¼",
                    ("3", "4") => "¾",
                    _ => $"{numFmt}/{denFmt}"
                };
                s = s[..idx] + rep + s[(endDen + 1)..];
            }
        }
        return s;
    }

    private static string ReplaceRoots(string s)
    {
        var guard = 0;
        int idx;
        while (guard++ < 24 && (idx = s.IndexOf(@"\sqrt", StringComparison.Ordinal)) >= 0)
        {
            var p = idx + 5;
            var deg = "";
            if (p < s.Length && s[p] == '[')
            {
                var closeBracket = s.IndexOf(']', p + 1);
                if (closeBracket > p)
                {
                    deg = ToSuper(s.Substring(p + 1, closeBracket - p - 1).Trim());
                    p = closeBracket + 1;
                }
            }
            while (p < s.Length && s[p] == ' ') p++;
            if (p >= s.Length || s[p] != '{') break;
            var end = FindMatchingBrace(s, p);
            if (end < 0) break;
            var body = s.Substring(p + 1, end - p - 1).Trim();
            var rep = body.Length <= 2 && !body.Contains(' ') ? $"{deg}√{body}" : $"{deg}√({body})";
            s = s[..idx] + rep + s[(end + 1)..];
        }
        return s;
    }

    private static string ReplaceScripts(string s)
    {
        var sb = new StringBuilder(s.Length);
        var i = 0;
        while (i < s.Length)
        {
            var c = s[i];
            if ((c == '^' || c == '_') && i + 1 < s.Length)
            {
                string token;
                int nextIdx;
                if (s[i + 1] == '{')
                {
                    var close = FindMatchingBrace(s, i + 1);
                    if (close > i + 1)
                    {
                        token = s.Substring(i + 2, close - i - 2);
                        nextIdx = close + 1;
                    }
                    else
                    {
                        sb.Append(c);
                        i++;
                        continue;
                    }
                }
                else
                {
                    token = s[i + 1].ToString();
                    nextIdx = i + 2;
                }

                var mapped = c == '^' ? TryConvert(token, Superscripts) : TryConvert(token, Subscripts);
                if (mapped is not null)
                    sb.Append(mapped);
                else
                    sb.Append(c).Append(token.Length > 1 ? $"({token})" : token);

                i = nextIdx;
                continue;
            }
            sb.Append(c);
            i++;
        }
        return sb.ToString();
    }

    private static string ToSuper(string text) => TryConvert(text, Superscripts) ?? text;

    private static string? TryConvert(string text, Dictionary<char, char> map)
    {
        if (string.IsNullOrEmpty(text)) return null;
        var sb = new StringBuilder(text.Length);
        foreach (var ch in text)
        {
            if (ch == ' ') continue;
            if (!map.TryGetValue(ch, out var mapped)) return null;
            sb.Append(mapped);
        }
        return sb.ToString();
    }

    private static bool NeedsParen(string expr) =>
        expr.Length > 1 && (expr.Contains('+') || expr.Contains('-') || expr.Contains(' '));

    private static int FindMatchingBrace(string s, int openIdx)
    {
        var depth = 0;
        for (var i = openIdx; i < s.Length; i++)
        {
            if (s[i] == '{') depth++;
            else if (s[i] == '}')
            {
                depth--;
                if (depth == 0) return i;
            }
        }
        return -1;
    }
}
