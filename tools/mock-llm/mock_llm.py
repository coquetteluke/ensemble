#!/usr/bin/env python3
"""Scripted OpenAI-compatible chat model for Ensemble tests.

Standard library only (works with the macOS /usr/bin/python3, 3.9+).

Serves:
  GET  /v1/models
  POST /v1/chat/completions   (streaming SSE and plain JSON, text and tool calls)
  POST /v1/images/generations (one small PNG as base64, in the OpenAI images shape)
  GET  /health

With `--flavor ollama` it also answers like an Ollama server: GET /, /api/version, /api/tags, /api/ps and
POST /api/show, and /v1/models lists the same three models. POST /api/create with `from` and `parameters.num_ctx`
makes a copy of one of them in memory (nothing is downloaded or written), which the lists then show.
With `--flavor lmstudio` it also answers GET /api/v1/models and /api/v0/models, /v1/models lists the same models,
and any other GET gets status 200 with an error object, as LM Studio itself answers.
The chat and image routes are the same in every flavor.

Replies come from a script file (JSON). Example:

  {
    "default": {"text": "Mock reply."},
    "rules": [
      {"match": ["hello"], "text": "Hello from the mock model."},
      {"match": ["run the echo"],
       "steps": [
         {"tool": {"name": "bash", "arguments": {"command": "echo hi", "description": "Print hi"}}},
         {"text": "The command printed hi."}
       ]},
      {"match": ["think first"], "reasoning": "Let me think.", "text": "Thought about it."}
    ]
  }

A rule matches when any of its `match` keywords (case-insensitive substrings) appear in the
newest user message. `steps` play in order: step N is used when N assistant messages already
follow that user message (so a tool call step is followed by the next step once the tool result
comes back). Shorthand: `text`, `tool`, `then` (text after the tool) and `reasoning` on the rule.
Each step may set `delay` (seconds between streamed chunks) and `chunks` (how many pieces the
text is split into). Requests without tools (title generation and similar) always get text.

Two more rule keys:
  "model": "mock-2" (or a list): the rule only matches requests for that model id. With no `match`
           it matches every request for that model.
  "status": 429 (with an optional "error" text): answer with that HTTP status and an error body instead
           of a reply, to make a model fail on purpose. A step may set it too, to fail in the middle of a turn.
Image requests use the same rules: `match` is looked for in the prompt.

Every request is appended to the `--log` file as one JSON line when given.
"""

import argparse
import base64
import json
import os
import re
import struct
import sys
import threading
import time
import uuid
import zlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

MODEL_ID = "mock-1"


def ollama_model(name, modified_at, created, size, digest, parameter_size, parameter_count, embedding_length,
                 block_count, tools):
    """One Ollama model, with what `/api/tags`, `/api/show` and `/v1/models` say about it."""
    return {
        "name": name, "modified_at": modified_at, "created": created, "size": size, "digest": digest,
        "parameter_size": parameter_size, "parameter_count": parameter_count, "embedding_length": embedding_length,
        "block_count": block_count,
        "capabilities": ["completion", "tools", "insert"] if tools else ["completion", "insert"],
    }


# Captured from Ollama 0.40.17 on 2026-11-27: three tags of one model, of which only the first can call tools.
OLLAMA_VERSION = "0.40.17"
OLLAMA_CONTEXT = 32768
OLLAMA_MODELS = [
    ollama_model("qwen2.5-coder:7b", "2026-11-23T20:26:32.67602163-05:00", 1795483592, 4683087561,
                 "dae161e27b0e90dd1856c8bb3209201fd6736d8eb66298e75ed87571486f4364", "7.6B", 7615616512, 3584, 28, True),
    ollama_model("qwen2.5-coder:3b-base", "2026-11-23T20:03:33.615722857-05:00", 1795482213, 1929910826,
                 "b71a053ff1b3ed4ad9871c96aa73aa13b9edd2fa0845f9accff14892400c0731", "3.1B", 3085938688, 2048, 36, False),
    ollama_model("qwen2.5-coder:7b-base", "2026-11-23T20:03:10.829494815-05:00", 1795482190, 4683085825,
                 "bd8755145f1c58dcc43bbac9958832257a5c0c65c1bfeca859867ad71f6a9f60", "7.6B", 7615616512, 3584, 28, False),
]


def ollama_details(model, listing):
    details = {"parent_model": "", "format": "gguf", "family": "qwen2", "families": ["qwen2"],
               "parameter_size": model["parameter_size"], "quantization_level": "Q4_K_M"}
    if listing:
        # `/api/tags` adds these three; `/api/show` has the lengths in `model_info` instead.
        details.update({"context_length": OLLAMA_CONTEXT, "embedding_length": model["embedding_length"], "runner": "ggml"})
    return details


def ollama_tags(models=None):
    return {"models": [{
        "name": m["name"], "model": m["name"], "modified_at": m["modified_at"], "size": m["size"], "digest": m["digest"],
        "details": ollama_details(m, True), "capabilities": m["capabilities"]} for m in (models or OLLAMA_MODELS)]}


def ollama_copy(source, name, num_ctx):
    """What `POST /api/create` with `from` makes: the same weights under another name, with its own `num_ctx`. The
    digest is that of the new manifest, so it differs from the source's."""
    copy = dict(source)
    copy["name"] = name
    copy["digest"] = uuid.uuid5(uuid.NAMESPACE_URL, name + "|" + str(num_ctx)).hex * 2
    copy["modified_at"] = time.strftime("%Y-%m-%dT%H:%M:%S-05:00")
    copy["num_ctx"] = num_ctx
    return copy


def ollama_show(name, models=None):
    """The `/api/show` answer for one model, or None. The long texts (license, modelfile, tokenizer lists) are cut."""
    for m in (models or OLLAMA_MODELS):
        if m["name"] != name:
            continue
        answer = {
            "license": "Apache License, Version 2.0 (text left out by the mock)",
            "modelfile": "# Modelfile left out by the mock\nFROM " + name + "\n",
            "template": "{{ .Prompt }}",
            "template_source": "go_template",
            "details": ollama_details(m, False),
            "model_info": {
                "general.architecture": "qwen2", "general.basename": "Qwen2.5-Coder", "general.file_type": 15,
                "general.parameter_count": m["parameter_count"], "general.quantization_version": 2,
                "general.size_label": m["parameter_size"].split(".")[0] + "B", "general.type": "model",
                "qwen2.block_count": m["block_count"], "qwen2.context_length": OLLAMA_CONTEXT,
                "qwen2.embedding_length": m["embedding_length"],
            },
            "capabilities": m["capabilities"],
            "modified_at": m["modified_at"],
        }
        if "tools" in m["capabilities"]:
            answer["system"] = "You are Qwen, created by Alibaba Cloud. You are a helpful assistant."
        if m.get("num_ctx"):
            # Ollama lists a model's own parameters as text, one per line, the name padded to a column.
            answer["parameters"] = "num_ctx                        %d" % m["num_ctx"]
        return answer
    return None


# The example in LM Studio's REST API documentation for `GET /api/v0/models`. Not captured from a running LM Studio.
LMSTUDIO_MODELS = [
    {"id": "qwen2-vl-7b-instruct", "object": "model", "type": "vlm", "publisher": "mlx-community", "arch": "qwen2_vl",
     "compatibility_type": "mlx", "quantization": "4bit", "state": "not-loaded", "max_context_length": 32768},
    {"id": "meta-llama-3.1-8b-instruct", "object": "model", "type": "llm", "publisher": "lmstudio-community",
     "arch": "llama", "compatibility_type": "gguf", "quantization": "Q4_K_M", "state": "not-loaded",
     "max_context_length": 131072},
    {"id": "text-embedding-nomic-embed-text-v1.5", "object": "model", "type": "embeddings", "publisher": "nomic-ai",
     "arch": "nomic-bert", "compatibility_type": "gguf", "quantization": "Q4_0", "state": "not-loaded",
     "max_context_length": 2048},
]


def lmstudio_models():
    """The same three models as `GET /api/v1/models` lists them, the list OpenCode's own LM Studio discovery reads.

    Field names are the ones OpenCode 2.3.0 decodes (`type`, `key`, `display_name`, `architecture`, `loaded_instances`,
    `max_context_length`, `capabilities`) plus those in LM Studio's documentation. Not captured from a running LM Studio.
    """
    extras = {
        "qwen2-vl-7b-instruct": ("Qwen2 VL 7B Instruct", 4, 4680000000, "7B", {"vision": True, "trained_for_tool_use": False}),
        "meta-llama-3.1-8b-instruct": ("Meta Llama 3.1 8B Instruct", 4, 4920000000, "8B", {"vision": False, "trained_for_tool_use": True}),
        "text-embedding-nomic-embed-text-v1.5": ("Nomic Embed Text v1.5", 4, 84000000, None, None),
    }
    models = []
    for m in LMSTUDIO_MODELS:
        name, bits, size, params, capabilities = extras[m["id"]]
        entry = {
            "type": "embedding" if m["type"] == "embeddings" else "llm", "publisher": m["publisher"], "key": m["id"],
            "display_name": name, "architecture": m["arch"],
            "quantization": {"name": m["quantization"], "bits_per_weight": bits}, "size_bytes": size, "params_string": params,
            "loaded_instances": [], "max_context_length": m["max_context_length"], "format": m["compatibility_type"],
        }
        if capabilities is not None:
            entry["capabilities"] = capabilities
        models.append(entry)
    return {"models": models}


def openai_models(flavor, ollama_models=None):
    """The `/v1/models` list: the flavor's own models, or the one mock model."""
    if flavor == "ollama":
        entries = [{"id": m["name"], "object": "model", "created": m["created"], "owned_by": "library"}
                   for m in (ollama_models or OLLAMA_MODELS)]
    elif flavor == "lmstudio":
        entries = [{"id": m["id"], "object": "model", "owned_by": "organization_owner"} for m in LMSTUDIO_MODELS]
    else:
        entries = [{"id": MODEL_ID, "object": "model", "created": 0, "owned_by": "mock"}]
    return {"object": "list", "data": entries}


def png_bytes(width=8, height=8, rgb=(139, 124, 246)):
    """A valid PNG of one colour."""
    def chunk(kind, data):
        body = kind + data
        return struct.pack(">I", len(data)) + body + struct.pack(">I", zlib.crc32(body) & 0xFFFFFFFF)
    row = b"\x00" + bytes(rgb) * width
    header = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header) + chunk(b"IDAT", zlib.compress(row * height, 9)) + chunk(b"IEND", b"")


class Script(object):
    def __init__(self, path):
        self.path = path
        self.mtime = None
        self.data = {"default": {"text": "Mock reply."}, "rules": []}
        self.lock = threading.Lock()
        self.reload()

    def reload(self):
        if not self.path:
            return
        try:
            mtime = os.path.getmtime(self.path)
        except OSError:
            return
        if mtime == self.mtime:
            return
        with open(self.path, "r", encoding="utf-8") as f:
            self.data = json.load(f)
        self.mtime = mtime

    def rules(self):
        with self.lock:
            self.reload()
            return list(self.data.get("rules", [])), dict(self.data.get("default", {"text": "Mock reply."}))


def message_text(message):
    content = message.get("content")
    if content is None:
        return ""
    if isinstance(content, str):
        return content
    parts = []
    for part in content:
        if isinstance(part, dict):
            if part.get("type") == "text":
                parts.append(part.get("text", ""))
        elif isinstance(part, str):
            parts.append(part)
    return "\n".join(parts)


def rule_steps(rule):
    if "steps" in rule:
        return list(rule["steps"])
    if "status" in rule:
        return [failure_step(rule)]
    steps = []
    if "tool" in rule:
        first = {"tool": rule["tool"]}
        if "reasoning" in rule:
            first["reasoning"] = rule["reasoning"]
        if "delay" in rule:
            first["delay"] = rule["delay"]
        steps.append(first)
        steps.append({"text": rule.get("then", "Done.")})
    else:
        step = {"text": rule.get("text", "")}
        for key in ("reasoning", "delay", "chunks"):
            if key in rule:
                step[key] = rule[key]
        steps.append(step)
    return steps


def failure_step(rule):
    step = {"status": rule["status"]}
    if "error" in rule:
        step["error"] = rule["error"]
    return step


def rule_matches(rule, lowered, model):
    """Whether a rule answers a request: its `model` (when set) is the request's model, and one of its `match`
    words is in the text. A rule with a `model` and no `match` answers every request for that model."""
    wanted = rule.get("model")
    if wanted is not None:
        if isinstance(wanted, str):
            wanted = [wanted]
        if model not in wanted:
            return False
    keywords = rule.get("match")
    if keywords is None:
        return wanted is not None
    if isinstance(keywords, str):
        keywords = [keywords]
    return any(k.lower() in lowered for k in keywords)


def first_match(script, text, model):
    rules, default = script.rules()
    lowered = text.lower()
    for rule in rules:
        if rule_matches(rule, lowered, model):
            return rule, default
    return None, default


OWN_WORKTREE = re.compile(r"Work only in your own git worktree: (\S+)")
ANY_WORKTREE = re.compile(r"\.ensemble/worktrees/[A-Za-z0-9._-]+")


def worktree_in(body):
    """The room worktree this conversation is about, as `.ensemble/worktrees/<folder>`, or None.

    Room worktree folders end in random id suffixes, so scripts write `{{worktree}}` instead of a fixed path.
    The agent's own brief wins; otherwise the newest worktree path any message mentions (a subagent's prompt).
    """
    texts = [message_text(m) for m in body.get("messages", [])]
    for pattern in (OWN_WORKTREE, ANY_WORKTREE):
        for text in reversed(texts):
            found = pattern.findall(text)
            if found:
                match = ANY_WORKTREE.search(found[-1])
                if match:
                    return match.group(0)
    return None


def fill_placeholders(value, body):
    if isinstance(value, str):
        if "{{worktree}}" in value:
            worktree = worktree_in(body)
            if worktree is not None:
                return value.replace("{{worktree}}", worktree)
        return value
    if isinstance(value, list):
        return [fill_placeholders(v, body) for v in value]
    if isinstance(value, dict):
        return {k: fill_placeholders(v, body) for k, v in value.items()}
    return value


def choose_step(script, body):
    return fill_placeholders(choose_step_raw(script, body), body)


def choose_step_raw(script, body):
    messages = body.get("messages", [])
    has_tools = bool(body.get("tools"))
    last_user_index = None
    for i in range(len(messages) - 1, -1, -1):
        if messages[i].get("role") == "user":
            last_user_index = i
            break
    user_text = message_text(messages[last_user_index]) if last_user_index is not None else ""
    assistant_after = 0
    if last_user_index is not None:
        assistant_after = sum(1 for m in messages[last_user_index + 1:] if m.get("role") == "assistant")

    chosen, default = first_match(script, user_text, body.get("model"))

    if not has_tools:
        # A rule that fails as a whole fails requests without tools too.
        if chosen is not None and "status" in chosen:
            return failure_step(chosen)
        # Title generation and other helper calls: answer with plain text.
        if chosen is not None and chosen.get("title"):
            return {"text": chosen["title"]}
        return {"text": default.get("title", "Mock session")}

    if chosen is None:
        steps = rule_steps(default)
    else:
        steps = rule_steps(chosen)
    if not steps:
        return {"text": ""}
    index = min(assistant_after, len(steps) - 1)
    if assistant_after >= len(steps):
        # Past the end of the script: finish with the last text step or a short default.
        last = steps[-1]
        if "tool" in last:
            return {"text": default.get("text", "Done.")}
        return last
    return steps[index]


def choose_image_failure(script, body):
    """The failure a rule asks for on this image request, or None when it gets a picture."""
    chosen, _ = first_match(script, str(body.get("prompt") or ""), body.get("model"))
    if chosen is not None and "status" in chosen:
        return failure_step(chosen)
    return None


def split_text(text, chunks):
    if not text:
        return []
    chunks = max(1, int(chunks))
    size = max(1, (len(text) + chunks - 1) // chunks)
    return [text[i:i + size] for i in range(0, len(text), size)]


def usage_for(body, completion_text):
    prompt_chars = len(json.dumps(body.get("messages", [])))
    prompt_tokens = max(1, prompt_chars // 4)
    completion_tokens = max(1, len(completion_text) // 4)
    return {
        "prompt_tokens": prompt_tokens,
        "completion_tokens": completion_tokens,
        "total_tokens": prompt_tokens + completion_tokens,
    }


class Handler(BaseHTTPRequestHandler):
    server_version = "MockLLM/1.0"
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt, *args):
        if self.server.verbose:
            sys.stderr.write("mock-llm: " + (fmt % args) + "\n")

    def _send_json(self, status, payload):
        data = json.dumps(payload).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def _send_text(self, status, text):
        data = text.encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "text/plain; charset=utf-8")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def _send_failure(self, step):
        """A rule's `status`: that HTTP status with an OpenAI-style error body."""
        try:
            status = int(step.get("status"))
        except (TypeError, ValueError):
            status = 500
        if status < 400 or status > 599:
            status = 500
        message = step.get("error") or "Mock failure with status %d." % status
        self._send_json(status, {"error": {"message": message, "type": "mock_error", "code": status}})

    def do_GET(self):
        path = self.path.split("?")[0].rstrip("/")
        flavor = self.server.flavor
        if flavor == "ollama" and path == "":
            self._send_text(200, "Ollama is running")
        elif flavor == "ollama" and path == "/api/version":
            self._send_json(200, {"version": OLLAMA_VERSION})
        elif flavor == "ollama" and path == "/api/tags":
            self._send_json(200, ollama_tags(self.server.ollama_models()))
        elif flavor == "ollama" and path == "/api/ps":
            # The list of loaded models. The mock never loads one.
            self._send_json(200, {"models": []})
        elif flavor == "lmstudio" and path == "/api/v1/models":
            self._send_json(200, lmstudio_models())
        elif flavor == "lmstudio" and path == "/api/v0/models":
            self._send_json(200, {"object": "list", "data": LMSTUDIO_MODELS})
        elif path in ("/health", ""):
            self._send_json(200, {"ok": True})
        elif path == "/v1/models" or (flavor == "openai" and path.endswith("/models")):
            # Without a flavor any path ending in /models lists the mock model. A flavor answers like the real
            # server: only its own paths.
            self._send_json(200, openai_models(flavor, self.server.ollama_models()))
        elif flavor == "lmstudio":
            # LM Studio answers a path it does not have with status 200 and an error object (captured from LM Studio
            # on 2026-11-27), not with a 404.
            self._send_json(200, {"error": "Unexpected endpoint or method. (GET %s)" % self.path.split("?")[0]})
        else:
            self._send_json(404, {"error": {"message": "not found: " + self.path}})

    def do_POST(self):
        length = int(self.headers.get("Content-Length") or 0)
        raw = self.rfile.read(length) if length else b"{}"
        try:
            body = json.loads(raw.decode("utf-8") or "{}")
        except ValueError:
            self._send_json(400, {"error": {"message": "bad json"}})
            return
        self.server.record(self.path, body)
        path = self.path.split("?")[0].rstrip("/")
        if self.server.flavor == "ollama" and path == "/api/show":
            self._ollama_show(body)
            return
        if self.server.flavor == "ollama" and path == "/api/create":
            self._ollama_create(body)
            return
        if path.endswith("/images/generations"):
            self._image(body)
            return
        if not path.endswith("/chat/completions"):
            self._send_json(404, {"error": {"message": "unsupported path: " + self.path}})
            return
        step = choose_step(self.server.script, body)
        if "status" in step:
            self._send_failure(step)
        elif body.get("stream"):
            self._stream(body, step)
        else:
            self._complete(body, step)

    def _ollama_show(self, body):
        name = body.get("model") or body.get("name") or ""
        answer = ollama_show(name, self.server.ollama_models())
        if answer is None:
            self._send_json(404, {"error": "model '%s' not found" % name})
        else:
            self._send_json(200, answer)

    def _ollama_create(self, body):
        """`POST /api/create` the way a copy is made from a model that is already there: `model` is the new name, `from`
        the existing model, `parameters` the new model's own parameters. With `stream: false` Ollama answers once with
        `{"status": "success"}`. Only copies are made here: anything that would download or read files is refused."""
        name = body.get("model") or body.get("name") or ""
        source_name = body.get("from") or ""
        parameters = body.get("parameters") or {}
        if not name:
            self._send_json(400, {"error": "a model name is required"})
            return
        if not source_name or body.get("files") or body.get("modelfile"):
            self._send_json(400, {"error": "the mock only makes copies of existing models with from"})
            return
        source = next((m for m in self.server.ollama_models() if m["name"] == source_name), None)
        if source is None:
            self._send_json(404, {"error": "model '%s' not found" % source_name})
            return
        try:
            num_ctx = int(parameters.get("num_ctx") or 0)
        except (TypeError, ValueError):
            num_ctx = 0
        self.server.add_ollama_copy(ollama_copy(source, name, num_ctx or None))
        if body.get("stream") is False:
            self._send_json(200, {"status": "success"})
        else:
            # Ollama streams its progress as JSON lines when `stream` is not false.
            data = b"".join(json.dumps(line).encode("utf-8") + b"\n" for line in (
                {"status": "using existing layer sha256:" + source["digest"]}, {"status": "writing manifest"}, {"status": "success"}))
            self.send_response(200)
            self.send_header("Content-Type", "application/x-ndjson")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)

    def _image(self, body):
        """`POST /v1/images/generations`: one small PNG as base64, whatever size or count was asked for."""
        failure = choose_image_failure(self.server.script, body)
        if failure is not None:
            self._send_failure(failure)
            return
        picture = base64.b64encode(png_bytes()).decode("ascii")
        self._send_json(200, {"created": int(time.time()), "data": [{"b64_json": picture}]})

    def _complete(self, body, step):
        completion_id = "chatcmpl-" + uuid.uuid4().hex[:12]
        message = {"role": "assistant", "content": None}
        finish = "stop"
        text = ""
        if "tool" in step:
            tool = step["tool"]
            message["tool_calls"] = [{
                "id": "call_" + uuid.uuid4().hex[:12],
                "type": "function",
                "function": {"name": tool["name"], "arguments": json.dumps(tool.get("arguments", {}))},
            }]
            finish = "tool_calls"
        else:
            text = step.get("text", "")
            message["content"] = text
        if step.get("reasoning"):
            message["reasoning_content"] = step["reasoning"]
        self._send_json(200, {
            "id": completion_id,
            "object": "chat.completion",
            "created": int(time.time()),
            "model": body.get("model", MODEL_ID),
            "choices": [{"index": 0, "message": message, "finish_reason": finish}],
            "usage": usage_for(body, text),
        })

    def _write_event(self, payload):
        data = "data: " + json.dumps(payload) + "\n\n"
        self.wfile.write(data.encode("utf-8"))
        self.wfile.flush()

    def _stream(self, body, step):
        completion_id = "chatcmpl-" + uuid.uuid4().hex[:12]
        created = int(time.time())
        model = body.get("model", MODEL_ID)
        delay = float(step.get("delay", 0.02))

        def chunk(delta, finish=None, usage=None):
            payload = {
                "id": completion_id,
                "object": "chat.completion.chunk",
                "created": created,
                "model": model,
                "choices": [{"index": 0, "delta": delta, "finish_reason": finish}],
            }
            if usage is not None:
                payload["usage"] = usage
            return payload

        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Cache-Control", "no-cache")
        self.send_header("Connection", "close")
        self.end_headers()
        self.close_connection = True
        try:
            self._write_event(chunk({"role": "assistant", "content": ""}))
            if step.get("reasoning"):
                for piece in split_text(step["reasoning"], 3):
                    time.sleep(delay)
                    self._write_event(chunk({"reasoning_content": piece}))
            text = ""
            if "tool" in step:
                tool = step["tool"]
                call_id = "call_" + uuid.uuid4().hex[:12]
                args = json.dumps(tool.get("arguments", {}))
                self._write_event(chunk({"tool_calls": [{
                    "index": 0, "id": call_id, "type": "function",
                    "function": {"name": tool["name"], "arguments": ""}}]}))
                for piece in split_text(args, 3):
                    time.sleep(delay)
                    self._write_event(chunk({"tool_calls": [{"index": 0, "function": {"arguments": piece}}]}))
                finish = "tool_calls"
            else:
                text = step.get("text", "")
                for piece in split_text(text, step.get("chunks", 4)):
                    time.sleep(delay)
                    self._write_event(chunk({"content": piece}))
                finish = "stop"
            self._write_event(chunk({}, finish=finish))
            self._write_event({
                "id": completion_id, "object": "chat.completion.chunk", "created": created, "model": model,
                "choices": [], "usage": usage_for(body, text)})
            self.wfile.write(b"data: [DONE]\n\n")
            self.wfile.flush()
        except (BrokenPipeError, ConnectionResetError):
            # The client stopped reading (interrupt). Nothing else to do.
            pass


class MockServer(ThreadingHTTPServer):
    daemon_threads = True

    def __init__(self, address, script, log_path, verbose, flavor="openai"):
        ThreadingHTTPServer.__init__(self, address, Handler)
        self.script = script
        self.log_path = log_path
        self.verbose = verbose
        self.flavor = flavor
        self.log_lock = threading.Lock()
        # Copies made through `POST /api/create`, in memory only.
        self.ollama_copies = []
        self.copies_lock = threading.Lock()

    def ollama_models(self):
        with self.copies_lock:
            copies = list(self.ollama_copies)
        return OLLAMA_MODELS + [c for c in copies if c["name"] not in {m["name"] for m in OLLAMA_MODELS}]

    def add_ollama_copy(self, copy):
        with self.copies_lock:
            self.ollama_copies = [c for c in self.ollama_copies if c["name"] != copy["name"]] + [copy]

    def record(self, path, body):
        if not self.log_path:
            return
        with self.log_lock:
            with open(self.log_path, "a", encoding="utf-8") as f:
                f.write(json.dumps({"time": time.time(), "path": path, "body": body}) + "\n")


def main():
    parser = argparse.ArgumentParser(description="Scripted OpenAI-compatible mock model")
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--port", type=int, default=0, help="0 picks a free port")
    parser.add_argument("--script", help="JSON script file (reloaded when it changes)")
    parser.add_argument("--port-file", help="write the chosen port to this file once listening")
    parser.add_argument("--log", help="append every request body to this file (JSON lines)")
    parser.add_argument("--verbose", action="store_true")
    parser.add_argument("--flavor", choices=["openai", "ollama", "lmstudio"], default="openai",
                        help="also answer like an Ollama or LM Studio server (default: OpenAI-compatible only)")
    args = parser.parse_args()

    server = MockServer((args.host, args.port), Script(args.script), args.log, args.verbose, args.flavor)
    port = server.server_address[1]
    if args.port_file:
        tmp = args.port_file + ".tmp"
        with open(tmp, "w") as f:
            f.write(str(port))
        os.rename(tmp, args.port_file)
    sys.stderr.write("mock-llm listening on http://%s:%d/v1\n" % (args.host, port))
    sys.stderr.flush()
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()


if __name__ == "__main__":
    main()
