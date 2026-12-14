# TaskSlip 2.1（跨项目桌面悬浮小纸条）多 Agent 接入指南

`TaskSlip.app` 已升级为全局跨项目应用（安装位置 `/Applications/TaskSlip.app`，数据目录 `~/Library/Application Support/TaskSlip/`），内置 **4 种接入通道**，所有工作区与所有 AI Agent（Antigravity、GPT / Codex、Hermes、Claude 等）均可共用同一个顶部小纸条。

---

## 通道 1：全局 CLI 工具（推荐给所有具备终端工具的 Agent）

命令路径：`/Users/icarus/.local/bin/taskslip`（内置于 `TaskSlip.app/Contents/Resources/bin/taskslip`，未启动时自动拉起 `/Applications/TaskSlip.app`）。

```bash
# 查看当前状态（含 activeProject、当前步骤、倒计时、坐标）
taskslip status

# 跨项目管理（不同项目各有独立 JSON 清单，互不覆盖）
taskslip projects
taskslip project use thesis --name "毕业论文" --menu-label "论文"
taskslip project use anatomy                        # 切回系统解剖学
taskslip project delete demo-proj

# 一键向任意项目推送小时任务（若项目不存在会自动创建并切换）
taskslip push "完成接口联调" -p backend-api --project-name "后端联调" -s "写单元测试" -s "跑验收" -m 45 -l "NOW"

# 当前项目内日常操作
taskslip list                                       # 列出当前项目的全部时段块
taskslip update --title "新标题" --step "新子步骤"
taskslip done                                       # 勾选完成当前子步骤
taskslip select D1-H2 / next / prev
taskslip timer 45 / reset
taskslip mode compact                               # compact | expanded | mini
taskslip move top-center                            # top-center | top-left | top-right | --x X --y Y
taskslip show / hide / reload
```

---

## 通道 2：本地回环 HTTP + JSON API（`127.0.0.1:17321`）

应用启动后仅监听本机回环地址 `127.0.0.1:17321`（可通过环境变量 `TASKSLIP_PORT` 覆盖），发现文件位于 `~/Library/Application Support/TaskSlip/runtime.json`。（终端若开了 HTTP 代理，用 `curl --noproxy 127.0.0.1` 直连回环。）

- `GET http://127.0.0.1:17321/health` → 健康检查（含 `version: "2.1"`、`activeProject`）
- `GET http://127.0.0.1:17321/status` → 返回完整实时状态 JSON
- `GET http://127.0.0.1:17321/projects` → 返回所有注册项目与当前激活项目
- `GET http://127.0.0.1:17321/blocks` → 返回当前项目全量任务块
- `POST http://127.0.0.1:17321/action`（`Content-Type: application/json`）：
  - `{"action": "select_project", "project": "thesis", "name": "毕业论文", "menuBarLabel": "论文", "tasksFile": "可选自定义路径"}`
  - `{"action": "delete_project", "project": "demo-proj"}`
  - `{"action": "push", "project": "可选slug", "id": "可选", "label": "NOW", "title": "必填", "steps": ["步骤1", "步骤2"], "minutes": 60}`
  - `{"action": "update", "title": "可选", "stepText": "可选"}`
  - `{"action": "complete_step"}` / `{"action": "toggle_step", "stepId": "..."}`
  - `{"action": "select_block", "id": "..."}` / `{"action": "next_block"}` / `{"action": "prev_block"}`
  - `{"action": "timer", "minutes": 45}` / `{"action": "reset_timer"}`
  - `{"action": "mode", "mode": "compact" | "expanded" | "mini"}`
  - `{"action": "move", "preset": "top-center" | "top-left" | "top-right"}` 或 `{"action": "move", "x": 400, "y": 880}`
  - `{"action": "show"}` / `{"action": "hide"}` / `{"action": "reload"}`

---

## 通道 3：全局 stdio MCP Server（适用于 Codex / Claude / GPT / Hermes 等）

可执行路径：`/Users/icarus/.local/bin/taskslip-mcp`（指向 `TaskSlip.app/Contents/Resources/bin/taskslip_mcp.py`）。

### JSON 配置片段（适用于 Claude / Antigravity / Hermes 等）
```json
{
  "mcpServers": {
    "taskslip": {
      "command": "/Users/icarus/.local/bin/taskslip-mcp"
    }
  }
}
```

### TOML 配置片段（适用于 `~/.codex/config.toml`）
```toml
[mcp_servers.taskslip]
command = "/Users/icarus/.local/bin/taskslip-mcp"
```

暴露 6 个工具：`taskslip_status`、`taskslip_projects`、`taskslip_push_task`、`taskslip_update_current`、`taskslip_complete_step`、`taskslip_control`。

---

## 通道 4：多项目配置热重载

项目注册表位于 `~/Library/Application Support/TaskSlip/state.json`，新项目默认任务文件位于 `~/Library/Application Support/TaskSlip/projects/<slug>.json`（也可关联任意外部 JSON 路径，如原解剖工作区的 `hourly_tasks.json`）。保存后 **1 秒内自动生效**。
