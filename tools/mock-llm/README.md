# mock-llm

A scripted OpenAI-compatible chat model for tests. No keys, no network, no cost. Python 3 standard library only
(the macOS `/usr/bin/python3` works).

```bash
/usr/bin/python3 tools/mock-llm/mock_llm.py --port 47811 --script tools/mock-llm/test-script.json --log /tmp/mock.jsonl
```

- `GET /v1/models`, `POST /v1/chat/completions` (streaming SSE and plain JSON, text, reasoning and tool calls).
- `POST /v1/images/generations` answers `{"created": ..., "data": [{"b64_json": "..."}]}` with one 8 x 8 PNG, whatever
  size or count is asked for.
- `--port 0` picks a free port; `--port-file FILE` writes the chosen port once it is listening.
- `--log FILE` appends every request body as one JSON line (handy to see what OpenCode sends).
- `--flavor ollama` or `--flavor lmstudio` also answers like that local server (see below).
- The script file is reloaded when it changes.

## Script format

```json
{
  "default": {"text": "Mock reply.", "title": "Mock session"},
  "rules": [
    {"match": ["hello"], "text": "Hello from the mock model."},
    {"match": ["run the echo"], "tool": {"name": "shell", "arguments": {"command": "echo hi"}}, "then": "It printed hi."},
    {"match": ["think first"], "reasoning": "Let me think.", "text": "Done thinking."},
    {"match": ["several steps"], "steps": [
      {"tool": {"name": "read", "arguments": {"path": "README.md"}}},
      {"tool": {"name": "shell", "arguments": {"command": "ls"}}},
      {"text": "Read and listed."}
    ]},
    {"match": ["go slow"], "text": "A long reply.", "chunks": 40, "delay": 0.5}
  ]
}
```

A rule matches when one of its `match` words appears (case-insensitive) in the newest user message. OpenCode sends
synthetic messages and subagent reports (`<subagent ...>`) as user messages too. Step N of a rule plays when N
assistant messages already follow that user message, so a tool call is followed by the next step once the tool result
comes back. Requests without tools (OpenCode's title generator) always get `default.title`.

OpenCode 2.3 tool names: `shell` (not `bash`), `subagent` (args `agent`, `description`, `prompt`), `edit`
(`path`, `oldString`, `newString`), `write` (`path`, `content`), `read` (`path`), `glob`, `grep`, `webfetch`,
`websearch`, `question`, `skill`, `execute`.

### Answering by model, and failing on purpose

```json
{
  "rules": [
    {"model": "broken-1", "status": 503, "error": "The model is overloaded."},
    {"match": ["limit"], "status": 429, "error": "Rate limit reached."},
    {"match": ["hello"], "model": "mock-2", "text": "Hello from mock two."},
    {"match": ["hello"], "text": "Hello from the mock model."},
    {"match": ["halfway"], "steps": [
      {"tool": {"name": "shell", "arguments": {"command": "ls"}}},
      {"status": 500, "error": "Failed after the tool call."}
    ]}
  ]
}
```

- `model` (one id or a list): the rule only matches requests for that model id, as the request names it (`mock-1`,
  not `mock/mock-1`). With no `match` it matches every request for that model. The first matching rule wins, so put a
  rule for one model above the general one.
- `status`: the answer is that HTTP status (400 to 599, anything else becomes 500) with the body
  `{"error": {"message": <error>, "type": "mock_error", "code": <status>}}`, for streaming requests too. On a rule
  it also fails requests without tools (the title generator), so the whole model fails. On a step it fails that step
  only.
- Image requests use the same rules: `match` is looked for in the `prompt`, and only `model` and `status` matter.
  Any other match gets the picture.

## Local server flavors

The chat and image routes are the same in every flavor. A flavor adds the server's own routes and makes `/v1/models`
list the flavor's models instead of `mock-1`. Other paths answer as on the real servers: 404 on Ollama, status 200 with
`{"error": "Unexpected endpoint or method. (GET /path)"}` on LM Studio (captured from LM Studio on 2026-11-27).

`--flavor ollama`, from answers captured from Ollama 0.40.17 on 2026-11-27 (three tags of one model, of which only
`qwen2.5-coder:7b` has the `tools` capability):

- `GET /` answers the text `Ollama is running`.
- `GET /api/version` answers `{"version": "0.40.17"}`.
- `GET /api/tags` lists `qwen2.5-coder:7b`, `qwen2.5-coder:3b-base` and `qwen2.5-coder:7b-base` with `size`, `digest`,
  `modified_at`, `details` (with `context_length`) and `capabilities`.
- `GET /api/ps` answers `{"models": []}`: nothing is ever loaded.
- `POST /api/show` with `{"model": ...}` answers `capabilities`, `details`, `model_info` (ten of its keys, among them
  `qwen2.context_length`), `modified_at`, `template_source`, and `system` for the chat model. The long texts
  (`license`, `modelfile`, `template`, the tokenizer lists) are cut short. An unknown model answers 404 with
  `{"error": "model 'x' not found"}`.
- `POST /api/create` with `model` (the new name), `from` (one of the models above) and `parameters.num_ctx` makes a
  copy in memory, as Ollama does from the same weights without a download. With `"stream": false` it answers
  `{"status": "success"}`, else three JSON lines of progress. The copy then shows in `/api/tags`, `/v1/models` and
  `/api/show` (with `parameters` holding its `num_ctx` line). An unknown `from` answers 404; a request with `files` or
  `modelfile` is refused: the mock makes copies only.

`--flavor lmstudio`:

- `GET /api/v0/models` answers the three models of the example in LM Studio's REST API documentation (`id`, `object`,
  `type` of `vlm`, `llm` or `embeddings`, `publisher`, `arch`, `compatibility_type`, `quantization`, `state`,
  `max_context_length`). Written from LM Studio's documentation; a capture from LM Studio on 2026-11-27 (only its
  bundled embedding model, `Packages/EnsembleKit/Tests/EnsembleKitTests/Fixtures/local/lmstudio-captured-*`) has the
  same fields, and `owned_by` in `/v1/models` is `organization_owner` there too.
- `GET /api/v1/models` answers the same three models in the newer shape, the list OpenCode's own LM Studio discovery
  reads: `{"models": [...]}` with `type` (`llm` or `embedding`), `publisher`, `key`, `display_name`, `architecture`,
  `quantization` (`name`, `bits_per_weight`), `size_bytes`, `params_string`, `loaded_instances` (always empty),
  `max_context_length`, `format` and, for the two chat models, `capabilities` (`vision`, `trained_for_tool_use`). Only
  `meta-llama-3.1-8b-instruct` is trained for tool use. The field names are the ones OpenCode 2.3.0 decodes plus
  those in LM Studio's documentation. The capture has every one of them except `architecture` and `capabilities`,
  which its embedding model leaves out.

## Registering it with OpenCode

Put an `opencode.json` in the project folder (see `opencode.json.example`, replace `PORT`). OpenCode reads
`opencode.json(c)` from the session's folder and every parent folder, so nothing global changes. The model is
then `mock/mock-1`. The example also turns on `experimental.schedules`, which the schedule API needs.

The example also registers an image model, `mock-image/mock-image-1` (`"type": "image"`, package
`@opencode/ai/providers/openai-compatible/images`). OpenCode lists it under `GET /api/model?types=image` and keeps it
out of the chat model list (checked against OpenCode 2.3.0).

`POST /api/experimental/generate/image` uses the server's base configuration only, so the image model must be in the
server's own config, not in a project's `opencode.json`: the live tests start a private `opencode serve` with
`OPENCODE_CONFIG` pointing at this example (`ImageGenerationLiveTests`). Captured with `--log` from OpenCode 2.3.0 on
2026-11-27, for `{"model": mock-image/mock-image-1, "prompt": "A red fox in snow", "aspect": "16:9", "resolution": "1K"}`:
the package sends `POST /v1/images/generations` with
`{"model": "mock-image-1", "prompt": "A red fox in snow", "response_format": "b64_json", "size": "1360x768"}`, and
OpenCode answers with the picture as `image/png` and no `cost` or `tokens`. A chat model asked for a picture gets
"mock/mock-1 is a chat model, not a image model"; an unknown one gets "Model not found: nobody/none".

The live tests (`scripts/test-live.sh`) start the mock on a free port and write this config into a temporary folder.
