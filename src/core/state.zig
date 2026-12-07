const std = @import("std");
const event = @import("event.zig");
const Event = event.Event;
const EventPayload = event.EventPayload;

pub const Stage = enum {
    design,
    refine,
    implement,
    verify,
    evolve,
    release,

    pub fn next(self: Stage) ?Stage {
        return switch (self) {
            .design => .refine,
            .refine => .implement,
            .implement => .verify,
            .verify => .evolve,
            .evolve => .release,
            .release => null,
        };
    }

    pub fn prev(self: Stage) ?Stage {
        return switch (self) {
            .design => null,
            .refine => .design,
            .implement => .refine,
            .verify => .implement,
            .evolve => .verify,
            .release => .evolve,
        };
    }
};

pub const RunState = struct {
    stage: Stage,
    amend_stack: []const Stage,
};

pub fn fold(events: []const Event) !RunState {
    var state = RunState{
        .stage = .design,
        .amend_stack = &[_]Stage{},
    };

    var gate_passed = false;

    for (events) |e| {
        switch (e.payload) {
            .run_started => {},
            .run_completed => {},
            .run_reversed => {
                const prev_stage = state.stage.prev() orelse return error.AlreadyAtInitialStage;
                state.stage = prev_stage;
            },
            .run_advanced => {
                if (!gate_passed) {
                    return error.GateNotPassed;
                }
                gate_passed = false;
                const next_stage = state.stage.next() orelse return error.AlreadyAtFinalStage;
                state.stage = next_stage;
            },
            .run_amend_started => {},
            .run_amend_completed => {},
            .run_checked => {
                gate_passed = e.payload.run_checked.passed;
            },
            .gear_changed => {},
        }
    }

    return state;
}

// --- tests ---------------------------------------------------------------
/// Wraps payloads into a ledger, numbering `seq` from 0. Envelope details live
/// here so each test only states what happened.
fn ledger(comptime payloads: []const EventPayload) [payloads.len]Event {
    var events: [payloads.len]Event = undefined;
    for (payloads, 0..) |payload, i| {
        events[i] = .{ .seq = i, .payload = payload };
    }
    return events;
}

// 64 hex chars, the length of a SHA-256 digest in the ledger.
const fake_hash: [64]u8 = @splat('a');
const fake_code_hash: [64]u8 = @splat('c');

const green: EventPayload = .{ .run_checked = .{ .passed = true } };
const advance: EventPayload = .{ .run_advanced = .{
    .output_hash = fake_hash,
    .verified_code_hash = null,
} };
const advance_out_of_verify: EventPayload = .{ .run_advanced = .{
    .output_hash = fake_hash,
    .verified_code_hash = fake_code_hash,
} };

test "fold: start then five gated advances lands on release" {
    const events = ledger(&.{
        .run_started,
        green, advance, // design -> refine
        green, advance, // refine -> implement
        green, advance, // implement -> verify
        green, advance_out_of_verify, // verify -> evolve
        green, advance, // evolve -> release
    });

    const state = try fold(&events);

    try std.testing.expectEqual(Stage.release, state.stage);
}

test "fold: a green check is spent by the advance it gated" {
    const events = ledger(&.{
        .run_started,
        green, advance, // design -> refine
        advance, // refine -> implement, but nothing checked refine
    });

    try std.testing.expectError(error.GateNotPassed, fold(&events));
}
