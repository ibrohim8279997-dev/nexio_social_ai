# AI provider endpoints against official documentation

Checked on 12.11.2026 by reading the providers' own documentation pages. No request was sent to any provider (no keys were used),
so this confirms what the adapters *should* send, not that a live call succeeds.

| Provider | What the adapter sends | Official documentation says | Result |
| --- | --- | --- | --- |
| Anthropic | `GET /v1/models?limit=100&after_id=…`, header `anthropic-version: 2026-10-21`, `x-api-key`; reads `data[].id`, `display_name`, `has_more`, `last_id`; `POST /v1/messages` without `temperature`/`top_p`/`top_k` | `GET /v1/models`, `limit` 1–1000, `after_id`, `has_more`/`last_id`; `anthropic-version` current value `2026-10-21`; that version removes `temperature`, `top_p`, `top_k` (400 on every model); auth is `Authorization: Bearer`, with `x-api-key` kept as a "legacy fallback, still supported" | Matches. `x-api-key` still works; `Authorization: Bearer` is now the primary form. |
| OpenAI | `GET /v1/models` with `Authorization: Bearer` | `GET /v1/models`, Bearer token, response `data[].id` | Matches (OpenAI's own page refused the fetch, so this was confirmed through a search result quoting it). |
| Groq | base `https://api.groq.com/openai` + `/v1/models`, Bearer | base `https://api.groq.com/openai/v1`, `GET /models`, Bearer | Matches. |

## Not verified

- Generation endpoints other than list and chat: OpenAI `/v1/images/generations`, `/v1/audio/speech`, `/v1/videos`. Their payloads were not compared.
- Prices: the app has none built in. Model names come from each provider's own list when a connection is tested, and prices are typed in by the owner, so there is nothing to go stale in the code.
- Anthropic keys that are not tied to one workspace need an `anthropic-workspace-id` header ("required with an API key that isn't scoped to a workspace"). The app does not send it, so such a key will be refused until a workspace field is added to API Manager.

## Possible improvement found

Anthropic's model list returns `capabilities.image_input.supported` and `lifecycle` (`active`, `deprecated`, `retired`). The app could use them to set the vision flag and to hide deprecated models instead of guessing from the model name. Not done yet.

## Sources

- https://platform.claude.com/docs/en/api/models/list
- https://platform.claude.com/docs/en/api/versioning
- https://platform.claude.com/docs/en/api/overview
- https://platform.openai.com/docs/api-reference/models/list
- https://aistudio.google.com/api-reference/models/list-models
- https://console.groq.com/docs/api-reference
