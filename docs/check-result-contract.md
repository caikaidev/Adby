# check-result.json contract (adopted, schemaVersion 1)

Status: adopted. The tap-skills ship the writer side since v3.9-copy-ready
(`write-check-result` in the shared runner, spec in
`taphound-flash/references/check-result.md`); Adby ships the reader side
(`AgentCheckResult` plus the coordinator poll and the review tab's gates
panel). This file records the agreed contract from the Adby side.

## Purpose

Adby stages a review → fix → /tap-check loop and needs the skill's verdict in
a machine-readable form instead of parsing prose. The three gates, the RED
reproduction and the feedback ZIP otherwise exist solely in the agent
transcript. The result file lets Adby show a gates panel and open the
evidence.

## Location and delivery

The skill runs, after a successful `finish` and before the final reply:

```bash
node "$JOURNAL" write-check-result --dir "$FB" --review-file "$REVIEW_FILE"
```

`REVIEW_FILE` is the absolute path of the triggering `review.md` attachment;
the file lands **in that attachment's folder** (the Adby-created outbox
folder under `Application Support/Adby/AgentOutbox/<stamp>-<id>/`), written
atomically (temp + rename). The skill also copies the sealed feedback ZIP and
the archived Markdown summary under `taphound-evidence/` in the same folder;
`feedbackZip` and `evidence` are paths relative to it. In a review → fix →
separate /tap-check flow, only the final /tap-check publishes; a standalone
final tap-fix publishes the fix case. A run such as **Check This Change**,
with no attached review, delivers its verdict through the final reply only.

## Schema (v1)

```json
{
  "schemaVersion": 1,
  "verdict": "fixed",
  "gates": [
    {"name": "target", "state": "passed"},
    {"name": "existing_tests", "state": "skipped"},
    {"name": "regression", "state": "passed"}
  ],
  "redReproduction": true,
  "feedbackZip": "taphound-evidence/feedback.zip",
  "evidence": "taphound-evidence/summary.md",
  "summary": "Confirmed RED, verified the same target on GREEN and passed the affected regression. No related existing tests were found.",
  "timestamp": "2026-12-03T10:15:00.000Z"
}
```

- `schemaVersion` — integer, currently `1`. Any other value: Adby stops
  reading the file and uses the transcript fallback, so the contract can
  evolve without breaking hosts.
- `verdict` — required, non-empty. v1 tokens: `fixed`, `not_fixed`,
  `blocked`, `not_reproduced` (fix-side terminals), `passed`, `failed`,
  `inconclusive` (check-side terminals). `partially_fixed` is reserved by the
  skills for a future explicit terminal state and is not emitted yet. Adby
  renders unknown tokens verbatim.
- `gates` — array of `{name, state}`; names `target` / `existing_tests` /
  `regression`, states `passed` / `failed` / `skipped`. Gates that are
  missing, blocked or inconclusive are omitted from the array and named in
  the one-line summary. Adby also tolerates the map form and unknown names
  (listed verbatim), and drops entries with unrecognized states.
- `redReproduction` — bool, present only when established: `true` needs a
  hashed `reproduction-confirmed` event on a pre-fix attempt; `false` needs a
  `reproduction-not-observed` event after exercising the original trigger.
  Absent otherwise.
- `feedbackZip` / `evidence` — paths relative to the review folder.
- `summary` — one line; unverified gates are appended in parentheses.
- `timestamp` — ISO-8601, the time of `finish`.

## Reader behavior (Adby side, implemented)

- After the /tap-check phase of a staged review run settles, Adby polls the
  file in the outbox folder for 60 seconds (2-second interval).
- File found and valid → gates panel: verdict badge (`fixed`/`passed` green,
  `not_fixed`/`failed` red, others amber), gate rows, RED reproduction,
  summary, and an Open Feedback ZIP button for the sealed evidence.
- Missing after 60 s, or malformed / foreign schemaVersion → verdict parsed
  from the agent's last assistant replies; the full v1 token vocabulary
  (`FIXED`, `NOT REPRODUCED`, `PASSED`, `FAILED`, `INCONCLUSIVE`, …) is
  accepted case- and separator-insensitively, newest reply first.
- Neither → status line only, no panel.

## Retry and conflict semantics (writer side)

A retry reuses the same final evidence and timestamp and may report
`already_written`; another case's evidence in the same outbox produces
`OUTBOX_CONFLICT`. If the attachment is inaccessible or the outbox was
pruned, the skill reports the terminal outcome and the local journal path in
the reply — which is exactly the transcript path Adby falls back to. The
canonical journal and evidence stay in the skill's feedback directory after
Adby prunes its outbox; the outbox copy is the disposable one.
