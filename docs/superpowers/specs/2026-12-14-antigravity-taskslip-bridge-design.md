# 百题斩 × Antigravity × TaskSlip 数据联动设计文档

## 1. 背景与目标（Intent & Why）

用户日常学习由 Antigravity 深度辅助，同时使用 `TaskSlip.app` 管理每小时学习任务、使用 `百题斩.app` 刷题巩固。
本次改造的核心目标是打通 **Antigravity ↔ 百题斩 ↔ TaskSlip** 的数据闭环：
- Antigravity 可以把已知的薄弱点直接转化为定向题目或重点/重刷标记，实时推送到 `百题斩.app`。
- Antigravity 可以随时读取用户在 `百题斩.app` 的刷题记录、错题本、薄弱知识点与掌握进度，用于针对性辅导和复盘。
- `TaskSlip` 的任务与 `百题斩` 的题库/章节建立统一映射，由 Antigravity 统一调控两者的进度与内容。

## 2. 目标、非目标与底线

### Goals
1. **实时双向数据联动（Antigravity ↔ 百题斩）**：
   - 读取：状态总览、全部题库、章节统计、题目检索、错题本（含 `attempts` / `wrongs` / `lastWrongChoice`）、收藏/已掌握列表、AI 诊断报告。
   - 写入：创建/更新科目题库、向指定题库与章节批量推送题目（自动去重，支持标注 `isKey` / `tag` / `knowledgePoint`）、标记/取消重点与重刷（`mark_weak` / `unmark_mastered`）、写入或更新 AI 诊断报告。
   - 联动切换：按科目/章节/错题本切换百题斩当前视图，便于推送后立刻开刷。
2. **TaskSlip ↔ 百题斩 统一映射与联动**：
   - **映射规则**：`TaskSlip Project`（如 `anatomy` / 系统解剖学）↔ `百题斩 CourseBank`（`id = "ts_<projectId>"`）；`TaskSlip Block`（如 `D1-H2` / 三、内脏前半）↔ 该题库下的对应章节（`chapterId = "<blockId>"`，`chapterLabel = "<shortLabel> <title>"`）。
   - 这样既满足“每项任务在百题斩都有对应题库/专属刷题入口”，又保留了按科目汇总错题本和 AI 诊断仪表盘的能力。
   - 提供 `sync-taskslip` 一键联动指令：读取 TaskSlip 当前活跃的 Project 和 Block，自动切换百题斩到对应题库与章节（若尚未建库则自动建好空库或提示）。
3. **跨工作区全局可用**：
   - 通过全局 CLI（`~/.local/bin/baitizhan`）与全局 Skill（`~/.gemini/config/skills/baitizhan-control/SKILL.md`），让 Antigravity 在任意学习对话里都能统一调控 `TaskSlip` 与 `百题斩`。

### Non-Goals
- 不改动 `TaskSlip.app` 本体二进制（直接复用其现成的 `127.0.0.1:17321` HTTP API 与 `taskslip` CLI）。
- 不引入第三方 Swift 依赖（仅使用 macOS 原生 `Network.framework`）。
- 不暴露公网端口，不改变用户现有题库存储格式与 `UserDefaults` Key。

### Anti-Goals
- 绝不绕过运行中的 `ExamStore` 直接覆盖磁盘文件导致数据丢失。
- 绝不影响用户手动在百题斩里刷题、导入 PDF/MD 或使用内置 AI 诊断的原有体验。

## 3. 备选方案对比（Approaches）

| 方案 | 做法 | 权衡 | 结论 |
|---|---|---|---|
| **方案 A（选定）**：App 内置本地 HTTP 服务 + 全局 CLI + 全局 Skill | 在 `百题斩.app` 内嵌 `NWListener`（仅绑定 `127.0.0.1:17322`），直接读写 `@MainActor ExamStore`，配套 `~/.local/bin/baitizhan` CLI 与全局 Skill | 内存与磁盘强一致、实时刷新无覆盖冲突、与 `TaskSlip` 架构完全统一；需新增约 250 行 Swift 代码并重编安装 | **采用** |
| **方案 B**：外部脚本直接读写 JSON / `UserDefaults` | 不改 App，外部 Python 脚本直接改本地文件 | App 运行中不监听文件变化，用户答题后会用内存旧状态覆盖外部写入，存在数据丢失风险 | 放弃 |

## 4. 技术设计要点

### 4.1 百题斩本地控制服务（`LocalControlServer.swift`）
- **绑定地址**：严格 `127.0.0.1`，默认端口 `17322`（若冲突自动递增尝试），并在 `~/Library/Application Support/AIExamSlash/runtime.json` 写入 `{ "port": 17322, "pid": ..., "version": "4.2", "startedAt": ... }`。
- **核心端点**：
  - `GET /health`：存活检查。
  - `GET /status`：当前活跃题库、章节列表、当前视图、统计摘要（总题数/错题数/已掌握/收藏/累计作答）。
  - `GET /banks`：所有题库元数据与统计。
  - `GET /questions?bankId=&chapterId=&scope=all|wrong|mastered|favorites|key&q=&limit=`：按条件查询题目（附带 `studyRecord`：作答次数、错次、最近错选）。
  - `GET /wrongs?bankId=&chapterId=`：快捷导出错题与薄弱点汇总（供 Antigravity 精准辅导）。
  - `POST /action`：统一写入与控制入口，支持以下 `action`：
    - `upsert_bank`：创建或更新科目题库（支持绑定 `taskslipProjectId` / `id = "ts_<projectId>"`）。
    - `push_questions`：向指定题库（及可选 `chapterId` / `chapterLabel`）批量推题，自动按题干去重，支持 `isKey` / `tag` 标记薄弱点；可选 `switchTo: true` 立即切到该章节。
    - `mark_weak`：把指定题目或关键词匹配的题目标记为重点（`isKey = true` / `tag`）并移出 `mastered`，使其重新进入待刷队列与错题本。
    - `select_bank` / `navigate`：切换科目题库或侧边栏视图（`all` / `chapter` / `wrong` / `mastered` / `favorites` / `aiDiagnosis`）。
    - `set_diagnosis`：允许 Antigravity 将深度跨源诊断报告直接写入百题斩的诊断缓存。
- **UI 联动钩子**：在 `ExamStore` 中增加 `@Published var externalNavigationRequest: SidebarDestination?`，`RootSplitView` 通过 `.onChange` 响应外部切页请求，实现实时跳转。

### 4.2 全局 CLI（`~/.local/bin/baitizhan`）
- Python 3 单文件可执行脚本（与 `taskslip` 同目录）：
  - 读取 `runtime.json` 定位本机端口；若 `百题斩.app` 未运行，自动 `open -g -a /Applications/百题斩.app` 拉起并等待 `/health` 就绪（最多 5 秒）。
  - 所有本地 HTTP 请求强制禁用系统代理（等价于 `--noproxy 127.0.0.1`）。
  - 常用命令：`status`、`banks`、`wrongs`、`questions`、`push-json`、`mark-weak`、`focus`、`sync-taskslip`。
  - `sync-taskslip`：直接查询 `TaskSlip`（`127.0.0.1:17321/status`），获取当前活跃的 `activeProject` + `activeBlock`，自动在百题斩中对齐 `ts_<projectId>` 题库并切到对应 `blockId` 章节。

### 4.3 全局 Antigravity Skill（`~/.gemini/config/skills/baitizhan-control/SKILL.md`）
- 规范 Antigravity 在跨工作区辅导学习时的标准联动流程：
  1. 刷题前：读 `taskslip status` + `baitizhan wrongs` 掌握当前任务与薄弱点。
  2. 讲完薄弱点后：用 `baitizhan push-json` 按当前 TaskSlip 任务对应的 `bankId` / `chapterId` 推送针对性练习题，并同步聚焦。
  3. 刷完复盘：读 `baitizhan wrongs` 复盘仍做错的题，并在 `taskslip` 中更新步骤完成状态或安排下一轮巩固任务。

## 5. 验证标准
1. `百题斩.app`（v4.2）编译通过、Ad-hoc 签名通过、Vision OCR 与原有功能不受影响。
2. `baitizhan status` 能自动拉起或连接运行中的 `百题斩.app` 并返回 JSON。
3. 端到端测试：`baitizhan sync-taskslip` 能读取当前 `TaskSlip` 的 `系统解剖学 / D1-H2` 任务，在百题斩创建/对齐对应题库，推入测试题后通过 `baitizhan wrongs` / `questions` 准确读回，且百题斩界面实时刷新。
