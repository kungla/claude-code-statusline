---
name: maintain
description: Bring claude-code-statusline up to date on main — run the shell checks and a smoke test, fix every finding at the root, refresh the model rate table and tool compatibility, commit in logical steps and push to main.
---

# /maintain — claude-code-statusline

## What this repo is (checked when this skill was written; re-check, don't trust it blindly)

- One Bash script, `statusline.sh`, plus `README.md` and `LICENSE`. There's no package manager, lockfile, build, test suite, linter config or CI workflow.
- Runtime dependencies are tools on the user's machine, not pinned packages: `bash`, `jq`, `awk` (gawk, mawk or busybox), `stat` (GNU or BSD), `sed`, `cut`, `date`, `whoami`, `hostname`. The README says it supports Linux and macOS.
- The thing that does go stale is **the model rate table**: the `rates()` and `energy()` jq functions in `statusline.sh`, mirrored in the README's pricing tables, which carry an "as of <month year>" date. The cache key has a version prefix (`key="v7:…"`) that **must be bumped** whenever pricing or the cached field layout changes.
- Changes land **directly on `main`** (no PRs in the history, no branch protection, the remote is `origin` on GitHub). Push to `origin main`.

If the repo has changed (a `package.json`, a test dir, `.github/workflows/`, a `.shellcheckrc`, an `.editorconfig`, a PR-only workflow, branch protection), go by what exists now and say so in the report.

## 0. Preflight: stop early if it isn't safe

1. `git status --porcelain`. If anything is listed, **stop**. It's the user's work, not yours. Report what's there and do nothing else.
2. Find the default branch with `gh repo view --json defaultBranchRef -q .defaultBranchRef.name`, or fall back to `git symbolic-ref refs/remotes/origin/HEAD`. Then `git fetch origin`, `git switch <default>`, `git pull --ff-only origin <default>`. Always name the remote branch explicitly: local `main` has been seen tracking a stale `origin/master`, which no longer exists. Don't change the tracking config yourself. Mention it in the report. If it can't fast-forward (local commits that diverge from the remote), **stop** and report. Don't rebase, reset or merge on your own.
3. Check for branch protection: `gh api repos/{owner}/{repo}/branches/<default>/protection`. A 404 means pushing straight to the branch is fine. If the branch is protected, the push at the end goes through a branch and a PR instead (see step 6).
4. Write down the starting SHA. Everything you commit goes on top of it.

## 1. Run the real checks (baseline)

Run all of these and keep the full output. Each finding goes on the fix list.

- **Syntax:** `bash -n statusline.sh`.
- **Lint:** `shellcheck -S style statusline.sh`. If shellcheck isn't installed, try `uvx --from shellcheck-py shellcheck`, then `docker run --rm -v "$PWD:/mnt" koalaman/shellcheck:stable -S style /mnt/statusline.sh`. If none of them work, say so in the report ("lint not run: shellcheck unavailable") and carry on. Don't pretend lint passed.
- **Format:** the repo has no formatter config. **Don't** run `shfmt -w` over the file: reformatting the whole thing isn't maintenance. Fix only what's genuinely inconsistent: mixed tabs and spaces, trailing whitespace, a missing final newline.
- **Smoke test** (this is the test suite, since the repo has none). Build fixtures in the scratchpad, never in the repo:
  - Input JSON with `workspace.current_dir`, `model.display_name`, `session_id` (use a throwaway id such as `maintain-smoke-<random>`), `transcript_path`, `effort.level`, `fast_mode`, `context_window.used_percentage`, `cost.total_cost_usd`.
  - A transcript `.jsonl` with a few assistant lines carrying `message.id`, `message.model` and `message.usage` (with `cache_creation.ephemeral_1h_input_tokens`). Include a duplicate `message.id` to exercise dedupe, a `"speed":"fast"` turn, a second model so the `[ … ]` breakdown shows, user lines with `timestamp` (one with string `message.content`), a `<transcript>/subagents/agent-1.jsonl`, and a workflow agent in `<transcript>/subagents/workflows/wf_1/agent-2.jsonl` next to a `journal.jsonl` (which must not count as an agent).
  - Run `bash statusline.sh < input.json`. Require exit 0, nothing on stderr, and each segment present: user@host:cwd, model · effort · fast · ctx %, ⬇️ 💾 ⬆️ 💲 (cc …) ⚡, 🤖 count and cost, ⏳/🏃, `[ … ]`. Work out the expected cost by hand from `rates()` and compare it with the output to the cent.
  - Run it a second time to check the cache-hit path gives the same output.
  - Edge cases: input `{}` (must still print the base segment and model "unknown"), a missing `transcript_path`, a nonexistent transcript file, ctx 75 and 95 (yellow and red), and a truncated last transcript line (it must fall back to the cached result and not crash).
  - If `busybox` is installed, rerun the main case with `busybox awk` first in PATH. The README promises it works.
  - Afterwards, delete the `~/.claude/statusline-cache/maintain-smoke-*.cache` files you created, and only those.

## 2. Fix every failure and warning, at the root

- Fix the code, not the symptom: quote the expansion, use `read -r`, replace a useless `echo | jq` with a here-string where that clears a warning, and so on. Keep behaviour and output byte-for-byte the same unless the finding is a real bug.
- Keep every existing comment that explains *why*. They record facts that were worked out empirically (transcript shape, the IFS `\x1f` trick, cache field count). Update a comment only when the code it describes changes.
- **Don't** add `# shellcheck disable=`, a `.shellcheckrc`, or anything else that turns rules off or loosens them, and don't delete a smoke-test case to make it pass. The one exception is a finding that's clearly a false positive where the "fix" would make the code worse (for example SC2016 on a jq program that's single-quoted on purpose). Then a targeted, *line-scoped* disable with a short reason comment is fine. **List every such disable in the report.**
- After each fix, rerun the checks that were failing.

## 3. Update the "dependencies"

This repo has no package manifest, so "updating dependencies" here means three things:

1. **Model rate table.** Look up current Anthropic API list prices on Anthropic's official pricing page (WebSearch/WebFetch), and the current model ids. Compare them with `rates()` and the README table. For each difference:
   - Update `rates()` (specific versions before family fallbacks: `x-5-5` before `x-5` before `x`), the README pricing table and its "as of" date, the fallback-model note, and the fast-mode, cache-write and tiered-Haiku notes if those rules changed.
   - Bump the cache-key version (`v7:` → `v8:` …) and the comment listing what each version means.
   - Only use figures from an official Anthropic source. If you can't confirm a price, don't change it. Put it under "needs a human" in the report.
   - Add a new model family (a rate and an energy row) only when it's confirmed. Leave the energy figures alone unless a new family needs a row. Derive a new row from the nearest tier's ratio and say in the report that it's an estimate.
2. **Tool compatibility.** Check the script against the current stable `jq` (1.7+/1.8 behaviour of `fromdateiso8601`, `test`, `sub`, `tostring`) and current Claude Code statusline input fields (official Claude Code docs for the statusLine JSON). If a field the script reads was renamed or removed, adapt the code and keep a fallback for older versions, the way `.workspace.current_dir // .cwd` does. If there's a newly documented field that clearly fits an existing segment, mention it in the report. **Don't** add new features on your own.
3. **Security.** No ecosystem audit tool applies here. Instead, review the script for injection and unsafe handling: untrusted JSON values reaching `printf` format strings or `eval`, unquoted globs, the cache file path built from `session_id` (path traversal through a crafted id), and `mkdir`/write locations. Fix real issues at the root. Report anything you looked at and left alone, with the reason.

## 4. Run the checks again and fix what the updates broke

Rerun all of step 1. Adapt the code to fix anything that's now broken. If an update can't be made to work, **back out just that update**, keep the rest, and say why in the report.

## 5. Commit in logical steps (only once everything is green)

Use separate commits, in this order, and skip any that have nothing in them:

1. `Fix shellcheck findings in statusline.sh` (lint and quoting fixes), or one commit per distinct real bug if the smoke test found any.
2. `Harden <thing>` for security fixes.
3. `Update pricing for <models> (as of <Mon YYYY>)` for the rate table, README table and cache-key bump together.
4. `Adapt to <jq / Claude Code> <change>` for compatibility changes.

Write messages in the repo's style: imperative mood, a short subject, a body that says why if it isn't obvious. End each with the `Co-Authored-By` trailer from the session's attribution instruction. Stage specific files (`git add statusline.sh README.md`), never `git add -A`, and never commit scratchpad fixtures or cache files. **Never** use `--no-verify`, and never amend or rewrite commits that already exist.

## 6. Push

- Unprotected `main` (the normal case): `git push origin main`. If it's rejected because the remote moved, `git pull --ff-only`, rerun the checks, and push again. If it can't fast-forward, stop and report. **Never force-push.**
- Protected branch: push to `maintain/<YYYY-MM-DD>`, open a PR with `gh pr create` (its body ends with the session's PR attribution line), and report the URL. Don't merge it.
- If nothing changed, there's nothing to push. Say so.

## 7. Report (short)

- **Fixed:** each lint or bug fix in one line.
- **Updated:** pricing changes (old → new), compatibility changes, security hardening.
- **Backed out:** any update that couldn't be made to work, and why.
- **Pushed:** commit SHAs and subjects, and where they went (main or the PR URL).
- **Needs a human:** prices you couldn't confirm, any targeted lint disables you added, checks that couldn't run (for example shellcheck unavailable, macOS/BSD paths untested), and suggestions you didn't act on.
