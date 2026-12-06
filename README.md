# driver

A CLI that walks a unit of work through six gated stages: Design, Refine,
Implement, Verify, Evolve, Release. Built for humans at a terminal and for
shell-capable agents alike.

Nothing is implemented yet. The design is in
[docs/architecture-v0.1.md](docs/architecture-v0.1.md), including the
[build order](docs/architecture-v0.1.md#9-build-order).

```sh
zig build run -- <args>           # run the CLI
zig build test --summary all      # all tests
zig build test -Dtest-filter=fold # only tests whose name contains "fold"
zig build check                   # compile only; ZLS uses this for build-on-save
zig build verify                  # install, tests, formatting; run before committing
```

Requires Zig 0.17.0.

## Layout

```text
src/main.zig   CLI glue
src/core/      pure: no I/O, plain unit tests
src/io/        impure: filesystem, git, subprocesses; tested in tmpDir
```

A new source file has to be added to the `test` block in `src/main.zig`, or
its tests are silently skipped.
