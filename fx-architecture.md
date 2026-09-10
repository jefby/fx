# fx 架构分析

## 项目概述

**fx** 是一个用 **Zig 0.16+** 编写的轻量级代码助手（coding agent），专注于研究用途和可嵌入性。

- **语言**: Zig 0.16+
- **二进制大小**: 7.8 MiB（PGSO 生产上限 7.800 MiB）
- **许可**: Apache-2.0
- **特点**: 模型无关、纯原生、无 JavaScript 运行时依赖（libfx 无运行时依赖）

---

## 核心架构层次

```
┌──────────────────────────────────────────────────────┐
│                    UI Layer                          │
│  (src/ui/)                                           │
│  - 终端渲染引擎、事件循环、输入处理                   │
│  - shell_runtime.zig      - AlternateScreenOwner      │
│  - render_engine/         - 帧构建/布局/差分/滚动     │
│  - transcript/            - 会话转录与全量视图        │
│  - footer/                - 内联菜单与选择器呈现      │
│  - full_transcript_screen.zig / approval_screen.zig   │
│  - help/models/resume/settings/mcp/skills 均已内联化：│
│    不再有独立 screen 文件，统一走 catalog_menu 独占类 │
└──────────────────────────────────────────────────────┘
                          ↓
┌──────────────────────────────────────────────────────┐
│                   Runtime Layer                      │
│  (src/core/app/)                                     │
│  ┌────────────────────────────────────────────┐     │
│  │ app_lifecycle.zig           - 生命周期管理  │     │
│  │ app_runtime_setup.zig       - 运行时组装    │     │
│  │ app_bootstrap_runtime.zig   - 启动引导      │     │
│  │ app_render_runtime.zig      - 渲染管理      │     │
│  │ app_input_runtime.zig       - 输入处理      │     │
│  │ app_permission_runtime.zig  - 权限处理      │     │
│  │ app_session_runtime.zig     - 会话管理      │     │
│  │ app_agent_runtime.zig       - 智能体核心    │     │
│  │ app_workspace_runtime.zig   - 工作空间管理  │     │
│  │ input_*_runtime.zig         - 输入子域拆分  │     │
│  │   (approval/completion/history/interrupt/   │     │
│  │    submit/paste/question/selection/...)     │     │
│  └────────────────────────────────────────────┘     │
└──────────────────────────────────────────────────────┘
                          ↓
┌──────────────────────────────────────────────────────┐
│                  Core Services                       │
│  (src/core/)                                         │
│  ┌────────────┐  ┌────────────┐  ┌────────────┐     │
│  │ permissions│  │ gateway    │  │ mcp        │     │
│  │ 权限管理    │  │ 网关集合    │  │ MCP 支持    │     │
│  └────────────┘  └────────────┘  └────────────┘     │
│  ┌────────────┐  ┌────────────┐  ┌────────────┐     │
│  │ tooling    │  │ agent      │  │ session    │     │
│  │ 工具框架    │  │ 智能体逻辑  │  │ 会话状态    │     │
│  └────────────┘  └────────────┘  └────────────┘     │
│  ┌────────────┐  ┌────────────┐  ┌────────────┐     │
│  │ auth       │  │ terminal   │  │ config     │     │
│  │ 认证/登录   │  │ 终端引擎    │  │ 配置/偏好   │     │
│  └────────────┘  └────────────┘  └────────────┘     │
└──────────────────────────────────────────────────────┘
                          ↓
┌──────────────────────────────────────────────────────┐
│                 Built-in Tools                       │
│  (src/tools/ + src/builtins/)                        │
│  - filesystem  - glob/grep/read/write/edit            │
│  - shell       - run/interact/stop（3 个 action）     │
│  - web         - fetch/search                         │
│  - skills      - skill/install_skill                  │
│  - capabilities- capability_search                    │
│  - agent       - subagent/ask_user_question/vision    │
│  - session     - read_tool_result                     │
│  共 17 个内置工具，默认对外广播 15 个                 │
└──────────────────────────────────────────────────────┘
```

---

## 关键模块详解

### 1. 核心运行时 (src/core/app/, 36 个文件)

| 模块 | 职责 |
|------|------|
| `app_lifecycle.zig` | 应用生命周期管理 |
| `app_entry_runtime.zig` | 入口分发（含 FX_BENCH 快速路径） |
| `app_runtime_setup.zig` | 运行时组装 |
| `app_bootstrap_runtime.zig` | 启动引导流程 |
| `provider_runtime.zig` | 模型提供者管理 |
| `provider_picker_runtime.zig` | provider/登录/API key 列选择器 |
| `app_auth_runtime.zig` | 认证管理 |
| `app_session_runtime.zig` | 会话状态管理 |
| `app_workspace_runtime.zig` | 工作空间上下文 |
| `app_agent_runtime.zig` | 智能体核心逻辑 |
| `app_render_runtime.zig` | 渲染状态管理 |
| `app_input_runtime.zig` | 用户输入处理 |
| `app_permission_runtime.zig` | 权限审批流程 |
| `app_notification_runtime.zig` | 通知系统 |
| `app_process_runtime.zig` | 进程管理 |
| `app_worker_runtime.zig` | 后台工作 |
| `app_mcp_runtime.zig` | MCP 运行时挂载 |
| `app_mcp_menu_runtime.zig` | MCP 内联浏览器 |
| `app_terminal_runtime.zig` | 托管终端会话管理 |
| `app_host_config_runtime.zig` | 主机配置 |
| `app_upgrade_runtime.zig` | 升级检查 |
| `app_callbacks.zig` / `app_commands.zig` | 回调与命令 |
| `input_approval_runtime.zig` | 审批输入 |
| `input_completion_runtime.zig` | 补全输入 |
| `input_history_runtime.zig` | 输入历史 |
| `input_interrupt_runtime.zig` | 中断（esc/ctrl+c）输入 |
| `input_submit_runtime.zig` | 提交/转向（steering）输入 |
| `input_paste_runtime.zig` | 粘贴输入 |
| `input_question_runtime.zig` | 提问输入 |
| `input_selection_runtime.zig` | 选择输入 |
| `input_full_transcript_runtime.zig` | 全量会话输入 |
| `input_limit_feedback.zig` | 输入上限反馈 |
| `prompt_history_runtime.zig` | 提示历史管理 |
| `model_cache_runtime.zig` | 模型缓存 |
| `usage_dashboard_runtime.zig` | 用量面板 |

### 2. 权限系统 (src/core/permissions/)

```zig
pub const PermissionMode = enum {
    ask,          // 需要用户确认敏感操作
    auto,         // 常规操作自动批准，未决动作走一次安全审查
    yolo,         // 无限制模式（对外展示为 full-access）
};
```

| 模块 | 职责 |
|------|------|
| `permissions.zig` | 权限契约与决策核心 |
| `permission_gate.zig` | 审批闸门 |
| `permission_prompter.zig` / `approval_prompt.zig` | 人类审批界面 |
| `auto_classifier.zig` / `auto_classifier_context.zig` | auto 模式的自动安全审查 |
| `command_admission.zig` / `direct_command.zig` | 命令准入与直通命令 |
| `session_permission_state.zig` | 会话级授权状态 |
| `permission_request.zig` / `approval_decision.zig` / `approval_amendment.zig` | 请求/决策/修订契约 |

**权限决策流程**:
1. 配置的 deny 规则优先
2. 再评估保存会话级规则（精确 deny 可收窄配置 allow，精确 allow 可满足未决的配置 ask）
3. auto 模式下，常规解析命令与可逆新建文件直接执行，其余未决动作各获得一次基于当前已证根请求的安全审查
4. `clear` 只授权该次未变更动作；`caution`/审查不可用只挂起该动作并把建议返回给智能体，不打开人类审批界面

### 3. 网关层 (src/gateway/)

| 模块 | 职责 |
|------|------|
| `client.zig` | 网关客户端：SSE 流解析、用量统计（`parseSseUsage` 读 `finish.usage`）、重试与超时 |
| `vercel_protocol.zig` | Vercel AI SDK v5 私有协议（请求 `prompt`/扁平 tools，响应流事件） |
| `vercel_model_policy.zig` | Vercel 模型策略 |
| `vercel_failure_diagnostics.zig` | Vercel 失败诊断 |
| `provider_versions.zig` | provider 客户端版本解析与缓存 |
| `responses_protocol.zig` | OpenAI Responses API 协议（codex/grok 共用） |
| `responses_permission_reviewer.zig` | Responses 权限审查 |
| `openai_codex.zig` | OpenAI Codex/ChatGPT 订阅集成 |
| `openai_codex_models.zig` | Codex 模型目录 |
| `openai_codex_permission_reviewer.zig` | Codex 权限审查 |
| `xai_grok.zig` | xAI Grok 订阅集成 |
| `xai_grok_models.zig` | Grok 模型目录 |
| `xai_grok_permission_reviewer.zig` | Grok 权限审查 |
| `web_search.zig` | 网络搜索（Gateway 默认 Exa，Parallel 兜底） |
| `web_search_types.zig` | 网络搜索类型 |
| `generation_usage.zig` | 生成用量统计 |
| `sse.zig` | SSE 基础解析 |
| `tool_call_ids.zig` | 工具调用 ID 规范化 |
| `host_model_catalog.zig` / `host_stream_provider.zig` | 宿主（JS/Wasm）模型目录与流式提供者 |
| `js_host_model_catalog.zig` / `js_host_stream_provider.zig` | JS 宿主绑定 |

原生 provider 仍只有 3 个（见 `src/core/config/model_provider.zig`）：`gateway` / `codex` / `grok`。

### 4. MCP 支持 (src/core/mcp/, 59 个文件)

Model Context Protocol 完整实现，按职责可分为:

```
运行/生命周期
├── mcp_runtime.zig              # MCP 运行时
├── server_lifecycle.zig         # 服务器生命周期
├── server_lifetime.zig          # 生命周期期限
├── server_connection.zig        # 连接管理
├── server_transport.zig         # 传输选择
├── server_auth.zig / mcp_auth.zig / mcp_auth_store.zig  # 认证
├── health.zig                   # 健康检查
├── startup_admission.zig        # 启动准入
└── connection_control.zig       # 连接控制

协议与传输
├── protocol_negotiation.zig     # 协议协商（2025/2024，可 opt-in 2026-07-28）
├── protocol_messages.zig        # 协议消息
├── streamable_http.zig          # Streamable HTTP
├── legacy_sse.zig               # 旧版 SSE
├── legacy_http_sse.zig          # 旧版 HTTP SSE
├── legacy_streamable_http.zig   # 旧版 Streamable HTTP
├── legacy_url_completion.zig    # 旧版 URL 补全
├── legacy_elicitation_runtime.zig # 旧版 elicitation
├── stdio_dispatcher.zig         # STDIO 传输
└── docker_run.zig               # 托管 docker run stdio

目录与特性
├── tool_catalog.zig / tool_operations.zig / tool_snapshot.zig / tool_search.zig
├── feature_catalog.zig / feature_catalog_runtime.zig / feature_operations.zig
├── feature_result.zig / feature_snapshot.zig / feature_transport.zig
├── catalog_state.zig / catalog_freshness.zig / catalog_refresh.zig
├── model_catalog.zig            # MCP 模型目录
├── menu_state.zig               # 内联浏览器状态
├── server_views.zig             # 服务器视图投影
├── features/                    # 协议特性 (tools/prompts/resources/completion/common)
├── elicitation.zig / elicitation_interaction.zig  # 需求澄清
└── access_policy.zig / project_config.zig / workspace_config.zig  # 访问与项目信任

数据与并发
├── mcp_contract.zig             # MCP 契约
├── mcp_json.zig                 # JSON 序列化
├── json_number.zig              # JSON 数值解析
├── json_schema_pattern.zig      # Schema pattern
├── json_schema_unicode_letter.zig # Unicode 字母判定
├── selected_schema.zig          # 已选 schema
├── tool_result.zig              # 工具结果处理
├── tool_subscription.zig        # 工具订阅
├── tool_names.zig               # 工具名约束
├── server_subscriptions.zig     # 服务器订阅
├── operation_control.zig / operation_authority.zig / mrtr.zig
├── atomic_value.zig / controlled_lock.zig
└── command_provider.zig         # 命令提供者
```

### 5. 工具系统 (src/tools/ + src/core/tooling/)

```
src/tools/                        # 工具实现
├── agent/          ask_user_question.zig / subagent.zig / vision.zig
├── capabilities/   capability_search.zig
├── filesystem/     edit_file.zig / glob_files.zig / grep_files.zig
│                   read_file.zig / write_file.zig
├── session/        read_tool_result.zig
├── shell/          shell.zig / browser_shell.zig / process_provider.zig
├── skills/         install_skill.zig / skill.zig / skill_search.zig
└── web/            fetch.zig / fetch_args.zig / content.zig / http_fetch.zig
                    html_to_markdown.zig / search.zig / search_args.zig / url_policy.zig

src/core/tooling/                 # 通用工具契约与分发（34 个文件）
├── tool_specs.zig / tool_set.zig / tool_runtime.zig / tool_dispatch.zig
├── tool_admission.zig / tool_args.zig / tool_content.zig / tool_projection.zig
├── tool_presentation.zig / tool_result_display.zig / tool_result_errors.zig
├── tool_result_limits.zig / result_commit.zig
├── model_tool_schema.zig / model_request_budget.zig
├── command_policy.zig / command_result_mapping.zig
├── captured_command.zig / command_output_content.zig
├── file_mutation.zig / file_mutation_contract.zig / file_mutation_execution.zig
├── capability_retrieval.zig
├── web_fetch_runtime.zig / web_fetch_content_contract.zig
├── web_search_policy.zig / web_search_provider.zig / web_search_runtime.zig / web_search_contract.zig
├── host_tool_runtime.zig
└── tool_mcp_dispatch.zig / tool_mcp_feature_dispatch.zig / tool_mcp_registry.zig / tool_mcp_runtime.zig
```

**内置工具清单**（`src/builtins/tools.zig` 的 `all`，共 17 个）:

`glob_files`、`grep_files`、`read_file`、`write_file`、`edit_file`、`web_fetch`、
`web_search`、`shell`、`capability_search`、`skill`、`install_skill`、`subagent`、
`mcp_select_tool`、`mcp_features`、`ask_user_question`、`vision`、`read_tool_result`。

默认广播 15 个（`advertisement_order`）；`vision` 仅在模型无原生图像能力时出现，
`read_tool_result` 按需出现。`shell` 只有 3 个 action：`run` / `interact` / `stop`；
`subagent` 只有 2 个操作：`run` / `message`。

### 6. 智能体 (src/core/agent/)

```
src/core/agent/
├── runtime/                    # 运行时
│   ├── orchestrator.zig            # 智能体编排
│   ├── agent.zig                   # 智能体状态机
│   ├── assistant_stream.zig        # 助手消息流
│   ├── gateway_step.zig            # gateway 步进
│   ├── tool_admission.zig          # 工具准入
│   ├── tool_batch.zig              # 工具批处理
│   ├── tool_contracts.zig          # 工具契约
│   ├── tool_presentation.zig       # 工具呈现
│   ├── finalization.zig            # 会话收尾
│   ├── interruption.zig            # 中断处理
│   ├── lifecycle.zig               # 生命周期
│   ├── checkpoint.zig              # 检查点
│   ├── config.zig / deps.zig       # 配置与依赖
│   ├── context_compaction.zig      # 上下文压缩（按模型优化）
│   ├── context_compaction_state.zig
│   ├── execution_memory.zig        # 执行记忆
│   ├── image_provider.zig          # 图像提供者
│   ├── model_response_recovery.zig # 响应恢复
│   ├── parallel_execution.zig      # 并行执行
│   ├── prompt_context.zig          # 提示上下文
│   ├── response_language.zig       # 回复语言对齐
│   ├── telemetry.zig               # 遥测
│   ├── vision_contracts.zig        # 视觉能力接口
│   └── vision_executor.zig         # 视觉执行
├── presentation/               # 呈现层
│   ├── ansi.zig / inline_render.zig / block_render.zig / block_parse.zig
│   ├── payload.zig / text_util.zig / unicode_classes.zig
├── agent_runtime.zig           # 智能体运行时
├── assistant_presentation.zig  # 助手呈现
├── execution_memory.zig        # 执行记忆
├── question_answer.zig / question_prompt.zig # 提问
├── stream_provider.zig         # 流提供者
├── tool_preparation.zig        # 工具准备
└── worker_runtime.zig          # 后台工作
```

### 7. 智能体协议 (src/acp/)

Agent Client Protocol JSON-RPC 2.0 服务器:

```
├── jsonrpc.zig              # JSON-RPC 实现（含 writeJsonStr 转义助手）
├── server.zig               # ACP 服务器（含 streamProviderFor 入口）
├── sessions.zig             # 会话管理
├── types.zig                # 协议类型
├── prompt.zig               # 提示
├── mcp_servers.zig          # MCP 服务器接入
└── prompt_test_controls.zig # 提示测试控制
```

`session/list` 支持省略 `cwd` 时跨工作空间列举、返回保存的标题、按 100 条分页。

### 8. 其他核心子系统

| 目录 | 说明 |
|------|------|
| `src/core/auth/` (19 文件) | 登录流程、browser callback、OAuth session/transport、chatgpt/grok session、credential authority、`provider_catalog.zig`、`provider_picker_catalog.zig`、`session_presence.zig` |
| `src/core/session/` (39 文件) | 会话存储/编解码/迁移/恢复、`usage_recovery.zig`、用量与历史、`artifact_digest.zig`、`command_replay_store.zig` |
| `src/core/terminal/` (16 文件) | 共享有界文本终端引擎（`engine.zig`）、托管会话（`native_session.zig`、`tmux_session.zig`）、`recovery.zig`、`protocol.zig` |
| `src/core/config/` (10 文件) | `config_runtime.zig`、`settings_store.zig`/`settings_catalog.zig`、`model_provider.zig`、`model_preferences.zig`、`model_capabilities.zig`、`context_limits.zig`、`agent_steps.zig`、`prompt_policy.zig` |
| `src/core/execution/` (10 文件) | 托管执行、进程树/身份、命令运行器与环境 |
| `src/core/input/` (28 文件) | composer 编辑、选区、kill ring、撤销、路径/文件补全、paste framing |
| `src/core/workspace/` (22 文件) | 文件索引、glob/grep、分支（`current_branch.zig`）、状态栏身份、`record_tape.zig`（FX_RECORD）|
| `src/core/shared/` | 显式 IO 封装 `io.zig`、`types.zig`、`message.zig`、`lexical_relevance.zig`、`token_estimate.zig`、`display_width.zig` |
| `src/core/hosts/` (14 文件) | native/wasm/JS 宿主抽象、keychain、clipboard、url opener、`runtime_profile.zig` |
| `src/core/output/` | 文本/JSON 共用输出契约 `output_contracts.zig`、全量会话分页、activity 状态 |
| `src/core/subagent/` (11 文件) | 子代理域模型、授权、执行、审批注册、`model_contract.zig`（模型/effort 覆盖）|
| `src/core/slash_commands/` | `command_specs.zig`（唯一 help 文本来源）+ `command_router.zig` |
| `src/core/cli/` | `cli_surface.zig` 分发、`cli_ask.zig`、`cli_replay.zig`、`doctor_runtime.zig` |

### 9. 本次合并 main 的新增/变化子系统

本次合并 upstream `main`（**984 个提交**，版本从 `0.0.6` 推进到 `0.0.8`）引入的显著变化
（以下均为相对合并前 `0.0.6` 状态的实际文件增删，已逐项核对）:

- **工具面收窄**（`0.0.7`/`0.0.8`）: `src/tools/filesystem/` 删除 8 个工具
  （`copy_file`、`create_folder`、`delete_file`、`file_info`、`list_files`、`open_file`、
  `rename_file`、`semantic_search`）；`src/tools/memory/` 删除（不删除已保存记忆）；
  `src/tools/terminal/` 删除，`src/tools/shell/` 重建为 `shell.zig` +
  `browser_shell.zig` + `process_provider.zig`（3 个 action，最多 64 个活动执行）；
  `background_process.zig` 随 `terminal` 移除；`skill_search`/`mcp_search_tools` 不再是
  对外广播的工具，入口统一为 `capability_search`。
- **子代理重写**: `src/core/subagent/` 从 20 个文件的 manager/communication/store 结构
  重写为 11 个文件（`domain`、`authority`、`execution`、`child_state`、`managed_owner`、
  `model_contract`、`resume_admission`、`tool_host`、`tool_provider`、`agent_adapter`、
  `approval_registry`）；`subagent` 工具从 6 个命令缩到 2 个（`run`/`message`）；
  新增创建时的 `model`/`effort` 覆盖（`model_contract.zig`）；`src/ui/subagent/` 删除。
- **AlternateScreenOwner 精简**: 独占类目从 5 个（`file_approval`、`full_transcript`、
  `catalog_menu`、`subagent_manager`、`terminal_session`）降为 3 个；
  `src/core/app/app_terminal_takeover_runtime.zig` 删除。
- **UI 收敛**: 删除 `src/ui/catalog_screen_layout.zig`、`src/ui/skills_screen.zig`；
  新增 `src/ui/footer/mcp_menu_presentation.zig`、`src/ui/transcript/full_transcript_worker.zig`；
  `src/core/app/` 新增 `app_mcp_menu_runtime.zig`、`provider_picker_runtime.zig`、
  `usage_dashboard_runtime.zig`，删除 `input_queue_runtime.zig`、`input_subagent_runtime.zig`；
  渲染引擎（`src/ui/render_engine/`）文件集未变，本次改动集中在 `terminal_diff.zig`、
  `transcript_blocks.zig`、`frame_*` 等 8 个文件的帧差分/滚动实现。
- **转向（steering）与转录**: `Enter` 与 `ctrl+enter` 改为在安全模型边界转向活动回合；
  Up 可从空 composer 撤回排队中的更新；等待中的更新以点状轨显示；流式输出按完整块出现；
  `ctrl+o` 显示时间戳、完整工具详情、错误与每回合 token 用量。
- **上下文压缩与检查点**: `src/core/agent/runtime/` 新增 `context_compaction.zig`、
  `context_compaction_state.zig`、`checkpoint.zig`、`agent.zig`；删除 `stop_policy.zig`，
  新增 `response_language.zig`（回复语言对齐）；`src/core/agent/presentation/` 新增
  `unicode_classes.zig`。
- **用量与全量会话**: `src/core/output/` 新增 `compaction_activity.zig`、
  `full_transcript_metadata.zig`、`full_transcript_page.zig`；`src/core/session/` 新增
  `legacy_background_migration.zig`、`session_catalog_cache.zig`，删除
  `session_latest_pointer.zig`、`session_resume_view.zig`；`fx ask --json` 新增
  `usage.input_tokens`/`usage.output_tokens`。
- **输入**: `src/core/input/file_completion_state.zig` 新增。
- **认证**: `src/core/auth/` 新增 `provider_picker_catalog.zig`、`session_presence.zig`；
  `/provider`（别名 `/setup`）与 `/login` 统一为列选择器，覆盖 provider、登录方式、
  API key 与 Vercel team；新增 `FX_AUTH_MODE=host-managed` 供宿主注入认证；
  `--full-access` 与 `/permissions full-access` 取代 UI/命令中的 yolo（旧别名仍可用）。
- **MCP 增强**: `src/core/mcp/` 从 36 个文件增到 59 个；`fx mcp` 成为顶层命令
  （`add`/`list`/`path`/`remove`/`auth`/`logout`/`trust`）；项目 `.mcp.json` 需显式信任；
  `/mcp` 内联浏览器；服务器独立连接、按需启动；支持 `2026-07-28` 协议 opt-in；
  MCP 工具图像可达模型并在 resume 后保留。
- **网关**: `src/gateway/` 新增 `host_model_catalog.zig`、`provider_versions.zig`、
  `sse.zig`、`tool_call_ids.zig`；`js_host_model_catalog.zig`/`js_host_stream_provider.zig`
  保留为 JS 宿主绑定；`src/builtins/system_prompt.md` 新增。
- **libfx / WebAssembly SDK**: `createFxAgent()` 改为暴露 `prompt`/`checkpoint`/`close`，
  直接接收 `apiKey` 与可选 `model`，不再接受环境变量配置；新增 `listModels()`、
  `getBackendInfo()`；无运行时依赖；原生初始化从数百毫秒降到个位数毫秒。
- **会话**: 新增 `fx session recover <id>` 从损坏会话恢复；新会话 ID 缩短为 12 字符
  （旧 ID 仍可 resume）；`fx -c` 跳过不完整会话。

> 注：`scripts/pgso/`（含 `corpus.json`）、`scripts/binary_size.py`、
> `scripts/sign-and-notarize-macos.sh` 在合并前已存在，本次只跟随上游演进而非新增。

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
│ (API/Stream)│◀───│ 网关层        │     │ (Gateway │
└─────────────┘     └──────────────┘     │ Codex/   │
                                         │ Grok)    │
                                         └──────────┘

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
   ├── FX_GATEWAY_CHAT_URL
   ├── FX_AUTH_MODE
   └── ...

2. ~/.fx/settings.json (workspace 级别)
   └── workspaces["<workspace_path>"]

3. ~/.fx/settings.json (全局配置)
   └── top-level settings

4. workspace/.fx.json (项目默认)
   └── repo-safe defaults: sandbox / max_agent_steps /
      max_tool_result_bytes / context

5. 内置默认值 (最低优先级)
```

项目 `.fx.json` 只接受仓库安全默认值；`model`、`effort`、`fast_mode`、
`permission_mode`、`credential_source`、`slash_menu_categories`、
`startup_scrollback`、`prompt_history`、`statusLine`、`skill_match_fuzzy`、
`first_call_tool_choice`、`auto_upgrade`、`permission` 等 profile 拥有的键
在解析前即被忽略。

**运行时状态**: `~/.fx/sessions/<session-id>/`（`session.json`、`background/`、`subagent/`、`logs/`）。
会话是全局的，可跨工作空间 resume，每个会话记录自己的 `workspace_root`。

---

## 测试体系

### Zig 单元测试
```bash
zig build test                        # 全部单元测试（ReleaseSafe，Full CI 中运行）
```

### E2E 测试 (TypeScript + Bun)
```bash
cd tests/e2e && bun test              # 所有 E2E 测试
cd tests/e2e && bun test cli.test.ts  # CLI 测试
cd tests/e2e && bun test acp.test.ts  # ACP 协议测试
cd tests/e2e && bun test tui-*.test.ts # TUI 测试 (需要 tmux)
```

每个 `tests/e2e/*.test.ts` 文件必须在 `scripts/pgso/corpus.json` 中有唯一分类
（Training / Verification-only / Intentional exclusion）；PR CI 会拒绝缺失、重复、
过期或未分类的文件。Full CI 在四平台各跑 4 个 E2E shard。

### LLM 评估测试
```bash
cd tests/evals && bun test            # 所有评估测试（需要 AI_GATEWAY_API_KEY）
cd tests/evals && bun run eval:matrix # 多模型矩阵测试
```

---

## 构建与测试

### 构建
```bash
zig build                    # 构建（ReleaseSafe）
zig build test               # 运行单元测试
zig build run                # 构建并运行
zig fmt src/                 # 格式化代码
```

### 运行
```bash
./zig-out/bin/fx             # 使用本仓库构建的二进制
```

### 性能基准
```bash
./benchmarks/startup.sh          # 完整运行（100 次迭代，需要 hyperfine）
./benchmarks/startup.sh --quick  # 快速运行（20 次迭代）
```

### 复现渲染问题
```bash
FX_RECORD=/tmp/bug.fxtape fx          # 录制
fx replay /tmp/bug.fxtape             # 打印最终 cell 网格
fx replay /tmp/bug.fxtape --frames    # 逐帧回放
fx replay /tmp/bug.fxtape --json      # 结构化帧元数据
fx replay /tmp/bug.fxtape --golden out.txt
```

---

## 可嵌入性

fx 提供多种嵌入方式:

| 接口 | 用途 |
|------|------|
| `fx acp` | 连接原生智能体到编辑器（Agent Client Protocol） |
| `createFxAgent()` | 在 JS 宿主（Node/Bun/浏览器）中嵌入智能体核心，使用 `fx-core.wasm` |
| `createFxTerminal()` | 嵌入交互式终端，使用 `fx-term.wasm` |
| `listModels()` | 显式模型发现，无需创建 Agent |
| `getBackendInfo()` | 报告可用后端与加载错误，无需创建 Agent |

宿主可提供网络传输、会话存储、配置、权限处理与终端 I/O；提供认证时设置
`FX_AUTH_MODE=host-managed`。

---

## 支持的平台

- **Linux**: x86_64, ARM64
- **macOS**: Intel (x86_64), Apple Silicon (ARM64)，稳定版签名并公证
- **WebAssembly**: 实验性支持

---

## 安全模型

### 权限模式

1. **ask**: 敏感操作需要用户确认
2. **auto** (默认): 常规操作自动批准，未决动作各获一次针对性的安全审查
3. **yolo**: 无限制模式（对外展示为 `full-access`，绕过 fx 权限策略）

### 安全边界

- 所有敏感工具行为集成 `src/core/permissions/permissions.zig`
- 配置的 deny 在保存会话规则之前评估
- 精确的保存会话 deny 可收窄配置 allow；精确的保存会话 allow 可满足未决的配置 ask
- 命令审批匹配精确命令，其他类别可使用模式
- auto 审查只处理精确未决动作，助手行文、权限反馈、压缩摘要、待处理工具组、后续结果与历史请求都不进入审查
- ACP 请求必须指向活动会话；托管子会话对父会话保持私有
- 项目 MCP 服务器与环境值在批准前保持不活动，工具调用在到达服务器前再次检查

---

## 文件组织

```
src/
├── main.zig                      # 组合根 (composition root)
├── builtins/                     # 内置工具与默认规格
│   ├── commands.zig
│   ├── context.zig
│   ├── gateway.zig / gateway/     # gateway 集成 (含 permission_reviewer.zig)
│   ├── hooks.zig / hooks/         # herdr.zig / notifications.zig
│   ├── mcp.zig
│   ├── modes.zig
│   ├── providers.zig
│   ├── skills.zig
│   ├── system_prompt.md
│   ├── browser_workspace_tools.zig
│   └── tools.zig                  # 17 个内置工具 + 广播顺序
├── core/                          # 核心服务
│   ├── agent/                     # 智能体
│   ├── app/                       # 运行时 (36 文件)
│   ├── auth/                      # 认证 (19 文件)
│   ├── cli/                       # CLI 表面
│   ├── config/                    # 配置 (10 文件)
│   ├── execution/                 # 托管执行与进程
│   ├── feedback/                  # 反馈
│   ├── gateway/                   # 网关集合 (provider_set 等)
│   ├── github/                    # GitHub 集成
│   ├── hooks/                     # 钩子
│   ├── hosts/                     # 宿主抽象 (native/wasm/JS)
│   ├── images/                    # 图像附件
│   ├── input/                     # composer 与补全 (28 文件)
│   ├── mcp/                       # MCP 支持 (59 文件)
│   ├── modes/                     # 模式
│   ├── mods/                      # mods
│   ├── notifications/             # 通知
│   ├── output/                    # 输出契约
│   ├── permissions/               # 权限 (12 文件)
│   ├── session/                   # 会话 (39 文件)
│   ├── shared/                    # 共享工具
│   ├── shell_command/             # shell 命令
│   ├── skills/                    # 技能
│   ├── slash_commands/            # 斜杠命令规格与路由
│   ├── subagent/                  # 子代理 (11 文件)
│   ├── terminal/                  # 终端引擎 (16 文件)
│   ├── tooling/                   # 工具框架 (34 文件)
│   ├── upgrade/                   # 升级
│   └── workspace/                 # 工作空间 (22 文件)
├── acp/                          # ACP JSON-RPC 服务器
├── gateway/                      # 网关实现 (vercel/codex/grok/responses/client)
├── tools/                        # 工具实现
└── ui/                           # UI 组件
    ├── render_engine/            # 帧构建/布局/差分/滚动
    ├── transcript/               # 转录与全量视图
    ├── footer/                    # 内联菜单与选择器
    ├── input/                    # 终端输入解析
    └── terminal/                 # 终端探测与主题

tests/
├── e2e/                          # E2E 测试 (CLI / ACP / TUI)
└── evals/                        # LLM 评估测试

sdk/                              # WebAssembly / JavaScript SDK (libfx)
examples/                         # Node / Bun / 浏览器 / Next.js / Nuxt 示例
scripts/                          # CI 辅助、PGSO、签名公证、字节大小
benchmarks/                       # 启动延迟基准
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
   - 0.16 I/O：`std.Io.File.stdin()/.stdout()/.stderr()`、`io_mod.getIo()`、显式 `Io` 参数

---

## 性能目标

- **启动延迟**: Linux CI 每条命令 raw mean ≤ 2ms（`benchmarks/check_budgets.py`）
- **CLI 启动**: 终端初始化前约 0.5ms（`0.0.8` 基准）
- **TUI 交互**: 22 项交互在 50 样本下 p95 ≤ 15ms
- **二进制大小**: ReleaseSafe 约 7.8 MiB；macOS arm64 PGSO 生产上限 7.800 MiB
  （偏好 0.250 MiB 余量，p50/p95 回归上限 10%）
- **libfx**: 原生 Agent 初始化个位数毫秒级；Node 合成宿主工具往返 p95 3.10ms、
  Bun p95 1.56ms

---

*文档生成时间：2026-08-27（合并 upstream `main` 984 个提交后修订，版本 `0.0.6` → `0.0.8`）*
