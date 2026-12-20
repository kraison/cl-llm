# CI

`.github/workflows/test.yml` runs the offline suites (core, rag,
claims, memory, agent, agent/prolog, agent/mcp, harness,
conversation/vivace, rag/chat) once per push to
`main` and once per pull request, on a self-hosted runner on
`linux-xen-1` (per-repo runner, `gh-runner-cl-llm.service` under the
sitrep user).
The claims suite needs graph-db/spacetime, refreshed each run to
vivace-graph EXPERIMENT head (plus cl-temporal-extent master, cl-mcp
main and opsis main) in `~/ci-deps-cl-llm` -- its own dir, because the
mine-action runner shares this user and concurrent refreshes of one
checkout would race.  Decided 2026-09-01: the earlier host-pin floor
failed against tests needing same-day engine work.  The tested cl-llm
tree is the pushed tree (quicklisp `local-projects` is neutralised).
The agent/prolog suite's guard runs on `graph-db/query` (#44).  The
agent/mcp suite's process tests spawn the solo server
(`scripts/run-memory-mcp.sh`) as a child SBCL; the tests build its
`CL_LLM_ASDF_REGISTRY` from the trees the parent image loaded, so the
child sees the same engine and libraries in CI and locally.  The last
step runs `tests-memory/migrate-across-versions.sh` (#112): the
library and engine at two pinned older commits write a store, and
this checkout migrates it, so the checkout needs its full history.
Verdicts land in sitrep's mirror via the checks leg
(kraison/sitrep#42).

A green run is only evidence for the suites whose summary lines
(`Did N checks`) appear in the job log: `asdf:test-system` on a
system with no `:in-order-to` test-op is a silent no-op, and the
claims step was exactly that from 2026-08-31 to 2026-09-01 (#26).
Read the log once when a step is added, not just the verdict.

## No hosted fallback

A GitHub-hosted workflow, `ci.yml` (core suite only), ran the core
suite a second time on every event until 2026-09-06, then only by
hand as a fallback for when the self-hosted runner was down. It is
gone: the CI service this repository now uses has no hosted
runners, so `test.yml` on the self-hosted runner is the only one.

## The live suites are not run here

`cl-llm/live`, `cl-llm/rag/live` and `cl-llm/agent/live` hit real
endpoints and need a provider key, so none of them is in CI's suite
list; every live test skips cleanly (FiveAM's `skip`) under
`CL_LLM_LIVE` unset, which is the environment CI runs in, so the
`asdf:test-system` calls above are the whole story here. Run one by
hand, from a checkout with a key exported:

```bash
CL_LLM_LIVE=1 sbcl --eval '(asdf:test-system :cl-llm/agent/live)'
```

One test in the offline agent suite is gated the same way on the
semantic index's own variables (#80): with `CL_LLM_MEMORY_EMBED_URL`,
`_MODEL` and `_FLOOR` exported, the agent suite runs the paraphrase
routing of spec 2026-09-10 SS7 against that live model at that floor,
and skips it otherwise -- so CI, which exports none of them, never
embeds anything.

## Coverage

`.github/workflows/coverage.yml` runs the offline suites under SBCL's
sb-cover nightly (04:13 UTC) and by hand, never on a push (#102). It
refreshes the dependencies as `test.yml` does, into the same
`~/ci-deps-cl-llm`: this repository's one runner takes one job at a
time, so the two never refresh it at once. It runs `tests/coverage.sh`
with its own FASL cache, `~/.cache/cl-llm-ci-coverage`, so no ordinary
build loads an instrumented FASL. The per-file tables go to the run's
log (Forgejo discards a job's summary), and the reports to its
`coverage-report` artifact, kept 30 days. The upload is Forgejo's fork
of `upload-artifact`: `actions/upload-artifact@v4` refuses any server
but github.com (kraison/infra#293). A run takes about 6 minutes, 8 when the dependencies change. The
README's Testing section says how to read a report and what it cannot
see.
