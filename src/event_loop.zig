// SPDX-License-Identifier: GPL-3.0-or-later
//! The shell's main loop: it waits for the compositor, a client, a config
//! file change, a request to stop or one of the optional sources (Mango, the
//! clock, the tray, ... see `loop/sources.zig`), and redraws the bars when the
//! compositor asks. Clicks on tags and tray icons go to Mango and the tray;
//! hovers and clicks on popout triggers open their cards. Keys, pointer
//! input on overlays and closed overlay surfaces come from the overlay set
//! and go to the sources that own them (`loop/overlay_routes.zig`).

const std = @import("std");
const linux = std.os.linux;
const posix = std.posix;
const Connection = @import("wayland/connection.zig").Connection;
const BarSet = @import("bar/bar_set.zig").BarSet;
const ConfigStore = @import("config/config_store.zig").ConfigStore;
const ConfigWatcher = @import("config/config_watcher.zig").ConfigWatcher;
const Server = @import("ipc/server.zig").Server;
const poll_slot = @import("loop/poll_slot.zig");
const sources_module = @import("loop/sources.zig");
const Sources = sources_module.Sources;
const client_requests = @import("loop/client_requests.zig");
const OverlayRoutes = @import("loop/overlay_routes.zig").OverlayRoutes;
const stop_signals = @import("loop/stop_signals.zig");

/// Why the loop ended without an error.
pub const StopReason = enum {
    /// SIGINT or SIGTERM arrived.
    signal,
    /// The compositor removed every bar, so there is nothing left to show.
    all_bars_closed,
    /// A client sent `quit`.
    quit_requested,
};

/// What the shell learnt from its environment at start.
pub const Environment = sources_module.Environment;

/// Positions of the fixed slots in the list given to `poll`.
const display_index = 0;
const signal_index = 1;
const server_index = 2;
const watcher_index = 3;
/// The overlay set's key-repeat timer, while a keyboard overlay has the
/// keyboard.
const key_repeat_index = 4;
/// The optional sources take the slots from here on.
const first_source_index = 5;
const poll_fd_count = first_source_index + Sources.slot_count;

/// Runs until a stop signal or `quit` arrives or every bar is closed, answering
/// the clients of `server` meanwhile. `reload` re-reads the config into `store`
/// (`allocator` only holds the file text meanwhile) and rebuilds `bars` from
/// it. Each optional source runs only while the config shows it. Fails if the
/// connection to the compositor breaks.
pub fn run(
    io: std.Io,
    allocator: std.mem.Allocator,
    connection: *Connection,
    bars: *BarSet,
    store: *ConfigStore,
    server: *Server,
    environment: Environment,
) !StopReason {
    const signal_fd = try stop_signals.open();
    defer _ = linux.close(signal_fd);

    var watcher = openWatcher(store);
    defer if (watcher) |*open_watcher| open_watcher.deinit();

    var sources = Sources.init(io, allocator, environment);
    sources.clipboard.attach(connection);
    sources.dock.attach(connection);
    sources.screenshot.attach(connection);
    sources.controls.attach(connection);
    sources.settings.attachFile(store.filePath());
    sources.sync(&store.config);
    defer sources.close();
    sources.show(bars);

    var poll_fds: [poll_fd_count]posix.pollfd = @splat(poll_slot.empty);
    poll_fds[display_index].fd = connection.fd();
    poll_fds[signal_index].fd = signal_fd;
    poll_fds[server_index].fd = server.fd();
    if (watcher) |open_watcher| poll_fds[watcher_index].fd = open_watcher.fd();
    const source_slots = poll_fds[first_source_index..];
    const routes: OverlayRoutes = .{ .sources = &sources, .bars = bars };
    while (true) {
        try connection.dispatchPending();
        sources.clipboard.followCompositor();
        sources.dock.followCompositor(bars);
        handlePointer(connection, bars, &sources, routes);
        // Keys first change their overlays, which are then shown once each.
        routes.showChanged(bars.overlays.drainKeys(routes));
        sources.clipboard.copyCalcResult(sources.launcher.launcher.takeCopyRequest());
        sources.followControls(bars, &store.config);
        sources.followPowerMenu(bars);
        sources.followScreenshot();
        if (sources.prompt.follow(&sources.polkit, &sources.keyring)) sources.prompt.show(bars);
        while (bars.overlays.lock.takeEvent()) |event| sources.lock.compositorSaid(event, bars);
        try bars.update();
        try sources.controls.drawIdleInhibitor();
        routes.surfacesGone(bars.overlays.takeLost());
        if (bars.allGone()) return .all_bars_closed;

        // Refused while events are still queued: go round and handle them.
        if (!connection.prepareRead()) continue;
        const timeout_ms = sources.setPollFds(source_slots);
        poll_fds[key_repeat_index].fd = bars.overlays.keyRepeatFd() orelse poll_slot.unused_fd;
        try waitAndRead(connection, &poll_fds, timeout_ms);
        if (poll_fds[signal_index].revents != 0) return .signal;
        // The repeats are queued now and handled at the top of the next turn.
        if (poll_fds[key_repeat_index].revents != 0) bars.overlays.handleKeyRepeat();
        var reloaded = false;
        if (poll_fds[server_index].revents != 0) {
            switch (client_requests.answerClient(io, allocator, bars, store, server, &sources)) {
                .quit => return .quit_requested,
                .reloaded => reloaded = true,
                .answered => {},
            }
        }
        if (poll_fds[watcher_index].revents != 0 and watcher.?.drain()) {
            client_requests.reloadAfterFileChange(io, allocator, bars, store);
            reloaded = true;
        }
        sources.process(source_slots, bars);
        // Rebuilt bars start empty, so they get the current state again.
        if (reloaded) {
            sources.sync(&store.config);
            sources.show(bars);
        }
    }
}

// Drains the pointer events the last dispatch queued: a click on a tag
// switches to it, a click or scroll on a tray icon goes to its item,
// hovers and clicks open, pin and close popouts, and input on an overlay
// goes to its source. The card then matches.
fn handlePointer(connection: *Connection, bars: *BarSet, sources: *Sources, routes: OverlayRoutes) void {
    while (connection.nextPointerEvent()) |event| {
        const result = bars.handlePointer(event);
        sources.popout.pointerOver(bars.popoutTarget());
        if (result.pressed_bar) sources.popout.closePopout();
        const action = result.action orelse continue;
        switch (action) {
            .switch_tag => |tag_number| sources.mango.switchTag(tag_number),
            .tray_item => |request| sources.tray.send(request.index, request.action),
            .popout_trigger => |trigger| sources.popout.pressTrigger(trigger),
            .toggle_controls => {
                _ = sources.controls.command(.toggle);
                sources.controls.show(bars);
            },
            .overlay => |input| routes.handlePointer(input),
            .popout => |card_action| switch (card_action) {
                .close => sources.popout.closePopout(),
                .set_volume => |percent| sources.audio.setVolume(percent),
                .toggle_mute => sources.audio.toggleMute(),
                .set_default_sink => |index| sources.audio.setDefaultSink(index),
                .set_wifi => |on| sources.system.setWifiEnabled(on),
                .join_access_point => |index| sources.system.activateAccessPoint(index),
                .set_bluetooth_power => |on| sources.system.setBluetoothPower(on),
                .toggle_bluetooth_device => |index| sources.system.toggleBluetoothDevice(index),
                .music => |control| sources.music.send(control),
            },
        }
    }
    sources.popout.show(bars);
}

// Must follow a successful `prepareRead`, which this always completes with
// either a read or a cancel.
fn waitAndRead(connection: *Connection, poll_fds: []posix.pollfd, timeout_ms: i32) !void {
    {
        errdefer connection.cancelRead();
        try connection.flush();
        _ = try posix.poll(poll_fds, timeout_ms);
    }

    // A hang up or error also counts: reading is what reports it.
    if (poll_fds[display_index].revents != 0) {
        try connection.readEvents();
    } else {
        connection.cancelRead();
    }
}

// Watches the directory of the config file; null when there is no file or
// the directory cannot be watched (the `reload` command still works).
fn openWatcher(store: *const ConfigStore) ?ConfigWatcher {
    const file_path = store.filePath() orelse return null;
    const directory = std.fs.path.dirname(file_path) orelse return null;
    return ConfigWatcher.init(directory);
}
