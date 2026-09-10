# fx 本地模式接入指南（Ornith-9B + llama-server）

> 让 `fx` CLI 通过本机 llama-server 使用本地 9B 模型（Ornith-1.5-9B / Qwen3.5-9B），
> 不依赖 Vercel AI Gateway 与外网。

## 一、架构总览

```
fx (CLI)
  │  FX_GATEWAY_CHAT_URL=http://127.0.0.1:9921/v1/chat/completions
  ▼
fx_llama_proxy.py  (127.0.0.1:9921, 仅本机回环, 协议适配层)
  │  标准 OpenAI chat completions
  ▼
llama-server  (127.0.0.1:8080, ~/scripts/llama-server.sh 管理)
```

全部流量仅走本机回环，不涉及对外开放端口/防火墙。

## 二、为什么需要适配代理

fx 的 gateway provider 与 llama-server 的协议有多处不兼容，**无法直连**：

| # | 差异点 | fx 发送的格式 | llama-server 要求 | 代理的处理 |
|---|--------|--------------|------------------|-----------|
| 1 | 对话字段 | `{"prompt": [...]}` | `{"messages": [...]}` | 字段改名 |
| 2 | 工具定义 | 扁平 `{"type":"function","name":...}` | 嵌套 `{"type":"function","function":{...}}` | 请求转嵌套 |
| 3 | 内置工具 | 会发 `type:"provider"` 型工具（`gateway.exa_search` / `gateway.perplexity_search` / `gateway.parallel_search`） | 不认识，直接 400 | 过滤掉 |
| 4 | 工具 schema | 全部缺 `parameters` 字段 | 缺失时约束文法失效 → 模型生成空 `<tool_call>` → 500 | 自动补空对象 schema |
| 5 | 工具结果回传 | assistant 带 `{type:"tool-call"}` 部件、tool 角色带 `{type:"tool-result"}` 部件 | 标准 `tool_calls` 数组 + 纯文本 content | 双向消息转换 |
| 6 | 流式协议 | **Vercel AI SDK v5 私有流协议**（`start`/`start-step`/`text-start`/`text-delta`/`tool-call`/`finish-step`/`finish` ...），且总是按 SSE 解析 | 标准 OpenAI chunk 流 | 完整流式转换器 |
| 7 | finishReason | 工具调用后必须是 `"tool-calls"`，否则报 InvalidProviderFinishReason；形状为 `{"unified":...,"raw":...}` | — | 按有无工具调用动态生成 |
| 8 | stream 字段 | 请求里不带 `stream` | 不带则返回非流式 JSON，fx 解析出 0 个事件 | 强制 `stream=true` |

## 三、前置条件

### 1. llama-server 运行中

```bash
~/scripts/llama-server.sh start        # 监听 127.0.0.1:8080
curl http://127.0.0.1:8080/health      # 应返回 {"status":"ok"}
```

- 默认模型：Ornith-1.5-9B Q4_K_M（可用 `llama-server.sh use <9b|ornith>` 切换）
- KV: q4_0:q8_0，ctx 128K~160K（RTX 3080 10GB 显存上限内）

### 2. Python 3（系统自带即可）

代理只用标准库（http.server / http.client / json），无需 pip 安装任何依赖。

### 3. fx 已安装

```bash
command -v fx    # ~/.local/bin/fx
```

### 4. ⚠️ 环境变量陷阱：http(s)_proxy

若 shell 里有 `https_proxy=http://127.0.0.1:7897`（Clash 等）且 Clash 未运行：
- `NO_PROXY` 里 `127.*` 这种通配写法 fx 的 HTTP 客户端**不认**
- 本地请求会被转发给死掉的 7897 → 无限 ConnectionRefused 重试

启动脚本已自动 `unset https_proxy http_proxy all_proxy HTTPS_PROXY HTTP_PROXY ALL_PROXY`，
**务必通过脚本启动 fx**，不要裸跑 `fx`。

## 四、文件清单

本仓库 `local-scripts/` 目录下有两个文件（`start_fx_local.sh` 会自动在同目录找代理脚本，
拷到任何机器都能直接用）：

| 文件 | 作用 |
|------|------|
| `local-scripts/start_fx_local.sh` | 一键启动：检查 llama-server → 幂等拉起代理（以端口监听为准）→ 设置环境变量 → `exec fx` |
| `local-scripts/fx_llama_proxy.py` | 协议适配代理，监听 9921，上游 8080，纯标准库 |

部署到其他机器时：

```bash
cp local-scripts/* ~/scripts/    # 或放任意目录, 保持两个文件同目录即可
```

## 五、使用方法

```bash
# 交互模式
~/scripts/start_fx_local.sh

# 单次问答
~/scripts/start_fx_local.sh ask "只回复两个字: 正常"

# 让它干活（工具调用已验证可用）
~/scripts/start_fx_local.sh ask "运行 ls /tmp 并告诉我里面有几个以 fx 开头的文件"
```

正常启动会看到：

```
[OK] 适配代理已启动 :9921 -> :8080 (日志 /tmp/fx-proxy.log)
[OK] fx 本地模式: model=Ornith-9b
𝒇x v0.0.8 · Run /help for commands
```

> 版本号仅作示例，以本仓库 `src/main.zig` 的 `pub const version` 为准（当前为 `0.0.8`）。

## 六、故障排查

| 症状 | 原因 | 处理 |
|------|------|------|
| `ConnectionRefused` 无限重试 | ① 代理没起来/被回收 ② 环境有死代理变量 ③ 端口不一致 | ① `pkill -9 -f fx_llama_proxy.py` 后重跑启动脚本 ② 用脚本启动（自动 unset）③ 确认脚本 `PROXY_PORT` 与实际一致 |
| `Address already in use` | 旧代理残留占端口 | `pkill -9 -f fx_llama_proxy.py` 后重试 |
| `Loading model · 503` | llama-server 还在加载 | 等待即可，fx 会自动重试 |
| `Failed to parse tools` 500 | 工具格式没经过代理（直连了 9900/8080） | 确认 `FX_GATEWAY_CHAT_URL` 指向 9921 |
| `InvalidProviderFinishReason` | finishReason 形状/取值不对 | 已在代理内处理；出现说明请求绕过了代理 |
| 回答质量差/路径打花 | 温度过高 | 服务端默认 temp 0.1 最稳（llama-server.sh 已配） |

调试日志：

```bash
tail -f /tmp/fx-proxy.log          # 代理与上游交互日志
FX_TRACE=1 FX_TRACE_STDERR=1 fx ask "hi"   # fx 详细 trace
```

## 七、已知限制

- Ornith-1.5-9B 面对 fx 的长 system prompt + 15 个默认广播工具时偶尔生成畸形 tool_call，
  小提示词下工具调用稳定——属模型能力边界，非链路问题
- fx 的内置工具集会随上游演进：`0.0.7` 删除 8 个文件系统工具，`0.0.8` 移除 `memory`
  工具、用只有 3 个 action（`run`/`interact`/`stop`）的 `shell` 取代 `terminal`，
  默认广播的 15 个工具见 `src/builtins/tools.zig` 的 `advertisement_order`；
  代理按 `type:"function"` 通用转换，不需要随工具增删改代码
- fx 的 `provider` 型内置工具（`gateway.exa_search` 等联网搜索）本地不可用，已由代理过滤
- 上下文受显存限制（160K 配置下余量约 1.3GB），超长任务注意 OOM
