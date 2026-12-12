const std = @import("std");

const event = @import("event.zig");
const Event = event.Event;
const EventPayload = event.EventPayload;
const Gear = event.Gear;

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

    pub fn isGreaterThan(self: Stage, other: Stage) bool {
        return @backingInt(self) > @backingInt(other);
    }
};

const AmendFrame = struct {
    target: Stage,
    reason: []const u8,
};

pub const RunState = struct {
    stage: Stage,
    amend_stack: std.ArrayList(AmendFrame),
    gate_passed: bool,
    gear: Gear,
    artifact_hashes: std.EnumArray(Stage, ?[32]u8),
    verified_code_hash: ?[32]u8,

    pub fn init() RunState {
        var buffer: [5]AmendFrame = undefined;
        const stack = std.ArrayList(AmendFrame).initBuffer(&buffer);

        const hashes = std.EnumArray(Stage, ?[32]u8).init(.{
            .design = null,
            .refine = null,
            .implement = null,
            .verify = null,
            .evolve = null,
            .release = null,
        });

        return RunState{
            .stage = .design,
            .amend_stack = stack,
            .gate_passed = false,
            .gear = .manual,
            .artifact_hashes = hashes,
            .verified_code_hash = null,
        };
    }
};

pub fn fold(events: []const Event) !RunState {
    var state = RunState.init();

    for (events) |e| {
        switch (e.payload) {
            .run_started => {},
            .run_completed => {},
            .run_reversed => |payload| {
                if (payload.to == state.stage) {
                    return error.CannotReverseToCurrentStage;
                }
                if (payload.to.isGreaterThan(state.stage)) {
                    return error.CannotReverseToLaterStage;
                }
                if (Stage.verify.isGreaterThan(payload.to) or payload.to == .verify) {
                    state.verified_code_hash = null;
                }
                while (state.stage != payload.to) : (state.stage = state.stage.prev().?) {
                    state.artifact_hashes.set(state.stage, null);
                }
                state.artifact_hashes.set(state.stage, null);
                state.gate_passed = false;
            },
            .run_advanced => |payload| {
                if (!state.gate_passed) {
                    return error.GateNotPassed;
                }
                state.gate_passed = false;
                state.artifact_hashes.set(state.stage, payload.output_hash);
                if (payload.verified_code_hash) |code_hash| {
                    state.verified_code_hash = code_hash;
                }
                const next_stage = state.stage.next() orelse return error.AlreadyAtFinalStage;
                state.stage = next_stage;
            },
            .run_amend_started => |payload| {
                if (payload.to.isGreaterThan(state.stage) or payload.to == state.stage) {
                    return error.CannotAmendToLaterStage;
                }
                for (state.amend_stack.items) |frame| {
                    if (frame.target == payload.to) {
                        return error.CannotAmendAlreadyOnStack;
                    }
                }
                const new_frame = AmendFrame{
                    .target = payload.to,
                    .reason = payload.reason,
                };
                try state.amend_stack.appendBounded(new_frame);
            },
            .run_amend_completed => |payload| {
                if (state.amend_stack.items.len == 0) {
                    return error.AmendStackEmpty;
                }
                const frame = state.amend_stack.pop().?;
                state.artifact_hashes.set(frame.target, payload.output_hash);
            },
            .run_checked => |payload| {
                state.gate_passed = payload.passed;
            },
            .gear_changed => |payload| {
                state.gear = payload.to;
            },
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

// Raw SHA-256 digests. Hex is the codec's concern.
const fake_hash: [32]u8 = @splat('a');
const fake_code_hash: [32]u8 = @splat('c');

const green: EventPayload = .{ .run_checked = .{ .passed = true } };
const advance: EventPayload = .{ .run_advanced = .{
    .output_hash = fake_hash,
    .verified_code_hash = null,
} };
const advance_out_of_verify: EventPayload = .{ .run_advanced = .{
    .output_hash = fake_hash,
    .verified_code_hash = fake_code_hash,
} };

fn reverseTo(stage: Stage) EventPayload {
    return .{ .run_reversed = .{ .to = stage, .reason = "test" } };
}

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

test "fold: reverse lands on the named stage, however far back" {
    const events = ledger(&.{
        .run_started,
        green, advance, // design -> refine
        green, advance, // refine -> implement
        green, advance, // implement -> verify
        reverseTo(.design), // three stages back in one event
    });

    const state = try fold(&events);

    try std.testing.expectEqual(Stage.design, state.stage);
}

test "fold: a green check does not survive a reverse" {
    const events = ledger(&.{
        .run_started,
        green, advance, // design -> refine
        green, // refine is green
        reverseTo(.design), // one step back, so only the gate is under test
        advance, // design -> refine on refine's stale green
    });

    try std.testing.expectError(error.GateNotPassed, fold(&events));
}

test "fold: reverse to the current stage is an error" {
    const events = ledger(&.{
        .run_started,
        reverseTo(.design),
    });

    try std.testing.expectError(error.CannotReverseToCurrentStage, fold(&events));
}

test "fold: reverse to a later stage is illegal" {
    const events = ledger(&.{
        .run_started,
        reverseTo(.verify),
    });

    try std.testing.expectError(error.CannotReverseToLaterStage, fold(&events));
}

fn changeGear(gear: Gear) EventPayload {
    return .{ .gear_changed = .{ .to = gear } };
}

test "fold: gear changes are caught and recorded" {
    const events = ledger(&.{
        .run_started,
        changeGear(.autopilot),
    });

    const state = try fold(&events);

    try std.testing.expectEqual(.autopilot, state.gear);
}

test "fold: hashes are recorded in the advance event" {
    const events = ledger(&.{
        .run_started,
        green, advance, // design -> refine
        green, advance, // refine -> implement
        green, advance, // implement -> verify
        green, advance_out_of_verify, // verify -> evolve
        green, advance, // evolve -> release
    });

    const state = try fold(&events);

    try std.testing.expectEqual(fake_hash, state.artifact_hashes.get(.design));
    try std.testing.expectEqual(fake_hash, state.artifact_hashes.get(.refine));
    try std.testing.expectEqual(fake_hash, state.artifact_hashes.get(.implement));
    try std.testing.expectEqual(fake_hash, state.artifact_hashes.get(.verify));
    try std.testing.expectEqual(fake_hash, state.artifact_hashes.get(.evolve));
    try std.testing.expectEqual(fake_hash, state.artifact_hashes.get(.verify));
    try std.testing.expectEqual(fake_code_hash, state.verified_code_hash);
}

// --- reverse and hashes --------------------------------------------------
/// A digest unique to `stage`, so a test can tell whose hash sits in a slot.
fn hashOf(stage: Stage) [32]u8 {
    return @splat(@as(u8, 'A') + @backingInt(stage));
}

fn amendHashOf(stage: Stage) [32]u8 {
    return @splat(@backingInt(stage));
}

/// The advance out of `stage`, carrying that stage's own digest, plus the
/// code hash when the stage is Verify.
fn advanceFrom(stage: Stage) EventPayload {
    return .{ .run_advanced = .{
        .output_hash = hashOf(stage),
        .verified_code_hash = if (stage == .verify) fake_code_hash else null,
    } };
}

/// The amend started to `stage`, carrying the stage and a reason.
fn amendStartedTo(stage: Stage) EventPayload {
    return .{ .run_amend_started = .{
        .to = stage,
        .reason = "test",
    } };
}

fn amendCompleted(stage: Stage) EventPayload {
    return .{ .run_amend_completed = .{
        .output_hash = amendHashOf(stage),
    } };
}

/// Fills `buf` with the ledger of a Run that walked from Design to `to`, then
/// appends `last` if given. Returns the used part.
fn walk(buf: *[12]Event, to: Stage, last: ?EventPayload) []const Event {
    var len: usize = 0;
    buf[len] = .{ .seq = len, .payload = .run_started };
    len += 1;

    var stage: Stage = .design;
    while (stage != to) : (stage = stage.next().?) {
        buf[len] = .{ .seq = len, .payload = green };
        buf[len + 1] = .{ .seq = len + 1, .payload = advanceFrom(stage) };
        len += 2;
    }

    if (last) |payload| {
        buf[len] = .{ .seq = len, .payload = payload };
        len += 1;
    }
    return buf[0..len];
}

test "fold: reverse clears the artifact hashes at and after its target" {
    const events = ledger(&.{
        .run_started,
        green, advanceFrom(.design), // design -> refine
        green, advanceFrom(.refine), // refine -> implement
        green,              advanceFrom(.implement), // implement -> verify
        reverseTo(.refine),
    });

    const state = try fold(&events);

    // Upstream of the target: still passed, hash kept.
    try std.testing.expectEqual(hashOf(.design), state.artifact_hashes.get(.design));
    // The target is the active stage again, so it has no exit hash.
    try std.testing.expectEqual(null, state.artifact_hashes.get(.refine));
    // Downstream of the target: abandoned.
    try std.testing.expectEqual(null, state.artifact_hashes.get(.implement));
}

test "fold: reverse to verify clears the verified code hash" {
    const events = ledger(&.{
        .run_started,
        green, advanceFrom(.design), // design -> refine
        green, advanceFrom(.refine), // refine -> implement
        green, advanceFrom(.implement), // implement -> verify
        green, advanceFrom(.verify), // verify -> evolve, records the code hash
        reverseTo(.verify), // nearest target that un-passes Verify
    });

    const state = try fold(&events);

    try std.testing.expectEqual(null, state.verified_code_hash);
}

test "fold: reverse to evolve keeps the verified code hash" {
    const events = ledger(&.{
        .run_started,
        green, advanceFrom(.design), // design -> refine
        green, advanceFrom(.refine), // refine -> implement
        green, advanceFrom(.implement), // implement -> verify
        green, advanceFrom(.verify), // verify -> evolve, records the code hash
        green, advanceFrom(.evolve), // evolve -> release
        reverseTo(.evolve), // Verify is still passed
    });

    const state = try fold(&events);

    try std.testing.expectEqual(fake_code_hash, state.verified_code_hash);
    try std.testing.expectEqual(hashOf(.verify), state.artifact_hashes.get(.verify));
}

test "fold: a reverse leaves the hashes a fresh run to its target would have" {
    for (std.enums.values(Stage)) |from| {
        for (std.enums.values(Stage)) |target| {
            if (!from.isGreaterThan(target)) continue;
            errdefer std.debug.print("reverse {t} -> {t}\n", .{ from, target });

            var reversed_buf: [12]Event = undefined;
            var fresh_buf: [12]Event = undefined;
            const reversed = try fold(walk(&reversed_buf, from, reverseTo(target)));
            const fresh = try fold(walk(&fresh_buf, target, null));

            try std.testing.expectEqual(fresh.artifact_hashes, reversed.artifact_hashes);
            try std.testing.expectEqual(fresh.verified_code_hash, reversed.verified_code_hash);
        }
    }
}

test "fold: amend stack can push only strictly earlier stages" {
    const events = ledger(&.{
        .run_started,
        green, advanceFrom(.design), // design -> refine
        green, advanceFrom(.refine), // refine -> implement
        amendStartedTo(.implement), // illegal: not strictly earlier than implement
    });

    try std.testing.expectError(error.CannotAmendToLaterStage, fold(&events));
}

test "fold: amend stack cannot push one already on the stack" {
    const events = ledger(&.{
        .run_started,
        green, advanceFrom(.design), // design -> refine
        amendStartedTo(.design), // legal: design is strictly earlier than refine
        amendStartedTo(.design), // illegal: design is already on the stack
    });

    try std.testing.expectError(error.CannotAmendAlreadyOnStack, fold(&events));
}

test "fold: run_amend_completed re-hashes the artifact and returns to the interrupted stage" {
    const events = ledger(&.{
        .run_started,
        green, advanceFrom(.design), // design -> refine
        green, advanceFrom(.refine), // refine -> implement
        amendStartedTo(.design), // legal: design is strictly earlier than implement
        amendCompleted(.design), // re-hash design and return to implement
    });

    const state = try fold(&events);

    try std.testing.expectEqual(Stage.implement, state.stage);
    try std.testing.expectEqual(amendHashOf(.design), state.artifact_hashes.get(.design));
}
