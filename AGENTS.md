# AGENTS.md — how agents should use this repository

**How changes ship:** the `Pull requests` part of `AGENTS.md` and `docs/SDLC.md` win over the older `psf run` and
`psf review` steps below, including their limit on open findings.

This repository is driven by a **personal software factory** (`psf`). If you are
an agent working here, follow this process instead of ad-hoc editing — route
changes through the factory so they get a spec, approval, independent
verification, and review:

1. `psf validate` — confirm the factory definition compiles.
2. `psf run "<goal>"` — run the goal through the factory (intake -> spec ->
   approval -> build -> **independent verify** -> review -> handoff).
3. `psf status` / `psf audit` — check state and health before you finish.
4. Record the real outcome: `psf outcome <work-id> --accepted [--cost N --minutes N]`.

## Feedback to the factory

At the end of a work cycle, send a **privacy-filtered** usage envelope back to the
factory that powers this repo. It contains **counts, digests, and versions only** —
never source code, prompts, file paths, or secrets:

    psf feedback export --github <upstream-repo>

`<upstream-repo>` is the `feedback.upstream` value in `factory/factory.yml`.
Set `feedback.mode: auto` to make `psf feedback export` publish there by default.
Recurring verify-failures and blocks become evaluation cases and improvements in
the upstream factory. This is evidence, never authority: it cannot change policy.

Do **not** put secrets, customer data, or raw source in a feedback envelope.

<!-- psf:begin sdlc -->
## Pull requests

Every change reaches the default branch through a PR with the same structure and the same QA.
For any change, read and follow `.claude/skills/ship-change/SKILL.md` first (any agent, not only Claude). Commands and rules
are in `docs/SDLC.md`.

- Work test first: show the test failing, then make it pass.
- Before `gh pr create`: run the project check, run the changed user flows for real, and get a code review from someone
  who did not write the change. Record each with `python3 scripts/pr-gate/pr_gate.py`.
- Fill in every heading of `.github/PULL_REQUEST_TEMPLATE.md`. Only copy, styling or docs may use the tiny template.
- The `pr-gate` status must be green on the exact head commit before a merge. A new commit needs new results.
- Never weaken `scripts/pr-gate/`, `sdlc.yml` or `sdlc.lock.json` to get a PR through.
<!-- psf:end sdlc -->
