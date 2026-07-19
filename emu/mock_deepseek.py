"""Minimal DeepSeek-compatible mock for testing deepseek.lua in the emulator.
Round 1 (no tool messages yet): streams two tool_calls with the JSON arguments
split across SSE chunks (exercises the client's delta accumulation).
Round 2 (tool results present): streams text echoing the last tool output."""
import json
import time
from http.server import BaseHTTPRequestHandler, HTTPServer


def sse(chunk):
    return b"data: " + json.dumps(chunk).encode() + b"\n\n"


class Handler(BaseHTTPRequestHandler):
    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        auth = self.headers.get("Authorization", "")
        if not auth.startswith("Bearer sk-"):
            payload = json.dumps({"error": {"message": "mock: bad auth"}}).encode()
            self.send_response(401)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(payload)))
            self.end_headers()
            self.wfile.write(payload)
            return

        messages = body["messages"]
        has_tool_results = any(m.get("role") == "tool" for m in messages)
        tool_names = [t["function"]["name"] for t in body.get("tools") or []]
        user_text = next((m["content"] for m in reversed(messages)
                          if m.get("role") == "user"), "")
        sys_text = next((m["content"] for m in messages
                         if m.get("role") == "system"), "")
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.end_headers()

        if body.get("tools") and not has_tool_results and "加" in user_text \
                and "calc_add" in tool_names:
            # skill scenario: call the mounted external skill
            self.wfile.write(sse({"choices": [{"delta": {"tool_calls": [
                {"index": 0, "id": "call_add", "function": {
                    "name": "calc_add", "arguments": '{"a":2,"b":40}'}}]}}]}))
            self.wfile.write(sse({"choices": [{"delta": {}, "finish_reason": "tool_calls"}]}))
        elif body.get("tools") and not has_tool_results and "眼镜" in user_text \
                and "glasses_hud_text" in tool_names:
            self.wfile.write(sse({"choices": [{"delta": {"tool_calls": [
                {"index": 0, "id": "call_hud", "function": {
                    "name": "glasses_hud_text",
                    "arguments": '{"text":"MOCK-HUD","x":10,"y":10,"r":1,"g":1,"b":0}'}}]}}]}))
            self.wfile.write(sse({"choices": [{"delta": {}, "finish_reason": "tool_calls"}]}))
        elif body.get("tools") and not has_tool_results:
            # round 1: ask the client to run oc_list, then oc_invoke
            self.wfile.write(sse({"choices": [{"delta": {"tool_calls": [
                {"index": 0, "id": "call_list",
                 "function": {"name": "oc_list", "arguments": ""}}]}}]}))
            self.wfile.write(sse({"choices": [{"delta": {"tool_calls": [
                {"index": 0, "function": {"arguments": '{"filter":'}}]}}]}))
            self.wfile.write(sse({"choices": [{"delta": {"tool_calls": [
                {"index": 0, "function": {"arguments": '"gpu"}'}}]}}]}))
            self.wfile.write(sse({"choices": [{"delta": {"tool_calls": [
                {"index": 1, "id": "call_res", "function": {
                    "name": "oc_invoke",
                    "arguments": '{"component":"gpu","method":"getResolution","args":[]}'}}]}}]}))
            self.wfile.write(sse({"choices": [{"delta": {}, "finish_reason": "tool_calls"}]}))
        else:
            if has_tool_results:
                last_tool = [m for m in messages if m.get("role") == "tool"][-1]
                sysflag = "Y" if "sys_status" in sys_text else "N"
                reply = "TOOLOK[sys:%s]:%s" % (sysflag, last_tool["content"][:80])
            elif "长文" in user_text:
                reply = "开始。" + "".join(
                    "第%d句:这是一段用来测试超长回复自动转发私聊的文字内容。" % i
                    for i in range(1, 25)) + "结束。"
            else:
                reply = "echo:%s|ctx:%d|model:%s" % (
                    messages[-1]["content"], len(messages), body.get("model"))
            for i in range(0, len(reply), 8):
                self.wfile.write(sse({"choices": [{"delta": {"content": reply[i:i + 8]}}]}))
                self.wfile.flush()
                time.sleep(0.03)
        self.wfile.write(b"data: [DONE]\n\n")
        self.wfile.flush()

    def log_message(self, *a):
        pass


HTTPServer(("127.0.0.1", 18923), Handler).serve_forever()
