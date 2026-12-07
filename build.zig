// SPDX-License-Identifier: GPL-3.0-or-later
//! Build script: the `ryoku-shell` executable, the `run` and `test` steps. The
//! library links live in `build/libraries.zig`, the test tools (`fake-mango`,
//! `virtual-pointer`, `key-probe`, the fake D-Bus services) in `build/tools.zig`.

const std = @import("std");
const libraries = @import("build/libraries.zig");
const tools = @import("build/tools.zig");

/// Declares the build steps that `zig build` can run.
pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const shell_module = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    libraries.addWayland(b, shell_module, target, optimize);
    libraries.addText(b, shell_module, target, optimize);
    libraries.addTime(b, shell_module, target, optimize);
    libraries.addDbus(b, shell_module, target, optimize);
    libraries.addPng(b, shell_module, target, optimize);
    libraries.addJpeg(b, shell_module, target, optimize);
    libraries.addWebp(b, shell_module, target, optimize);
    libraries.addAudio(b, shell_module, target, optimize);
    libraries.addPam(b, shell_module, target, optimize);
    // The preset files are compiled in, so the binary works installed alone.
    shell_module.addAnonymousImport("preset_minimal", .{ .root_source_file = b.path("presets/minimal.conf") });
    shell_module.addAnonymousImport("preset_ryoku", .{ .root_source_file = b.path("presets/ryoku.conf") });

    // Same for the Mango keybinds, the systemd unit and the runit script that `install-session` writes.
    shell_module.addAnonymousImport("session_mango_conf", .{ .root_source_file = b.path("session/mango-ryoku-shell.conf") });
    shell_module.addAnonymousImport("session_service", .{ .root_source_file = b.path("session/ryoku-shell.service") });
    shell_module.addAnonymousImport("session_runit_run", .{ .root_source_file = b.path("session/runit/ryoku-shell/run") });

    const executable = b.addExecutable(.{
        .name = "ryoku-shell",
        .root_module = shell_module,
    });
    b.installArtifact(executable);

    const tool_modules = tools.addToolSteps(b, target, optimize);
    addRunStep(b, executable);
    addTestStep(b, shell_module, &tool_modules);
}

fn addRunStep(b: *std.Build, executable: *std.Build.Step.Compile) void {
    const run_command = b.addRunArtifact(executable);
    run_command.step.dependOn(b.getInstallStep());
    // Hands everything after `--` on to the program.
    run_command.addPassthruArgs();

    const run_step = b.step("run", "Run ryoku-shell");
    run_step.dependOn(&run_command.step);
}

fn addTestStep(b: *std.Build, shell_module: *std.Build.Module, tool_modules: []const *std.Build.Module) void {
    const test_step = b.step("test", "Run the unit tests");
    // Fails the build when a file with tests is missing from src/test_modules.zig.
    const test_list_check = b.addSystemCommand(&.{"scripts/check-test-list.sh"});
    test_list_check.has_side_effects = true;
    test_step.dependOn(&test_list_check.step);
    const shell_tests = b.addTest(.{ .root_module = shell_module });
    test_step.dependOn(&addAlwaysRun(b, shell_tests).step);
    for (tool_modules) |module| {
        const tests = b.addTest(.{ .root_module = module });
        test_step.dependOn(&addAlwaysRun(b, tests).step);
    }
}

/// Runs a test binary on every `zig build test`, even when nothing changed.
/// Some tests talk to sockets, files and timers, so a cached "passed" from an
/// earlier run would hide failures that only show up now and then.
fn addAlwaysRun(b: *std.Build, tests: *std.Build.Step.Compile) *std.Build.Step.Run {
    const run = b.addRunArtifact(tests);
    run.has_side_effects = true;
    return run;
}
