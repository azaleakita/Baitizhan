# 版本迭代更新日志（CHANGELOG）

本套件包含两个协同工作的原生 macOS SwiftUI 应用：**百题斩** 与 **TaskSlip**。以下记录各自的版本演进与关键改动。

---

## 一、百题斩（`com.aiexam.review.mac.blank`）

### v4.3（2026-12-14）— OCR 健壮性修复、刷题页热刷新与单题 CRUD
- **修复**：`BankImportView` 的 PDF/图片 OCR 改为 `withTaskCancellationHandler` 透传取消信号，点击“取消”时立即中止后台多页识别，不再空耗 CPU。
- **修复**：图片导入改用 `VNImageRequestHandler(url:)`，自动保留 iPhone/相机照片的 EXIF 旋转方向；PDF 渲染优先使用 `.cropBox`（兜底 `.mediaBox`），提升扫描件有效分辨率。
- **修复**：`ExamStore` 新增 `dataRevision`，`SlashView` 监听并原地同步 `queue`，外部调用 `mark_weak` 或 `update_question` 后当前刷题卡片实时更新标签与内容且不丢题号。
- **修复**：`LocalControlServer` 在 `activate: true` 且主窗口被 `⌘W` 关闭时自动恢复/新建主窗口；监听 `willTerminateNotification` 在 App 退出时清理 `runtime.json`。
- **新增**：单题原地修改（`update_question`）与精准删除（`delete_questions`）本地 API 及对应 `baitizhan` CLI 命令。
- **优化**：`baitizhan sync-taskslip` 支持自动拉起未启动的 `TaskSlip.app`，并优先复用同名已有科目题库避免重复建库；清理主要 macOS 14 `onChange` 废弃警告。

### v4.2（2026-12-14）— Antigravity 本地控制协议与 TaskSlip 数据联动
- **新增**：`LocalControlServer.swift`（原生 `Network.framework`），仅绑定本机 `127.0.0.1:17322`（端口冲突自动递增 17322–17339），写入 `~/Library/Application Support/AIExamSlashBlank/runtime.json`。
- **新增**：本地 REST 接口 `GET /health`、`GET /status`、`GET /banks`、`GET /questions`、`GET /wrongs` 与 `POST /action`（支持 `upsert_bank`、`push_questions`、`mark_weak`、`select_bank`/`navigate`、`set_diagnosis`、`delete_bank`）。
- **新增**：全局 CLI `~/.local/bin/baitizhan`（自动拉起 App、强制禁用代理、支持 `sync-taskslip` 一键同步 TaskSlip 当前项目与小时任务）。
- **新增**：全局 Antigravity Skill `~/.gemini/config/skills/baitizhan-control/SKILL.md`。
- **修复**：构建脚本补回 `-DBLANK_EDITION` 编译宏，确保空白通用版数据目录与原版 `AIExamSlashBlank` 100% 一致。

### v4.1（2026-12-14）— 本地离线 Apple Vision OCR 与 PDF 智能导入修复
- **新增**：接入 macOS 原生 `Vision.framework`（`VNRecognizeTextRequest`，`.accurate` 级别 + `zh-Hans`/`zh-Hant`/`en-US` 自动语言检测），实现零外部依赖、零 API 费用的本地离线 OCR。
- **改进**：PDF 导入升级为**逐页智能混合提取**——单页有效中英文/数字字符 ≥ 25 时直接走 `PDFKit` 文本层，否则自动渲染位图走 Vision OCR 并按自然阅读顺序（上到下、同行左到右）排版；新增加密 PDF 明确提示，并支持直接导入试卷图片/截图（PNG/JPG/HEIC/TIFF）。
- **改进**：文件提取迁移至后台异步线程并增加实时进度条与取消按钮，不再阻塞主线程。
- **改进**：切块大小从 `4200` 字调优为 `2600` 字（兼容超长单行），AI 输出上限提至 `4096` tokens，并增加截断 JSON 数组逐对象抢救逻辑。
- **改进**：重写 `build_mac_swiftui.sh`，移除原硬编码路径，自动检测 SDK 并执行 Ad-hoc 签名校验。

### v4.0（原始基线版本，同学制作）
- 原生 macOS SwiftUI 全科刷题应用（`AIExamSlashBlank`，arm64，macOS 14.0+）。
- 支持多科目题库管理、沉浸式百题斩刷题（触控板滑动切题、动效反馈、极简纠错教练与一对一追问）。
- 支持多格式文本导入（PDF 文本层 / DOCX / TXT / MD / HTML / JSON）与 AI 题目结构化抽取。
- 内置 `ai_diagnosis_skill.md` 5 标签流式协议与可视化错题诊断仪表盘（环形饼图、章节风险排行、易混概念对照卡、P0–P2 冲刺清单）。

---

## 二、TaskSlip（`local.icarus.taskslip`）

### v2.4（当前成品版本）
- 稳定版原生 SwiftUI + AppKit 顶部悬浮小时任务条（`LSUIElement` 菜单栏常驻，macOS 13.0+，arm64）。
- 完整支持多项目管理（`state.json` + `projects/<slug>.json` 热重载）、自定义菜单栏标签、紧凑/展开/迷你三种显示模式、位置预设与自定义坐标、专注倒计时。
- 内置 4 种多 Agent 接入通道：
  1. 全局 CLI（内置于 `TaskSlip.app/Contents/Resources/bin/taskslip`，未启动时自动拉起 App）
  2. 本地回环 HTTP + JSON API（`127.0.0.1:17321`，发现文件 `~/Library/Application Support/TaskSlip/runtime.json`）
  3. 全局 stdio MCP Server（`TaskSlip.app/Contents/Resources/bin/taskslip_mcp.py`，暴露 6 个 MCP 工具）
  4. 本地 JSON 配置文件 1 秒内热重载
- 配套 DMG 打包脚本（`package_dmg.sh`）与多 Agent 接入文档（`AGENT_INTEGRATION.md`）。

### v2.1 – v2.3（历史迭代里程碑）
- 从单工作区复习小纸条演进为全局跨项目悬浮任务条，逐步完善多项目隔离存储、`127.0.0.1:17321` 本地控制接口、CLI/MCP 打包内置、多模式窗口交互与 DMG 分发构建。
