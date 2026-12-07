const Stage = @import("state.zig").Stage;

pub const EventPayload = union(enum) {
    run_started,
    run_completed,
    run_reversed: struct { to: Stage, reason: []const u8 },
    run_advanced: struct { output_hash: [32]u8, verified_code_hash: ?[32]u8 },
    run_amend_started: struct { to: Stage, reason: []const u8 },
    run_amend_completed: struct { output_hash: [32]u8 },
    run_checked: struct { passed: bool },
    gear_changed: struct { to: Gear },
};

pub const Event = struct {
    seq: u64,
    payload: EventPayload,
};

pub const Gear = enum {
    manual,
    assist,
    cruise,
    autopilot,
};
