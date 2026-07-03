#!/usr/bin/env bash
#
# EasyEDA Bridge 一键启动脚本
#
# 用法:
#   ./scripts/start-bridge.sh          # 启动（默认）
#   ./scripts/start-bridge.sh status   # 查看状态
#   ./scripts/start-bridge.sh stop     # 停止
#   ./scripts/start-bridge.sh restart  # 重启
#
# 也可通过 npm:
#   npm start
#   npm run bridge:status
#   npm run bridge:stop

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
PID_FILE="$PROJECT_DIR/.bridge-server.pid"
LOG_FILE="$PROJECT_DIR/.bridge-server.log"
BRIDGE_SCRIPT="$PROJECT_DIR/scripts/bridge-server.mjs"

PORT_START=49620
PORT_END=49629
SERVICE_ID="easyeda-bridge"

info()  { printf '▶ %s\n' "$*"; }
ok()    { printf '✅ %s\n' "$*"; }
warn()  { printf '⚠️  %s\n' "$*" >&2; }
fail()  { printf '❌ %s\n' "$*" >&2; exit 1; }

require_cmd() {
  command -v "$1" >/dev/null 2>&1 || fail "未找到命令: $1，请先安装后再试。"
}

find_bridge_port() {
  local port resp
  for port in $(seq "$PORT_START" "$PORT_END"); do
    resp="$(curl -s --max-time 1 "http://127.0.0.1:${port}/health" 2>/dev/null || true)"
    if echo "$resp" | grep -q "\"service\":\"${SERVICE_ID}\""; then
      echo "$port"
      return 0
    fi
  done
  return 1
}

print_health() {
  local port="$1"
  local health
  health="$(curl -s --max-time 2 "http://127.0.0.1:${port}/health" 2>/dev/null || true)"
  if [ -z "$health" ]; then
    warn "无法读取健康状态 (端口 $port)"
    return 1
  fi

  ok "Bridge 运行中: http://localhost:${port}"
  echo "$health" | sed 's/^/   /'

  if echo "$health" | grep -q '"edaConnected":true'; then
    ok "嘉立创EDA 已连接"
  else
    warn "嘉立创EDA 尚未连接"
    echo "   请在嘉立创EDA 中安装并启用 run-api-gateway 扩展:"
    echo "   https://ext.lceda.cn/item/oshwhub/run-api-gateway"
  fi
}

ensure_node() {
  require_cmd node
  require_cmd curl
  if ! node -e "process.exit(0)" >/dev/null 2>&1; then
    fail "Node.js 不可用，请安装 Node.js 18+。"
  fi
}

ensure_deps() {
  if [ ! -d "$PROJECT_DIR/node_modules/ws" ]; then
    info "首次运行，正在安装依赖..."
    require_cmd npm
    (cd "$PROJECT_DIR" && npm install)
  fi
}

is_bridge_process() {
  local pid="$1"
  ps -p "$pid" -o args= 2>/dev/null | grep -q "bridge-server.mjs"
}

cleanup_stale_pid() {
  if [ ! -f "$PID_FILE" ]; then
    return 0
  fi

  local pid
  pid="$(cat "$PID_FILE" 2>/dev/null || true)"
  if [ -z "$pid" ]; then
    rm -f "$PID_FILE"
    return 0
  fi

  if ! kill -0 "$pid" 2>/dev/null; then
    rm -f "$PID_FILE"
    return 0
  fi

  if ! is_bridge_process "$pid"; then
    rm -f "$PID_FILE"
  fi
}

cmd_status() {
  ensure_node
  local port
  if port="$(find_bridge_port)"; then
    print_health "$port"
    return 0
  fi

  warn "Bridge 未运行"
  if [ -f "$LOG_FILE" ]; then
    echo "   最近日志: $LOG_FILE"
    tail -n 5 "$LOG_FILE" 2>/dev/null | sed 's/^/   /' || true
  fi
  return 1
}

cmd_stop() {
  cleanup_stale_pid

  local port pid
  if port="$(find_bridge_port)"; then
    if [ -f "$PID_FILE" ]; then
      pid="$(cat "$PID_FILE")"
      if kill -0 "$pid" 2>/dev/null && is_bridge_process "$pid"; then
        info "正在停止 Bridge (PID $pid, 端口 $port)..."
        kill "$pid" 2>/dev/null || true

        local i
        for i in $(seq 1 20); do
          if ! find_bridge_port >/dev/null 2>&1; then
            rm -f "$PID_FILE"
            ok "Bridge 已停止"
            return 0
          fi
          sleep 0.2
        done

        warn "进程未在预期时间内退出，发送 SIGKILL..."
        kill -9 "$pid" 2>/dev/null || true
        rm -f "$PID_FILE"
        ok "Bridge 已强制停止"
        return 0
      fi
    fi

    warn "检测到 Bridge 在端口 $port 运行，但无有效 PID 记录。"
    warn "请手动结束占用该端口的进程，或执行: lsof -ti :$port | xargs kill"
    return 1
  fi

  ok "Bridge 未在运行"
  rm -f "$PID_FILE"
}

cmd_start() {
  ensure_node
  ensure_deps
  cleanup_stale_pid

  local port
  if port="$(find_bridge_port)"; then
    ok "Bridge 已在运行，无需重复启动"
    print_health "$port"
    return 0
  fi

  info "正在后台启动 Bridge 服务器..."
  nohup node "$BRIDGE_SCRIPT" >>"$LOG_FILE" 2>&1 &
  echo $! >"$PID_FILE"

  local i
  for i in $(seq 1 30); do
    if port="$(find_bridge_port)"; then
      ok "Bridge 启动成功"
      print_health "$port"
      echo "   日志文件: $LOG_FILE"
      echo "   停止服务: ./scripts/start-bridge.sh stop"
      return 0
    fi
    sleep 0.2
  done

  rm -f "$PID_FILE"
  fail "Bridge 启动超时，请查看日志: $LOG_FILE"
}

cmd_restart() {
  cmd_stop || true
  sleep 0.5
  cmd_start
}

main() {
  local action="${1:-start}"
  case "$action" in
    start)   cmd_start ;;
    stop)    cmd_stop ;;
    status)  cmd_status ;;
    restart) cmd_restart ;;
    -h|--help|help)
      cat <<EOF
EasyEDA Bridge 一键启动脚本

用法:
  $0 [start|stop|status|restart]

命令:
  start    安装依赖（如需）并后台启动 Bridge（默认）
  stop     停止 Bridge
  status   查看运行状态与 EDA 连接情况
  restart  重启 Bridge

示例:
  ./scripts/start-bridge.sh
  npm start
EOF
      ;;
    *)
      fail "未知命令: $action（可用: start | stop | status | restart）"
      ;;
  esac
}

main "$@"
