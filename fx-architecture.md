# fx 架构分析

## 项目概述

**fx** 是一个用 **Zig 0.16+** 编写的轻量级代码助手（coding agent），专注于研究用途和可嵌入性。

- **语言**: Zig 0.16+
- **二进制大小**: ~7.8 MiB
- **许可**: Apache-2.0
- **特点**: 模型无关、纯原生、无 JavaScript 依赖

---

## 核心架构层次

```
┌──────────────────────────────────────────────────────┐
│                    UI Layer                          │
│  (src/ui/)                                           │
│  - 终端渲染、事件循环、输入处理                       │
│  - 审批界面、全量会话、目录/技能界面                 │
│  - full_transcript_screen.zig                       │
│  - catalog_screen_layout.zig                        │
│  - skills_screen.zig                                │
│  - approval_screen.zig                              │
│  - help/models/resume/settings 已内联化：上游       │
│    inline-core-menus 重构后不再有独立 screen 文件    │
└──────────────────────────────────────────────────────┘
                          ↓
┌──────────────────────────────────────────────────────┐
│                   Runtime Layer                      │
│  (src/core/app/)                                     │
│  ┌────────────────────────────────────────────┐     │
│  │ app_lifecycle.zig          - 生命周期管理   │     │
│  │ app_bootstrap_runtime.zig  - 启动引导       │     │
│  │ app_render_runtime.zig      - 渲染管理      │     │
│  │ app_input_runtime.zig       - 输入处理      │     │
│  │ app_permission_runtime.zig  - 权限处理      │     │
│  │ app_session_runtime.zig     - 会话管理      │     │
│  │ app_agent_runtime.zig       - 智能体核心    │     │
│  │ app_workspace_runtime.zig   - 工作空间管理  │     │
│  │ app_process_runtime.zig     - 进程管理      │     │
│  │ app_notification_runtime.zig - 通知         │     │
│  │ app_upgrade_runtime.zig      - 升级         │     │
│  └────────────────────────────────────────────┘     │
└──────────────────────────────────────────────────────┘
                          ↓
┌──────────────────────────────────────────────────────┐
│                  Core Services                       │
│  (src/core/)                                         │
│  ┌──────────┐  ┌──────────┐  ┌──────────┐          │
│  │ permissions/ │  │ gateway/     │  │ mcp/       │          │
│  │ 权限管理    │  │ 模型网关    │  │ MCP 支持    │          │
│  └──────────┘  └──────────┘  └──────────┘          │
│  ┌──────────┐  ┌──────────┐  ┌──────────┐          │
│  │ tools/    │  │ agent/     │  │ session/    │          │
│  │ 工具执行  │  │ 智能体逻辑  │  │ 会话状态    │          │
│  └──────────┘  └──────────┘  └──────────┘          │
└──────────────────────────────────────────────────────┘
                          ↓
┌──────────────────────────────────────────────────────┐
│                 Built-in Tools                       │
│  (src/builtins/)                                     │
│  - filesystem  - 文件系统操作                         │
│  - shell       - Shell 命令执行                       │
│  - web         - Web 访问与搜索                       │
│  - skills      - 技能加载                           │
│  - subagent    - 子代理管理                           │
│  - memory      - 记忆管理                             │
│  - terminal    - 终端控制                             │
└──────────────────────────────────────────────────────┘
```

---

## 关键模块详解

### 1. 核心运行时 (src/core/app/)

| 模块 | 职责 |
|------|------|
| `app_lifecycle.zig` | 应用生命周期管理 |
| `provider_runtime.zig` | 模型提供者管理 |
| `app_auth_runtime.zig` | 认证管理 |
| `app_session_runtime.zig` | 会话状态管理 |
| `app_workspace_runtime.zig` | 工作空间上下文 |
| `app_entry_runtime.zig` | 入口分发（含 FX_BENCH 路径） |
| `app_runtime_setup.zig` | 运行时组装 |
| `app_callbacks.zig` / `app_commands.zig` | 回调与命令 |
| `app_mcp_runtime.zig` | MCP 运行时挂载 |
| `app_terminal_runtime.zig` | 终端会话管理 |
| `app_terminal_takeover_runtime.zig` | 子终端接管（AlternateScreenOwner） |
| `input_queue_runtime.zig` | 输入队列处理 |
| `prompt_history_runtime.zig` | 提示历史管理 |
| `model_cache_runtime.zig` | 模型缓存 |
| `app_agent_runtime.zig` | 智能体核心逻辑 |
| `app_render_runtime.zig` | 渲染状态管理 |
| `app_notification_runtime.zig` | 通知系统 |
| `app_permission_runtime.zig` | 权限审批流程 |
| `app_input_runtime.zig` | 用户输入处理 |
| `app_bootstrap_runtime.zig` | 启动引导流程 |
| `app_process_runtime.zig` | 进程管理 |
| `app_worker_runtime.zig` | 后台工作 |
| `app_host_config_runtime.zig` | 主机配置 |
| `app_upgrade_runtime.zig` | 升级检查 |

### 2. 权限系统 (src/core/permissions/)

```zig
pub const PermissionMode = enum {
    ask,   // 需要用户确认敏感操作
    auto,  // 自动批准常规操作
    yolo,  // 无限制模式
};

pub const PermissionEngine = struct {
    mode: PermissionMode,
    grants: std.ArrayList(PermissionGrant),
    rules: PermissionRuleSet,
};
```

**权限决策流程**:
1. 检查配置规则 (configured denies)
2. 检查会话级允许规则 (session grants)
3. 执行敏感操作前请求确认 (ask 模式)

### 3. 网关层 (src/gateway/)

| 模块 | 职责 |
|------|------|
| `openai_codex.zig` | OpenAI Codex API 集成 |
| `openai_codex_models.zig` | OpenAI 模型目录 |
| `openai_codex_permission_reviewer.zig` | OpenAI 权限审查 |
| `xai_grok.zig` | xAI Grok API 集成 |
| `xai_grok_models.zig` | xAI 模型目录 |
| `xai_grok_permission_reviewer.zig` | xAI 权限审查 |
| `web_search.zig` | 网络搜索功能 |
| `web_search_types.zig` | 网络搜索类型 |
| `generation_usage.zig` | 生成用量统计 |
| `js_host_model_catalog.zig` | JS 主机模型目录 |
| `js_host_stream_provider.zig` | JS 主机流式提供者 |
| `host_stream_provider.zig` | 主机流式提供者 |
| `responses_protocol.zig` | OpenAI Responses API 协议 |
| `responses_permission_reviewer.zig` | Responses 权限审查 |
| `client.zig` | SSE 流解析与用量统计（`parseSseUsage` 读 finish.usage） |
| `vercel_protocol.zig` | Vercel gateway 协议 (原 gateway_json.zig) |
| `vercel_model_policy.zig` | Vercel 模型策略 |
| `vercel_failure_diagnostics.zig` | Vercel 失败诊断 (原 gateway_failure_diagnostics.zig) |

### 4. MCP 支持 (src/core/mcp/)

Model Context Protocol 完整实现:

```
├── mcp_runtime.zig            # MCP 运行时
├── protocol_negotiation.zig   # 协议协商
├── streamable_http.zig        # HTTP 流式协议
├── legacy_sse.zig             # SSE 协议
├── legacy_http_sse.zig        # HTTP SSE 协议
├── legacy_streamable_http.zig # 旧版流式 HTTP
├── legacy_url_completion.zig  # 旧版 URL 补全
├── stdio_dispatcher.zig       # STDIO 协议
├── tool_subscription.zig      # 工具订阅
├── tool_result.zig            # 工具结果处理
├── mcp_contract.zig           # MCP 契约
├── mcp_auth.zig               # 认证管理
├── mcp_auth_store.zig         # 认证存储
├── mcp_json.zig               # JSON 序列化
├── json_schema.zig            # JSON Schema
├── json_schema_resolver.zig   # JSON Schema 解析
├── json_schema_pattern.zig    # Schema pattern 处理
├── json_schema_unicode_letter.zig # Unicode 字母判定
├── json_number.zig            # JSON 数值解析
├── access_policy.zig          # 访问策略
├── startup_admission.zig      # 启动准入
├── elicitation.zig            # 需求澄清
├── elicitation_interaction.zig # 需求澄清交互
├── feature_cache.zig          # 功能缓存
├── health.zig                 # 健康检查
├── atomic_value.zig           # 原子值
├── controlled_lock.zig        # 受控锁
├── command_provider.zig       # 命令提供者
├── model_catalog.zig          # MCP 模型目录
├── mrtr.zig                   # 模型请求追踪
├── operation_control.zig      # 操作控制
└── features/                  # 协议特性 (tools/prompts/resources/completion/common)
```

### 5. 工具系统 (src/tools/)

```
src/tools/
├── agent/          # 智能体相关工具
├── filesystem/     # 文件系统操作
├── memory/         # 记忆管理
├── shell/          # Shell 命令执行
├── web/            # Web 访问
├── terminal/       # 终端控制
├── skills/         # 技能加载
├── capabilities/   # 能力发现 (natural language capability discovery)
└── session/        # 会话管理
```

### 6. 智能体 (src/core/agent/)

```
src/core/agent/
├── runtime/          # 运行时
│   ├── orchestrator.zig      # 智能体编排
│   ├── assistant_stream.zig  # 助手消息流
│   ├── gateway_step.zig      # gateway 步进
│   ├── tool_admission.zig    # 工具准入
│   ├── tool_batch.zig        # 工具批处理
│   ├── tool_contracts.zig    # 工具契约
│   ├── tool_presentation.zig # 工具呈现
│   ├── finalization.zig      # 会话收尾
│   ├── interruption.zig      # 中断处理
│   ├── lifecycle.zig         # 生命周期
│   ├── parallel_execution.zig # 并行执行
│   ├── prompt_context.zig    # 提示上下文
│   ├── stop_policy.zig       # 停止策略
│   ├── telemetry.zig         # 遥测
│   ├── model_response_recovery.zig # 响应恢复
│   ├── vision_contracts.zig  # 视觉能力接口
│   └── vision_executor.zig   # 视觉执行
├── presentation/     # 呈现层 (ansi/block_parse/block_render/inline_render/payload/text_util)
├── agent_runtime.zig # 智能体运行时
├── assistant_presentation.zig # 助手呈现
├── execution_memory.zig # 执行记忆
├── question_answer.zig / question_prompt.zig # 提问
├── stream_provider.zig # 流提供者
├── tool_preparation.zig # 工具准备
└── worker_runtime.zig # 后台工作
```

### 7. 智能体协议 (src/acp/)

Agent Client Protocol JSON-RPC 2.0 服务器:

```
├── jsonrpc.zig          # JSON-RPC 实现
├── server.zig           # ACP 服务器
├── sessions.zig         # 会话管理
├── types.zig            # 协议类型
├── prompt.zig           # 提示
├── mcp_servers.zig      # MCP 服务器接入
├── prompt_test_controls.zig   # 测试控制
└── session_test_controls.zig  # 会话测试控制
```

### 8. 最近合并 main 的新增/变化子系统

本次合并 `main`（upstream 61 个提交）引入的显著变化:

- **认证/登录** (`src/core/auth/`): `login_flow.zig`、`browser_callback.zig`、`credential_authority.zig`、`oauth_session.zig`、`oauth_transport.zig`、`secret.zig`、`api_key_validator.zig`、`grok_session.zig`、`chatgpt_session.zig`，以及 `provider_catalog.zig`、`credentials.zig`、`oauth.zig`、`js_host_auth.zig`、`chatgpt_oauth.zig`、`grok_oauth.zig`、`auth_transition.zig`、`auth_runtime.zig`；签入 UI 右对齐订阅状态。
- **内联核心菜单** (`inline-core-menus` 重构): `src/ui/` 删除 `help_screen.zig`、`models_screen.zig`、`resume_screen.zig`、`settings_screen.zig`，help/models/resume/settings 全部改为内联菜单/选择器（`AlternateScreenOwner` 的独占类目随之调整）；模型选择也移入内联 picker（`inline-model-workflow`）。
- **终端超时与取消**: 终端超时在 shell 侧截断（`terminal-timeout-shell-cutoff`），取消状态在超时时被保留（`preserve-cancellation-at-timeout`），并覆盖超时后代的清理测试。
- **回答前的工具组收尾** (`finalize-tool-groups-before-answer`): 最终回答流式输出前完成工具组收尾，`src/ui/transcript/tool_group_projection.zig` 相应更新；最终响应流式输出时保留滚动缓冲。
- **工具结果处理**: 恢复被省略的工具结果后缀（`tool-result-handle-suffix`，如 `File written successfully` 摘要）。
- **MCP 诊断**: 移出状态栏热路径（`keep-mcp-diagnostics-off-the-status-hot-path`），并缩减原生 MCP 解析器代码体积（`reduce-native-binary-layout`）。
- **OpenAI Responses API** (`src/gateway/`): `responses_protocol.zig` 与 `responses_permission_reviewer.zig`；`gateway_json.zig` → `vercel_protocol.zig`、`gateway_failure_diagnostics.zig` → `vercel_failure_diagnostics.zig`。
- **能力发现** (`src/tools/capabilities/`): `capability_search.zig` 与 `src/core/shared/lexical_relevance.zig`，支持自然语言能力发现。
- **模型偏好** (`src/core/config/`): `model_preferences.zig`、`prompt_policy.zig`。
- **工作区** (`src/core/workspace/`): `current_branch.zig` 与 `src/core/shared/self_exe.zig`。
- **网关集合** (`src/core/gateway/`): `provider_set.zig`；tooling 层 `gateway_schema.zig` → `model_tool_schema.zig`、`tool_advertisement.zig` → `tool_projection.zig`。
- **macOS 签名公证**: `scripts/sign-and-notarize-macos.sh`，配套 `scripts/tests/test_macos_signing.py`。

---

## 数据流

```
┌─────────┐     ┌──────────────┐     ┌─────────────┐
│ 用户    │────▶│ UI 事件循环   │────▶│ Runtime     │
│ 输入    │     │ (事件分发)    │     │ 分发        │
└─────────┘     └──────────────┘     └──────┬──────┘
                                             │
                                             ▼
┌─────────┐     ┌──────────────┐     ┌─────────────┐
│ 工具    │◀───│ 工具执行      │◀───│ 权限检查     │
│ 执行    │     │ (src/tools/) │     │ (权限系统)   │
└─────────┘     └──────────────┘     └─────────────┘
                                             ▲
                                             │
┌─────────────┐     ┌──────────────┐     ┌────▼─────┐
│ 模型调用    │────▶│ Gateway      │────▶│ Provider │
│ (API/Stream)│◀───│ 网关层        │     │ (OpenAI  │
└─────────────┘     └──────────────┘     │ Grok)    │
                                         └───────────┘

结果返回路径:
Provider → Gateway → 工具执行 → 权限检查 → Runtime → UI → 用户
```

---

## 配置优先级

fx 的配置采用多层优先级机制:

```
1. 环境变量 (最高优先级)
   ├── FX_MODEL
   ├── FX_PERMISSION_MODE
   ├── FX_MAX_AGENT_STEPS
   └── ...

2. ~/.fx/settings.json (workspace 级别)
   └── workspaces["<workspace_path>"]

3. ~/.fx/settings.json (全局配置)
   └── top-level settings

4. workspace/.fx.json (项目默认)
   └── repo-safe defaults

5. 内置默认值 (最低优先级)
```

### 支持的配置项

- `model`: AI 模型选择
- `effort`: 努力程度
- `fast_mode`: 快速模式
- `permission_mode`: 权限模式
- `credential_source`: 凭证来源
- `slash_menu_categories`: 菜单分类
- `statusLine`: 状态栏配置
- `auto_upgrade`: 自动升级
- ...

---

## 测试体系

### Zig 单元测试
```bash
zig build test    # 运行所有单元测试
```

### E2E 测试 (TypeScript + Bun)
```bash
cd tests/e2e && bun test              # 所有 E2E 测试
cd tests/e2e && bun test cli.test.ts  # CLI 测试
cd tests/e2e && bun test acp.test.ts  # ACP 协议测试
cd tests/e2e && bun test tui-*.test.ts # TUI 测试 (需要 tmux)
```

### LLM 评估测试
```bash
cd tests/evals && bun test            # 所有评估测试
cd tests/evals && bun run eval:matrix # 多模型矩阵测试
```

---

## 构建与测试

### 构建
```bash
zig build              # 构建 ReleaseSafe
zig build test         # 运行单元测试
zig build run          # 构建并运行
zig fmt src/           # 格式化代码
```

### 运行
```bash
./zig-out/bin/fx       # 使用构建的二进制
```

---

## 可嵌入性

fx 提供多种嵌入方式:

| 接口 | 用途 |
|------|------|
| `fx acp` | 连接原生智能体到编辑器 |
| `createFxAgent()` | 在 JS 主机中嵌入智能体核心 |
| `createFxTerminal()` | 嵌入交互式终端 |

---

## 支持的平台

- **Linux**: x86_64, ARM64
- **macOS**: Intel (x86_64), Apple Silicon (ARM64)
- **WebAssembly**: 实验性支持

---

## 安全模型

### 权限模式

1. **ask** (默认): 敏感操作需要用户确认
2. **auto**: 常规操作自动批准，敏感操作请求确认
3. **yolo**: 无限制模式 (绕过权限策略)

### 安全边界

- 所有敏感工具行为集成 `permissions.zig`
- 配置规则在会话规则之前评估
- 会话级允许规则可以覆盖配置询问
- 命令级审批匹配精确命令，其他类别可使用模式

---

## 文件组织

```
src/
├── main.zig                      # 组合根 (composition root)
├── builtins/                     # 内置工具
│   ├── commands.zig
│   ├── context.zig
│   ├── gateway.zig / gateway/     # gateway 集成 (含 permission_reviewer.zig)
│   ├── hooks.zig / hooks/
│   ├── mcp.zig
│   ├── modes.zig
│   ├── providers.zig
│   ├── skills.zig
│   ├── browser_workspace_tools.zig
│   └── tools.zig
├── core/                         # 核心服务
│   ├── agent/                    # 智能体
│   ├── app/                      # 运行时
│   ├── auth/                     # 认证
│   ├── background/               # 后台
│   ├── cli/                      # CLI 表面
│   ├── config/                   # 配置
│   ├── execution/                # 执行
│   ├── feedback/                 # 反馈
│   ├── gateway/                  # 模型网关集合
│   ├── github/                   # GitHub 集成
│   ├── hooks/                    # 钩子
│   ├── hosts/                    # 宿主
│   ├── images/                   # 图像
│   ├── input/                    # 输入处理
│   ├── mcp/                      # MCP 支持
│   ├── modes/                    # 模式
│   ├── mods/                     # mods
│   ├── notifications/            # 通知
│   ├── output/                   # 输出契约
│   ├── permissions/              # 权限
│   ├── session/                  # 会话
│   ├── shared/                   # 共享工具
│   ├── shell_command/            # shell 命令
│   ├── skills/                   # 技能
│   ├── slash_commands/           # 斜杠命令
│   ├── subagent/                 # 子代理
│   ├── tasks/                    # 任务
│   ├── terminal/                 # 终端引擎
│   ├── tooling/                  # 工具框架
│   ├── upgrade/                  # 升级
│   └── workspace/                # 工作空间
├── acp/                          # ACP JSON-RPC 服务器
├── gateway/                      # 网关实现 (vercel/codex/grok/responses/client)
├── tools/                        # 工具实现
└── ui/                           # UI 组件 (含 transcript/ 子目录)

tests/
├── e2e/                          # E2E 测试
├── evals/                        # LLM 评估
└── json-schema/                  # JSON Schema 测试
```

---

## 关键设计原则

1. **关注点分离**:
   - `main.zig` 不添加叶子功能逻辑
   - `core/` 拥有契约、运行时、配置、会话、权限、MCP、技能
   - `tools/` 拥有内置工具实现
   - `tooling/` 拥有通用工具契约和分发
   - `ui/` 拥有终端渲染，不拥有产品状态
   - `gateway/` 拥有传输层，不拥有产品状态逻辑

2. **内存管理**:
   - 显式分配器，不使用全局分配器
   - 偏好 `ArenaAllocator` 用于请求范围工作
   - 使用 `defer` 清理

3. **错误处理**:
   - 返回错误而非恐慌
   - 使用 `errdefer` 清理部分状态
   - 偏好特定错误集而非 `anyerror`

4. **Zig 特定模式**:
   - `pub` 表面区域最小化
   - 标识符使用 `snake_case`
   - 类型使用 `PascalCase`
   - 字符串为 `[]const u8`，无隐式空终止

---

## 性能目标

- **启动延迟**: Linux CI 2ms (每条命令)
- **二进制大小**: ~7.8 MiB (ReleaseSafe)
- **内存效率**: 基于 Zig 的零开销抽象

---

*文档生成时间：2025-07-11（合并 upstream main 61 个提交后修订）*
