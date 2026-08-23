// SPDX-License-Identifier: Apache-2.0
//! Llama Server / llama.cpp OpenAI 兼容提供者。
//!
//! 与 gateway/codex 不同, 本提供者使用**非流式**请求 (stream=false):
//! 本地 llama-server 延迟极低, 一次性读取完整 JSON 更简单可靠。
//! 若前置了协议适配代理 (scripts/fx_llama_proxy.py), 代理会把
//! 响应转换为本提供者期望的扁平 tool_calls 形状。
//!
//! 端点由 FX_GATEWAY_CHAT_URL 控制 (runtime 注入 request.chat_url),
//! 认证使用 AI_GATEWAY_API_KEY (本地服务不校验, 但 fx 要求非空)。
const std = @import("std");
const types = @import("../core/shared/types.zig");
const stream_provider = @import("../core/agent/stream_provider.zig");
const gateway_client = @import("client.zig");
const io_mod = @import("../core/shared/io.zig");

const Allocator = std.mem.Allocator;

pub const agent_stream_provider = stream_provider.Provider{
    .build_fn = buildRequest,
    .stream_fn = streamCompletion,
};

const max_response_body_bytes: usize = 64 * 1024 * 1024;
const transfer_buffer_bytes: usize = 256 * 1024;

/// 构建 OpenAI Chat Completions 请求体 (非流式)。
fn buildRequest(
    _: ?*anyopaque,
    alloc: Allocator,
    request: stream_provider.BuildRequest,
) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(alloc);
    errdefer out.deinit();
    const w = &out.writer;

    try w.writeAll("{\"model\":");
    try std.json.Stringify.value(request.model, .{}, w);

    // 消息: Qwen 等模板只允许一条 system 且必须最前;
    // fx 会在会话中段插入 system 消息, 这里把全部 system 合并到开头
    var has_system = false;
    for (request.messages) |msg| {
        if (msg.role == .system and msg.content != null) has_system = true;
    }
    try w.writeAll(",\"messages\":[");
    if (has_system) {
        var merged: std.Io.Writer.Allocating = .init(alloc);
        defer merged.deinit();
        var parts: usize = 0;
        for (request.messages) |msg| {
            if (msg.role != .system) continue;
            const content = msg.content orelse continue;
            if (content.len == 0) continue;
            if (parts > 0) merged.writer.writeAll("\n\n") catch return error.OutOfMemory;
            merged.writer.writeAll(content) catch return error.OutOfMemory;
            parts += 1;
        }
        try w.writeAll("{\"role\":\"system\",\"content\":");
        try std.json.Stringify.value(merged.written(), .{}, w);
        try w.writeAll("},");
    }
    var msg_index: usize = 0;
    for (request.messages) |msg| {
        if (msg.role == .system) continue; // 已合并
        if (msg_index > 0) try w.writeByte(',');
        msg_index += 1;
        try w.writeAll("{\"role\":");
        try std.json.Stringify.value(roleLabel(msg.role), .{}, w);
        try w.writeAll(",\"content\":");
        try writeContent(w, msg);
        // assistant 的工具调用
        if (msg.tool_calls.len > 0) {
            try w.writeAll(",\"tool_calls\":[");
            for (msg.tool_calls, 0..) |call, j| {
                if (j > 0) try w.writeByte(',');
                try w.writeAll("{\"id\":");
                try std.json.Stringify.value(call.id, .{}, w);
                try w.writeAll(",\"type\":\"function\",\"function\":{\"name\":");
                try std.json.Stringify.value(call.name, .{}, w);
                try w.writeAll(",\"arguments\":");
                if (call.arguments_json.len > 0) {
                    try w.writeAll(call.arguments_json);
                } else {
                    try w.writeAll("{}");
                }
                try w.writeAll("}}");
            }
            try w.writeByte(']');
        }
        // tool 角色需要回传 tool_call_id
        if (msg.role == .tool) {
            if (msg.tool_call_id) |id| {
                try w.writeAll(",\"tool_call_id\":");
                try std.json.Stringify.value(id, .{}, w);
            }
        }
        try w.writeByte('}');
    }
    try w.writeByte(']');

    // 工具定义: fx 的扁平网关格式 {type:function,name,description,inputSchema}
    // 需转换为 OpenAI 嵌套格式 {type:function,function:{name,description,parameters}},
    // 并过滤掉 llama-server 不支持的 provider 型内置工具
    if (request.serialized_tools.len > 0) {
        try w.writeAll(",\"tools\":");
        try writeNestedTools(w, alloc, request.serialized_tools);
        try w.writeAll(",\"tool_choice\":");
        try std.json.Stringify.value(request.tool_choice.label(), .{}, w);
    }

    // 非流式: 一次性读取完整响应, 简单可靠。
    // fx_native 标记告知前置适配代理保持非流式 (官方 fx 则会被强制 stream=true)
    try w.writeAll(",\"stream\":false,\"fx_native\":true");
    if (request.max_output_tokens) |limit| {
        try w.print(",\"max_tokens\":{d}", .{limit});
    }
    try w.writeByte('}');
    return out.toOwnedSlice();
}

fn roleLabel(role: types.ChatRole) []const u8 {
    return switch (role) {
        .system => "system",
        .user => "user",
        .assistant => "assistant",
        .tool => "tool",
    };
}

/// content 序列化为字符串; tool 角色回退空串由 tool_call_id 关联。
fn writeContent(w: *std.Io.Writer, msg: types.ChatMessage) !void {
    if (msg.content) |content| {
        try std.json.Stringify.value(content, .{}, w);
    } else {
        try w.writeAll("null");
    }
}

fn streamCompletion(
    _: ?*anyopaque,
    alloc: Allocator,
    request: stream_provider.Request,
) !stream_provider.Result {
    return streamCompletionCore(alloc, request) catch |err| {
        if (request.cancel_flag.load(.seq_cst)) return error.Cancelled;
        request.attempt_evidence.network_failure = gateway_client.networkFailureEvidence(err, request.delivery.load());
        return err;
    };
}

fn streamCompletionCore(alloc: Allocator, request: stream_provider.Request) !stream_provider.Result {
    if (request.cancel_flag.load(.seq_cst)) return error.Cancelled;
    if (request.chat_url.len == 0) return error.LlamaCompatChatUrlMissing;

    const uri = try std.Uri.parse(request.chat_url);
    const auth_header = try std.fmt.allocPrint(alloc, "Bearer {s}", .{request.api_key});
    defer alloc.free(auth_header);

    var client: std.http.Client = .{ .allocator = alloc, .io = io_mod.getIo() };
    defer client.deinit();

    var http_request = try client.request(.POST, uri, .{
        .headers = .{
            .content_type = .{ .override = "application/json" },
            .authorization = .{ .override = auth_header },
            .accept_encoding = .omit,
        },
        .keep_alive = false,
        .redirect_behavior = .unhandled,
    });
    defer http_request.deinit();

    http_request.transfer_encoding = .{ .content_length = request.payload.len };
    var send_buffer: [8192]u8 = undefined;
    request.delivery.markPossiblySent();
    var body_writer = try http_request.sendBodyUnflushed(&send_buffer);
    try body_writer.writer.writeAll(request.payload);
    try body_writer.end();
    if (request.cancel_flag.load(.seq_cst)) return error.Cancelled;

    var response = try http_request.receiveHead(&.{});
    var transfer: [transfer_buffer_bytes]u8 = undefined;
    const reader = response.reader(&transfer);
    const body = reader.allocRemaining(alloc, .limited(max_response_body_bytes)) catch |err| switch (err) {
        error.StreamTooLong => try alloc.dupe(u8, "Llama Server response exceeded the local limit"),
        else => return err,
    };
    errdefer alloc.free(body);

    if (response.head.status != .ok) {
        return .{
            .status = response.head.status,
            .err_body = body,
            .ownership = .owned,
        };
    }

    var completion = try parseCompletion(alloc, body);
    alloc.free(body);

    // 兜底: 模型有时把 hermes 风格工具调用当纯文本输出, 服务端未解析时在此恢复
    if (completion.tool_calls.len == 0) {
        if (completion.content) |content| {
            if (std.mem.indexOf(u8, content, "<tool_call>") != null) {
                var recovered = try recoverHermesToolCalls(alloc, content);
                defer recovered.calls.deinit(alloc);
                completion.content = if (recovered.content.len > 0)
                    try alloc.dupe(u8, recovered.content)
                else
                    null;
                completion.tool_calls = try recovered.calls.toOwnedSlice(alloc);
                completion.finish_reason = .tool_calls;
            }
        }
    }

    // 内容一次性回调给 runtime
    if (completion.content) |content| {
        if (content.len > 0) {
            request.on_content_chunk(request.callback_ctx, content);
        }
    }
    // 工具调用回调: 运行时依赖这些回调确认"工具活动已交付",
    // 缺失会被判定为流中断 (StreamInterrupted/uncertain tool state)
    for (completion.tool_calls) |call| {
        if (request.on_tool_start) |cb| cb(request.callback_ctx, call.id, call.name, null);
        if (request.on_tool_input_chunk) |cb| cb(request.callback_ctx, call.arguments_json);
    }

    return .{
        .status = .ok,
        .completion = completion,
        .ownership = .owned,
    };
}

const ParsedChoiceMessage = struct {
    content: ?[]const u8 = null,
    tool_calls: []types.ToolCall = &.{},
    finish_reason: ?[]const u8 = null,
};

/// 解析 OpenAI 非流式响应。兼容两种 tool_calls 形状:
///   嵌套: {"function":{"name":..,"arguments":..}} (llama-server 原生)
///   扁平: {"name":..,"arguments":..} (经 fx_llama_proxy 转换后)
fn parseCompletion(alloc: Allocator, body: []const u8) !types.GatewayCompletion {
    var arena_state = std.heap.ArenaAllocator.init(alloc);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const parsed = try std.json.parseFromSliceLeaky(std.json.Value, arena, body, .{ .allocate = .alloc_always });
    if (parsed != .object) return error.LlamaCompatInvalidResponse;
    const root = parsed.object;

    // 错误响应: {"error":{"message":..}}
    if (root.get("error")) |err_val| {
        if (err_val == .object) {
            if (err_val.object.get("message")) |msg| {
                if (msg == .string) return error.LlamaCompatUpstreamError;
            }
        }
        return error.LlamaCompatUpstreamError;
    }

    const choices = root.get("choices") orelse return error.LlamaCompatInvalidResponse;
    if (choices != .array or choices.array.items.len == 0) return error.LlamaCompatInvalidResponse;
    const choice = choices.array.items[0];
    if (choice != .object) return error.LlamaCompatInvalidResponse;

    var result: types.GatewayCompletion = .{};
    var owned_content: ?[]u8 = null;
    var owned_calls: std.ArrayList(types.ToolCall) = .empty;
    errdefer {
        if (owned_content) |c| alloc.free(c);
        owned_calls.deinit(alloc);
    }

    var finish_reason_raw: ?[]const u8 = null;

    if (choice.object.get("message")) |message| {
        if (message == .object) {
            if (message.object.get("content")) |content| {
                if (content == .string and content.string.len > 0) {
                    owned_content = try alloc.dupe(u8, content.string);
                }
            }
            if (message.object.get("tool_calls")) |calls| {
                if (calls == .array) {
                    for (calls.array.items) |call| {
                        if (call != .object) continue;
                        const obj = call.object;
                        const id = jsonStringOr(obj.get("id"), "") orelse continue;
                        // 嵌套形状
                        var name: ?[]const u8 = null;
                        var args: []const u8 = "";
                        if (obj.get("function")) |fn_val| {
                            if (fn_val == .object) {
                                name = jsonStringOr(fn_val.object.get("name"), "") orelse null;
                                args = jsonStringOr(fn_val.object.get("arguments"), "") orelse "";
                            }
                        }
                        // 扁平形状 (代理转换后)
                        if (name == null) name = jsonStringOr(obj.get("name"), "");
                        if (args.len == 0) args = jsonStringOr(obj.get("arguments"), "") orelse "";
                        const call_name = name orelse continue;

                        const owned_id = try alloc.dupe(u8, id);
                        errdefer alloc.free(owned_id);
                        const owned_name = try alloc.dupe(u8, call_name);
                        errdefer alloc.free(owned_name);
                        const owned_args = try alloc.dupe(u8, if (args.len > 0) args else "{}");
                        errdefer alloc.free(owned_args);
                        // provider_executed 需要 provider_result 非空 (fx 的
                        // authoritativeToolAdmission 检查); 本地服务无此概念, 填占位
                        const owned_provider_result = try alloc.dupe(u8, "{}");
                        errdefer alloc.free(owned_provider_result);
                        try owned_calls.append(alloc, .{
                            .id = owned_id,
                            .name = owned_name,
                            .arguments_json = owned_args,
                            .provider_result = owned_provider_result,
                            .provenance = .provider_executed,
                        });
                    }
                }
            }
        }
    }
    if (choice.object.get("finish_reason")) |fr| {
        if (fr == .string) finish_reason_raw = fr.string;
    }

    // usage
    if (root.get("usage")) |usage| {
        if (usage == .object) {
            result.usage = .{
                .input_tokens = jsonU64Or(usage.object.get("prompt_tokens"), null),
                .output_tokens = jsonU64Or(usage.object.get("completion_tokens"), null),
            };
        }
    }

    if (owned_content) |c| result.content = c;
    result.tool_calls = try owned_calls.toOwnedSlice(alloc);
    // OpenAI/llama-server 用下划线 "tool_calls"; parse_unified 只认连字符,
    // 解析失败会让 fx 把完成判定为 interrupted, 必须用 legacy 解析
    if (finish_reason_raw) |raw| result.finish_reason = types.ProviderFinishReason.parse_legacy(raw);
    if (root.get("id")) |id| {
        if (id == .string) result.generation_id = try alloc.dupe(u8, id.string);
    }
    return result;
}

fn jsonStringOr(value: ?std.json.Value, default: []const u8) ?[]const u8 {
    const v = value orelse return if (default.len > 0) default else null;
    if (v == .string) return v.string;
    return if (default.len > 0) default else null;
}

fn jsonU64Or(value: ?std.json.Value, default: ?u64) ?u64 {
    const v = value orelse return default;
    if (v == .integer and v.integer >= 0) return @intCast(v.integer);
    return default;
}

/// 把 fx 网关扁平工具数组转换为 OpenAI 嵌套格式并写出。
fn writeNestedTools(w: *std.Io.Writer, alloc: Allocator, serialized_tools: []const u8) !void {
    var arena_state = std.heap.ArenaAllocator.init(alloc);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const parsed = try std.json.parseFromSliceLeaky(std.json.Value, arena, serialized_tools, .{ .allocate = .alloc_always });
    if (parsed != .array) return error.LlamaCompatInvalidResponse;

    try w.writeByte('[');
    var first = true;
    for (parsed.array.items) |item| {
        if (item != .object) continue;
        const obj = item.object;
        if (obj.get("type")) |t| {
            if (t != .string or !std.mem.eql(u8, t.string, "function")) continue; // 过滤 provider 型
        } else continue;
        const name = obj.get("name") orelse continue;
        if (!first) try w.writeByte(',');
        first = false;
        try w.writeAll("{\"type\":\"function\",\"function\":{\"name\":");
        try std.json.Stringify.value(name.string, .{}, w);
        if (obj.get("description")) |d| {
            if (d == .string) {
                try w.writeAll(",\"description\":");
                try std.json.Stringify.value(d.string, .{}, w);
            }
        }
        try w.writeAll(",\"parameters\":");
        if (obj.get("inputSchema")) |schema| {
            // 简化 schema: llama.cpp 把参数 schema 转成约束文法,
            // fx 的复杂 anyOf(动作对象+null 备选)会超出文法重复上限导致
            // 生成中途断流; 递归取 anyOf 第一个非 null 分支并裁剪约束
            var simplified = schema;
            simplifyJsonSchema(alloc, &simplified);
            try std.json.Stringify.value(simplified, .{}, w);
        } else {
            try w.writeAll("{\"type\":\"object\",\"properties\":{}}");
        }
        try w.writeAll("}}");
    }
    try w.writeByte(']');
}

const RecoveredTools = struct {
    content: []const u8,
    calls: std.ArrayList(types.ToolCall),
};

/// 从内容中提取 hermes 风格的工具调用标记并转换为标准 ToolCall。
/// 格式: <tool_call><function=NAME><parameter=KEY>VALUE</parameter>...</function></tool_call>
fn recoverHermesToolCalls(alloc: Allocator, text: []const u8) !RecoveredTools {
    var calls: std.ArrayList(types.ToolCall) = .empty;
    errdefer calls.deinit(alloc);
    var cleaned: std.ArrayList(u8) = .empty;
    errdefer cleaned.deinit(alloc);

    var rest = text;
    while (std.mem.indexOf(u8, rest, "<tool_call>")) |block_start| {
        const block_end = std.mem.indexOfPos(u8, rest, block_start, "</tool_call>") orelse break;
        try cleaned.appendSlice(alloc, rest[0..block_start]);
        const block = rest[block_start + "<tool_call>".len .. block_end];

        const fn_prefix = "<function=";
        if (std.mem.indexOf(u8, block, fn_prefix)) |fn_pos| {
            const name_start = fn_pos + fn_prefix.len;
            const name_end_rel = std.mem.indexOfAnyPos(u8, block, name_start, ">\n") orelse block.len;
            var name = block[name_start..name_end_rel];
            if (std.mem.endsWith(u8, name, ">")) name = name[0 .. name.len - 1];
            name = std.mem.trim(u8, name, " \t\r\n");

            var args_map = std.json.ObjectMap.empty;
            errdefer args_map.deinit(alloc);
            var p_rest = block[name_end_rel..];
            while (std.mem.indexOf(u8, p_rest, "<parameter=")) |p_start| {
                const p_end = std.mem.indexOfPos(u8, p_rest, p_start, "</parameter>") orelse break;
                const kv = p_rest[p_start + "<parameter=".len .. p_end];
                const key_end = std.mem.indexOfScalar(u8, kv, '>') orelse break;
                const key = std.mem.trim(u8, kv[0..key_end], " \t\r\n");
                const value = std.mem.trim(u8, kv[key_end + 1 ..], " \t\r\n");
                var parsed_val: ?std.json.Value = null;
                if (value.len > 0 and (value[0] == '{' or value[0] == '[')) {
                    parsed_val = std.json.parseFromSliceLeaky(std.json.Value, alloc, value, .{}) catch null;
                }
                if (parsed_val == null) {
                    parsed_val = .{ .string = try alloc.dupe(u8, value) };
                }
                try args_map.put(alloc, try alloc.dupe(u8, key), parsed_val.?);
                p_rest = p_rest[p_end + "</parameter>".len ..];
            }

            const owned_id = try std.fmt.allocPrint(alloc, "call_{d}", .{calls.items.len});
            errdefer alloc.free(owned_id);
            const owned_name = try alloc.dupe(u8, name);
            errdefer alloc.free(owned_name);
            // 单参数且值为对象时直接解包 (hermes 常把整个参数对象塞进一个
            // <parameter=request> 之类的键里, 而 fx 期望扁平参数)
            var final_args = std.json.Value{ .object = args_map };
            if (args_map.count() == 1) {
                var it = args_map.iterator();
                const entry = it.next().?;
                if (entry.value_ptr.* == .object) {
                    final_args = entry.value_ptr.*;
                }
            }
            const owned_args = try std.json.Stringify.valueAlloc(alloc, final_args, .{});
            errdefer alloc.free(owned_args);
            const owned_provider_result = try alloc.dupe(u8, "{}");
            errdefer alloc.free(owned_provider_result);
            try calls.append(alloc, .{
                .id = owned_id,
                .name = owned_name,
                .arguments_json = owned_args,
                .provider_result = owned_provider_result,
                .provenance = .provider_executed,
            });
        }
        rest = rest[block_end + "</tool_call>".len ..];
    }
    try cleaned.appendSlice(alloc, rest);
    const trimmed_content = std.mem.trim(u8, cleaned.items, " \t\r\n");
    return .{ .content = trimmed_content, .calls = calls };
}

/// 递归简化 JSON Schema 以适配 llama.cpp 文法转换:
/// - anyOf/oneOf: 取第一个非 null 分支 (fx 大量 action 对象 + null 备选)
/// - 移除 pattern/minLength/maxLength 等会生成巨型重复规则的约束
fn simplifyJsonSchema(arena: Allocator, v: *std.json.Value) void {
    switch (v.*) {
        .object => |*obj| {
            if (obj.getPtr("anyOf") orelse obj.getPtr("oneOf")) |branches| {
                if (branches.* == .array) {
                    var chosen: ?std.json.Value = null;
                    const desc: ?std.json.Value = obj.get("description");
                    for (branches.array.items) |item| {
                        if (item == .object) {
                            if (item.object.get("type")) |t| {
                                if (t == .string and std.mem.eql(u8, t.string, "null")) continue;
                            }
                        }
                        chosen = item;
                        break;
                    }
                    if (chosen) |c| {
                        var simplified = c;
                        simplifyJsonSchema(arena, &simplified);
                        if (desc) |d| {
                            if (simplified == .object) {
                                simplified.object.put(arena, "description", d) catch {};
                            }
                        }
                        v.* = simplified;
                        return;
                    }
                }
            }
            _ = obj.orderedRemove("pattern");
            _ = obj.orderedRemove("minLength");
            _ = obj.orderedRemove("maxLength");
            if (obj.getPtr("properties")) |props| {
                if (props.* == .object) {
                    var it = props.object.iterator();
                    while (it.next()) |entry| {
                        simplifyJsonSchema(arena, entry.value_ptr);
                    }
                }
            }
            if (obj.getPtr("items")) |it| {
                simplifyJsonSchema(arena, it);
            }
            if (obj.getPtr("additionalProperties")) |ap| {
                if (ap.* == .object) simplifyJsonSchema(arena, ap);
            }
        },
        .array => |*arr| {
            for (arr.items) |*it| {
                simplifyJsonSchema(arena, it);
            }
        },
        else => {},
    }
}
