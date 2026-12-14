#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_DIR="$ROOT_DIR/TaskSlip.app"
DIST_DIR="$ROOT_DIR/dist"
OUT_DMG="$DIST_DIR/TaskSlip-2.4-arm64.dmg"
STAGE_DIR="$DIST_DIR/.stage_dmg"

if [ ! -d "$APP_DIR" ]; then
  echo "TaskSlip.app not found, running build.sh first..."
  "$ROOT_DIR/build.sh"
fi

rm -rf "$STAGE_DIR" "$OUT_DMG"
mkdir -p "$STAGE_DIR" "$DIST_DIR"

cp -R "$APP_DIR" "$STAGE_DIR/TaskSlip.app"
ln -s /Applications "$STAGE_DIR/Applications"

cat > "$STAGE_DIR/使用与接入说明.txt" << 'EOF'
TaskSlip 2.4（跨项目桌面悬浮小纸条 · 支持纯手动 & AI 接入）
==============================================================

1. 安装方法
   将 TaskSlip.app 拖入右侧 Applications 文件夹即可。

2. 另一台 Mac 首次打开遇到“Apple 无法验证”弹窗怎么办？（只需放行一次）
   - 方法 A（点鼠标）：先点弹窗「完成」→ 打开「系统设置 → 隐私与安全性」拉到最下面 → 点「仍要打开」并输密码。
   - 方法 B（终端一行命令）：
       xattr -cr /Applications/TaskSlip.app && open /Applications/TaskSlip.app

3. 纯手动使用（无需任何 AI）
   - 双击打开 TaskSlip.app，小纸条会出现在屏幕顶部居中（全屏看 PDF/网页时也可见）。
   - 点左侧时间胶囊（如 H1 · ▶ 60分钟）：一键开始 / 暂停 / 继续倒计时。
   - 点右侧 ▾ 展开清单 → 点「+ 新建」或「编辑」（也可点右上角菜单栏 → 新建/手动录入任务）：
     可手动填写目标标题、短标签、按时间间隔（25/45/60/90分钟或自定义）或按起止时刻（HH:mm–HH:mm，支持跨午夜如 23:30–00:30）、以及多行子步骤（回车换行，⌘↩ 保存）。
   - 按住小纸条任意位置拖动可自由改位置；点 × 隐藏（按住 Option 点 × 彻底退出）。

4. 给 AI Agents 接入（Antigravity / GPT Codex / Hermes / Claude）
   打开 TaskSlip.app 后，点右上角菜单栏 ->「安装/更新 CLI 命令 (~/.local/bin/taskslip)」。
   - CLI：~/.local/bin/taskslip（支持 taskslip projects / project use / push -p <project>）
   - stdio MCP Server：~/.local/bin/taskslip-mcp
   - 本地回环 HTTP API：http://127.0.0.1:17321
   - 多项目数据目录：~/Library/Application Support/TaskSlip/
EOF

hdiutil create \
  -volname "TaskSlip" \
  -srcfolder "$STAGE_DIR" \
  -ov \
  -format UDZO \
  "$OUT_DMG"

hdiutil verify "$OUT_DMG"
rm -rf "$STAGE_DIR"
ls -lh "$OUT_DMG"
