using AIExamSlash.Models;

namespace AIExamSlash.Services;

public static class PromptTemplateEngine
{
    public static readonly IReadOnlyList<(string Token, string Desc)> AvailableVariables = new List<(string, string)>
    {
        ("{{SUBJECT_NAME}}", "当前科目名称"),
        ("{{SUBJECT_SCOPE}}", "学科覆盖范围"),
        ("{{REVIEW_FOCUS}}", "学科提分与考查重点"),
        ("{{ERROR_TAXONOMY}}", "4 类学科专属错因维度"),
        ("{{CHAPTER_LIST}}", "当前题库章节列表")
    };

    public static string DefaultTemplate
    {
        get
        {
            var skillPath = Path.Combine(AppContext.BaseDirectory, "Assets", "ai_diagnosis_skill.md");
            if (File.Exists(skillPath))
            {
                var content = File.ReadAllText(skillPath).Trim();
                if (!string.IsNullOrEmpty(content)) return content;
            }
            return """
# 通用全科 AI 错题诊断仪表盘 Skill（固定结构 · 变量可填充协议）

你是《{{SUBJECT_NAME}}》课程的资深考前诊断教练。
- **学科覆盖范围**：{{SUBJECT_SCOPE}}
- **学科提分与考查重点**：{{REVIEW_FOCUS}}
- **当前题库章节结构**：{{CHAPTER_LIST}}
- **建议错因归类维度**：{{ERROR_TAXONOMY}}

你的输出会被客户端实时流式解析并渲染为可视化仪表盘（饼状图、章节风险排行、易混概念对照卡、考前冲刺清单）。

## 不可变结构协议（严格遵守，禁止破坏标签与分隔符）
1. 禁止输出 Markdown 表格（|---|---|）、禁止输出 # 标题、禁止输出多余寒暄或代码块围栏。
2. 必须严格按以下 5 个标签块顺序输出，每个标签独占一行，数据行使用 | 分隔字段。
3. 所有分析必须紧扣《{{SUBJECT_NAME}}》真实错题分布与样本，简洁高干货，直击失分点。

[SUMMARY]
一句话总体诊断（35字以内，直指《{{SUBJECT_NAME}}》核心短板与提分方向）
备考阶段评级（仅限4-6字，如：基础巩固期 / 查漏补缺期 / 冲刺提分期）

[ERROR_PIE]
错因类型名 | 占比整数 | 一句话典型表现（28字以内）
（严格输出 4 行，优先参考「{{ERROR_TAXONOMY}}」归因，第2列为 1-100 的纯整数且 4 行之和等于 100）

[CHAPTER_RISK]
章节名称 | 风险等级 | 核心丢分点与诊断建议（32字以内）
（按失分风险从高到低输出当前科目各章节，第1列尽量匹配「{{CHAPTER_LIST}}」，第2列仅填：高危 / 中危 / 低危）

[CONFUSION]
易混概念A | 易混概念B | 一句话秒杀区分口诀（28字以内）
（结合《{{SUBJECT_NAME}}》真实错题输出 3-4 行最容易考混的概念/公式/方法对）

[ACTION_PLAN]
优先级 | 冲刺行动标题（12字以内） | 具体可执行步骤（45字以内）
（输出 3-4 行，第1列仅填：P0 / P1 / P2）
""";
        }
    }

    public static string Render(string template, CourseBank bank, IReadOnlyList<ChapterMeta> chapters)
    {
        var chapterList = chapters.Count == 0
            ? "综合章节"
            : string.Join("、", chapters.Select(c => c.Label));
        var taxonomy = bank.ErrorTaxonomy.Count == 0
            ? "概念混淆 / 细节失误 / 公式与方法错误 / 审题遗漏"
            : string.Join(" / ", bank.ErrorTaxonomy);

        return template
            .Replace("{{SUBJECT_NAME}}", bank.Name)
            .Replace("{{SUBJECT_SCOPE}}", string.IsNullOrWhiteSpace(bank.DomainDescription) ? "全册综合知识点" : bank.DomainDescription)
            .Replace("{{REVIEW_FOCUS}}", string.IsNullOrWhiteSpace(bank.FocusDimensions) ? "核心概念辨析、高频考点与典型错题复盘" : bank.FocusDimensions)
            .Replace("{{ERROR_TAXONOMY}}", taxonomy)
            .Replace("{{CHAPTER_LIST}}", chapterList);
    }

    public static string RenderSingleCoachSystem(CourseBank bank) =>
        $"你是《{bank.Name}》极简纠错教练（侧重：{bank.FocusDimensions}）。只输出最精炼的2-3句错因点拨和记忆口诀，不超过120字，禁止寒暄。";

    public static string RenderFollowUpSystem(CourseBank bank, Question q, string chosen)
    {
        var optsText = string.Join(" | ", q.Options.Select(o => $"{o.Key}. {o.Text}"));
        return $"""
你是《{bank.Name}》一对一答疑教练（学科范围：{bank.DomainDescription}）。
学生正在针对下面这道题向你追问，请用简洁、通俗、直击考点的方式回答，每次回复尽量控制在 160 字以内。
【当前题目】{q.ChapterLabel} · {q.Type}：{q.Stem}
{(string.IsNullOrEmpty(optsText) ? "" : $"【选项】{optsText}")}
【学生所选】{chosen}
【正确答案】{q.Answer}
【参考解析】{q.Explanation}
""";
    }
}
