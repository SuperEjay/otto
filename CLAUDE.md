# Otto

A pipeline of GitHub Copilot agents for VS Code that takes a ClickUp task to a reviewed GitLab MR, installed into other projects with `install.sh`.

`payload/` is the product: its agents, skills, hooks and instructions are what Copilot reads in a user's project, not instructions for working on this repo.

## Read before changing

- `GLOSSARY.md`: the domain terms. Use them in code, docs and messages.
- `docs/adr/`: why the design is as it is. Check the area you're touching.
- `payload/docs/agent-pipeline.md`: the user-facing behaviour.

## Tests

Plain bash, one script per area, each run on its own (`tests/test-<area>.sh`, listed under Development in `README.md`). The whole suite:

```bash
for t in tests/test-*.sh; do echo "== $t"; bash "$t" || echo "FAILED: $t"; done
```

Tests must pass on macOS (bash 3.2, BSD tools) as well as GNU/Linux: use `sedi` and `tty_run` from `tests/lib/portable.sh`, not `sed -i` or `script`. On bash 3.2 a script can abort early yet exit 0, so check that its last line reports the pass count, not just its exit status.

## Rules the code must keep

- `install.sh` and `payload/scripts/` run on macOS's bash 3.2. Tests run on whatever bash is installed, so only `tests/test-portability.sh`'s static scan catches a bash 4 construct.
- Some knowledge has one owner script; extend the owner rather than reading its format elsewhere: `glab` in `forge-lib.sh`, `state.env` in `task-state.sh`, the run record (`status.md`, `run.log`) in `run-record-lib.sh`, `code-review.md` findings in `findings-lib.sh`, Duo rounds in `duo-round-lib.sh`, the push rule in `ship-gate.sh`.
- A new pipeline file gets an entry in the guard's protected list (`payload/scripts/agent/hooks/pre-tool-guard.sh`).
- The agents and `next-stage.sh` share line formats (`Result:`, `Commit:`, Stop flags, stop ids). Change the template and the reader together.
- Behaviour changes update `README.md`, `payload/docs/agent-pipeline.md` and `CHANGELOG.md` in the same branch.
- A release bumps `VERSION`, `PIPELINE_VERSION` in `install.sh`, the CHANGELOG's newest heading and the pinned tags in `README.md`.
