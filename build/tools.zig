// SPDX-License-Identifier: GPL-3.0-or-later
//! Build helpers: the test tools (`zig build fake-mango`, `virtual-pointer`, `key-probe`, ...).

const std = @import("std");
const libraries = @import("libraries.zig");
const addWaylandProtocol = @import("wayland_protocol.zig").addWaylandProtocol;

/// Comes from Fedora's `wlr-protocols-devel`.
const virtual_pointer_xml = "/usr/share/wlr-protocols/unstable/wlr-virtual-pointer-unstable-v1.xml";

/// How many tool modules carry unit tests.
const tool_module_count = 12;

/// Declares every test-tool step and returns the tools' modules, whose unit
/// tests `zig build test` also runs.
pub fn addToolSteps(
    b: *std.Build,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
) [tool_module_count]*std.Build.Module {
    const fake_mango_module = b.createModule(.{
        .root_source_file = b.path("tools/fake_mango_server.zig"),
        .target = target,
        .optimize = optimize,
    });
    const fake_tray_item_module = dbusTool(b, target, optimize, "tools/fake_tray_item.zig");
    const fake_upower_module = dbusTool(b, target, optimize, "tools/fake_upower.zig");
    const fake_network_manager_module = dbusTool(b, target, optimize, "tools/fake_network_manager.zig");
    const fake_bluez_module = dbusTool(b, target, optimize, "tools/fake_bluez.zig");
    const fake_mpris_player_module = dbusTool(b, target, optimize, "tools/fake_mpris_player.zig");
    const fake_logind_module = dbusTool(b, target, optimize, "tools/fake_logind.zig");
    const fake_keyring_client_module = fakeKeyringClientModule(b, target, optimize);
    const fake_polkit_module = dbusTool(b, target, optimize, "tools/fake_polkit.zig");
    const fake_polkit_helper_module = b.createModule(.{
        .root_source_file = b.path("tools/fake_polkit_helper.zig"),
        .target = target,
        .optimize = optimize,
    });

    addFakeMangoStep(b, fake_mango_module);
    addVirtualPointerStep(b, target, optimize);
    addFakeTrayItemStep(b, fake_tray_item_module);
    addFakeUpowerStep(b, fake_upower_module);
    addFakeNetworkManagerStep(b, fake_network_manager_module);
    addFakeBluezStep(b, fake_bluez_module);
    addFakeMprisPlayerStep(b, fake_mpris_player_module);
    addFakeLogindStep(b, fake_logind_module);
    addFakeKeyringClientStep(b, fake_keyring_client_module);
    addFakePolkitSteps(b, fake_polkit_module, fake_polkit_helper_module);
    addKeyProbeStep(b, target, optimize);
    const image_modules = addImageToolSteps(b, target, optimize);

    return .{ image_modules[0], image_modules[1], fake_mango_module, fake_tray_item_module, fake_upower_module, fake_network_manager_module, fake_bluez_module, fake_mpris_player_module, fake_logind_module, fake_keyring_client_module, fake_polkit_module, fake_polkit_helper_module };
}

// A tool that talks D-Bus: the tool's source plus the D-Bus wrapper import.
fn dbusTool(
    b: *std.Build,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
    source_path: []const u8,
) *std.Build.Module {
    const module = b.createModule(.{
        .root_source_file = b.path(source_path),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    module.addImport("dbus", dbusToolModule(b, target, optimize));
    return module;
}

// The D-Bus wrapper as its own module, for tools that live outside `src/`.
fn dbusToolModule(
    b: *std.Build,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
) *std.Build.Module {
    const module = b.createModule(.{
        .root_source_file = b.path("src/dbus/dbus.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    libraries.addDbus(b, module, target, optimize);
    return module;
}

// `zig build fake-tray-item` puts the stand-in tray item in `zig-out/bin/`
// for the tray check. A plain `zig build` leaves it out.
fn addFakeTrayItemStep(b: *std.Build, module: *std.Build.Module) void {
    const tool = b.addExecutable(.{ .name = "fake-tray-item", .root_module = module });
    const step = b.step("fake-tray-item", "Build the fake tray item used by the tray check");
    step.dependOn(&b.addInstallArtifact(tool, .{}).step);
}

// `zig build fake-upower` puts the stand-in UPower in `zig-out/bin/` for the
// indicator check. A plain `zig build` leaves it out.
fn addFakeUpowerStep(b: *std.Build, module: *std.Build.Module) void {
    const tool = b.addExecutable(.{ .name = "fake-upower", .root_module = module });
    const step = b.step("fake-upower", "Build the fake UPower used by the indicator check");
    step.dependOn(&b.addInstallArtifact(tool, .{}).step);
}

// `zig build fake-network-manager` puts the stand-in NetworkManager in
// `zig-out/bin/` for the indicator check. A plain `zig build` leaves it out.
fn addFakeNetworkManagerStep(b: *std.Build, module: *std.Build.Module) void {
    const tool = b.addExecutable(.{ .name = "fake-network-manager", .root_module = module });
    const step = b.step("fake-network-manager", "Build the fake NetworkManager used by the indicator check");
    step.dependOn(&b.addInstallArtifact(tool, .{}).step);
}

// `zig build fake-bluez` puts the stand-in BlueZ in `zig-out/bin/` for the
// indicator check. A plain `zig build` leaves it out.
fn addFakeBluezStep(b: *std.Build, module: *std.Build.Module) void {
    const tool = b.addExecutable(.{ .name = "fake-bluez", .root_module = module });
    const step = b.step("fake-bluez", "Build the fake BlueZ used by the indicator check");
    step.dependOn(&b.addInstallArtifact(tool, .{}).step);
}

// `zig build fake-mpris-player` puts the stand-in media player in
// `zig-out/bin/` for the popout check.
fn addFakeMprisPlayerStep(b: *std.Build, module: *std.Build.Module) void {
    const tool = b.addExecutable(.{ .name = "fake-mpris-player", .root_module = module });
    const step = b.step("fake-mpris-player", "Build the fake media player used by the popout check");
    step.dependOn(&b.addInstallArtifact(tool, .{}).step);
}

// `zig build fake-logind` puts the stand-in logind in `zig-out/bin/` for the
// brightness checks.
fn addFakeLogindStep(b: *std.Build, module: *std.Build.Module) void {
    const tool = b.addExecutable(.{ .name = "fake-logind", .root_module = module });
    const step = b.step("fake-logind", "Build the fake logind used by the brightness checks");
    step.dependOn(&b.addInstallArtifact(tool, .{}).step);
}

// The fake keyring client needs the D-Bus wrapper and the shell's own
// secret exchange, so both sides of the test run the same `sx-aes-1` code
// that the unit tests check against known answers.
fn fakeKeyringClientModule(
    b: *std.Build,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
) *std.Build.Module {
    const module = dbusTool(b, target, optimize, "tools/fake_keyring_client.zig");
    module.addImport("keyring_exchange", b.createModule(.{
        .root_source_file = b.path("src/keyring/secret_exchange.zig"),
        .target = target,
        .optimize = optimize,
    }));
    return module;
}

// `zig build fake-keyring-client` puts the stand-in gnome-keyring client in
// `zig-out/bin/` for the keyring prompter checks.
fn addFakeKeyringClientStep(b: *std.Build, module: *std.Build.Module) void {
    const tool = b.addExecutable(.{ .name = "fake-keyring-client", .root_module = module });
    const step = b.step("fake-keyring-client", "Build the fake gnome-keyring client used by the prompt checks");
    step.dependOn(&b.addInstallArtifact(tool, .{}).step);
}

// `zig build fake-polkit` and `zig build fake-polkit-helper` put the
// stand-in polkitd and its helper in `zig-out/bin/` for the polkit checks.
fn addFakePolkitSteps(b: *std.Build, polkit_module: *std.Build.Module, helper_module: *std.Build.Module) void {
    const polkit = b.addExecutable(.{ .name = "fake-polkit", .root_module = polkit_module });
    const polkit_step = b.step("fake-polkit", "Build the fake polkitd used by the prompt checks");
    polkit_step.dependOn(&b.addInstallArtifact(polkit, .{}).step);
    const helper = b.addExecutable(.{ .name = "fake-polkit-helper", .root_module = helper_module });
    const helper_step = b.step("fake-polkit-helper", "Build the fake polkit helper used by the prompt checks");
    helper_step.dependOn(&b.addInstallArtifact(helper, .{}).step);
}

// `zig build virtual-pointer` puts the click helper in `zig-out/bin/` for
// `scripts/check-bar.sh`. A plain `zig build` leaves it out.
fn addVirtualPointerStep(
    b: *std.Build,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
) void {
    const module = b.createModule(.{
        .root_source_file = b.path("tools/virtual_pointer.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    module.linkSystemLibrary("wayland-client", .{});
    const headers = b.addTranslateC(.{
        .root_source_file = b.path("tools/virtual_pointer.h"),
        .target = target,
        .optimize = optimize,
    });
    const header = addWaylandProtocol(b, module, .{ .cwd_relative = virtual_pointer_xml }, "wlr-virtual-pointer-unstable-v1");
    headers.addIncludePath(header.dirname());
    module.addImport("virtual_pointer_c", headers.createModule());

    const tool = b.addExecutable(.{ .name = "virtual-pointer", .root_module = module });
    const step = b.step("virtual-pointer", "Build the virtual pointer used by the click check");
    step.dependOn(&b.addInstallArtifact(tool, .{}).step);
}

// `zig build key-probe` puts the keyboard probe in `zig-out/bin/` for the
// keyboard checks. It uses the shell's own Wayland wrapper through
// `src/tool_api.zig`, so the probe tests the real keyboard code.
fn addKeyProbeStep(
    b: *std.Build,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
) void {
    const shell_api = b.createModule(.{
        .root_source_file = b.path("src/tool_api.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    libraries.addWayland(b, shell_api, target, optimize);
    const module = b.createModule(.{
        .root_source_file = b.path("tools/key_probe.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    module.addImport("shell", shell_api);

    const tool = b.addExecutable(.{ .name = "key-probe", .root_module = module });
    const step = b.step("key-probe", "Build the keyboard probe used by the keyboard checks");
    step.dependOn(&b.addInstallArtifact(tool, .{}).step);
}

// `zig build fake-mango` puts the stand-in Mango server in `zig-out/bin/` for
// `scripts/check-mango.sh`. A plain `zig build` leaves it out.
fn addFakeMangoStep(b: *std.Build, module: *std.Build.Module) void {
    const tool = b.addExecutable(.{ .name = "fake-mango", .root_module = module });
    const step = b.step("fake-mango", "Build the fake Mango server used by the checks");
    step.dependOn(&b.addInstallArtifact(tool, .{}).step);
}

// `zig build make-test-image` puts the test picture writer in `zig-out/bin/`
// for `scripts/check-wallpaper.sh`, and `zig build png-probe` the pixel
// reader for `scripts/check-screenshot.sh`. Both use the shell's own image
// wrappers (`src/image_tool_api.zig`).
fn addImageToolSteps(
    b: *std.Build,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
) [2]*std.Build.Module {
    const image_api = b.createModule(.{
        .root_source_file = b.path("src/image_tool_api.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    libraries.addPng(b, image_api, target, optimize);
    libraries.addJpeg(b, image_api, target, optimize);
    libraries.addWebp(b, image_api, target, optimize);
    const module = b.createModule(.{
        .root_source_file = b.path("tools/make_test_image.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    module.addImport("shell_images", image_api);

    const tool = b.addExecutable(.{ .name = "make-test-image", .root_module = module });
    const step = b.step("make-test-image", "Build the test picture writer used by the wallpaper check");
    step.dependOn(&b.addInstallArtifact(tool, .{}).step);

    const probe_module = b.createModule(.{
        .root_source_file = b.path("tools/png_probe.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    probe_module.addImport("shell_images", image_api);
    const probe = b.addExecutable(.{ .name = "png-probe", .root_module = probe_module });
    const probe_step = b.step("png-probe", "Build the PNG pixel reader used by the screenshot check");
    probe_step.dependOn(&b.addInstallArtifact(probe, .{}).step);
    return .{ module, probe_module };
}
