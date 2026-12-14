---
name: taskslip-control
description: "Use when reading, updating, pushing hourly tasks, switching projects, toggling steps, starting countdown timers, or moving the macOS floating task slip across any workspace (复习小纸条 / 顶部小纸条 / TaskSlip / 小时任务提示条)."
---

# TaskSlip Control (跨项目悬浮小纸条控制)

Control the user's global macOS top-of-screen floating task slip (`/Applications/TaskSlip.app`, data under `~/Library/Application Support/TaskSlip/`). Never recreate or replace the app; use the global CLI, loopback HTTP API, stdio MCP server, or project JSON files.

## Quick Reference (CLI — Preferred)

Global CLI `~/.local/bin/taskslip` (auto-launches `TaskSlip.app` if stopped):

```bash
# Inspect live state & registered projects
taskslip status
taskslip projects
taskslip list

# Switch or create a project for the current workspace (keeps other projects intact)
taskslip project use my-proj --name "我的项目" --menu-label "项目"
taskslip project use anatomy                 # switch back to anatomy review

# Push a new task onto any project (-p auto-creates if new) and start focus countdown
taskslip push "完成接口联调" -p my-proj -s "写单测" -s "跑验收" -m 45 -l "NOW"

# Update / complete / navigate within the active project
taskslip update --title "新标题" --step "新子步骤"
taskslip done
taskslip select H1 / next / prev
taskslip timer 45 / reset
taskslip mode compact                        # compact | expanded | mini
taskslip move top-center                     # top-center | top-left | top-right | --x X --y Y
taskslip show / hide / reload
```

## Alternative Channels

- **Loopback HTTP API** (`http://127.0.0.1:17321`, strict localhost; discovery file `~/Library/Application Support/TaskSlip/runtime.json`; pass `--noproxy 127.0.0.1` if using `curl`):
  - `GET /health`, `GET /status`, `GET /projects`, `GET /blocks`
  - `POST /action` with JSON body e.g. `{"action": "select_project", "project": "my-proj"}` or `{"action": "push", "project": "my-proj", "title": "...", "minutes": 45}`
- **Stdio MCP Server**: `~/.local/bin/taskslip-mcp`
- **Direct Hot-Reload**: Edit `~/Library/Application Support/TaskSlip/state.json` or the active project's JSON file (auto-reloads within 1s).
