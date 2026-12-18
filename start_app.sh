#!/bin/bash
# Launch / manage MiniSkydive (native Swift app, no Python runtime or local backend server).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
APP="$ROOT/app/build/MiniSkydive.app"

ensure_built() {
  if [ ! -d "$APP" ]; then
    echo "[..] 未找到已构建的应用，正在构建 MiniSkydive.app..."
    "$ROOT/app/scripts/bundle.sh"
  fi
}

MODE="${1:-app}"
case "$MODE" in
  app)
    ensure_built
    pkill -x MiniSkydive 2>/dev/null || true
    sleep 0.3
    echo "[OK] 正在启动 MiniSkydive.app（内置 Swift 原生引擎）..."
    open "$APP"
    ;;
  build)
    "$ROOT/app/scripts/bundle.sh"
    ;;
  stop)
    pkill -x MiniSkydive 2>/dev/null || true
    echo "[OK] 已停止 MiniSkydive.app。"
    ;;
  doctor)
    ensure_built
    echo "[检查] 应用路径：$APP"
    if codesign --verify --strict "$APP" 2>/dev/null; then
      echo "[OK] 代码签名校验通过"
    else
      echo "[警告] 代码签名校验未通过（可运行 ./app/scripts/bundle.sh 重新构建）"
    fi
    if plutil -lint "$APP/Contents/Info.plist" >/dev/null 2>&1; then
      echo "[OK] Info.plist 格式正确"
    else
      echo "[警告] Info.plist 格式异常"
    fi
    if [ -d "$APP/Contents/Resources/backend" ]; then
      echo "[警告] 发现旧版 Python 后端目录，请重新构建应用"
    else
      echo "[OK] 无 Python 后端依赖（纯原生 Swift 引擎）"
    fi
    if pgrep -x MiniSkydive >/dev/null 2>&1; then
      echo "[OK] MiniSkydive 正在运行"
    else
      echo "[信息] MiniSkydive 当前未运行"
    fi
    ;;
  *)
    echo "用法：$0 [app|build|stop|doctor]"
    exit 2
    ;;
esac
