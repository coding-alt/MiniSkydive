#!/bin/bash
# Build a distributable macOS .dmg installer for MiniSkydive (native Swift app + Applications link).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
ROOT="$(cd "$APP_DIR/.." && pwd)"

ARCH="$(uname -m)"
VOL_NAME="${SKYDIVE_VOL_NAME:-MiniSkydive}"
APP_NAME="${SKYDIVE_APP_NAME:-MiniSkydive.app}"
OUT_DIR="$ROOT/dist"
DMG_NAME="${SKYDIVE_DMG_NAME:-MiniSkydive-macOS-${ARCH}.dmg}"
DMG_PATH="$OUT_DIR/$DMG_NAME"

# bundle.sh 会自动优先使用本机固定证书（如 "Skydive-Agent Dev"），
# 这样本机反复重新打包安装时 macOS 会把它当成同一个应用，不会重复申请权限。
# 如需强制使用指定证书，可通过 SKYDIVE_SIGN_ID 传入；对外分发请使用 Developer ID。
SIGN_ID="${SKYDIVE_SIGN_ID:-}"

echo "==> 步骤 1/4：构建 Release 应用包"
"$SCRIPT_DIR/bundle.sh"

mkdir -p "$OUT_DIR"
STAGE="$(mktemp -d "${TMPDIR:-/tmp}/miniskydive-dmg.XXXXXXXX")"
trap 'rm -rf "$STAGE"' EXIT

DMG_ROOT="$STAGE/dmg"
mkdir -p "$DMG_ROOT"

echo "==> 步骤 2/4：组装 ${APP_NAME}（纯原生 Swift，无 Python 后端）"
DEST_APP="$DMG_ROOT/$APP_NAME"
cp -R "$APP_DIR/build/MiniSkydive.app" "$DEST_APP"

# 清除旧版本可能遗留的 Python 后端目录（防御性校验）
rm -rf "$DEST_APP/Contents/Resources/backend"
if [ -e "$DEST_APP/Contents/Resources/backend" ]; then echo "[错误] 仍存在旧版后端目录" >&2; exit 1; fi

codesign --verify --strict "$DEST_APP"
plutil -lint "$DEST_APP/Contents/Info.plist" >/dev/null

# Standard macOS DMG layout: App + Applications symlink + Quick Start note
ln -s /Applications "$DMG_ROOT/Applications"

cat > "$DMG_ROOT/快速上手.txt" <<'TXT'
MiniSkydive — 你说，我来操作（macOS 14 及以上）
================================================

1. 把「MiniSkydive.app」拖进「Applications（应用程序）」。
2. 从「应用程序」打开 MiniSkydive。
3. 按屏幕提示开启需要的权限：
   - 屏幕录制：看到当前屏幕，才能看懂界面并帮你操作。
   - 辅助功能：帮你点击、输入和滚动页面。
   - 麦克风：听你说话，接收语音指令。
   - 语音识别：把你说的话转成文字。
4. 点击悬浮栏上的钥匙图标（或打开「设置 → 模型设置」），
   填写接口地址、模型名称和密钥。

快捷键：
  Ctrl+Space  暂停 / 恢复语音监听
  Opt+Space   显示 / 隐藏悬浮栏
  Opt+D       开启 / 退出屏幕绘画
  Esc         清除涂鸦 / 停止当前任务
  Esc ×2      立即暂停监听
TXT

if [ -f "$APP_DIR/Resources/AppIcon.icns" ]; then
  cp "$APP_DIR/Resources/AppIcon.icns" "$DMG_ROOT/.VolumeIcon.icns"
  if command -v SetFile >/dev/null 2>&1; then
    SetFile -a C "$DMG_ROOT" || true
  fi
fi

echo "==> 步骤 3/4：生成压缩 DMG 镜像 -> $DMG_PATH"
rm -f "$DMG_PATH"
hdiutil create \
  -volname "$VOL_NAME" \
  -srcfolder "$DMG_ROOT" \
  -ov \
  -format UDZO \
  -imagekey zlib-level=9 \
  "$DMG_PATH"

echo "==> 步骤 4/4：校验磁盘镜像完整性"
hdiutil verify "$DMG_PATH"
SIZE="$(du -h "$DMG_PATH" | awk '{print $1}')"
SHA="$(shasum -a 256 "$DMG_PATH" | awk '{print $1}')"
echo "==> DMG 已生成：${DMG_PATH}（${SIZE}）"
echo "    SHA-256: $SHA"
