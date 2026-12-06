const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const test_filters = b.option(
        []const []const u8,
        "test-filter",
        "Only run tests whose name contains this string (repeatable)",
    ) orelse &.{};

    // One module rooted at main.zig. The executable and the test binary share
    // it, so `zig build test` sees every file main.zig references.
    const root_module = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
    });

    const exe = b.addExecutable(.{
        .name = "driver",
        .root_module = root_module,
    });
    b.installArtifact(exe);

    // zig build run -- <args>
    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    run_cmd.addPassthruArgs();
    const run_step = b.step("run", "Run the CLI (zig build run -- <args>)");
    run_step.dependOn(&run_cmd.step);

    // zig build test [-Dtest-filter=<substring>]
    const tests = b.addTest(.{
        .root_module = root_module,
        .filters = test_filters,
    });
    const test_step = b.step("test", "Run all tests");
    test_step.dependOn(&b.addRunArtifact(tests).step);

    // zig build check: compile the executable and the tests without installing
    // or running anything. ZLS picks this step up for build-on-save diagnostics.
    const exe_check = b.addExecutable(.{
        .name = "driver",
        .root_module = root_module,
    });
    const check_step = b.step("check", "Compile only (used by ZLS build-on-save)");
    check_step.dependOn(&exe_check.step);
    check_step.dependOn(&tests.step);

    // zig build verify: the one command to run before committing.
    const fmt_check = b.addFmt(.{
        .paths = &.{ b.path("src"), b.path("build.zig"), b.path("build.zig.zon") },
        .check = true,
    });
    const verify_step = b.step("verify", "Full check: install, tests, formatting");
    verify_step.dependOn(b.getInstallStep());
    verify_step.dependOn(test_step);
    verify_step.dependOn(&fmt_check.step);
}
