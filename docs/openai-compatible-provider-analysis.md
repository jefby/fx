# fx 接入 OpenAI-compatible 上游（DeepSeek 等）可行性分析

> 背景：本地 `fx` 通过 `local-scripts/fx_llama_proxy.py` 适配代理才能连 llama-server（llama-server 只输出标准 OpenAI chat completions，而 fx 默认走 Vercel AI Gateway 的私有协议）。
> 问题：这套代理能否用来接其它 OpenAI-compatible 的 API（例如 DeepSeek）？以及在 fx(Zig) 里直接加一个原生 OpenAI chat-completions provider 的改动量有多大？

---

## 一、fx 原生 provider 现状

fx 一共只有 **3 个原生 provider**（`src/core/config/model_provider.zig` 的 `ProviderId` 枚举：`gateway` / `codex` / `grok`），**没有一个 speak 标准 OpenAI chat-completions**。

| provider | 端点 | 协议 |
|---|---|---|
| `gateway`（默认） | `https://ai-gateway.vercel.sh/v3/ai/language-model` | **Vercel AI SDK v5 私有协议**：请求 `{"prompt":[...]，扁平 tools，toolChoice:{type:...}}`；响应为 AI SDK 流事件（`start-step`/`text-delta`/`tool-call`/`finish`...） |
| `codex` | `https://chatgpt.com/backend-api/codex/responses` | **OpenAI Responses API**（`/v1/responses`），由 `responses_protocol.zig` 构造/解析 |
| `grok` | `https://cli-chat-proxy.grok.com/v1/responses` | **OpenAI Responses API**，复用 `responses_protocol.zig` |

provider 的注册结构见 `src/core/gateway/provider_set.zig`（`Set` 只有 `gateway`/`codex`/`grok` 三个字段）、`src/builtins/providers.zig`（native bundle）、`src/acp/server.zig` 的 `streamProviderFor`。

provider 选择：通过配置文件里 `"provider"` 字段（`model_provider.parse`），对应各 provider 的模型/凭据来源（`codex_model`/`grok_model`、`AI_GATEWAY_API_KEY` 等）。

---

## 二、DeepSeek 是 OpenAI-compatible，为什么还是需要代理

DeepSeek 只暴露 **OpenAI chat-completions**：

```
POST https://api.deepseek.com/v1/chat/completions
请求: {"model","messages":[...],"tools":[...嵌套...],"tool_choice":...,"stream":true}
响应: SSE 流, /choices[].delta 的 OpenAI chunk (content / tool_calls / finish_reason / usage)
```

它**不支持**：

- **Responses API**（`/v1/responses`）⟹ `codex`/`grok` 直连不了；
- **Vercel AI SDK v5 私有协议**（`prompt` 字段、扁平 tools、AI SDK 流事件）⟹ `gateway` 直连也不行。

所以 `fx_llama_proxy.py`（它做的正是「Vercel AI SDK v5 协议 ↔ OpenAI chat-completions」双向转换）正好能接 DeepSeek。**要去掉代理，只能在 Zig 里新增一个原生 OpenAI chat-completions provider（见下），或等 DeepSeek 支持 Responses API（目前不支持）。**

---

## 三、用代理接 DeepSeek（推荐，改动最小）

只需要 3 处改动：

1. **代理支持 HTTPS**：现在用 `http.client.HTTPConnection`（明文），DeepSeek 是 `https://api.deepseek.com`，需改用 `HTTPSConnection`。
2. **上游 host/port 可配置**：现在硬编码 `UPSTREAM_HOST="127.0.0.1"` / 8080（启动脚本写死 `python3 fx_llama_proxy.py 8080 9921`）。
3. **fx 侧配置**：
   ```bash
   export AI_GATEWAY_API_KEY="sk-你的-deepseek-key"
   export FX_MODEL="deepseek-chat"
   export FX_GATEWAY_CHAT_URL="http://127.0.0.1:9921/v1/chat/completions"
   ```

DeepSeek 注意事项：

- **模型选择**：`deepseek-chat` 支持 function calling（能用工具）；`deepseek-reasoner` **不支持**工具调用。
- **用量统计**：DeepSeek 返回 `prompt_tokens`/`completion_tokens`，对应代理里 `usage.get("prompt_tokens",0)` 的映射；配合已修的 `usage` 字段可正常显示。
- 代理里两个硬编码调试路径 `/tmp/last_payload.json`、`/tmp/raw_upstream.txt` 在 Linux/WSL 下没问题，纯 Windows 需处理。

> 备注：fx 一直读 `finish.usage.{inputTokens,outputTokens}.total`（`src/gateway/client.zig` `parseSseUsage`），合并前后都是如此；之前代理发的是 `totalUsage` 导致用量统计为空，已修复为 `usage`。

---

## 四、Zig 原生 OpenAI chat-completions provider 评估

### 结论

| 维度 | 评估 |
|---|---|
| 工作量 | 中等偏大：≈ **1500~2500 LOC 核心代码** + 跨约 10 个文件的接线改动 + 一批测试 |
| 耗时 | 单个开发者含测试/调优：**2~4 天**；最小可用可压到 1~2 天，风险较高 |
| 正确性风险 | 集中在消息/工具映射、chunk 流聚合、provider 选择链路 3 处 |

### 要新增 / 改动的文件

**1. 核心协议模块（新增，~400-600 LOC）** `src/gateway/chat_completions_protocol.zig`
- 请求写器：`RequestData` → OpenAI `{"model","messages":[...],"tools":[...嵌套...],"tool_choice":...,"stream":true}`（等价于代理 `do_POST` 逻辑，含消息/工具/`tool_choice`/图片映射）。
- SSE reducer：把 OpenAI chunk（`choices[].delta` 的 `content`/`tool_calls`/`reasoning_content`/`finish_reason` + `usage`）组装成 fx 期望的 content/tool/reasoning 回调（等价于代理 `ChatToAISDK` 反向）。参考 `responses_protocol.zig`（2793 行）的 `Reducer` 骨架。
- billing：`usage.prompt_tokens/completion_tokens` → fx `ProviderBilling`。

**2. Provider 封装（新增，~250-400 LOC）** `src/gateway/openai_completions.zig`
- `agent_stream_provider` / `buildRequest` / `streamCompletion` / 模型校验 / 各种上限常量 / 可配置 endpoint。参考 `openai_codex.zig`（921 行）。

**3. 模型目录（新增，~150-250 LOC）** `openai_completions_models.zig`（参考 `openai_codex_models.zig`，378 行）
**4. 权限审查（新增，~60-90 LOC）** `openai_completions_permission_reviewer.zig`（参考 `openai_codex_permission_reviewer.zig`，84 行）

**5. 接线 / 配置（改 ~200-350 LOC，跨 ~10 文件）**
- `model_provider.zig`：`ProviderId` 加 `.openai`、`parse`、`authorizesCredential`
- `provider_set.zig`：`Set` 加字段、`select()`、`deferredUsageProviders()`
- `builtins/providers.zig`、`auth/provider_catalog.zig`：注册 bundle + presentation/auth_strategy
- `config_runtime.zig` / `settings_store.zig`：加 `openai_model`/`openai_base_url`/provider 选择（复用 `codex_model`/`grok_model` 模式）
- `main.zig` / `wasm_core_main.zig` / `napi_core_main.zig`：import 导出

**6. 测试（~300-500 LOC）**：协议单测（核心）、provider set/配置单测、ACP/gateway fixture——**很多现有测试硬编码「只有 gateway/codex/grok 三个 provider」**，加一个会连锁更新。

### 真正难的 3 点（不是行数，是正确性）

1. **消息/工具映射**：`tool_calls` ↔ assistant `tool_calls`+`tool_call_id`、扁平 `tools` → 嵌套 `tools`、image parts → `image_url`、`tool_choice` 语义。代理已验证逻辑，但移植到 Zig 要对齐 fx 内建 `ChatMessage`/`ToolCall` 结构。
2. **chunk 流聚合**：OpenAI 的 `tool_calls` 是**按 `index` 分散的 `arguments` 增量**，要正确聚合并触发 fx 的「`on_tool_start` → `on_tool_input` → 完成」回调时序。
3. **provider 选择链路**：config → settings UI → session → ACP `streamProviderFor` → orchestrator，贯穿长，容易漏改。

### 参考文件规模

| 文件 | 行数 |
|---|---|
| `src/gateway/responses_protocol.zig`（协议参考） | 2793 |
| `src/gateway/openai_codex.zig`（wrapper 参考） | 921 |
| `src/gateway/openai_codex_models.zig` | 378 |
| `src/gateway/openai_codex_permission_reviewer.zig` | 84 |
| `src/core/gateway/provider_set.zig` | 165 |
| `src/builtins/providers.zig` | 29 |
| `src/core/config/model_provider.zig` | 50 |

`src/gateway/client.zig`（8336 行）与 `src/acp/server.zig`（2993 行）是最大的接线点，
新增 provider 时这两处的 SSE 解析与 `streamProviderFor` 分支需要一并复核。

---

## 五、对比与建议

| 路线 | 成本 | 适用场景 |
|---|---|---|
| **改代理（推荐）** | ~30 行（HTTPS + 可配置上游 host/token），30 分钟 | 连 DeepSeek 等少量 OpenAI-compatible 端点，零长期维护 |
| **Zig 原生 provider** | 数天 + 长期维护，要跟随 fx 上游迭代 | 要去掉 Python 依赖 / 要支持大量 OpenAI-compatible 端点 / 深度接入 fx 认证·用量·权限体系 |

**建议**：沿用代理。除非有「发布不依赖 Python 的版本」或「支持一堆不同厂商 OpenAI-compatible 端点」的长期需求，否则为单个 DeepSeek 写原生 provider 性价比很低。

若确定走 Zig 原生路线，可先只做第 1、2 步的最小可用「协议 + wrapper」（不接模型目录/权限/配置面），跑通 DeepSeek 直连作为 PoC。

---

*分析时间：基于 `dev` 分支（已合并 upstream `main`，版本 `0.0.6` → `0.0.8`，共 984 个上游提交）的代码状态；2026-08-27 复核——`ProviderId` 枚举仍为 `gateway`/`codex`/`grok` 三个、`provider_set.Set` 仍为 165 行、`parseSseUsage`（`src/gateway/client.zig`）仍读 `finish.usage.{inputTokens,outputTokens}.total`、`streamProviderFor`（`src/acp/server.zig`）仍是唯一 provider 选择入口，各参考文件行数已按当前代码更新。*
