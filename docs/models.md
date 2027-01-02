# Models and providers

`/model` switches the model, also in the middle of a session. `/thinking` sets the thinking level. The next `den` starts with the model and level that you used last. To always start with the same ones, set them in `/settings`, under `den`. In both lists, `•` marks what you use now, and `default` what you set there.

## A Claude subscription

1. Install [Claude Code](https://code.claude.com/docs) and log in.
2. Run `den --provider claude-code`.

## An API key or a local model

den reads the endpoints from `~/.den/providers.json`:

```json
{
  "$schema": "https://raw.githubusercontent.com/saifymatteo/den/main/schemas/providers.schema.json",
  "providers": {
    "openai": {
      "api": "openai-completions",
      "baseUrl": "https://api.openai.com/v1"
    },
    "ollama": {
      "api": "openai-completions",
      "baseUrl": "http://127.0.0.1:11434/v1",
      "models": [{ "id": "qwen3:8b", "name": "Qwen3 8B", "contextWindow": 40960, "reasoning": true }]
    }
  }
}
```

To add an endpoint:

1. Add it under `providers`. [This example](examples/providers.json) has one of each kind.
2. Type `/reload`.
3. When the endpoint needs a key, type `/settings` and set the key under `http-providers`.
4. Type `/model` and choose a model.

Each provider can have these fields:

| Field | Meaning |
|---|---|
| `api` | `openai-completions` or `anthropic-messages`: the format of the API |
| `baseUrl` | The address, with `/v1` for `openai-completions` and without it for `anthropic-messages` |
| `apiKey` | Where the key is, when it is not in `/settings`: `$NAME` for a variable, or `!command` for what a command prints. den refuses the key itself. |
| `headers` | More headers. A value can be `$NAME` or `!command` too. |
| `models` | The models. Without it, den asks the endpoint. |

⚠ Every command that the agent runs can read the variables in `~/.den/.env`, so a key is safer in `/settings`. To set a variable there, write one `NAME=value` on each line.

The [schema](../schemas/providers.schema.json) has the fields of a model.

## Another kind of API

An extension can add a provider in Lua. See [Providers](extensions.md#providers).
