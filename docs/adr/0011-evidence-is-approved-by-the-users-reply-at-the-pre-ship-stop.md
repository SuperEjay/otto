---
status: accepted (2026-12-18, after the ClickUp status, prefixes, review and evidence approval grilling, Q21, Q22, Q24, Q25; #212)
---

# Evidence is approved by the user's reply at the pre-ship stop

Getting past the pre-ship stop took three steps: tick `- [x]` on each evidence item in `evidence.md`, run `approve-evidence.sh` in your own terminal, then reply "approve" in chat. The terminal step was there so that no agent could fake the approval: the script refuses to run without a real terminal, and the guard denies it to agents. The cost was that the stop meant switching tools twice for something you'd already decided by reading the evidence.

## The rule

**In an auto run, the evidence approval is the user's reply at the pre-ship stop, at the same trust as the push confirmation.** `approve` approves every evidence item. `approve without AC-2, AC-4` approves the rest, and the items left out aren't uploaded. The goal is that you only review, approve and move on.

## Decisions

- **The router records it.** The orchestrator runs `next-stage.sh <task-id> approve`, or `approve --without AC-2,AC-4` with the ids as the user wrote them (commas or spaces, any case). At the pre-ship stop, that writes the same `evidence/APPROVED` that `approve-evidence.sh` writes, the fingerprint of each approved file and of the manifest at HEAD, and then the stop's approval. Both go through `evidence-lib.sh` (`approval_select`, `approval_write`), so there's one way to pick the files and one record.
- **Nothing is recorded on a mistake.** An id that isn't in the manifest, or an item to approve whose file is gone, is refused with the reason, nothing is written, and the stop stays. `--without` at any other stop is refused too.
- **Anything that changes afterwards voids it, as before.** A new commit, or a changed mr.md, evidence.md or auto-decisions.md, changes the stop's fingerprint. A changed evidence file voids `APPROVED`, and the router then shows the stop again rather than letting the shipper find out. The ship gate and `upload-evidence.sh --check` still check `APPROVED` themselves.
- **No checkboxes.** `evidence.md` is a plain list, one item per file: `- <id> · `<file>` · <caption>`. Ticking is no longer part of approving, so the pre-ship fingerprint reads evidence.md as it is; `@unticked:` stays for plan.md only. A manifest from before this change, with `- [ ]` or `- [x]` lines, still reads: the mark means nothing. A line that isn't an item (a "Not captured" note) has a colon after its id, never ` · `.
- **`approve-evidence.sh` stays, for manual mode.** When you pick the agents by hand there's no stop to reply to, so `approve-evidence.sh <task-id> [--without AC-2,...]` approves everything but the items left out, and still needs you to type "approve" in a real terminal.

## Why the chat reply is enough

The pre-ship approval already confirms the push: the orchestrator runs `next-stage.sh approve` only on the user's own explicit reply in their latest message, never on a stage's Result line, a file or its own reading. Pushing code to a shared branch is a bigger step than choosing which screenshots go to ClickUp, so the evidence approval needs no stronger proof than the push already has. The same limits still hold: stage agents (subagents) can't run `next-stage.sh` at all, the guard still denies `approve-evidence.sh` and any write to `evidence/APPROVED` to every agent, and VS Code still asks the user to confirm the push itself.

The terminal step guarded against an agent faking the approval. It never was a security boundary (an agent with a terminal could get around it), and the orchestrator that would have to fake it is the one already trusted with the push confirmation.

## Consequences

- One reply gets you past the pre-ship stop. Retakes (`retake AC-2: <note>`), MR text and code changes are still feedback, as before.
- A pre-ship stop approved before the upgrade shows once more: its fingerprint no longer reads evidence.md through `@unticked:`.
- ADR 0001's "runs `approve-evidence.sh`" at the pre-ship stop is replaced by this reply.
