# OpenCode fixtures

Real responses from the OpenCode 2.3.0 background service, captured on 2026-11-17 with the mock model
(`tools/mock-llm`). Paths were replaced with `/tmp/ensemble-probe` and `/Users/me`. The only key in
`integration-accounts.json` is a fake one (`fake-test-key-not-real`) that was stored and then removed.

- `session.json`, `sessions.json`, `children.json`: `GET /api/session/{id}`, `GET /api/session`, `GET /api/session?parentID=`
- `messages.json`: `GET /api/session/{id}/message?order=asc` for a session that ran a subagent, a synthetic board message,
  write and edit tools (with reasoning), a failing read, an interrupted reply, an attachment and a reasoning reply
- `messages-permission.json`: a session in Ask mode whose shell call was approved once
- `context.json`: `GET /api/session/{id}/context`
- `diff.json`: `GET /api/session/{id}/diff?from=&to=&context=3`
- `models.json`, `model-default.json`, `integrations.json`, `integration-accounts.json`, `mcp.json`, `schedules.json`, `info.json`,
  `locations.json`, `active.json`
- `models-local.json`: `GET /api/model` narrowed to the `ollama` provider, captured on 2026-11-27 from a Mac running
  Ollama 0.40.17 with three tags of one model. Only `qwen2.5-coder:7b` has `capabilities.tools` true; the two base
  tags are completion models. The folder was replaced with `/Users/me`.
- `local/ollama-tags.json`, `ollama-version.json`, `ollama-ps-empty.json`, `ollama-show-7b.json`, `ollama-show-3b-base.json`:
  Ollama 0.40.17's own answers (`GET /api/tags`, `/api/version`, `/api/ps`, `POST /api/show`), captured on 2026-11-27
  from the same Mac. In the two `show` files the long texts (`license`, `modelfile`, `template`, `system`) and the
  tokenizer lists are left out; the modelfile holds a path.
- `local/ollama-tags-cloud.json`: **not a capture.** Two cloud entries written from Ollama's documentation (`remote_model`
  and `remote_host` are the field names OpenCode 2.3.0 decodes), next to one captured local entry.
- `local/lmstudio-v1-models.json`, `local/lmstudio-v0-models.json`: **not captures.** `GET /api/v1/models` and
  `GET /api/v0/models` in the shape of LM Studio's documentation and of the fields OpenCode 2.3.0 decodes, with chat
  models that can and cannot call tools. Kept next to the captures below, which have no chat model; every field the
  captures have is spelled the same here.
- `local/lmstudio-captured-v1-models.json`, `lmstudio-captured-v0-models.json`, `lmstudio-captured-openai-models.json`:
  LM Studio's own answers to `GET /api/v1/models`, `/api/v0/models` and `/v1/models`, captured on 2026-11-27 from a Mac
  whose LM Studio had only its bundled embedding model. `lmstudio-captured-unknown-endpoint.json` is what it answers
  for a path it does not have (`GET /api/tags`): status 200 with an `error` object, not a 404. Its answers carry no
  `Server` header (`X-Powered-By: Express`).
- `events.sse`: the raw `GET /api/event` stream for the same runs (heartbeats included), plus the permission ask and
  reply from the Ask mode session and `filesystem.changed` / `mcp.status.changed` events
