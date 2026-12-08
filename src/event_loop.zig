// SPDX-License-Identifier: GPL-3.0-or-later
//! The shell's main loop: it waits for the compositor, a client, a config
//! file change, a request to stop or one of the optional sources (Mango, the
//! clock, the tray, ... see `loop/sources.zig`), and redraws the bars when the
//! compositor asks. Pointer input on the bars goes to the sources that own
//! what was hit (`loop/pointer_routes.zig`). Keys, pointer input on overlays
//! and closed overlay surfaces come from the overlay set and go to the
//! sources that own them (`loop/overlay_routes.zig`). What sources ask of
//! each other goes through the request router once per turn
//! (`loop/request_delivery.zig`); this file names no source.

const std = @import("std");
const linux = std.os.linux;
const posix = std.posix;
const Connection = @import("wayland/connection.zig").Connection;
const BarSet = @import("bar/bar_set.zig").BarSet;
const schema = @import("config/schema.zig");
const ConfigStore = @import("config/config_store.zig").ConfigStore;
const ConfigWatcher = @import("config/config_watcher.zig").ConfigWatcher;
const Server = @import("ipc/server.zig").Server;
const poll_slot = @import("loop/poll_slot.zig");
const sources_module = @import("loop/sources.zig");
const Sources = sources_module.Sources;
const client_requests = @import("loop/client_requests.zig");
const OverlayRoutes = @import("loop/overlay_routes.zig").OverlayRoutes;
const pointer_routes = @import("loop/pointer_routes.zig");
const stop_signals = @import("loop/stop_signals.zig");
const RequestRouter = @import("loop/request_router.zig").RequestRouter;
const RequestDelivery = @import("loop/request_delivery.zig").RequestDelivery;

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

    var watcher = openWatcher(io, store);
    defer if (watcher) |*open_watcher| open_watcher.deinit();

    var sources = Sources.init(io, allocator, environment);
    sources.attach(connection);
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
    // Lives as long as the loop, so a limit it hits is logged only once.
    var router = RequestRouter{};
    while (true) {
        try connection.dispatchPending();
        sources.followCompositor(bars);
        pointer_routes.handlePointer(connection, routes);
        // Keys first change their overlays, which are then shown once each.
        routes.showChanged(bars.overlays.drainKeys(routes));
        routeRequests(&router, &sources, bars, &store.config);
        try bars.redraw();
        try sources.drawOwnSurfaces();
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

// Delivers what the sources asked of each other since the last turn.
fn routeRequests(router: *RequestRouter, sources: *Sources, bars: *BarSet, config: *const schema.Config) void {
    sources.leaveRequests(router);
    var delivery = RequestDelivery{ .sources = sources, .config = config };
    router.drain(&delivery);
    delivery.finish(bars);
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

// Watches the directory of the config file, creating it first so a config
// written later is seen; null when there is no config path or the directory
// cannot be made or watched (the `reload` command still works).
fn openWatcher(io: std.Io, store: *const ConfigStore) ?ConfigWatcher {
    const file_path = store.filePath() orelse return null;
    const directory = std.fs.path.dirname(file_path) orelse return null;
    return ConfigWatcher.initCreating(io, directory);
}
