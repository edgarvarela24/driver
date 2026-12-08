# DRIVER v0.1 Architecture

Status: locked for v0.1, 2026-12-06. Two command-surface decisions are still
open; see [Open decisions](#10-open-decisions).

DRIVER is a CLI that walks a unit of work (a Run) through six gated stages:
Design, Refine, Implement, Verify, Evolve, Release. It tracks where a Run is,
refuses to advance until the current stage's exit gate passes, and detects
anything that changed behind its back.

## 1. Scope

**Goal.** An end-to-end passive CLI engine covering all six stages. Humans at
a terminal and shell-capable AI agents get the same surface: every read and
gate command supports `--json`, and exit codes are deterministic.

**Control plane.** v0.1 is a passive state engine. It does what it is told and
reports state; it does not orchestrate anything.

**Workspace isolation.** One dedicated non-`main` git branch per Run.

**Deferred to v0.2.** The active orchestrator layers on top of `src/core/`
without changing it:

- git worktrees per Run, replacing branch-only isolation
- a `tmux` / `libghostty-vt` multiplexer
- a live TUI cockpit
- an MCP server

## 2. Invariants

Workflow invariants:

1. Every active Run operates on a dedicated non-`main` branch.
2. A stage never advances unless its exit gate passes.
3. Every stage honors its typed frontmatter input/output contract.
4. Every Run enters at Design. Ceremony profiles scale gate strictness; they
   never skip entry.

Systems invariants:

5. **Fail-closed drift detection.** Passed upstream artifacts are SHA-256
   hashed in the ledger. Out-of-band edits fail gates until they are
   reconciled through `amend` or reverted.
6. **Atomic transitions.** Every state transition is all-or-nothing across git
   and disk. A crash rolls back cleanly and never corrupts state.
7. **Sacred working tree.** Uncommitted changes are never silently destroyed.
   Before any destructive reset, DRIVER captures a private snapshot
   (`git stash create`, stored under `refs/driver/snapshots/...`).
8. **Verifiable progression.** State is derived by replaying `events.jsonl`
   and is verified against live artifact hashes and git checkpoint ancestry.
   No single field can be forged to fake progress.

## 3. On-disk layout and source of truth

| What | Where | Tracked? |
| --- | --- | --- |
| Repo config | `driver.toml` | Yes |
| Stage artifacts | `.driver/runs/{id}/01-design.md` through `06-release.md` | Yes, on the Run's branch |
| Event ledger | `.git/driver/runs/{id}/events.jsonl` | No, local only |
| Branch index | `.git/driver/index` | No, local only |
| Write lock | `.git/driver/lock` | No, local only |

**`driver.toml`** holds the build/test command (`verify_cmd`), protected
paths, and the doc paths excluded from the code hash.

**Stage artifacts** are typed Markdown: strict YAML-subset frontmatter followed
by freeform prose. At Release, DRIVER packs the Run's folder into
`refs/driver/runs/{id}` and removes it from the working tree.

**`.git/driver/index`** maps `branch_name -> active_run_id`.

**Single source of truth.** `RunState` is derived purely by `fold(events)`.
Nothing else is authoritative. It contains:

- the active stage
- the autonomy gear
- the amend stack
- upstream artifact SHA-256 hashes
- `verified_code_hash`
- telemetry counts

## 4. State machine

### Forward flow

```text
Design -> Refine -> Implement -> Verify -> Evolve -> Release
```

### `amend`: in-place detour

For fixing an upstream artifact without losing your place.

- The stack is a bounded `[5]AmendFrame` array, so it needs no heap
  allocation.
- Only strictly earlier stages may be pushed, and never one already on the
  stack.
- The working tree stays live. A silent safety snapshot is taken first.
- Passing the amended stage's gate re-hashes the updated artifact and pops the
  stack back to the interrupted stage.

### `reverse`: append-only rollback

For abandoning downstream work and going back.

- Snapshots the dirty tree.
- Resets the branch and artifacts to the target stage's git checkpoint.
- Appends a `run_reversed` event.

History is never truncated, so Evolve keeps the full failure telemetry.

### Evolve gate composition

When Verify shifts to Evolve, DRIVER records `verified_code_hash`: a hash of
the tracked code and config files, excluding `.driver/` and docs.

Inside Evolve:

- If `current_code_hash == verified_code_hash`, the gate passes without
  re-running tests.
- If code or linter config changed, Evolve runs Verify's gate inline. The
  stage does not bounce backward.

## 5. Atomicity and concurrency

### Read path

Lock-free. Readers open `events.jsonl` without taking a lock. Because the
ledger is only ever replaced by atomic rename, a reader sees either the
complete previous ledger or the complete new one.

### Write path

Optimistic concurrency, with `flock(2)` held only for the commit.

1. **Read** (unlocked). Read `events.jsonl` and capture `expected_seq`.
2. **Prepare** (unlocked, idempotent). Run the slow checks and tests, create
   the git checkpoint ref, and scaffold the next template with
   exclusive-create so an existing file is never clobbered.
3. **Commit** (critical section, about 1ms).
   1. Acquire `flock(2)` on `.git/driver/lock`.
   2. Re-verify `seq == expected_seq`.
   3. Write the full ledger to `events.jsonl.tmp`.
   4. `fsync`.
   5. Atomic `rename` over `events.jsonl`.
   6. Release the lock.

### Coexisting with git

Normal git commits are always allowed, and DRIVER installs nothing in
`.git/hooks`. Instead, every `driver` command reconciles on entry: current
branch, checkpoint ancestry, and upstream artifact SHA-256 hashes.

## 6. Command surface

Frozen for v0.1. These eight commands are the smallest set that completes the
full loop for both humans and agents.

| Command | What it does |
| --- | --- |
| `driver init` | Creates `driver.toml` and `.git/driver/`. |
| `driver start {slug}` | Creates a non-`main` branch, starts a Run at Design, scaffolds `01-design.md`. |
| `driver status` | Lock-free read of the active stage, gear, amend stack, drift status, and the next gate requirement. |
| `driver check` | Runs the current stage's exit gate (mechanics, drift, traceability) and appends the result to the ledger. |
| `driver shift` | Validates a green gate, prepares the checkpoint and next template, then atomically advances the stage. Inside an amend it pops the stack instead; at Release it seals the Run. |
| `driver amend {stage} --reason "..."` | Silently snapshots the dirty tree, pushes the upstream stage onto the amend stack, and unlocks that stage's artifact for editing in place. |
| `driver reverse {stage} --reason "..."` | Snapshots the dirty tree, resets the branch and artifacts to the `{stage}` checkpoint, and appends `run_reversed`. |
| `driver handoff {manual\|assist\|cruise\|autopilot}` | Records a new autonomy gear in the ledger. |

## 7. Code layout

```text
driver/
├── build.zig
└── src/
    ├── main.zig          CLI arg parsing, human/JSON output formatting
    ├── core/             Pure. No I/O. Fast unit tests.
    │   ├── event.zig     Tagged-union Event, JSONL parse/serialize
    │   ├── state.zig     Stage/Gear enums, AmendStack, RunState, fold(), transition rules
    │   ├── artifact.zig  Strict YAML-subset frontmatter parser, typed stage structs
    │   └── gate.zig      Gate evaluation: drift, traceability, blast radius, Evolve hash
    └── io/               Impure. Integration-tested in std.testing.tmpDir.
        ├── fs.zig        flock(2), atomic rename, SHA-256 hashing, non-clobber scaffolding
        ├── git.zig       Thin `git` CLI adapter: branches, checkpoints, snapshots, shadow refs
        └── runner.zig    Runs verify_cmd, collects @verifies tags and changed-file lists
```

### The pure/impure split

`src/core/` is deterministic and testable with zero mocks: pass plain Zig
structs in, assert on the returned state or error. `src/io/` does everything
that touches the outside world. `main.zig` wires io to core to io.

What keeps the core pure is that it receives facts, never the means of
getting them:

- **`artifact.zig`** takes `[]const u8`, bytes already in memory, instead of a
  file path. Parsing frontmatter from a slice has no filesystem dependency and
  runs in microseconds under `zig test`.
- **`gate.zig`** decides over pre-collected facts: hashes, changed paths,
  `@verifies` tags, and the command's exit code. Collecting them is `io/`'s
  job.
- **`event.zig`** encodes and decodes JSONL lines. Reading and writing the
  ledger file is `fs.zig`'s job.

On the impure side:

- **`fs.zig`** reads files, takes the `flock(2)`, does the
  tmp → `fsync` → `rename` sequence, and computes SHA-256 hashes.
- **`git.zig`** spawns `git`.
- **`runner.zig`** spawns `verify_cmd` (for example `zig build test`) and
  scans source files for `@verifies` tags.

## 8. Git integration

**Decision: shell out to the `git` CLI** through `std.process.Child`, behind a
thin adapter in `io/git.zig`. `libgit2` is not used.

| Factor | `git` CLI | `libgit2` |
| --- | --- | --- |
| Build friction | None. Pure Zig build, no C headers, no OpenSSL or libssh2 to link. | High. Zig 0.17 removed `@cImport`, so C headers have to go through the build system. |
| User environment | Inherits the user's `.gitconfig`, SSH agent, GPG signing, and credential helpers. | Prone to breaking on custom SSH configs, hooks, and newer ref formats. |
| Performance | Roughly 5–15ms per call. Invisible at 1–3 calls per `check` or `shift`. | Microseconds per call, which v0.1's call frequency does not need. |
| Feature parity | Native worktrees (needed in v0.2), `git stash create`, custom shadow refs. | Lags behind current git. |

### Testing against git

Integration tests never touch a real repository. Each test:

1. Creates an isolated directory with `std.testing.tmpDir(.{})`.
2. Runs `git init -b main`, sets a local `user.name` and `user.email`, and
   makes one seed commit.
3. Calls the `git.zig` functions with that directory as `cwd`.
4. Asserts on the resulting refs, commits, and working tree.
5. Tears down with `defer tmp.cleanup()`.

## 9. Build order

1. **`core/event.zig` and `core/state.zig`.** The tagged-union events, the
   `[5]AmendFrame` stack, and `fold()`. Unit-test every happy path, nested
   `amend`, and `reverse` edge case before moving on.

   Progress:

   - [x] `Event` envelope and `EventPayload` tagged union
   - [x] Forward flow: an advance needs a green check, and spends it
   - [x] `reverse` lands on the named stage and clears the green check
   - [x] Decide: is `reverse` to the current stage legal, or an error?
   - [x] Reverse guard: reject a target later than the current stage
   - [x] Gear: `RunState.gear`, set by `gear_changed`
   - [ ] Hashes: keep each `run_advanced.output_hash` per stage, and
         `verified_code_hash`, in `RunState`
   - [ ] Decide: what a `reverse` does to hashes at or after its target
   - [ ] Amend stack: `[5]AmendFrame` plus a length, replacing the slice
   - [ ] Amend push: only a strictly earlier stage, never one already on the
         stack
   - [ ] Amend pop: `run_amend_completed` re-hashes the artifact and returns
         to the interrupted stage
   - [ ] Decide: what `RunState.stage` means mid-amend, and whether the green
         check is per frame
   - [ ] Nested amend tests, including a full stack
   - [ ] Lifecycle: empty ledger, `run_started` first and exactly once,
         `run_completed` only at Release, nothing after it
   - [ ] `seq` is contiguous from 0
   - [ ] Delete `Stage.prev()`, unused since `reverse` takes a target
   - [ ] Pull the body of `fold`'s loop into a per-event function, so a
         command can ask whether a candidate event is legal
   - [ ] JSONL encode/decode in `event.zig`, hashes as hex
   - [ ] Telemetry counts, once Evolve reads them

   Open questions:

   - Does `run_checked` carry the hash of what it checked, so a `shift` can
     tell a stale green from a current one?
   - Does the checkpoint commit go in the ledger, or is it found by ref name?
   - Do events carry a timestamp, and if so who supplies it to a pure core?

2. **`core/artifact.zig`.** The strict frontmatter parser over `[]const u8`,
   with line-numbered errors.
3. **`core/gate.zig`.** The four pure checks: SHA-256 drift, `@verifies`
   coverage, protected paths, and the Evolve code hash.
4. **`io/fs.zig`, `io/git.zig`, `io/runner.zig`.** The impure shell, with
   `tmpDir` integration tests.
5. **`main.zig`.** Thin CLI glue. Once it works, DRIVER builds itself: Run
   #001 is the first dogfooded Run.

## 10. Open decisions

Both are in-or-out calls for v0.1 versus v0.1.1.

### `driver quick "{goal}"`

A `micro` ceremony profile for small changes.

- **In v0.1:** small changes get a lighter path from day one, at the cost of
  a second ceremony profile to build and validate before anything ships.
- **Defer to v0.1.1:** fastest route to a first build. The `standard` ceremony
  gets validated on its own, and `micro` becomes Run #001 inside DRIVER.

### `driver log`

A ledger dump plus an Evolve telemetry digest. Estimated at about 40 lines.

- **In v0.1 as its own command:** immediately useful for debugging dogfooding
  Runs. Makes the surface nine commands.
- **In v0.1 as `driver status --log`:** same capability, and the surface stays
  at eight.
- **Defer to v0.1.1:** the surface stays frozen as listed; debugging means
  reading `events.jsonl` by hand.
