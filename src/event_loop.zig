// SPDX-License-Identifier: GPL-3.0-or-later
//! The shell's main loop: it waits for the compositor, a client, a config
//! file change, a request to stop or one of the optional sources (Mango, the
//! clock, the tray, ... see `loop/sources.zig`), and redraws the bars when the
//! compositor asks. Clicks on tags and tray icons go to Mango and the tray;
//! hovers and clicks on popout triggers open their cards. Keys go to the
//! launcher, the power menu, the control centre, the overview, the lock
//! screen and the settings window, the surfaces that take the keyboard.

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
/// The key repeat timer of the launcher's keyboard, while it is open.
const key_repeat_index = 4;
/// The same for the power menu's keyboard.
const power_key_repeat_index = 5;
/// The same for the lock screen's keyboard.
const lock_key_repeat_index = 6;
/// The same for the overview's keyboard.
const overview_key_repeat_index = 7;
/// The same for the clipboard panel's keyboard.
const clipboard_key_repeat_index = 8;
/// The same for the control centre's keyboard.
const controls_key_repeat_index = 9;
/// The same for the password prompt's keyboard.
const prompt_key_repeat_index = 10;
/// The same for the screenshot overlay's keyboard.
const screenshot_key_repeat_index = 11;
/// The same for the settings window's keyboard.
const settings_key_repeat_index = 12;
/// The optional sources take the slots from here on.
const first_source_index = 13;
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
    while (true) {
        try connection.dispatchPending();
        sources.clipboard.followCompositor();
        sources.dock.followCompositor(bars);
        handlePointer(connection, bars, &sources);
        handleKeys(bars, &sources);
        sources.clipboard.copyCalcResult(sources.launcher.launcher.takeCopyRequest());
        sources.followControls(bars, &store.config);
        sources.followPowerMenu(bars);
        sources.followScreenshot();
        if (sources.prompt.follow(&sources.polkit, &sources.keyring)) sources.prompt.show(bars);
        while (bars.overlays.lock.takeEvent()) |event| sources.lock.compositorSaid(event, bars);
        try bars.update();
        try sources.controls.drawIdleInhibitor();
        if (bars.overlays.launcher.takeCompositorClosed()) sources.launcher.surfaceGone(bars);
        if (bars.overlays.clipboard.takeCompositorClosed()) sources.clipboard.surfaceGone(bars);
        if (bars.overlays.power.takeCompositorClosed()) sources.power.surfaceGone(bars);
        if (bars.overlays.prompt.takeCompositorClosed()) {
            _ = sources.prompt.surfaceGone(&sources.polkit, &sources.keyring);
            sources.prompt.show(bars);
        }
        if (bars.overlays.controls.takeCompositorClosed()) sources.controls.surfaceGone(bars);
        if (bars.overlays.overview.takeCompositorClosed()) sources.overview.surfaceGone(bars);
        if (bars.overlays.screenshot.takeCompositorClosed()) sources.screenshot.surfaceGone(bars);
        if (bars.overlays.settings.takeCompositorClosed()) sources.settings.surfaceGone(bars);
        if (bars.allGone()) return .all_bars_closed;

        // Refused while events are still queued: go round and handle them.
        if (!connection.prepareRead()) continue;
        const timeout_ms = sources.setPollFds(source_slots);
        poll_fds[key_repeat_index].fd = bars.overlays.launcher.repeatFd() orelse poll_slot.unused_fd;
        poll_fds[clipboard_key_repeat_index].fd = bars.overlays.clipboard.repeatFd() orelse poll_slot.unused_fd;
        poll_fds[power_key_repeat_index].fd = bars.overlays.power.repeatFd() orelse poll_slot.unused_fd;
        poll_fds[controls_key_repeat_index].fd = bars.overlays.controls.repeatFd() orelse poll_slot.unused_fd;
        poll_fds[lock_key_repeat_index].fd = bars.overlays.lock.repeatFd() orelse poll_slot.unused_fd;
        poll_fds[prompt_key_repeat_index].fd = bars.overlays.prompt.repeatFd() orelse poll_slot.unused_fd;
        poll_fds[overview_key_repeat_index].fd = bars.overlays.overview.repeatFd() orelse poll_slot.unused_fd;
        poll_fds[screenshot_key_repeat_index].fd = bars.overlays.screenshot.repeatFd() orelse poll_slot.unused_fd;
        poll_fds[settings_key_repeat_index].fd = bars.overlays.settings.repeatFd() orelse poll_slot.unused_fd;
        try waitAndRead(connection, &poll_fds, timeout_ms);
        if (poll_fds[signal_index].revents != 0) return .signal;
        // The repeats are queued now and handled at the top of the next turn.
        if (poll_fds[key_repeat_index].revents != 0) bars.overlays.launcher.handleRepeatTimer();
        if (poll_fds[clipboard_key_repeat_index].revents != 0) bars.overlays.clipboard.handleRepeatTimer();
        if (poll_fds[power_key_repeat_index].revents != 0) bars.overlays.power.handleRepeatTimer();
        if (poll_fds[controls_key_repeat_index].revents != 0) bars.overlays.controls.handleRepeatTimer();
        if (poll_fds[lock_key_repeat_index].revents != 0) bars.overlays.lock.handleRepeatTimer();
        if (poll_fds[prompt_key_repeat_index].revents != 0) bars.overlays.prompt.handleRepeatTimer();
        if (poll_fds[overview_key_repeat_index].revents != 0) bars.overlays.overview.handleRepeatTimer();
        if (poll_fds[screenshot_key_repeat_index].revents != 0) bars.overlays.screenshot.handleRepeatTimer();
        if (poll_fds[settings_key_repeat_index].revents != 0) bars.overlays.settings.handleRepeatTimer();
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
// switches to it, a click or scroll on a tray icon goes to its item, and
// hovers and clicks open, pin and close popouts. The card then matches.
fn handlePointer(connection: *Connection, bars: *BarSet, sources: *Sources) void {
    while (connection.nextPointerEvent()) |event| {
        const result = bars.handlePointer(event);
        sources.screenshot.handlePointer(event, bars);
        sources.popout.pointerOver(bars.popoutTarget());
        if (result.pressed_bar) sources.popout.closePopout();
        const action = result.action orelse continue;
        switch (action) {
            .switch_tag => |tag_number| sources.mango.switchTag(tag_number),
            .tray_item => |request| sources.tray.send(request.index, request.action),
            .popout_trigger => |trigger| sources.popout.pressTrigger(trigger),
            .notification => |click| sources.notifications.click(click),
            .launcher => |input| {
                if (sources.launcher.handlePointer(input)) sources.launcher.show(bars);
            },
            .clipboard => |input| {
                if (sources.clipboard.handlePointer(input)) sources.clipboard.show(bars);
            },
            .power => |input| {
                if (sources.power.handlePointer(input)) sources.power.show(bars);
            },
            .prompt => |hit| {
                if (sources.prompt.handlePress(hit, &sources.polkit, &sources.keyring)) sources.prompt.show(bars);
            },
            .controls => |input| {
                if (sources.controls.handlePointer(input)) sources.controls.show(bars);
            },
            .toggle_controls => {
                _ = sources.controls.command(.toggle);
                sources.controls.show(bars);
            },
            .overview => |input| {
                if (sources.overview.handlePointer(input)) sources.overview.show(bars);
            },
            .dock => |input| {
                if (sources.dock.handlePointer(input)) sources.dock.show(bars);
            },
            .settings => |input| {
                if (sources.settings.handlePointer(input, bars.overlays.settings.heights())) sources.settings.show(bars);
            },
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

// Drains the key events the last dispatch (or the repeat timers) queued
// into the launcher, the power menu, the control centre, the overview and
// the lock screen, then
// shows each panel what changed.
fn handleKeys(bars: *BarSet, sources: *Sources) void {
    var launcher_changed = false;
    while (bars.overlays.launcher.nextKey()) |event| {
        if (sources.launcher.handleKey(event)) launcher_changed = true;
    }
    if (launcher_changed) sources.launcher.show(bars);
    var clipboard_changed = false;
    while (bars.overlays.clipboard.nextKey()) |event| {
        if (sources.clipboard.handleKey(event)) clipboard_changed = true;
    }
    if (clipboard_changed) sources.clipboard.show(bars);
    var power_changed = false;
    while (bars.overlays.power.nextKey()) |event| {
        if (sources.power.handleKey(event)) power_changed = true;
    }
    if (power_changed) sources.power.show(bars);
    var controls_changed = false;
    while (bars.overlays.controls.nextKey()) |event| {
        if (sources.controls.handleKey(event, bars.overlays.controls.panelHeight())) controls_changed = true;
    }
    if (controls_changed) sources.controls.show(bars);
    var overview_changed = false;
    while (bars.overlays.overview.nextKey()) |event| {
        if (sources.overview.handleKey(event)) overview_changed = true;
    }
    if (overview_changed) sources.overview.show(bars);
    var prompt_changed = false;
    while (bars.overlays.prompt.nextKey()) |event| {
        if (sources.prompt.handleKey(event, &sources.polkit, &sources.keyring)) prompt_changed = true;
    }
    if (prompt_changed) sources.prompt.show(bars);
    var lock_changed = false;
    while (bars.overlays.lock.nextKey()) |event| {
        if (sources.lock.handleKey(event)) lock_changed = true;
    }
    if (lock_changed) sources.lock.show(bars);
    while (bars.overlays.screenshot.nextKey()) |event| sources.screenshot.handleKey(event, bars);
    var settings_changed = false;
    while (bars.overlays.settings.nextKey()) |event| {
        if (sources.settings.handleKey(event, bars.overlays.settings.heights())) settings_changed = true;
    }
    if (settings_changed) sources.settings.show(bars);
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
