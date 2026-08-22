#!/usr/bin/env bash
# 启动 fx 本地模式: 通过适配代理连接 llama-server (Ornith-9B)。
# 用法: ~/scripts/start_fx_local.sh [fx 参数...]   例如: ~/scripts/start_fx_local.sh ask "hi"
# 代理作用:
#   1. fx gateway 发 {"prompt":[...]}, llama-server 要 {"messages":[...]} → 字段改名
#   2. fx 的 tools 是扁平格式 {type,function-name...}, llama-server 要嵌套
#      {type:function,function:{...}} → 请求转嵌套、响应转回扁平
set -euo pipefail

# 工作目录被删时回退 HOME (uv_cwd 防护)
if ! /usr/bin/pwd >/dev/null 2>&1; then
    cd "$HOME"
fi

# 代理脚本默认与本启动脚本同目录; 也可用 FX_PROXY_SCRIPT 覆盖
PROXY_SCRIPT="${FX_PROXY_SCRIPT:-$(dirname "$(readlink -f "$0")")/fx_llama_proxy.py}"
PROXY_LOG="/tmp/fx-proxy.log"
PROXY_PORT=9921

# llama-server 必须在跑
if ! curl -sf http://127.0.0.1:8080/health >/dev/null 2>&1; then
    echo "[ERROR] llama-server 未运行, 先执行: ~/scripts/llama-server.sh start" >&2
    exit 1
fi

# 拉起适配代理 (幂等): 以端口监听为准, 不信进程列表
if ! ss -ltn 2>/dev/null | grep -q ":$PROXY_PORT "; then
    pkill -9 -f fx_llama_proxy.py 2>/dev/null || true   # 清僵死残留
    sleep 1
    nohup setsid python3 "$PROXY_SCRIPT" 8080 $PROXY_PORT > "$PROXY_LOG" 2>&1 < /dev/null &
    for _ in $(seq 1 20); do
        ss -ltn 2>/dev/null | grep -q ":$PROXY_PORT " && break
        sleep 0.5
    done
    ss -ltn 2>/dev/null | grep -q ":$PROXY_PORT " \
        && echo "[OK] 适配代理已启动 :$PROXY_PORT -> :8080 (日志 $PROXY_LOG)" \
        || { echo "[ERROR] 代理启动失败:"; tail -5 "$PROXY_LOG"; exit 1; }
fi

export FX_GATEWAY_CHAT_URL="http://127.0.0.1:$PROXY_PORT/v1/chat/completions"
export FX_MODEL="Ornith-9b"
export AI_GATEWAY_API_KEY="sk-none"   # 本地服务不校验, 但 fx 需要非空

# 关键: 清掉环境里的 http(s)_proxy。NO_PROXY 的 "127.*" 通配写法 fx 不认,
# 会把本地请求发给 7897 的 Clash (若未运行则 ConnectionRefused 无限重试)。
unset https_proxy http_proxy all_proxy HTTPS_PROXY HTTP_PROXY ALL_PROXY

echo "[OK] fx 本地模式: model=$FX_MODEL"
exec fx "$@"
