// SPDX-License-Identifier: GPL-3.0-or-later
//! Entry point of `ryoku-shell`. As `daemon` it shows a bar on every monitor and
//! answers commands until told to stop; with other words it is the client that
//! sends them to the daemon.

const std = @import("std");
const version = @import("version.zig");
const cli = @import("cli.zig");
const session_command = @import("session/session_command.zig");
const client_mode = @import("client_mode.zig");
const preset_command = @import("preset/preset_command.zig");
const socket_path = @import("ipc/socket_path.zig");
const Server = @import("ipc/server.zig").Server;
const event_loop = @import("event_loop.zig");
const Connection = @import("wayland/connection.zig").Connection;
const bar = @import("bar/bar.zig");
const BarSet = @import("bar/bar_set.zig").BarSet;
const ConfigStore = @import("config/config_store.zig").ConfigStore;
const config_path = @import("config/config_path.zig");
const keyring_source = @import("loop/keyring_source.zig");
const polkit_source = @import("loop/polkit_source.zig");
const Font = @import("text/font.zig").Font;
const FontLibrary = @import("text/font_face.zig").FontLibrary;
const font_defaults = @import("text/defaults.zig");

/// Longest hello line that fits; far more than the name and a version need.
const hello_line_capacity = 64;
/// Room for the whole command list, so it is written in one go.
const command_list_capacity = 512;
/// Exit status when the shell cannot start or cannot go on.
const failure_status = 1;
/// Exit status when the program was called without saying what to do.
const usage_status = 2;
const runtime_dir_variable = "XDG_RUNTIME_DIR";
const config_home_variable = "XDG_CONFIG_HOME";
const home_variable = "HOME";
const cache_home_variable = "XDG_CACHE_HOME";
/// Set by Mango to the path of its IPC socket.
const mango_socket_variable = "MANGO_INSTANCE_SIGNATURE";
/// Where icon themes and desktop files live, for the tray and the launcher.
const data_dirs_variable = "XDG_DATA_DIRS";
/// The user's own data folder, for their desktop files.
const data_home_variable = "XDG_DATA_HOME";
/// Where the launcher keeps its use counts.
const state_home_variable = "XDG_STATE_HOME";
/// Names the desktop, for `OnlyShowIn` and `NotShowIn` in desktop files.
const current_desktop_variable = "XDG_CURRENT_DESKTOP";
/// Where programs are looked for, to see whether a screenshot's "Open folder" can run.
const path_variable = "PATH";
const usage_text =
    \\Usage: ryoku-shell daemon      run the shell
    \\       ryoku-shell <command> [words]   send a command to the running shell
    \\       ryoku-shell commands   list every command
    \\       ryoku-shell install-session [--print] [--force] [--systemd] [--runit]   Mango keybinds (+ service files)
    \\       ryoku-shell preset list|show <name>|apply <name>   example configs
    \\
;

/// Runs the mode the command line asks for and returns the exit status.
pub fn main(init: std.process.Init) !u8 {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const runtime_dir = init.environ_map.get(runtime_dir_variable);
    // The first argument is the program's own name.
    switch (cli.parseArgs(args[@min(args.len, 1)..])) {
        .usage => {
            try std.Io.File.stderr().writeStreamingAll(init.io, usage_text);
            return usage_status;
        },
        .commands => return printCommands(init.io),
        .daemon => return runDaemon(init.io, runtime_dir, init.environ_map),
        .preset => |words| return preset_command.run(init.io, .{
            .xdg_config_home = init.environ_map.get(config_home_variable),
            .home = init.environ_map.get(home_variable),
        }, words),
        .install_session => |words| return session_command.run(init.io, .{
            .xdg_config_home = init.environ_map.get(config_home_variable),
            .home = init.environ_map.get(home_variable),
        }, words),
        .client => |words| {
            var path_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
            const path = try socket_path.socketPath(&path_buffer, runtime_dir);
            return client_mode.run(init.io, path, words);
        },
    }
}

// Prints every accepted first word, one per line.
fn printCommands(io: std.Io) !u8 {
    var stdout_buffer: [command_list_capacity]u8 = undefined;
    var stdout = std.Io.File.stdout().writerStreaming(io, &stdout_buffer);
    try cli.writeCommandList(&stdout.interface);
    try stdout.interface.flush();
    return 0;
}

// Prints the hello line, claims the socket and runs the shell.
fn runDaemon(io: std.Io, runtime_dir: ?[]const u8, environ: *const std.process.Environ.Map) !u8 {
    var line_buffer: [hello_line_capacity]u8 = undefined;
    try std.Io.File.stdout().writeStreamingAll(io, try helloLine(&line_buffer));

    var socket_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = try socket_path.socketPath(&socket_buffer, runtime_dir);
    var lock_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const lock_path = try socket_path.lockPath(&lock_buffer, runtime_dir);
    // Claimed before Wayland, so a second daemon never draws anything.
    var server = Server.open(io, path, lock_path) catch |err| {
        switch (err) {
            error.AlreadyRunning => std.log.err("daemon already running", .{}),
            else => std.log.err("ipc: cannot listen at {s}: {s}", .{ path, @errorName(err) }),
        }
        return failure_status;
    };
    defer server.close(io);

    var debug_allocator: std.heap.DebugAllocator(.{}) = .init;
    // `deinit` logs any leak itself, so its result needs no handling.
    defer _ = debug_allocator.deinit();

    var config_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const config_file = config_path.filePath(
        &config_buffer,
        environ.get(config_home_variable),
        environ.get(home_variable),
    ) catch |err| blk: {
        std.log.warn("config: path too long ({s}), using defaults", .{@errorName(err)});
        break :blk null;
    };
    var store = ConfigStore.init(config_file);
    const allocator = debug_allocator.allocator();
    // A bad or missing file is already logged and leaves the defaults.
    _ = store.load(io, allocator);

    const environment: event_loop.Environment = .{
        .mango_path = environ.get(mango_socket_variable),
        .tray = .{ .data_dirs = environ.get(data_dirs_variable), .home = environ.get(home_variable) },
        .theme = .{ .xdg_cache_home = environ.get(cache_home_variable), .home = environ.get(home_variable) },
        .launcher = .{
            .apps = .{
                .data_home = environ.get(data_home_variable),
                .home = environ.get(home_variable),
                .data_dirs = environ.get(data_dirs_variable),
                .current_desktop = environ.get(current_desktop_variable) orelse "",
            },
            .state_home = environ.get(state_home_variable),
        },
        .power = .{ .mango_path = environ.get(mango_socket_variable), .home = environ.get(home_variable) },
        .clipboard = .{ .state_home = environ.get(state_home_variable), .home = environ.get(home_variable) },
        .wallpaper = .{ .state_home = environ.get(state_home_variable), .home = environ.get(home_variable) },
        .keyring = .{ .test_answer = keyring_source.testAnswerFrom(environ) },
        .polkit = polkit_source.environmentFrom(environ),
        .screenshot = .{ .home = environ.get(home_variable), .path = environ.get(path_variable) },
        .config_file = store.filePath(),
    };
    return runShell(allocator, io, &server, &store, environment);
}

/// Returns the hello line, stored in `buffer`.
fn helloLine(buffer: []u8) ![]const u8 {
    return std.fmt.bufPrint(buffer, "ryoku-shell {s}\n", .{version.shell_version});
}

// Connects, shows the bars until told to stop and returns the exit status.
// `environment` says where Mango's socket and the icon themes are.
fn runShell(
    allocator: std.mem.Allocator,
    io: std.Io,
    server: *Server,
    store: *ConfigStore,
    environment: event_loop.Environment,
) u8 {
    const connection = Connection.open(allocator) catch |err| {
        std.log.err("wayland: cannot connect: {s}", .{@errorName(err)});
        return failure_status;
    };
    defer connection.close();
    std.log.info("wayland: connected, {d} output(s), layer-shell v{d}", .{
        connection.outputCount(),
        connection.layerShellVersion(),
    });

    return runWithFont(allocator, io, connection, server, store, environment);
}

// Opens the font the bars write with, runs them and returns the exit status.
fn runWithFont(
    allocator: std.mem.Allocator,
    io: std.Io,
    connection: *Connection,
    server: *Server,
    store: *ConfigStore,
    environment: event_loop.Environment,
) u8 {
    const library = FontLibrary.init() catch |err| {
        std.log.err("text: cannot start FreeType: {s}", .{@errorName(err)});
        return failure_status;
    };
    defer library.deinit();
    const font = Font.open(
        allocator,
        library,
        font_defaults.ui_font_family,
        bar.text_pixel_size,
    ) catch |err| {
        std.log.err("text: cannot open a font: {s}", .{@errorName(err)});
        return failure_status;
    };
    defer font.close();

    const text = BarText{ .font = font, .library = library };
    showBars(allocator, io, connection, server, text, store, environment) catch |err| {
        std.log.err("bar: stopped: {s}", .{@errorName(err)});
        return failure_status;
    };
    return 0;
}

// What the bars write with: the label font, and the library that opens the
// icon font when the config asks for icons.
const BarText = struct { font: *Font, library: FontLibrary };

// Shows the bars the config asks for and keeps them until the loop ends.
fn showBars(
    allocator: std.mem.Allocator,
    io: std.Io,
    connection: *Connection,
    server: *Server,
    text: BarText,
    store: *ConfigStore,
    environment: event_loop.Environment,
) !void {
    var bars = BarSet.init(allocator, io, connection, text.font, text.library);
    defer bars.deinit();
    try bars.rebuild(&store.config);
    std.log.info("bar: shown on {d} output(s)", .{bars.count()});

    switch (try event_loop.run(io, allocator, connection, &bars, store, server, environment)) {
        .signal => std.log.info("shutting down", .{}),
        .all_bars_closed => std.log.info("shutting down: no bar left to show", .{}),
        .quit_requested => std.log.info("shutting down: quit requested", .{}),
    }
}

test "hello line shows the name and version" {
    var line_buffer: [hello_line_capacity]u8 = undefined;
    const line = try helloLine(&line_buffer);
    try std.testing.expectEqualStrings("ryoku-shell 0.1.0\n", line);
}

test "hello line reports a buffer that is too small" {
    var tiny_buffer: [4]u8 = undefined;
    try std.testing.expectError(error.NoSpaceLeft, helloLine(&tiny_buffer));
}

test {
    _ = @import("test_modules.zig");
}
