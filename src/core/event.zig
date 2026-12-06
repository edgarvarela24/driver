//! Pure. Tagged-union Event and its JSONL line encode/decode.
pub const EventPayload = union(enum) {
    run_started,
    run_completed,
    run_reversed: struct {
        reason: []const u8,
    },
    run_advanced: struct {
        output_hash: []const u8,
        verified_code_hash: ?[]const u8,
    },
    run_amend_started: struct {
        to: Stage,
        reason: []const u8,
    },
    run_amend_completed: struct {
        output_hash: []const u8,
    },
    run_checked: struct {
        passed: bool,
    },
    gear_changed,
};

pub const Event = struct {
    seq: u64,
    payload: EventPayload,
    gear: Gear,
    git_checkpoint: ?[]const u8,
};

pub const Gear = enum {
    manual,
    asssist,
    cruise,
    autopilot,
};

pub const Stage = union(enum) {
    design,
    refine,
    implement,
    verify,
    evolve,
    release,
};
