<div align="center">
  <img src="macos/AppIcon_1024.png" width="112" height="112" alt="百题斩 App Icon" />
  <h1>百题斩（Baitizhan）</h1>
  <p><strong>极简克制、纯原生跨端、AI 驱动的全科刷题与错题诊断学习套件</strong></p>
  <p>
    <img src="https://img.shields.io/badge/macOS-SwiftUI%20%2B%20HIG-007AFF?style=flat-square&logo=apple" alt="macOS SwiftUI" />
    <img src="https://img.shields.io/badge/iPadOS-17%2B%20Native%20IPA-5856D6?style=flat-square&logo=ipad" alt="iPadOS SwiftUI" />
    <img src="https://img.shields.io/badge/Windows-WinUI%203%20%2B%20Fluent-0078D4?style=flat-square&logo=windows11" alt="Windows WinUI 3" />
    <img src="https://img.shields.io/badge/OCR-Apple%20Vision%20Offline-34C759?style=flat-square" alt="Apple Vision OCR" />
    <img src="https://img.shields.io/badge/License-MIT-F59E0B?style=flat-square" alt="MIT License" />
  </p>
</div>

---

## 项目简介

**百题斩（Baitizhan）** 是一款专为高校复习与全科备考打造的**零 WebView、纯原生**智能刷题应用，现已原生覆盖 **macOS（SwiftUI + Apple HIG）**、**iPadOS 17+（SwiftUI 触控/相册 OCR + 触觉反馈）** 与 **Windows（WinUI 3 + Fluent Design / Mica）** 三端，并配套菜单栏悬浮专注任务条 **TaskSlip** 与 **AI Agent 本地联动协议**。

你只需导入任意学科的试卷、PDF、Word、图片截图或复习笔记，内置 AI 即可自动提取结构化题库、生成该学科专属的系统提示词变量，并在刷题过程中提供**实时错题点拨、多轮追问、原生 LaTeX 公式渲染**以及**流式可视化 Bento 错题诊断仪表盘**。

---

## 界面预览

### 1. 百题斩刷题主界面（深色模式 · 原生 LaTeX 公式 · AI 教练点拨与多轮追问）
![百题斩刷题主界面](docs/screenshots/01_slash_dark.png)

### 2. AI 错题诊断 Bento 可视化仪表盘（深色模式 · 护眼米色纸张主题）
<table>
  <tr>
    <td><img src="docs/screenshots/02_dashboard_dark.png" alt="AI 诊断仪表盘 - 深色模式" /></td>
    <td><img src="docs/screenshots/03_dashboard_beige.png" alt="AI 诊断仪表盘 - 护眼米色模式" /></td>
  </tr>
  <tr>
    <td align="center"><sub>深色模式 · 6 宫格 KPI + 错因环形饼图 + 章节风险排行 + 易混卡 + 冲刺清单</sub></td>
    <td align="center"><sub>护眼米色纸张模式 · 低刺眼度长时间复盘体验</sub></td>
  </tr>
</table>

### 3. 全科 AI 智能导入题库（Apple Vision 离线 OCR + 结构化 Skill 变量自动生成）
![AI 智能导入题库](docs/screenshots/04_import_light.png)

---

## 核心特性

### 1. 纯原生低疲劳刷题体验（百题斩模式）
- **安静克制的界面规范**：macOS 端严格遵循 Apple HIG（San Francisco 排版 + `NavigationSplitView`），Windows 端遵循 Fluent Design（Windows 11 Mica 材质 + `NavigationView`）。
- **四档外观主题**：支持 **跟随系统 / 深色 / 浅色 / 护眼米色纸张** 实时切换，长时间刷题不刺眼。
- **丝滑交互与动效**：支持触控板双指左右滑、鼠标拖拽与 `←` / `→` 切题；答对粒子与连斩动效、答错晃动提示、可调答对自动切题停留时间（`0.5s – 5.0s`）。
- **一键「斩杀」与「已掌握」**：右上角点击「斩杀」即可将彻底掌握的题目移出后续刷题队列并收纳至「已掌握」栏，支持随时恢复；答题后自动展示 **本题累计已答与答错次数**。
- **全题型支持**：单选、多选、判断、填空、简答（简答题支持原生多行编辑与 `回车` / `Shift+回车` 换行）。

### 2. 原生离线 LaTeX 数学公式渲染
- 内置纯 SwiftUI 递归 LaTeX 解析与 2D 排版引擎（`MathTextView.swift`），**零 WebView、零网络依赖、毫秒级渲染**。
- 支持行内 `$...$` / `\(...\)`、块级 `$$...$$` / `\[...\]` 及常见裸 LaTeX 命令，完整渲染上下分式 `\frac`、根号 `\sqrt`、嵌套上下标、求和/积分上下限、矩阵/分段函数与希腊字母，覆盖题干、选项、解析、AI 追问与全册检索。

### 3. 全科 AI 智能导入 + 本地离线 Vision OCR
- **多格式一键导入**：支持 **PDF（逐页智能文本层 + Apple Vision 离线 OCR 混合提取）、试卷图片/截图（PNG/JPG/HEIC/TIFF，保留 EXIF 方向）、DOCX、RTF、HTML/MHTML、TXT、MD、CSV、JSON**，或直接粘贴文本/笔记。
- **固定结构 · 变量化 Skill 模板**：导入任意新学科时，AI 自动生成学科画像并填充至不可变结构的 Skill 模板变量（`{{SUBJECT_NAME}}`、`{{SUBJECT_SCOPE}}`、`{{REVIEW_FOCUS}}`、`{{ERROR_TAXONOMY}}`、`{{CHAPTER_LIST}}`），保证全科均能稳定驱动可视化仪表盘。
- **左下角多科目切换器**：按科目完全独立持久化题库、章节、错题本、已掌握、收藏夹与诊断报告。

### 4. AI 主动伴学与 Bento 可视化诊断仪表盘
- **答错即时点拨 + 多轮流式追问**：兼容所有 OpenAI 格式接口（支持直接填 Base URL 自动补全 `/chat/completions`，内置 DeepSeek / 通义千问 / Kimi / 硅基流动 / OpenAI 预设），答题后可在解析区一键追问或自由多轮对话。
- **流式 Bento 仪表盘**：遵循 `ai_diagnosis_skill.md` 5 标签流式协议（SSE），实时渲染 **6 宫格 KPI 水印卡片、错因环形饼状图（Donut Chart）、各章节风险排行、易混概念秒杀卡、P0/P1/P2 考前冲刺清单**。

### 5. LocalControlServer + TaskSlip 双端 AI Agent 联动
- **本地控制协议**：`百题斩` 监听 `127.0.0.1:17322`（`LocalControlServer.swift`），提供 REST 接口与 `baitizhan` CLI，支持外部 AI Agent 读写题库、推题、标记薄弱点、单题 CRUD 与刷题页热刷新。
- **TaskSlip 联动**：配套原生 macOS 顶部悬浮小时任务条 `TaskSlip`（`127.0.0.1:17321`，内置 CLI 与 MCP Server），支持 `baitizhan sync-taskslip` 一键同步复习计划与题库章节。

---

## 仓库目录结构

```text
.
├── macos/                  # macOS / iPadOS 共享纯原生 SwiftUI v4.3 源码（含 Vision OCR、MathTextView、LocalControlServer）
├── ipados/                 # iPadOS 17+ XcodeGen 工程配置、Info.plist 与 1024px 全出血 AppIcon 资源
├── windows/                # Windows 原生 WinUI 3（.NET 8 + Windows App SDK 1.6）完整源码与一键构建脚本
├── taskslip/               # TaskSlip v2.4 菜单栏悬浮专注任务条源码（含 CLI 与 stdio MCP Server）
├── agent_kit/              # baitizhan CLI、Antigravity Skills 与工作区记忆模板
├── docs/                   # 架构设计与联动协议文档
├── .github/workflows/      # GitHub Actions 三平台自动构建流水线（macOS arm64 + iPadOS arm64 IPA + Windows x64）
├── CHANGELOG.md            # 版本演进记录
├── install.sh              # macOS 一键安装与验签脚本
└── LICENSE                 # MIT 开源协议
```

---

## 快速构建指南

### macOS（Apple Silicon, macOS 14.0+）
需要安装 Apple Command Line Tools（`xcode-select --install`）：
```bash
# 编译百题斩 v4.3（生成 macos/../百题斩.app）
bash macos/build_mac_swiftui.sh

# 编译配套 TaskSlip v2.4（生成 taskslip/TaskSlip.app）
bash taskslip/build.sh
```

### iPadOS（iPadOS 17.0+, Apple Silicon / arm64）
可直接在 [Releases](https://github.com/azaleakita/Baitizhan/releases) 下载云端构建好的未签名 `Baitizhan_iPadOS_arm64.ipa`，通过 **AltStore / SideStore / Sideloadly / TrollStore** 直接安装到 iPad（兼容 iPhone）；或在装有完整 Xcode 的 Mac 上本地生成工程编译真机：
```bash
cd ipados
brew install xcodegen
xcodegen generate
open Baitizhan.xcodeproj
```

### Windows（Windows 10/11, .NET 8 SDK）
在 Windows 上安装 [.NET 8 SDK](https://dotnet.microsoft.com/download/dotnet/8.0) 后进入 `windows/` 目录：
```bat
:: 编译独立免安装全科空白版（输出到 windows\dist\百题斩_WinUI3_全科空白版\AIExamSlash.exe）
build_blank.bat
```
> 也可以直接查看本仓库的 **GitHub Actions** 自动构建产物，下载免编译的 macOS 与 Windows 版本。

---

## 开源协议

本项目基于 [MIT License](LICENSE) 开源，欢迎 Fork、二次开发与提交 PR。
