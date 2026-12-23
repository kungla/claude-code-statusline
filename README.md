# claude-code-statusline

A single-file, dependency-light **status line for [Claude Code](https://claude.com/claude-code)** that shows — at a glance — the model you're on (with effort level and context usage), how many tokens you've burned (subagents included), what it's roughly costing you, an estimate of the energy used, and how long you've actually been working.

```
kungla@thinkpad:~/vdev/dream-agents | Opus 5.6 · high · ctx 42% | ⬇️ 1.3M 💾 34.1M ⬆️ 86.8K 💲 ~14.62 (cc 13.90) ⚡ ~1.41kWh 🤖 4 $1.91 ⏳ 58m · 🏃 58m [opus-5-6 $12.71 · sonnet-5-6 $1.91]
```

It's one `bash` script. No Node, no Python, no npm install — just `bash`, `jq`, and `awk`, which you almost certainly already have.

---

## What it shows

Reading the line left to right:

| Segment | Example | Meaning |
|---|---|---|
| **`user@host:cwd`** | `kungla@thinkpad:~/vdev/dream-agents` | Your usual shell prompt context — who, where, which directory. Green user@host, blue path. |
| **`\| model`** | `\| Opus 5.6` | The model the current session is running on. |
| **effort** | `· high` | Current effort level (`low`…`max`), when the model supports it. `· fast` is added when fast mode is on. |
| **ctx** | `· ctx 42%` | How full the context window is, as Claude Code reports it. Since v2.1.336 that is a share of your auto-compact window, not of the model's full window. Turns yellow at 70% and red at 90%. |
| **⬇️ input** | `⬇️ 1.3M` | Real request **input** tokens (prompt + cache *writes*). This is fresh context you sent up. |
| **💾 cache** | `💾 34.1M` | **Cache-read** tokens — the prior context re-submitted on every turn. Shown separately because it's usually huge and would otherwise dwarf the real numbers and look like a bug. It *is* still counted in cost and energy. |
| **⬆️ output** | `⬆️ 86.8K` | **Output** tokens the model generated. |
| **💲 cost** | `💲 ~14.62` | Estimated spend in USD for the whole session, all models combined. The `~` is a reminder it's an estimate. |
| **(cc …)** | `(cc 13.90)` | Claude Code's own cost estimate (`cost.total_cost_usd`), shown dimmed as a cross-check. It resets on `/clear`, so it can be lower than the transcript-based figure. |
| **⚡ energy** | `⚡ ~1.41kWh` | Very rough estimated energy for the session's tokens (Wh, or kWh past 1000). |
| **🤖 agents** | `🤖 4 $1.91` | How many agents the session has used (subagents, in-process teammates and workflow agents) and their share of the 💲 cost. Only appears once an agent has run. |
| **⏳ elapsed** | `⏳ 58m` | Wall-clock time since the first request in this session. |
| **🏃 active** | `🏃 58m` | **Active** time — the same clock minus the stretches where Claude was just waiting on *you* to type. When these two diverge, the gap is your thinking time. |
| **`[ … ]`** | `[opus-5-6 $12.71 · sonnet-5-6 $1.91]` | Per-model cost breakdown, sorted by spend. Only appears when a session touched **2+ models** (e.g. a Haiku or Sonnet subagent under an Opus main thread). |

### Why the token split matters

Claude Code re-sends the growing conversation as **cache-read** tokens on every single turn, so that number climbs into the tens of millions fast. Lumping it in with your input/output would make the "real" traffic invisible. This status line keeps the three separate:

- **⬇️ input** — new stuff you're paying full price for
- **💾 cache** — re-read context, cheap per token but voluminous
- **⬆️ output** — what the model wrote back

All three feed the cost and energy figures.

---

## Install

**1. Requirements** — `bash`, `jq`, and `awk` (gawk or busybox awk both work). Check:

```bash
command -v bash jq awk
```

If `jq` is missing: `brew install jq` (macOS) or `sudo apt install jq` (Debian/Ubuntu).

**2. Grab the script** — drop it wherever you keep Claude Code config:

```bash
curl -fsSL https://raw.githubusercontent.com/kungla/claude-code-statusline/main/statusline.sh \
  -o ~/.claude/statusline-command.sh
chmod +x ~/.claude/statusline-command.sh
```

**3. Point Claude Code at it** — add this to `~/.claude/settings.json`:

```json
{
  "statusLine": {
    "type": "command",
    "command": "bash ~/.claude/statusline-command.sh",
    "refreshInterval": 30
  }
}
```

`refreshInterval` (seconds) is optional. It re-runs the script on a timer so the ⏳ elapsed clock keeps ticking while you're idle; without it the line only updates on session events. Re-runs are cheap because results are cached.

**4. Reload** — start a new Claude Code session (or `/statusline` to reconfigure). Done.

> **Tip:** you can also let Claude Code wire it up for you — run `/statusline` and paste the script path.

---

## How it works

Claude Code pipes a small JSON blob to the status line command on every render (model, cwd, session id, and the path to the session **transcript**). This script:

1. **Reads the transcript** (`transcript_path`) — a JSONL file with one line per turn, each carrying `message.usage` token counts.
2. **Includes subagents.** Subagent turns don't live in the main transcript; they sit in `agent-*.jsonl` files under `<session>/subagents/`, and workflow agents sit deeper, in `subagents/workflows/wf_*/`. The script searches the whole folder so every agent shows up in your totals instead of vanishing. See [Agent teams](#agent-teams) for teammates.
3. **Dedupes by message id** so a turn split across multiple JSONL lines (text + tool_use blocks) is only counted once.
4. **Prices each turn per-model.** Since subagents may run on a cheaper (or pricier) model than your main thread, cost is accumulated separately per model — that's what powers the `[ … ]` breakdown.
5. **Caches the result** keyed on the size + mtime of every transcript file involved. A render only re-parses the JSONL when something actually changed, so the status line stays snappy. (Elapsed time is always recomputed live — only the raw start timestamp is cached, never a frozen "58m".)
6. **Computes active time** by summing the gaps between consecutive turns (main session and agents together) and *excluding* any gap that ends at a genuine human prompt (that gap is you typing). Each gap is capped at 30 minutes so a laptop suspend doesn't get counted as work.

The cost and energy passes are deliberately independent: if a transcript ever has a shape the time logic doesn't expect, only the time segment drops out — your token and cost numbers keep rendering.

---

## Agent teams

- **In-process teammates** (Claude Code's default) run inside the lead's session, so they are expected to count in the lead's 🤖 segment and totals like any other subagent.
- **Split-pane teammates** (tmux or iTerm2) are separate Claude Code sessions with their own transcripts. Each pane shows its own status line and costs; the lead's line does **not** include them. For the team total, add the panes together.

---

## The numbers are estimates

**Cost** is computed from a built-in rate table of Anthropic API list prices (USD per million tokens). Rates change and your plan may differ, so treat the figure as a ballpark, not a bill. Current table (as of December 2026):

| Model | Input | Output | Cache read |
|---|---|---|---|
| Fable / Mythos 5.2 | $8 | $40 | $0.20 |
| Fable / Mythos 5.1 | $10 | $50 | $0.25 |
| Fable / Mythos 5 | $10 | $50 | $1.00 |
| Opus 5.6 / 5.5 | $4 | $20 | $0.20 |
| Opus 5 / 4.5–4.8 | $5 | $25 | $0.50 |
| Opus 4 / 4.1 | $15 | $75 | $1.50 |
| Sonnet 5.6 / 5.5 | $2 | $10 | $0.10 |
| Sonnet 5 | $2 | $10 | $0.20 |
| Sonnet 4.x | $3 | $15 | $0.30 |
| Haiku 5.5 (prompt ≤ 100K) | $0.10 | $0.50 | $0.01 |
| Haiku 5.5 (prompt > 100K) | $0.50 | $2.50 | $0.05 |
| Haiku 4.5 | $1 | $5 | $0.10 |

Cache writes are priced from the input rate: **1.25×** for 5-minute cache entries and **2×** for 1-hour entries, using the per-turn TTL breakdown in the transcript. Turns made in **fast mode** are billed at 2×. **US-only inference** (`inference_geo: "us"`) is billed at 1.1×, server-side web searches at $10 per 1,000, and advisor calls at the advisor model's own rates. Unknown models fall back to Opus 5.6 rates. Haiku 5.5's tier is chosen per request from its total prompt (input + cache reads + cache writes).

**Energy** is an even rougher order-of-magnitude estimate (Wh per million tokens), meant to give a *sense* of scale rather than a measurement:

| Model | Input | Cache read | Output |
|---|---|---|---|
| Opus | 270 | 22 | 5800 |
| Sonnet | 135 | 11 | 2900 |
| Haiku | 68 | 5.5 | 1450 |
| Fable / Mythos | 540 | 43 | 11500 |

Both tables live near the top of `statusline.sh` — edit them to match your pricing or drop the energy segment entirely if it's not your thing.

---

## Customizing

Everything is in one readable file:

- **Change rates / add a model** → the `rates()` function. Specific versions must come before family fallbacks (`sonnet-5-[56]` before `sonnet-5` before `sonnet`).
- **Change or remove energy** → the `energy()` function and the `energy_fmt` block.
- **Trim segments** → the final `printf` at the bottom assembles `base | model | usage | agents | time | per-model`. Drop any variable from it. Effort / fast / ctx are built into `model_seg` near the top; the `(cc …)` cross-check is `cc_str`.
- **Colors** → standard ANSI escapes (`\033[36m` cyan, `\033[2m` dim, etc.).

---

## Compatibility

- **Shell:** `bash` (uses arrays and `[[ ]]`).
- **OS:** Linux and macOS. Uses both GNU and BSD `stat` flag forms with fallback, so it works on both.
- **Fonts:** the emoji render best in a terminal with a decent emoji font (most modern ones). If you prefer plain text, swap the emoji in the two `printf` lines for labels like `in:` / `out:`.

---

## License

[MIT](LICENSE) © Valter Kungla

Contributions welcome — open an issue or PR.
