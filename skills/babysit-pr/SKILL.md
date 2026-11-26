---
name: babysit-pr
description: Monitor and fix a GitHub PR through CI and dot's code review using T3 Code PR watches. Use when asked to babysit, watch, or monitor a PR until checks pass and review findings are addressed.
---

# Babysit PR

## Dot's review

- You are looking for **exactly one** review from an agent called `dot`. It is posted when the PR opens and again every time a new commit is pushed to the PR's branch. Reviews from humans are not expected.
- Dot posts from the user's GitHub account, so **do not filter by author**. Identify its review by the note that opens the body:

  ```
  > [!NOTE]
  > 🤖 **dot responding on behalf of <user>**
  ```

- The review names the commit it covers by short SHA. Only a review posted after the latest push, for that commit, counts; earlier reviews do not cover a newer head.
- A review with nothing to fix says so explicitly (e.g. `No actionable findings in dc4c3f6.`). Otherwise it lists the findings to address, in the review body and/or inline review threads.
- Dot's review can take up to 10 minutes to show up. If none has arrived 10 minutes after the PR was opened or the latest commit was pushed, stop watching (see [Wait with T3 Code](#wait-with-t3-code)) and inform the user.
- Because dot shares the user's account, the T3 watcher never wakes on its review. Track it with the same-account script below; its `dot_review=` line reports `clean`, `findings`, `pending`, or `overdue` for the current head.

## Inspect and act

1. **Identify and link the PR.** Use the specified PR or detect the current branch's PR with GitHub tools or `gh pr view`. Confirm the repository, branch, base, and current head. On taking over the PR, make `link_pull_request` with its full URL the next tool call. Do the same immediately after each push, including every affected PR in a stack. Report a linking failure.
2. **Read the current state.** Check CI, mergeability, and dot's review of the current head. Useful read-only commands include `gh pr checks`, `gh pr view --comments`, and `gh run view --log-failed`. Use GitHub review-thread APIs or GraphQL to see dot's inline findings and which threads are unresolved or outdated; PR conversation alone is insufficient. Handle existing feedback before arming a watch because only later events trigger wakes. Also run the same-account sweep below.
3. **Fix CI failures and dot's findings.** Inspect logs and relevant code, make scoped fixes, run appropriate checks, commit, and push. Keep unrelated user edits out of commits. Tag every comment, reply, and review body you post with the marker described below. Reply to dot's findings and resolve their threads when the finding is actually addressed. If a finding is ambiguous or requires a product or design decision, ask the user before changing code for it, while completing independent work.
4. **Reassess the new head.** Right after each successful push, record the push time (`date -u +%Y-%m-%dT%H:%M:%SZ`) and pass it as `--pushed-at` to the script; dot's 10-minute clock starts then. After linking the pushed PR, check status for the latest head and wait for a new dot review of that commit; results and reviews for an older commit do not establish readiness. There is no cap on review rounds. Track attempts for the same CI failure across T3 wake turns. After three unsuccessful fix attempts for that failure, stop automatic fixes, stop watching, and ask the user with the failure evidence and attempted fixes.

## Same-account feedback

The T3 watcher ignores comments and reviews from the account `gh` is logged in as, because it treats them as the agent's own. Dot (and the user) post from that account, so their feedback never wakes the thread. Compensate as follows:

- **Mark your own posts.** End every PR comment, review-thread reply, and review body you post with `<!-- babysit-pr -->` on its own final line. Untagged posts from the viewer account are dot's review (or the user's feedback), not yours.
- **Sweep.** Run `~/.codex/skills/babysit-pr/scripts/self-comments.sh check <PR URL> [--since <next_since>] [--pushed-at <push time>]` at takeover (no `--since`; omit `--pushed-at` unless you pushed, and the script estimates it), on every wake, before arming a watch, and before reporting the PR ready. Each listed item is feedback; handle it as in step 3. An older untagged item that is plainly an earlier agent reply (e.g. "Fixed in <sha>." in a thread you addressed) or a dot review of an older commit needs no action. Read the `head=` and `dot_review=` lines for dot's status on the current head. Carry the printed `next_since` and your latest push time forward and state both in each turn's summary so later wake turns can reuse them. Exit 3 means the PR is no longer open.
- **Scheduled check for dot.** While `dot_review` is `pending` for the current head, keep one T3 scheduled task enabled for the PR. Create it with `schedule_task`: `schedule: {type: "interval", everyMs: 120000}`, `bindToCurrentThread: true`, a title like `babysit-pr dot check <PR URL>`, and this prompt: "babysit-pr dot check for <PR URL>. Run `~/.codex/skills/babysit-pr/scripts/self-comments.sh check <PR URL> --since <latest next_since stated in this thread> --pushed-at <latest push time stated in this thread, if any>`. If `dot_review` is `clean` or `findings`, or it lists other items, handle them with $babysit-pr, state the new next_since, and pause scheduled task <scheduledTaskId> if dot's review of the head arrived. If `dot_review` is `overdue`, unwatch the PR, delete scheduled task <scheduledTaskId>, and tell the user dot's review has not arrived 10 minutes after the push. If it is `pending` with no items, reply in one line with the next_since and end the turn. If it exits 3, unwatch the PR and delete scheduled task <scheduledTaskId>." After creating it, call `schedule_task` again with the returned `scheduledTaskId` to fill that id into the prompt. This is the one sanctioned exception to the no-polling rule below; it covers only what the watcher cannot see. State the returned `scheduledTaskId` in your summary. Keep one per PR: if a task for the PR already exists (check the thread or `list_scheduled_tasks`), reuse it. Once dot's review of the head arrives, pause it with `schedule_task` (`scheduledTaskId`, `enabled: false`); after your next push, re-enable it (`enabled: true`). Delegated children never create one.

## Wait with T3 Code

- When CI or dot's review is still pending and no useful immediate work remains, call `watch_pull_request` with the full PR URL (and keep the dot check enabled while its review is pending), then end the turn with an accurate progress summary. T3 wakes the thread on checks, conflicts, and other-account comments or reviews; the scheduled check covers dot. Do not wait with polling loops, sleeps, `gh --watch`, Monitor, or scheduled wakeups, except the scheduled dot check above.
- A watch persists across pushes and wake turns. On a wake, inspect the latest state and act; do not re-arm an existing watch. If it was removed and monitoring is requested again, call `watch_pull_request` again.
- Treat a wake as a prompt to inspect, not proof that CI passed or authorization to merge. If CI or dot's review of the head is still pending after handling the event, end the turn and leave the watch active.
- Stop monitoring once CI has finished and dot's review of the head has arrived with nothing left to fix, or when dot's review is overdue, the user asks to stop, the PR closes or merges, or progress requires a user decision after independent work is exhausted. Then call `unwatch_pull_request` and `delete_scheduled_task` for the dot check before the final handback. Keep a watch active only when intentionally waiting for the next PR event.
- If the required T3 watch tools are unavailable or fail, report the blocker and current PR state. Do not claim monitoring is active or replace it with a polling loop.
- If running as a delegated child, do the immediate fixes and return status to the parent; never call watch tools. End with `PR <full URL>, head <SHA>, checks and reviews <state>`.

## Completion and output

Never merge unless the user explicitly asks. Report the PR as ready only after checking the current head: all applicable CI checks have passed, dot's review of that commit has no actionable findings (`dot_review=clean`), and the same-account sweep shows nothing else to handle. Distinguish checks that are pending, skipped, cancelled, or failing, and mention any mergeability blocker (conflicts, branch protection) separately.

Return a summary of the ready-to-merge PR: the PR URL, current head, green CI status, dot's clean review, and a list of addressed review findings and CI fixes, or the remaining blockers. While waiting, say monitoring is active only after a successful watch call, and say whether the dot check is scheduled and enabled.
