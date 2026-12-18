#!/bin/bash
# One-command builder/installer for MiniSkydive (native Swift macOS app, macOS 14+)
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
cd "$ROOT"

echo "============================================================"
echo "  MiniSkydive 安装程序（纯原生 Swift，无 Python 依赖）"
echo "  项目目录：$ROOT"
echo "============================================================"

# 1. Check macOS Swift toolchain
if ! command -v swift >/dev/null 2>&1; then
  echo "[错误] 未找到 Swift / Xcode Command Line Tools。" >&2
  echo "       请运行：xcode-select --install" >&2
  exit 1
fi
echo "[OK] Swift: $(swift --version | head -n 1)"

# 2. Build native macOS app (in-process Swift runtime, no backend server)
echo "[..] 正在构建原生 macOS 应用（Release）..."
chmod +x "$ROOT/app/scripts/bundle.sh" "$ROOT/start_app.sh" "$ROOT/app/scripts/package_dmg.sh"
"$ROOT/app/scripts/bundle.sh"

echo ""
echo "============================================================"
echo "  安装完成！"
echo "============================================================"
echo "后续步骤："
echo "  1. 启动 MiniSkydive："
echo "       ./start_app.sh"
echo "     或直接打开 app/build/MiniSkydive.app"
echo "  2. 在应用内「设置 -> 模型设置」或悬浮栏钥匙面板中配置视觉推理模型的"
echo "     API 地址、模型与密钥（保存在本机 UserDefaults 与 macOS 钥匙串）。"
echo "  3. 首次启动时请按系统提示授予：屏幕录制、辅助功能、麦克风与语音识别权限"
echo "     （也可在「系统设置 -> 隐私与安全性」中开启）。"
echo "============================================================"
