# 百题斩 × Antigravity × TaskSlip 协议联动实现计划

**Goal:** 为 `百题斩.app` 增加本机 `127.0.0.1` HTTP 控制服务，配套全局 CLI `~/.local/bin/baitizhan` 与全局 Skill `~/.gemini/config/skills/baitizhan-control/SKILL.md`，实现 Antigravity 双向读写题库/错题/薄弱点，并与 `TaskSlip.app` 建立统一任务映射。

**Architecture:** 在 `百题斩.app` 中新增基于原生 `Network.framework` (`NWListener`) 的 `LocalControlServer.swift` 直接读写 `@MainActor ExamStore`，在 `~/Library/Application Support/AIExamSlashBlank/runtime.json` 公布端口与 PID；全局 Python CLI 通过 `127.0.0.1`（禁用代理）调用该服务并支持与 `TaskSlip` (`127.0.0.1:17321`) 联动。

**Tech Stack:** Swift 6 / SwiftUI / AppKit / Network.framework / Vision / PDFKit + Python 3 CLI + Antigravity Skill

**Spec:** `docs/superpowers/specs/2026-12-14-antigravity-taskslip-bridge-design.md`

---

### Task 1: 扩展 `ExamStore` 与 `RootSplitView` 联动接口
- 修改 `mac-swiftui/Models.swift`：
  - 将 `appSupportDir`、`loadQuestionsForBank(_:)`、`bankQuestionsURL(_:)` 调整为内部可见（`internal`），便于同模块服务访问。
  - 增加 `@Published var externalNavigationRequest: SidebarDestination? = nil` 与 `@Published var currentNavigation: SidebarDestination = .slashAll`。
  - 新增 `upsertBank(_:switchToIt:)`、`markQuestionsWeak(bankId:questionIds:keyword:tag:unmarkMastered:)`、`loadStudyState(forBankId:)`、`setExternalDiagnosisReport(bankId:report:markUnread:)` 等原子操作方法，保证内存与磁盘/UserDefaults 强一致。
- 修改 `mac-swiftui/AIExamApp.swift`：
  - 启动 `LocalControlServer.shared.start(store: store)`。
  - 在 `RootSplitView` 监听 `store.externalNavigationRequest` 自动切换侧边栏视图，并同步 `store.currentNavigation`。

### Task 2: 实现原生本地控制服务 `LocalControlServer.swift`
- 新建 `mac-swiftui/LocalControlServer.swift`：
  - 使用 `NWListener` 严格监听 `127.0.0.1:17322`（冲突时自动探测 17322–17339），写入 `runtime.json`。
  - 完整解析 HTTP/1.1 请求头 + `Content-Length` 请求体（支持大批量 JSON 推题分包接收）。
  - 实现 `GET /health`、`GET /status`、`GET /banks`、`GET /questions`、`GET /wrongs`、`POST /action`。

### Task 3: 更新构建脚本并编译安装 v4.2
- 修改 `mac-swiftui/build_mac_swiftui.sh`：
  - 加入 `-DBLANK_EDITION`（与原版目录 `AIExamSlashBlank` 100% 一致）、`-framework Network`、编译 `LocalControlServer.swift`，版本号升至 `4.2`。
  - 编译、Ad-hoc 签名并安装到 `/Applications/百题斩.app`。

### Task 4: 创建全局 CLI `~/.local/bin/baitizhan` 与全局 Skill
- 创建 `~/.local/bin/baitizhan`（chmod +x）：
  - 自动发现 `runtime.json`、App 未运行时自动 `open -g -a /Applications/百题斩.app` 并等待 `/health` 就绪、强制禁用代理。
  - 支持 `status`、`banks`、`wrongs`、`questions`、`upsert-bank`、`push-json`、`mark-weak`、`focus`、`set-diagnosis`、`sync-taskslip`。
- 创建 `~/.gemini/config/skills/baitizhan-control/SKILL.md`：
  - 定义 Antigravity 跨工作区联动 `TaskSlip` 与 `百题斩` 的标准命令与辅导闭环工作流。

### Task 5: 端到端实测验证
- 拉起 `/Applications/百题斩.app`，测试 `baitizhan status`、`baitizhan sync-taskslip`、推送测试题、查询 `baitizhan wrongs` / `baitizhan questions`、标记重点、以及清理测试数据，确保全部通过。
