#!/usr/bin/env bash
# 启动 fx 本地模式 (两种方式二选一):
#   A) 原生直连 (推荐): 使用自编译 fx (>= feature/llama-compat-provider 分支),
#      内置 OpenAI 兼容提供者, 直连 llama-server:8080, 无需 Python 代理。
#      需要设置 FX_PROVIDER=llama (或 ~/.fx/settings.json 写 {"provider":"llama"})。
#   B) 官方二进制 + Python 适配代理: 老版本 fx 用, 见 local-scripts/fx_llama_proxy.py。
#
# 用法: ~/scripts/start_fx_local.sh [fx 参数...]
set -euo pipefail

# 工作目录被删时回退 HOME (uv_cwd 防护)
if ! /usr/bin/pwd >/dev/null 2>&1; then
    cd "$HOME"
fi

NATIVE_FX="$HOME/fx-build/zig-out/bin/fx"
PROXY_SCRIPT="$HOME/scripts/fx_llama_proxy.py"
PROXY_LOG="/tmp/fx-proxy.log"
PROXY_PORT=9921

# llama-server 必须在跑
if ! curl -sf http://127.0.0.1:8080/health >/dev/null 2>&1; then
    echo "[ERROR] llama-server 未运行 (端口 8080), 先执行: ~/scripts/llama-server.sh start" >&2
    exit 1
fi

export AI_GATEWAY_API_KEY="sk-none"   # 本地服务不校验, 但 fx 需要非空
export FX_MODEL="${FX_MODEL:-qwen3.5-9b}"

# 清掉环境里的 http(s)_proxy。NO_PROXY 的 "127.*" 通配写法 fx 不认,
# 会把本地请求发给 7897 的 Clash (若未运行则 ConnectionRefused 无限重试)。
unset https_proxy http_proxy all_proxy HTTPS_PROXY HTTP_PROXY ALL_PROXY

# 启动适配代理 (原生模式也需要: fx 的辅助请求仍发 gateway prompt 格式)
if ! ss -ltn 2>/dev/null | grep -q ":$PROXY_PORT "; then
    pkill -9 -f fx_llama_proxy.py 2>/dev/null || true
    sleep 1
    nohup setsid python3 "$PROXY_SCRIPT" 8080 $PROXY_PORT > "$PROXY_LOG" 2>&1 < /dev/null &
    for _ in $(seq 1 20); do
        ss -ltn 2>/dev/null | grep -q ":$PROXY_PORT " && break
        sleep 0.5
    done
fi
ss -ltn 2>/dev/null | grep -q ":$PROXY_PORT " \
    && echo "[OK] 适配代理 :$PROXY_PORT -> :8080" \
    || { echo "[ERROR] 代理启动失败:"; tail -5 "$PROXY_LOG"; exit 1; }

if [ -x "$NATIVE_FX" ]; then
    # 方式 A: 原生二进制 + 代理
    export FX_GATEWAY_CHAT_URL="http://127.0.0.1:$PROXY_PORT/v1/chat/completions"
    echo "[OK] fx 原生模式: $NATIVE_FX -> 代理:$PROXY_PORT -> :8080"
    exec "$NATIVE_FX" "$@"
fi

# 方式 B: 官方 fx + Python 代理
FX_BIN="$(command -v fx || true)"
[ -n "$FX_BIN" ] || { echo "[ERROR] 未找到 fx"; exit 1; }
if ! ss -ltn 2>/dev/null | grep -q ":$PROXY_PORT "; then
    pkill -9 -f fx_llama_proxy.py 2>/dev/null || true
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

echo "[OK] fx 代理模式: model=$FX_MODEL"
exec "$FX_BIN" "$@"
