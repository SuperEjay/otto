---
status: accepted (2027-01-02; #247)
---

# Sync merges the base branch, and never rebases

When a task's branch fell behind or its MR had conflicts, Otto left it to the user, and then didn't verify or push what they did about it. `/sync <id>` brings the branch up to date and sends it back through the checks.

## The rule

**`/sync` merges `origin/<BASE_BRANCH>` into the task's branch with a merge commit. It never rebases, never pushes, and no agent ever resolves a conflict.**

## Why a merge

- **Pushes are never forced.** A rebase of a pushed branch needs a force push, which the guard denies and the ship gate has no place for. One wrong force push can lose a teammate's commits.
- **The record stays true.** The verified commit, the reviewed commit, evidence approvals and the MR's threads all point at commits. A rebase replaces every one of them; a merge adds one commit on top.
- **Conflicts come once.** A rebase can ask for the same conflict again at each commit.

The cost is a merge commit in the branch's history. Teams that squash on merge never see it.

## Decisions

- **The user resolves conflicts.** Choosing between two people's changes needs to know what both meant, and a wrong choice often still passes the tests. The script leaves the merge in progress, lists the files, and a second `/sync <id>` finishes it. `--abort` cancels it; since that throws away resolved conflicts, the guard asks first.
- **Only its own merge.** It records the commit it merged and where HEAD was (`sync.md`), and neither finishes nor cancels a merge the user started.
- **The router refuses while a merge is in progress.** HEAD and the files don't belong together then. `--peek` only refuses for the task whose branch is being merged, so `/tasks` still reads the others.
- **Before the MR, no new route.** HEAD moved, so verify, review, evidence and the pre-ship stop all run again by the rules that were already there. The review covers the whole branch without what the merge brought in.
- **With the MR open, a `sync` stop.** Where the run would end, the router compares the branch with `origin/<branch>`. Commits that aren't there are verified, shown at the stop with the files that had conflicts, and pushed once approved. This also covers commits made by hand after the MR opened, which nothing pushed before. During a Duo round there's no extra stop: the `duo` stop already covers the push.
- **The shipper pushes, with `push-branch.sh`.** There are no threads to reply to, so the review-responder has no part in it, and the ship gate applies as to any push. The MR's text, the evidence and ClickUp stay as they are.
- **A reply at the stop goes to the implementer.** It's about the code; the shipper can't change any.
- **The stop's approval is tied to HEAD,** so another commit brings it back after a new verify.

## Considered options

- **Rebase, with `--force-with-lease`:** see above. It would also need an exception in the guard.
- **An agent resolves simple conflicts:** rejected. Nothing can tell a simple conflict from one that only looks simple.
- **Syncing automatically, when a run starts or before the push:** rejected. It would change the code under the user's feet, and cost a full verify and review each time the base branch moves.
- **Review again after a sync with the MR open:** not done, as after a Duo round's fixes. The checks run on the merged code, and the stop names the files that had conflicts for the user to look at.

## Consequences

- **A run no longer always ends once the MR is open.** An unpushed commit on the branch is verified and shown first.
- **What origin has is what the last fetch or push saw.** The router asks no network. If someone else pushed to the branch meanwhile, the push is refused and the run stops.
- **The new commit cancels waivers and the evidence approval,** like any other.
