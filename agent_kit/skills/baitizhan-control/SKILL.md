---
name: baitizhan-control
description: "Use when reading wrong questions or study stats from 百题斩.app, pushing targeted weak-point practice questions, marking weak/key questions, or syncing TaskSlip tasks with 百题斩 question banks across any workspace."
---

# Baitizhan Control (百题斩题库控制与 TaskSlip 联动)

Control the user's macOS practice app (`/Applications/百题斩.app`, runtime discovery at `~/Library/Application Support/AIExamSlashBlank/runtime.json`, loopback HTTP `127.0.0.1:17322`) and keep it synchronized with `TaskSlip.app`.

## Unified Mapping Convention (TaskSlip ↔ 百题斩)

- **TaskSlip Project** (`projectId`, e.g. `anatomy` / `系统解剖学`) ↔ **百题斩 CourseBank** (`bankId = "ts_<projectId>"`, e.g. `ts_anatomy`)
- **TaskSlip Block** (`block.id`, e.g. `D1-H2`, `shortLabel` + `title`) ↔ **百题斩 Chapter** (`chapterId = "<block.id>"`, `chapterLabel = "<shortLabel> <title>"`)

## Quick Reference (CLI — Preferred)

Global CLI `~/.local/bin/baitizhan` (auto-launches `百题斩.app` if stopped; bypasses proxy automatically):

```bash
# 1. Inspect current state, banks, and wrong/weak questions
baitizhan status
baitizhan banks
baitizhan wrongs --bank ts_anatomy
baitizhan wrongs --bank ts_anatomy --chapter D1-H2
baitizhan questions --bank ts_anatomy --scope wrong -q "肝门"

# 2. Sync with current TaskSlip project & hourly block (creates/focuses matching bank & chapter)
baitizhan sync-taskslip

# 3. Push targeted weak-point questions from stdin (auto-deduplicates by stem; marks isKey=true by default)
baitizhan push-json - --bank ts_anatomy --bank-name "系统解剖学" \
  --chapter D1-H2 --chapter-label "D1·H2 三、内脏前半(1–11)" \
  --tag "薄弱点" --switch <<'EOF'
[
  {
    "type": "单选题",
    "stem": "关于 Calot 三角（胆囊三角）的边界，以下哪项正确？",
    "options": [
      {"key": "A", "text": "肝总管、胆囊管和肝下面"},
      {"key": "B", "text": "胆总管、胆囊管和肝下面"},
      {"key": "C", "text": "肝固有动脉、门静脉和胆总管"},
      {"key": "D", "text": "肝左管、肝右管和肝下面"}
    ],
    "answer": "A",
    "explanation": "胆囊三角由肝总管、胆囊管和肝下面围成，内有胆囊动脉通过。",
    "knowledgePoint": "Calot三角边界"
  }
]
EOF

# 4. Mark existing questions as weak/key and return them to the active practice queue
baitizhan mark-weak --bank ts_anatomy --keyword "齿状线" --tag "易混点"
baitizhan mark-weak --bank ts_anatomy --ids 12,15,19 --tag "考前必刷"

# 5. Fix or delete individual questions (e.g. OCR typos or duplicates)
baitizhan update-question 12 --bank ts_anatomy --answer "A" --explanation "更正解析..." --tag "已订正"
baitizhan delete-questions --bank ts_anatomy --ids 13,14

# 6. Switch UI view / chapter (optionally bring window to front / restore closed window)
baitizhan focus --bank ts_anatomy --chapter D1-H2 --activate
baitizhan focus --bank ts_anatomy --view wrong
```

## Recommended Closed-Loop Study Workflow

1. **Before tutoring or practice**: Run `baitizhan sync-taskslip` (or `taskslip status` + `baitizhan wrongs`) to see what the user is currently studying and which questions they already missed.
2. **After identifying weak points in chat**: Generate 5–15 high-precision questions targeting the exact misconceptions and push them via `baitizhan push-json - --bank ts_<projectId> --chapter <blockId> --chapter-label "<label>" --switch`.
3. **After the user practices**: Run `baitizhan wrongs --bank ts_<projectId> --chapter <blockId>` to inspect remaining wrong answers (`wrongs`, `lastWrongChoice`) and focus follow-up tutoring only on what is still missed.
