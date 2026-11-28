#!/usr/bin/env bash
# Claude Code statusline: user@host:cwd | model · effort · ctx% | tokens (in/out incl. subagents) | est. cost
input=$(cat)

cwd=$(echo "$input" | jq -r '.workspace.current_dir // .cwd // empty')
[ -z "$cwd" ] && cwd=$(pwd)

model_name=$(echo "$input" | jq -r '.model.display_name // .model.id // "unknown"')
transcript_path=$(echo "$input" | jq -r '.transcript_path // empty')

# Extra fields Claude Code provides directly (all optional; absent on older
# versions or before the first API response). Joined with \x1f, not a tab:
# read collapses runs of whitespace IFS, which would shift empty fields.
IFS=$'\x1f' read -r effort fast ctx_pct cc_cost <<< "$(echo "$input" | jq -r '[
  (.effort.level // ""),
  (if .fast_mode == true then "1" else "" end),
  (.context_window.used_percentage // "" | tostring),
  (.cost.total_cost_usd // "" | tostring)
] | join("\u001f")')"

# Separator and color escapes are real bytes ($'...'), so model_seg is
# printed with %s: the model name and effort come from untrusted JSON and
# must not have their backslash sequences interpreted (%b would turn a
# literal "\033" in display_name into a terminal escape).
dot=$'\302\267'
model_seg="$model_name"
[ -n "$effort" ] && model_seg="$model_seg $dot $effort"
[ -n "$fast" ] && model_seg="$model_seg $dot fast"
if [[ "$ctx_pct" =~ ^[0-9.]+$ ]]; then
  ctx_int=$(awk -v p="$ctx_pct" 'BEGIN { printf "%d", p + 0.5 }')
  # Yellow from 70%, red from 90% so a nearly full context stands out.
  ctx_color='36'
  [ "$ctx_int" -ge 70 ] && ctx_color='33'
  [ "$ctx_int" -ge 90 ] && ctx_color='31'
  model_seg="$model_seg $dot "$'\033['"${ctx_color}mctx ${ctx_int}%"$'\033[36m'
fi

# --- base segment: user@host:cwd (unchanged colors) ---
base=$(printf '\033[01;32m%s@%s\033[00m:\033[01;34m%s\033[00m' "$(whoami)" "$(hostname -s)" "$cwd")

usage_str=""
time_str=""
pm_str=""

if [ -n "$transcript_path" ] && [ -f "$transcript_path" ] && command -v jq >/dev/null 2>&1; then
  cache_dir="$HOME/.claude/statusline-cache"
  mkdir -p "$cache_dir" 2>/dev/null
  session_id=$(echo "$input" | jq -r '.session_id // "default"')
  # session_id comes from the input JSON: keep only filename-safe characters
  # so a crafted id like "../../x" can't write outside the cache dir. Real
  # ids are UUIDs and pass through unchanged.
  session_id="${session_id//[^A-Za-z0-9_-]/_}"
  cache_file="$cache_dir/${session_id}.cache"

  # Subagent turns are NOT in the main session jsonl - they live in sibling
  # files under <session-dir>/subagents/agent-*.jsonl (same line shape:
  # .message.usage / .message.model / .message.id). Collect all of them.
  files=("$transcript_path")
  subagent_dir="${transcript_path%.jsonl}/subagents"
  if [ -d "$subagent_dir" ]; then
    for f in "$subagent_dir"/*.jsonl; do
      [ -e "$f" ] && files+=("$f")
    done
  fi

  # Cache key must cover every file so a subagent finishing (or a new
  # subagent file appearing) invalidates the cache too. The version prefix
  # is bumped whenever the field layout or pricing changes so stale cache
  # lines are recomputed (v4: 8 fields; v5: Claude 5 pricing + 1h writes;
  # v6: Opus 4 / 4.1 at $15/$75).
  key="v6:"
  for f in "${files[@]}"; do
    fsize=$(stat -c '%s' "$f" 2>/dev/null || stat -f '%z' "$f" 2>/dev/null)
    fmtime=$(stat -c '%Y' "$f" 2>/dev/null || stat -f '%m' "$f" 2>/dev/null)
    key="${key}${f}:${fsize}:${fmtime};"
  done

  result=""
  cached_result=""
  if [ -f "$cache_file" ]; then
    cached_key=$(sed -n '1p' "$cache_file")
    cached_result=$(sed -n '2p' "$cache_file")
    if [ "$cached_key" = "$key" ]; then
      result="$cached_result"
    fi
  fi

  if [ -z "$result" ]; then
    # Single streaming pass over the main transcript plus every subagent
    # transcript file collected above, deduped by message id so a message
    # that spans multiple JSONL lines (text + tool_use blocks) is only
    # counted once. Cost is accumulated per-model since subagents may run on
    # a cheaper/pricier model than the main thread.
    cost_result=$(jq -n -r '
      # $/MTok list prices (input, output, cache read). Cache writes are
      # derived: 1.25x input for 5-minute TTL, 2x input for 1-hour TTL.
      # Order matters: specific versions must match before family fallbacks
      # (e.g. "sonnet-5-5" before "sonnet-5", "opus-5-5" before "opus").
      # $p = total prompt tokens for the request (Haiku 5.5 is tiered).
      def rates(model; $p):
        if   (model|test("(fable|mythos)-5-2";"i")) then {i:8,   o:40,  cr:0.20}
        elif (model|test("(fable|mythos)-5-1";"i")) then {i:10,  o:50,  cr:0.25}
        elif (model|test("fable|mythos";"i"))       then {i:10,  o:50,  cr:1.00}
        elif (model|test("opus-5-5";"i"))           then {i:4,   o:20,  cr:0.20}
        # Opus 4 / 4.1 (claude-opus-4-20250514, claude-opus-4-1-20250805)
        # kept the old $15/$75 price; Opus 4.5+ dropped to $5/$25.
        elif (model|test("opus-4(-1)?(-[0-9]{8})?($|\\[)";"i")) then {i:15, o:75, cr:1.50}
        elif (model|test("opus";"i"))               then {i:5,   o:25,  cr:0.50}
        elif (model|test("sonnet-5-5";"i"))         then {i:2,   o:10,  cr:0.10}
        elif (model|test("sonnet-5";"i"))           then {i:2,   o:10,  cr:0.20}
        elif (model|test("sonnet";"i"))             then {i:3,   o:15,  cr:0.30}
        elif (model|test("haiku-5-5";"i")) then
          (if $p > 100000 then {i:0.50, o:2.50, cr:0.05} else {i:0.10, o:0.50, cr:0.01} end)
        elif (model|test("haiku";"i"))              then {i:1,   o:5,   cr:0.10}
        else {i:4, o:20, cr:0.20}
        end;
      def energy(model):
        if (model|test("fable";"i")) or (model|test("mythos";"i")) then {in:540, cr:43, out:11500}
        elif (model|test("opus";"i")) then {in:270, cr:22, out:5800}
        elif (model|test("sonnet";"i")) then {in:135, cr:11, out:2900}
        elif (model|test("haiku";"i")) then {in:68, cr:5.5, out:1450}
        else {in:270, cr:22, out:5800}
        end;
      def shorten(m): m | sub("^claude-";"") | sub("\\[1m\\]$";"");
      (reduce inputs as $l (
        {seen:{}, tin:0, tcache:0, tout:0, cost:0, wh:0, per_model:{}};
        ($l.message.usage // null) as $u
        | ($l.message.id // $l.requestId // $l.uuid // null) as $mid
        | if ($u == null) or ($mid == null) or (.seen[$mid] // false) then .
          else
            .seen[$mid] = true
            | ($l.message.model // "unknown") as $m
            | ($u.input_tokens // 0) as $i
            | ($u.output_tokens // 0) as $o
            | ($u.cache_creation_input_tokens // 0) as $cw
            | ($u.cache_read_input_tokens // 0) as $cr
            # Split cache writes by TTL when the breakdown is present;
            # otherwise treat them all as 5-minute writes.
            | ($u.cache_creation.ephemeral_1h_input_tokens // 0) as $cw1h
            | ([$cw - $cw1h, 0] | max) as $cw5m
            | rates($m; $i + $cw + $cr) as $r
            | energy($m) as $e
            # Fast mode bills 2x on every model that offers it.
            | (if ($u.speed // "") == "fast" then 2 else 1 end) as $speed
            | (($i*$r.i + $o*$r.o + $cw5m*$r.i*1.25 + $cw1h*$r.i*2 + $cr*$r.cr) * $speed / 1000000) as $mc
            | .tin += ($i + $cw)
            | .tcache += $cr
            | .tout += $o
            | .cost += $mc
            | .per_model[$m] = ((.per_model[$m] // 0) + $mc)
            | .wh += (($i + $cw)/1000000*$e.in + $cr/1000000*$e.cr + $o/1000000*$e.out)
          end
      )) as $acc
      | ($acc.per_model | to_entries | sort_by(-.value)) as $pm
      | (if ($pm|length) >= 2 then ($pm | map("\(shorten(.key))=\(.value)") | join(",")) else "" end) as $pm_str
      | "\($acc.tin)\t\($acc.tcache)\t\($acc.tout)\t\($acc.cost)\t\($acc.wh)\t\($pm_str)"
    ' "${files[@]}" 2>/dev/null)

    # Separate pass for the two time metrics, kept isolated from the cost
    # pass above: if the timestamp/origin field assumptions below are ever
    # wrong for some transcript shape, this jq call fails independently and
    # only the time segment disappears - the cost/token segment still renders.
    #
    # first_ts: epoch seconds of the earliest timestamped line across main +
    # subagent transcripts - used at print time as "time since first request".
    #
    # active_seconds: sum of gaps between consecutive timestamped lines
    # (main + subagents merged and sorted), excluding any gap that ends at a
    # genuine user-typed entry (a real prompt or slash command) rather than a
    # synthesized/tool-result turn. Verified empirically against this
    # session's transcript: real prompts/commands carry origin.kind=="human"
    # OR a plain string message.content (lines 4, 8, 29); tool results and
    # synthesized turns carry an array content instead (checking origin
    # alone would miss command-style entries like "/clear", which have no
    # origin field and would otherwise get miscounted as active). Such a gap
    # is the user thinking/typing and is excluded as idle; every other gap
    # (agent working, tool running, subagent running) is counted in full,
    # capped at 1800s per gap so a laptop suspend doesn't count as active work.
    time_result=$(jq -n -r '
      def parse_ts(t): (t | sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601);
      ([inputs
        | select(.timestamp != null)
        | {ts: parse_ts(.timestamp),
           human: ((.type == "user")
                   and (((.origin.kind? // "") == "human")
                        or ((.message.content | type) == "string")))}
       ] | sort_by(.ts)) as $arr
      | if ($arr | length) == 0 then empty
        else
          ($arr[0].ts) as $first
          | (reduce range(1; ($arr | length)) as $i
               ({active: 0, prev: $arr[0].ts};
                (($arr[$i].ts - .prev) as $delta
                 | {active: (.active + (if $arr[$i].human then 0 else ([$delta, 1800] | min) end)),
                    prev: $arr[$i].ts})
               )
            ) as $acc
          | "\($first)\t\($acc.active)"
        end
    ' "${files[@]}" 2>/dev/null)
    # Keep the combined line at a fixed 8 fields even when the time pass
    # fails/returns nothing, so the NF-based stale-cache check below stays
    # meaningful instead of drifting between 6 and 8 fields across runs.
    [ -z "$time_result" ] && time_result=$'\t'

    if [ -n "$cost_result" ]; then
      result="${cost_result}$(printf '\t')${time_result}"
      { echo "$key"; echo "$result"; } > "$cache_file" 2>/dev/null
    elif [ -n "$cached_result" ] && [ "$(printf '%s' "$cached_result" | awk -F'\t' '{print NF}')" = "8" ]; then
      # jq failed (e.g. transcript mid-write) - show the last known-good
      # totals rather than dropping the segment entirely. Only reuse it if
      # it's already in the current (8-field, with time metrics) format.
      result="$cached_result"
    fi
  fi

  if [ -n "$result" ]; then
    tin=$(printf '%s' "$result" | cut -f1)
    tcache=$(printf '%s' "$result" | cut -f2)
    tout=$(printf '%s' "$result" | cut -f3)
    cost=$(printf '%s' "$result" | cut -f4)
    wh=$(printf '%s' "$result" | cut -f5)
    pm=$(printf '%s' "$result" | cut -f6)
    first_ts=$(printf '%s' "$result" | cut -f7)
    active_sec=$(printf '%s' "$result" | cut -f8)

    fmt_tokens() {
      awk -v n="$1" 'BEGIN {
        if (n >= 1000000) printf "%.1fM", n/1000000;
        else if (n >= 1000) printf "%.1fK", n/1000;
        else printf "%d", n;
      }'
    }

    tin_fmt=$(fmt_tokens "${tin:-0}")
    tcache_fmt=$(fmt_tokens "${tcache:-0}")
    tout_fmt=$(fmt_tokens "${tout:-0}")
    cost_fmt=$(awk -v c="${cost:-0}" 'BEGIN { printf "%.2f", c }')
    energy_fmt=$(awk -v w="${wh:-0}" 'BEGIN {
      if (w >= 1000) printf "~%.2fkWh", w/1000;
      else printf "~%.1fWh", w;
    }')

    # in/out are real request tokens; cache is shown separately since cache
    # reads re-submit the prior prefix and would otherwise dwarf the other
    # two and look like a mistake. cache tokens are still included in cost
    # and energy.
    # Claude Code's own estimate (cost.total_cost_usd) as a dim cross-check.
    # It resets on /clear, so it can legitimately be lower than ours.
    cc_str=""
    if [[ "$cc_cost" =~ ^[0-9.]+$ ]]; then
      cc_str=$(awk -v c="$cc_cost" 'BEGIN { printf " \033[2m(cc %.2f)\033[22m", c }')
    fi
    usage_str=$(printf ' \033[36m| \342\254\207\357\270\217 %s \360\237\222\276 %s \342\254\206\357\270\217 %s \360\237\222\262 ~%s%s \342\232\241 %s\033[0m' "$tin_fmt" "$tcache_fmt" "$tout_fmt" "$cost_fmt" "$cc_str" "$energy_fmt")

    # Per-model cost breakdown, only present (6th field non-empty) when 2+
    # distinct models were used this session. Entries arrive as
    # "<short>=<raw_cost>,<short>=<raw_cost>,..." sorted by cost descending.
    # Placed at the very end of the line (after the time metrics).
    if [ -n "$pm" ]; then
      entries=""
      IFS=',' read -ra pm_parts <<< "$pm"
      for p in "${pm_parts[@]}"; do
        short="${p%%=*}"
        val="${p#*=}"
        val_fmt=$(awk -v v="$val" 'BEGIN { printf "%.2f", v }')
        if [ -z "$entries" ]; then
          entries=$(printf '%s $%s' "$short" "$val_fmt")
        else
          entries=$(printf '%s \302\267 %s $%s' "$entries" "$short" "$val_fmt")
        fi
      done
      pm_str=$(printf ' \033[2m[%s]\033[0m' "$entries")
    fi

    # Two time metrics: elapsed wall-clock time since the first transcript
    # line (a proxy for "since the first request" - it's a few seconds
    # ahead of the first human prompt but tracks session start closely
    # enough), and cumulative active time (main session + subagents,
    # excluding idle gaps spent waiting on the user - see the jq pass above).
    # first_ts must NOT be cached as an already-computed elapsed value: the
    # cache key only changes when a transcript file changes, so a stale
    # elapsed number would freeze while the user is idle. Only the raw
    # epoch timestamp is cached; "now" is read fresh on every render.
    if [ -n "$first_ts" ] && [[ "$first_ts" =~ ^[0-9]+$ ]]; then
      now_epoch=$(date +%s)
      elapsed_min=$(( (now_epoch - first_ts) / 60 ))
      [[ "$active_sec" =~ ^[0-9]+$ ]] || active_sec=0
      active_min=$(( active_sec / 60 ))
      time_str=$(printf ' \033[2m\342\217\263 %dm \302\267 \360\237\217\203 %dm\033[0m' "$elapsed_min" "$active_min")
    fi
  fi
fi

printf '%s \033[36m| %s\033[0m%s%s%s' "$base" "$model_seg" "$usage_str" "$time_str" "$pm_str"
