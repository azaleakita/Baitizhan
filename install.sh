#!/usr/bin/env bash
set -euo pipefail

BUNDLE_DIR="$(cd "$(dirname "$0")" && pwd)"
ARCH="$(uname -m)"

echo "=========================================="
echo "  百题斩 (v4.3) × TaskSlip (v2.4) 一键安装"
echo "=========================================="

if [ "$ARCH" != "arm64" ]; then
  echo "[警告] 当前芯片架构为 $ARCH，本套件内置成品仅含 arm64 (Apple Silicon)。"
  echo "       若为 Intel Mac，请进入 source/ 目录自行编译。"
fi

echo "[1/4] 安装成品应用到 /Applications/ ..."
killall AIExamSlashBlank 2>/dev/null || true
killall TaskSlip 2>/dev/null || true
sleep 0.5

rm -rf "/Applications/百题斩.app" "/Applications/TaskSlip.app"
ditto "$BUNDLE_DIR/apps/百题斩.app" "/Applications/百题斩.app"
ditto "$BUNDLE_DIR/apps/TaskSlip.app" "/Applications/TaskSlip.app"

codesign --verify --deep --strict "/Applications/百题斩.app"
codesign --verify --deep --strict "/Applications/TaskSlip.app"
echo "      ✓ 已安装并校验 /Applications/百题斩.app 与 /Applications/TaskSlip.app"

echo "[2/4] 安装全局 CLI 到 ~/.local/bin/ ..."
mkdir -p "$HOME/.local/bin"
cp "$BUNDLE_DIR/agent_kit/bin/baitizhan" "$HOME/.local/bin/baitizhan"
chmod +x "$HOME/.local/bin/baitizhan"

ln -sf "/Applications/TaskSlip.app/Contents/Resources/bin/taskslip" "$HOME/.local/bin/taskslip"
ln -sf "/Applications/TaskSlip.app/Contents/Resources/bin/taskslip_mcp.py" "$HOME/.local/bin/taskslip-mcp"
echo "      ✓ 已安装 ~/.local/bin/baitizhan、taskslip、taskslip-mcp"

echo "[3/4] 安装 Antigravity 全局 Skills 到 ~/.gemini/config/skills/ ..."
mkdir -p "$HOME/.gemini/config/skills/baitizhan-control" "$HOME/.gemini/config/skills/taskslip-control"
cp "$BUNDLE_DIR/agent_kit/skills/baitizhan-control/SKILL.md" "$HOME/.gemini/config/skills/baitizhan-control/SKILL.md"
cp "$BUNDLE_DIR/agent_kit/skills/taskslip-control/SKILL.md" "$HOME/.gemini/config/skills/taskslip-control/SKILL.md"
echo "      ✓ 已安装 baitizhan-control 与 taskslip-control"

echo "[4/4] 检查 PATH 环境 ..."
if [[ ":$PATH:" != *":$HOME/.local/bin:"* ]]; then
  echo "      [提示] ~/.local/bin 当前不在 PATH 中，建议执行："
  echo "      echo 'export PATH=\"\$HOME/.local/bin:\$PATH\"' >> ~/.zshrc && source ~/.zshrc"
else
  echo "      ✓ ~/.local/bin 已在 PATH 中"
fi

echo ""
echo "安装完成！可执行以下命令验证双 App 联动："
echo "  ~/.local/bin/taskslip status"
echo "  ~/.local/bin/baitizhan status"
echo "  ~/.local/bin/baitizhan sync-taskslip"
echo ""
echo "（提示：若首次双击打开提示无法验证开发者，请在 /Applications 中右键应用 → 打开）"
