//! CLI entry point: argument parsing and human/JSON output formatting.
//! Thin glue that wires io -> core -> io. See docs/architecture-v0.1.md.

const std = @import("std");

pub fn main(init: std.process.Init) !void {
    _ = init;
}

// Zig only runs tests in files reachable from the test root, so every module
// is referenced here. A new file must be added to this list or its tests are
// silently skipped.
test {
    _ = @import("core/event.zig");
    _ = @import("core/state.zig");
    _ = @import("core/artifact.zig");
    _ = @import("core/gate.zig");
    _ = @import("io/fs.zig");
    _ = @import("io/git.zig");
    _ = @import("io/runner.zig");
}
