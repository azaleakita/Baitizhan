# 百题斩 · Windows 原生 WinUI 3 全科刷题应用

本工程与 macOS 原生 SwiftUI 版本功能 **1:1 完全一致**，采用 **WinUI 3 + Windows App SDK 1.6 + Fluent Design（Windows 11 Mica 材质）** 编写，支持非打包独立 `.exe` 直接运行。

## 功能清单（与 macOS 版完全同步）
- **WinUI 3 原生侧边栏（NavigationView）**：动态全科章节列表、错题本、已掌握、收藏、全册检索、刷题记录、AI 诊断、导入题库、设置，左下角固定科目切换器。
- **百题斩刷题主界面**：右上角「斩杀」（移出后续刷题并收纳至「已掌握」）、收藏、3×2 题型筛选与深/浅/护眼米色主题切换、26px 题干与 18px 独立 Fluent 圆角选项卡片、左右滑动/键盘切题动效、简答题原生多行换行（支持回车 / Shift+回车）、答错自动 AI 即时点拨 + 多轮流式追问对话框。
- **AI 错题诊断 Bento 仪表盘**：内置固定结构·变量可填充的通用全科 Skill 模板（`Assets/ai_diagnosis_skill.md`），实时 SSE 流式渲染 6 宫格 KPI 卡片、原生 Canvas 环形饼状图、章节风险排行、易混概念秒杀卡与 P0/P1/P2 冲刺清单。
- **AI 智能导入全科题库**：支持选择本地 DOCX / TXT / MD / HTML / MHTML / JSON / CSV 或直接粘贴试卷/笔记，AI 两阶段自动识别学科画像（填充模板变量）并结构化抽题。

## 一键编译方式（在 Windows 10/11 上）
1. 安装 [.NET 8 SDK](https://dotnet.microsoft.com/download/dotnet/8.0)（或 Visual Studio 2022 勾选「Windows 应用 SDK C# 模板」）。
2. 双击运行：
   - **`build_full.bat`**：编译完整版（内置 570 道《人工智能导论》题库），输出到 `dist\AI题库百题斩_WinUI3_完整版\AIExamSlash.exe`
   - **`build_blank.bat`**：编译全科空白版（零内置题库，打开显示「请导入题库」），输出到 `dist\百题斩_WinUI3_全科空白版\AIExamSlash.exe`
3. 或者直接推送到 GitHub，内置的 `.github/workflows/build-winui3.yml` 会在云端 Windows 构建机上自动编译打包这两个版本并上传为下载产物（Artifact）。
