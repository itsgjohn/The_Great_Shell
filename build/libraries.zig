// SPDX-License-Identifier: GPL-3.0-or-later
//! Build helpers: link each system library and expose its C declarations to a module.

const std = @import("std");
const addWaylandProtocol = @import("wayland_protocol.zig").addWaylandProtocol;

/// Comes from Fedora's `wayland-protocols-devel`.
const xdg_shell_xml = "/usr/share/wayland-protocols/stable/xdg-shell/xdg-shell.xml";

/// Comes from Fedora's `wayland-protocols-devel`; the lock screen uses it.
const session_lock_xml = "/usr/share/wayland-protocols/staging/ext-session-lock/ext-session-lock-v1.xml";

/// Comes from Fedora's `wayland-protocols-devel`; the clipboard history uses it.
const ext_data_control_xml = "/usr/share/wayland-protocols/staging/ext-data-control/ext-data-control-v1.xml";

/// Comes from Fedora's `wlr-protocols-devel`; the clipboard's fallback for
/// compositors without the ext protocol.
const wlr_data_control_xml = "/usr/share/wlr-protocols/unstable/wlr-data-control-unstable-v1.xml";

/// Comes from Fedora's `wayland-protocols-devel`; the control centre's idle
/// inhibit toggle uses it.
const idle_inhibit_xml = "/usr/share/wayland-protocols/unstable/idle-inhibit/idle-inhibit-unstable-v1.xml";

/// Comes from Fedora's `wlr-protocols-devel`; the dock lists windows with it.
const foreign_toplevel_xml = "/usr/share/wlr-protocols/unstable/wlr-foreign-toplevel-management-unstable-v1.xml";

/// Come from Fedora's `wayland-protocols-devel`; the screenshot tool copies
/// outputs with them.
const image_capture_source_xml = "/usr/share/wayland-protocols/staging/ext-image-capture-source/ext-image-capture-source-v1.xml";
const image_copy_capture_xml = "/usr/share/wayland-protocols/staging/ext-image-copy-capture/ext-image-copy-capture-v1.xml";

/// Comes from Fedora's `wlr-protocols-devel`; the screenshot tool's fallback
/// for compositors without the ext capture protocols.
const screencopy_xml = "/usr/share/wlr-protocols/unstable/wlr-screencopy-unstable-v1.xml";

/// Comes from Fedora's `wayland-protocols-devel`; only linked, see `addWayland`.
const foreign_toplevel_list_xml = "/usr/share/wayland-protocols/staging/ext-foreign-toplevel-list/ext-foreign-toplevel-list-v1.xml";

/// The libraries that find, rasterise and shape fonts.
const text_libraries = [_][]const u8{ "fontconfig", "freetype2", "harfbuzz" };
/// Header folders outside `/usr/include`, as `pkg-config --cflags` reports them
/// on Fedora; translating C does not ask `pkg-config` by itself.
const text_include_paths = [_][]const u8{ "/usr/include/freetype2", "/usr/include/harfbuzz" };

/// Links the system Wayland client library and gives `module` the C
/// declarations as the import `wayland_c`.
pub fn addWayland(
    b: *std.Build,
    module: *std.Build.Module,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
) void {
    module.linkSystemLibrary("wayland-client", .{});
    // Turns key codes into symbols and text (Fedora's `libxkbcommon-devel`).
    module.linkSystemLibrary("xkbcommon", .{});

    const headers = b.addTranslateC(.{
        .root_source_file = b.path("src/wayland/c.h"),
        .target = target,
        .optimize = optimize,
    });

    const layer_shell_xml = b.path("protocols/wlr-layer-shell-unstable-v1.xml");
    const layer_shell_header = addWaylandProtocol(b, module, layer_shell_xml, "wlr-layer-shell-unstable-v1");
    headers.addIncludePath(layer_shell_header.dirname());

    const session_lock_header = addWaylandProtocol(b, module, .{ .cwd_relative = session_lock_xml }, "ext-session-lock-v1");
    headers.addIncludePath(session_lock_header.dirname());

    const ext_data_control_header = addWaylandProtocol(b, module, .{ .cwd_relative = ext_data_control_xml }, "ext-data-control-v1");
    headers.addIncludePath(ext_data_control_header.dirname());

    const wlr_data_control_header = addWaylandProtocol(b, module, .{ .cwd_relative = wlr_data_control_xml }, "wlr-data-control-unstable-v1");
    headers.addIncludePath(wlr_data_control_header.dirname());

    const foreign_toplevel_header = addWaylandProtocol(b, module, .{ .cwd_relative = foreign_toplevel_xml }, "wlr-foreign-toplevel-management-unstable-v1");
    headers.addIncludePath(foreign_toplevel_header.dirname());

    const idle_inhibit_header = addWaylandProtocol(b, module, .{ .cwd_relative = idle_inhibit_xml }, "idle-inhibit-unstable-v1");
    headers.addIncludePath(idle_inhibit_header.dirname());

    const capture_source_header = addWaylandProtocol(b, module, .{ .cwd_relative = image_capture_source_xml }, "ext-image-capture-source-v1");
    headers.addIncludePath(capture_source_header.dirname());

    const copy_capture_header = addWaylandProtocol(b, module, .{ .cwd_relative = image_copy_capture_xml }, "ext-image-copy-capture-v1");
    headers.addIncludePath(copy_capture_header.dirname());

    const screencopy_header = addWaylandProtocol(b, module, .{ .cwd_relative = screencopy_xml }, "wlr-screencopy-unstable-v1");
    headers.addIncludePath(screencopy_header.dirname());

    // A capture source can also be made from a toplevel handle, so the
    // generated code needs that interface to link, as with xdg-shell below.
    _ = addWaylandProtocol(b, module, .{ .cwd_relative = foreign_toplevel_list_xml }, "ext-foreign-toplevel-list-v1");

    // Layer shell can parent an xdg popup, so its generated code needs the
    // xdg-shell symbols to link even though we include no xdg-shell header.
    _ = addWaylandProtocol(b, module, .{ .cwd_relative = xdg_shell_xml }, "xdg-shell");

    module.addImport("wayland_c", headers.createModule());
}

/// Links the system font libraries and gives `module` their C declarations as the
/// import `text_c`.
pub fn addText(
    b: *std.Build,
    module: *std.Build.Module,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
) void {
    for (text_libraries) |library| {
        module.linkSystemLibrary(library, .{});
    }

    const headers = b.addTranslateC(.{
        .root_source_file = b.path("src/text/c.h"),
        .target = target,
        .optimize = optimize,
    });
    for (text_include_paths) |path| {
        headers.addSystemIncludePath(.{ .cwd_relative = path });
    }

    module.addImport("text_c", headers.createModule());
}

/// Gives `module` the C time functions (`localtime_r`, `strftime`) as the import
/// `time_c`. The standard library has no time zone support, so libc does it.
pub fn addTime(
    b: *std.Build,
    module: *std.Build.Module,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
) void {
    const headers = b.addTranslateC(.{
        .root_source_file = b.path("src/clock/c.h"),
        .target = target,
        .optimize = optimize,
    });
    module.addImport("time_c", headers.createModule());
}

/// Which library provides sd-bus: systemd's on most distros, elogind's on Void.
const SdBus = enum { auto, systemd, elogind };

/// Where elogind installs its copy of the systemd headers (`<systemd/sd-bus.h>`).
const elogind_include_path = "/usr/include/elogind";

/// The `-Dsd_bus` choice once resolved, so each call to `addDbus` (the shell and
/// the test tools) agrees and the option is declared only once.
var resolved_sd_bus: ?SdBus = null;

/// Answers whether `pkg-config` knows `name`; false also when it is not installed.
fn pkgConfigHas(b: *std.Build, name: []const u8) bool {
    var exit_code: u8 = 0;
    _ = b.runAllowFail(&.{ "pkg-config", "--exists", name }, &exit_code, .ignore) catch return false;
    return exit_code == 0;
}

/// Reads `-Dsd_bus` and turns `auto` into `systemd` or `elogind`, stopping the
/// build with a clear message when the chosen library is missing.
fn resolveSdBus(b: *std.Build) SdBus {
    if (resolved_sd_bus) |choice| return choice;
    const wanted = b.option(SdBus, "sd_bus", "Library that provides sd-bus: systemd, elogind or auto (default: libsystemd if found, else libelogind)") orelse .auto;
    const choice: SdBus = switch (wanted) {
        .auto => if (pkgConfigHas(b, "libsystemd")) .systemd else .elogind,
        else => wanted,
    };
    const library = if (choice == .systemd) "libsystemd" else "libelogind";
    if (!pkgConfigHas(b, library)) {
        const package = if (choice == .systemd) "systemd-devel" else "elogind-devel";
        std.debug.panic("sd-bus: pkg-config cannot find {s}; install {s} or pick another -Dsd_bus", .{ library, package });
    }
    resolved_sd_bus = choice;
    return choice;
}

/// Links the sd-bus library chosen by `-Dsd_bus` and gives `module` its
/// declarations as the import `dbus_c`. sd-bus hands out one fd, which fits the
/// shell's single poll loop.
pub fn addDbus(
    b: *std.Build,
    module: *std.Build.Module,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
) void {
    const choice = resolveSdBus(b);
    module.linkSystemLibrary(if (choice == .systemd) "libsystemd" else "libelogind", .{});
    const headers = b.addTranslateC(.{
        .root_source_file = b.path("src/dbus/c.h"),
        .target = target,
        .optimize = optimize,
    });
    // elogind keeps the `systemd/` headers in a subfolder, so the include in c.h is unchanged.
    if (choice == .elogind) headers.addIncludePath(.{ .cwd_relative = elogind_include_path });
    module.addImport("dbus_c", headers.createModule());
}

/// Links libpng and gives `module` its declarations as the import `png_c`, for
/// decoding tray icons.
pub fn addPng(
    b: *std.Build,
    module: *std.Build.Module,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
) void {
    module.linkSystemLibrary("libpng", .{});
    const headers = b.addTranslateC(.{
        .root_source_file = b.path("src/image/c.h"),
        .target = target,
        .optimize = optimize,
    });
    module.addImport("png_c", headers.createModule());
}

/// Links libjpeg and compiles the shim that catches its errors, and gives
/// `module` the shim's declarations as the import `jpeg_c`, for JPEG
/// wallpapers (Fedora's `libjpeg-turbo-devel`).
pub fn addJpeg(
    b: *std.Build,
    module: *std.Build.Module,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
) void {
    module.linkSystemLibrary("libjpeg", .{});
    module.addCSourceFiles(.{
        .root = b.path("src/image"),
        .files = &.{"jpeg_shim.c"},
        .flags = &.{"-std=gnu11"},
    });
    const headers = b.addTranslateC(.{
        .root_source_file = b.path("src/image/jpeg_c.h"),
        .target = target,
        .optimize = optimize,
    });
    module.addImport("jpeg_c", headers.createModule());
}

/// Links libwebp and gives `module` its declarations as the import `webp_c`,
/// for WebP wallpapers (Fedora's `libwebp-devel`).
pub fn addWebp(
    b: *std.Build,
    module: *std.Build.Module,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
) void {
    module.linkSystemLibrary("libwebp", .{});
    const headers = b.addTranslateC(.{
        .root_source_file = b.path("src/image/webp_c.h"),
        .target = target,
        .optimize = optimize,
    });
    module.addImport("webp_c", headers.createModule());
}

/// Links libpam and gives `module` its declarations (and `getpwuid`) as the
/// import `pam_c`, for the lock screen's password check (Fedora's `pam-devel`).
pub fn addPam(
    b: *std.Build,
    module: *std.Build.Module,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
) void {
    module.linkSystemLibrary("pam", .{});
    const headers = b.addTranslateC(.{
        .root_source_file = b.path("src/lock/c.h"),
        .target = target,
        .optimize = optimize,
    });
    module.addImport("pam_c", headers.createModule());
}

/// Compiles the PipeWire shim, links libpipewire and gives `module` the shim's
/// declarations as the import `audio_c`. PipeWire's API is inline functions
/// and macros, so C calls it and Zig calls the shim.
pub fn addAudio(
    b: *std.Build,
    module: *std.Build.Module,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
) void {
    module.linkSystemLibrary("libpipewire-0.3", .{});
    module.addCSourceFiles(.{
        .root = b.path("src/audio"),
        .files = &.{ "pipewire_shim.c", "pipewire_controls.c" },
        .flags = &.{"-std=gnu11"},
    });
    const headers = b.addTranslateC(.{
        .root_source_file = b.path("src/audio/c.h"),
        .target = target,
        .optimize = optimize,
    });
    module.addImport("audio_c", headers.createModule());
}
