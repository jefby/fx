#!/usr/bin/env python3
"""fx → llama-server 适配代理。

fx 的 gateway provider 使用 Vercel AI SDK v5 风格的私有流协议
(text-start/text-delta/tool-call/start-step/finish-step ...),
llama-server 只说标准 OpenAI chat completions。本代理做双向转换:
  请求: {"prompt":[...]} -> {"messages":[...]}, 扁平工具 -> 嵌套格式,
        toolChoice -> tool_choice, 强制 stream=true
  响应: OpenAI chunk 流 -> AI SDK v5 UI message 流 (data: {json}\n\n + [DONE])

监听 127.0.0.1:9921 (仅本机), 上游 127.0.0.1:8080。
"""
import http.client
import json
import sys
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

UPSTREAM_HOST = "127.0.0.1"
UPSTREAM_PORT = int(sys.argv[1]) if len(sys.argv) > 1 else 8080
LISTEN_PORT = int(sys.argv[2]) if len(sys.argv) > 2 else 9921


def sse(obj):
    return b"data: " + json.dumps(obj, ensure_ascii=False).encode() + b"\n\n"


class ChatToAISDK:
    """把 OpenAI chat chunk 流增量转换为 AI SDK v5 UI message 流。"""

    def __init__(self):
        self.started = False
        self.step_started = False
        self.text_id = None
        self.tools = {}       # index -> {"name":..., "args":"", "input_started":bool}

    def _begin(self):
        if not self.started:
            self.started = True
            yield sse({"type": "start", "messageId": f"msg-{int(time.time()*1000)}"})
        if not self.step_started:
            self.step_started = True
            yield sse({"type": "start-step"})

    def feed(self, j):
        out = []
        sys.stderr.write("[evt] in: %s\n" % json.dumps({k:j.get(k) for k in ("choices","usage")}, ensure_ascii=False)[:250])
        choices = j.get("choices") or []
        ch = choices[0] if choices else {}
        delta = ch.get("delta") or {}

        content = delta.get("content")
        if isinstance(content, str) and content:
            out.extend(self._begin())
            if self.text_id is None:
                self.text_id = "txt-0"
                out.append(sse({"type": "text-start", "id": self.text_id}))
            out.append(sse({"type": "text-delta", "id": self.text_id, "delta": content}))

        reasoning = delta.get("reasoning_content")
        if isinstance(reasoning, str) and reasoning:
            out.extend(self._begin())
            out.append(sse({"type": "reasoning-delta", "id": "rsn-0", "delta": reasoning}))

        for tc in delta.get("tool_calls") or []:
            idx = tc.get("index", 0)
            st = self.tools.setdefault(idx, {"name": None, "args": "", "started": False})
            fn = tc.get("function") or {}
            name = tc.get("name") or fn.get("name")
            args = tc.get("arguments") or fn.get("arguments") or ""
            if isinstance(args, dict):
                args = json.dumps(args)
            if name:
                st["name"] = name
            if args:
                st["args"] += args
            if st["name"] and not st["started"]:
                out.extend(self._begin())
                st["tid"] = f"tc-{idx}"
                out.append(sse({"type": "tool-input-start",
                                "id": st["tid"], "toolName": st["name"]}))
                st["started"] = True
            elif st.get("started") and args:
                out.append(sse({"type": "tool-input-delta",
                                "id": st["tid"], "inputDelta": args}))

        finish = ch.get("finish_reason")
        if finish:
            out.extend(self._finalize(finish, j.get("usage")))
        return out

    def _finalize(self, finish, usage):
        out = []
        out.extend(self._begin())
        # 补齐未完成的工具调用
        for idx, st in sorted(self.tools.items()):
            if st.get("started"):
                try:
                    inp = json.loads(st["args"]) if st["args"].strip() else {}
                except json.JSONDecodeError:
                    inp = {}
                out.append(sse({"type": "tool-call", "toolCallId": st["tid"],
                                "toolName": st["name"], "input": inp}))
        if self.text_id is not None:
            out.append(sse({"type": "text-end", "id": self.text_id}))
        out.append(sse({"type": "finish-step"}))
        # 有工具调用时 finishReason 应为 tool-calls, 否则 fx 报 InvalidProviderFinishReason
        reason = "tool-calls" if self.tools else "stop"
        fin = {"type": "finish", "finishReason": {"unified": reason, "raw": reason}}
        if usage:
            fin["totalUsage"] = {
                "inputTokens": usage.get("prompt_tokens", 0),
                "outputTokens": usage.get("completion_tokens", 0),
                "totalTokens": usage.get("total_tokens", 0),
            }
        out.append(sse(fin))
        out.append(b"data: [DONE]\n\n")
        for o in out:
            if isinstance(o, bytes) and b'tool-call' in o or (isinstance(o,bytes) and b'finish' in o):
                sys.stderr.write("[evt] out: %s\n" % o.decode()[:300])
        return out

    def eof(self):
        """上游提前结束时也要给 fx 一个合法收尾。"""
        if not self.started:
            return [sse({"type": "start", "messageId": "msg-eof"}),
                    sse({"type": "start-step"}),
                    sse({"type": "finish-step"}),
                    sse({"type": "finish", "finishReason": {"unified": "error", "raw": "error"}}),
                    b"data: [DONE]\n\n"]
        return self._finalize("stop", None)


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def do_GET(self):
        # 如 /v1/models 等直接透传
        conn = http.client.HTTPConnection(UPSTREAM_HOST, UPSTREAM_PORT, timeout=600)
        conn.request("GET", self.path)
        resp = conn.getresponse()
        data = resp.read()
        self.send_response(resp.status)
        self.send_header("Content-Type", resp.getheader("Content-Type", "application/json"))
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)
        conn.close()

    def do_POST(self):
        n = int(self.headers.get("Content-Length", 0))
        body = self.rfile.read(n)

        obj = json.loads(body)
        if "prompt" in obj and "messages" not in obj:
            obj["messages"] = obj.pop("prompt")
        # AI SDK 消息 -> OpenAI 格式:
        #   assistant 的 {type:tool-call,...} 部件 -> 标准 tool_calls 数组
        #   tool 角色的 {type:tool-result,...} 部件 -> 纯文本 content
        for m in obj.get("messages", []):
            if not isinstance(m, dict):
                continue
            if m["role"] == "assistant" and isinstance(m.get("content"), list):
                calls, texts = [], []
                for part in m["content"]:
                    if isinstance(part, dict) and part.get("type") == "tool-call":
                        calls.append({"id": part.get("toolCallId", f"call_{len(calls)}"),
                                      "type": "function",
                                      "function": {"name": part.get("toolName", ""),
                                                   "arguments": json.dumps(part.get("input") or {})}})
                    elif isinstance(part, dict) and part.get("type") == "text":
                        texts.append(part.get("text", ""))
                if calls:
                    m["tool_calls"] = calls
                    m["content"] = "\n".join(texts) or None
            elif m["role"] == "tool" and isinstance(m.get("content"), list):
                outs = []
                for part in m["content"]:
                    if isinstance(part, dict) and part.get("type") == "tool-result":
                        o_ = part.get("output") or {}
                        outs.append(o_.get("value", "") if isinstance(o_, dict) else str(o_))
                m["content"] = "\n".join(outs)
        # 工具: fx 扁平 {type:function,name..} -> OpenAI 嵌套; 过滤 provider 型
        tools = obj.get("tools")
        if isinstance(tools, list):
            nt = []
            for t in tools:
                if not isinstance(t, dict):
                    continue
                if t.get("type") == "function" and "function" not in t:
                    fn = {k: t[k] for k in ("name", "description", "parameters") if k in t}
                    # fx 把参数 schema 放在 "inputSchema" 字段 (见 fx 源码
                    # src/core/tooling/gateway_schema.zig writeFunctionSchemaOpen),
                    # OpenAI 格式叫 "parameters", 必须改名, 否则 llama.cpp 约束
                    # 文法为空 -> 模型只能生成空 <tool_call>
                    if "inputSchema" in t:
                        fn["parameters"] = t["inputSchema"]
                    fn.setdefault("parameters", {"type": "object", "properties": {}, "required": []})
                    nt.append({"type": "function", "function": fn})
                elif t.get("type") == "function":
                    nt.append(t)
            obj["tools"] = nt
        if "toolChoice" in obj and "tool_choice" not in obj:
            tc = obj.pop("toolChoice")
            # llama-server 只接受字符串; fx 可能发对象(如 {type:auto,...})
            obj["tool_choice"] = tc if isinstance(tc, str) else "auto"
        # Qwen 等模板只允许一条 system 且必须在最前;
        # fx 会发多条散落 system, 合并为一条放到开头
        msgs = obj.get("messages")
        if isinstance(msgs, list):
            systems = [m for m in msgs if m.get("role") == "system"]
            if systems:
                merged = []
                for m in systems:
                    c = m.get("content")
                    if isinstance(c, list):
                        c = "\n".join(p.get("text", "") for p in c if isinstance(p, dict))
                    if c:
                        merged.append(c)
                first = {"role": "system", "content": "\n\n".join(merged)}
                obj["messages"] = [first] + [m for m in msgs if m.get("role") != "system"]
        is_native = bool(obj.pop("fx_native", None))
        if is_native:
            # 原生 zig 提供者: 自己按非流式 JSON 解析, 尊重其 stream 设置
            pass
        else:
            # 官方 fx 不带 stream 字段但按 SSE 解析响应, 强制上游流式返回
            obj.setdefault("stream", True)
        payload = json.dumps(obj, ensure_ascii=False).encode()
        if "/chat/completions" in self.path:
            open("/tmp/last_payload.json","wb").write(payload)

        conn = http.client.HTTPConnection(UPSTREAM_HOST, UPSTREAM_PORT, timeout=600)
        conn.request("POST", self.path, body=payload, headers={
            "Content-Type": "application/json",
            "Accept": "text/event-stream",
            "Authorization": self.headers.get("Authorization", "Bearer sk-none"),
        })
        resp = conn.getresponse()
        ctype = resp.getheader("Content-Type") or ""

        if "event-stream" not in ctype:
            # 非流式响应
            data = resp.read()
            if resp.status == 200 and is_native:
                # 原生 zig 提供者的正常 JSON 响应: 原样透传
                self.send_response(200)
                self.send_header("Content-Type", ctype or "application/json")
                self.send_header("Content-Length", str(len(data)))
                self.end_headers()
                self.wfile.write(data)
                conn.close()
                return
            # 上游出错: 转成 AI SDK 错误收尾
            conv = ChatToAISDK()
            try:
                err = json.loads(data)
                msg = str(err.get("error", {}).get("message", data[:200]))
            except Exception:
                msg = data[:200].decode("utf-8", "replace")
            sys.stderr.write(f"[proxy] upstream non-stream {resp.status}: {msg}\n")
            out = b"".join(conv.eof())
            self.send_response(resp.status if resp.status != 200 else 200)
            self.send_header("Content-Type", "text/event-stream")
            self.send_header("Content-Length", str(len(out)))
            self.end_headers()
            self.wfile.write(out)
            conn.close()
            return

        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Cache-Control", "no-cache")
        self.send_header("Transfer-Encoding", "chunked")
        self.end_headers()

        conv = ChatToAISDK()
        buf, n_ev, t0 = b"", 0, time.time()
        try:
            while True:
                chunk = resp.read(4096)
                if not chunk:
                    break
                buf += chunk
                open("/tmp/raw_upstream.txt","ab").write(chunk)
                while True:
                    i1, i2 = buf.find(b"\n\n"), buf.find(b"\r\n\r\n")
                    idxs = [i for i in (i1, i2) if i != -1]
                    if not idxs:
                        break
                    idx = min(idxs)
                    end = idx + (4 if buf[idx:idx + 4] == b"\r\n\r\n" else 2)
                    event, buf = buf[:end], buf[end:]
                    line = event.strip()
                    if not line.startswith(b"data: "):
                        continue
                    data = line[6:]
                    if data == b"[DONE]":
                        continue
                    try:
                        j = json.loads(data)
                    except json.JSONDecodeError:
                        continue
                    for piece in conv.feed(j):
                        self.wfile.write(f"{len(piece):x}\r\n".encode() + piece + b"\r\n")
                        n_ev += 1
                    self.wfile.flush()
            for piece in conv.eof():
                self.wfile.write(f"{len(piece):x}\r\n".encode() + piece + b"\r\n")
            self.wfile.write(b"0\r\n\r\n")
            self.wfile.flush()
            sys.stderr.write(f"[tmr] done: {n_ev} events in {time.time()-t0:.1f}s\n")
        except BrokenPipeError:
            sys.stderr.write("[tmr] client disconnected\n")
        except Exception as e:
            sys.stderr.write(f"[tmr] error: {e!r}\n")
        finally:
            conn.close()

    def log_message(self, fmt, *args):
        sys.stderr.write("[proxy] " + (fmt % args) + "\n")


if __name__ == "__main__":
    print(f"fx proxy: listen :{LISTEN_PORT} -> {UPSTREAM_HOST}:{UPSTREAM_PORT}", file=sys.stderr)
    ThreadingHTTPServer(("127.0.0.1", LISTEN_PORT), Handler).serve_forever()
