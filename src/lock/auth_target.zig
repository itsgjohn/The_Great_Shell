// SPDX-License-Identifier: GPL-3.0-or-later
//! Whose password the lock screen checks and with which PAM service: the
//! user the shell runs as, and `[lock] pam_service` when its service file
//! exists, else `login`. Worked out once per lock, before the child that
//! runs PAM is forked, so the child only reads it.

const std = @import("std");
const schema = @import("../config/schema.zig");
const pam_auth = @import("pam_auth.zig");

/// Used when the configured service has no file; every PAM system has it.
pub const fallback_service = "login";
const system_config_dir = "/etc/pam.d";
/// `access` mode that asks only whether a file exists.
const exists_mode = 0;
/// Room for a zero-terminated name or path.
const text_capacity = std.Io.Dir.max_path_bytes;

/// A zero-terminated piece of text in a fixed buffer.
const Text = struct {
    bytes: [text_capacity]u8 = undefined,
    len: usize = 0,

    fn of(text: []const u8) error{TextTooLong}!Text {
        if (text.len >= text_capacity) return error.TextTooLong;
        var result = Text{};
        @memcpy(result.bytes[0..text.len], text);
        result.bytes[text.len] = 0;
        result.len = text.len;
        return result;
    }

    fn slice(self: *const Text) [:0]const u8 {
        return self.bytes[0..self.len :0];
    }
};

/// The user, the PAM service and the service folder for one lock.
pub const AuthTarget = struct {
    user: Text,
    service: Text,
    /// Empty means the system's `/etc/pam.d`.
    config_dir: Text,

    /// Works out the target from `[lock]` and logs which service is used.
    pub fn fromSettings(settings: *const schema.Lock) !AuthTarget {
        const user = try currentUserName();
        const config_dir = settings.pam_config_dir.slice();
        const directory = if (config_dir.len > 0) config_dir else system_config_dir;
        const wanted = settings.pam_service.slice();
        const service = chooseService(directory, wanted);
        if (std.mem.eql(u8, service, wanted)) {
            std.log.info("lock: PAM service {s}", .{service});
        } else {
            std.log.info("lock: no PAM service {s} in {s}, using {s}", .{ wanted, directory, service });
        }
        return .{ .user = try Text.of(user), .service = try Text.of(service), .config_dir = try Text.of(config_dir) };
    }

    /// The target as PAM wants it; points into `self`.
    pub fn request(self: *const AuthTarget) pam_auth.Request {
        return .{
            .service = self.service.slice(),
            .user = self.user.slice(),
            .config_dir = if (self.config_dir.len > 0) self.config_dir.slice() else null,
        };
    }
};

/// `wanted` when `directory` holds a service file of that name, else the
/// fallback service.
pub fn chooseService(directory: []const u8, wanted: []const u8) []const u8 {
    var path_buffer: [text_capacity]u8 = undefined;
    const path = std.fmt.bufPrintSentinel(&path_buffer, "{s}/{s}", .{ directory, wanted }, 0) catch return fallback_service;
    if (wanted.len == 0 or std.mem.indexOfScalar(u8, wanted, '/') != null) return fallback_service;
    if (std.c.access(path.ptr, exists_mode) != 0) return fallback_service;
    return wanted;
}

// The login name of the user the shell runs as, from the password database
// (not `$USER`, which anyone can set).
fn currentUserName() error{UnknownUser}![]const u8 {
    const entry = std.c.getpwuid(std.c.getuid()) orelse return error.UnknownUser;
    const name = entry.name orelse return error.UnknownUser;
    return std.mem.span(name);
}

const testing = std.testing;

test "an existing service file is used, a missing one falls back to login" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "ryoku-shell", .data = "auth required pam_deny.so\n" });
    var path_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const relative = try std.fmt.bufPrint(&path_buffer, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    try testing.expectEqualStrings("ryoku-shell", chooseService(relative, "ryoku-shell"));
    try testing.expectEqualStrings(fallback_service, chooseService(relative, "missing"));
    try testing.expectEqualStrings(fallback_service, chooseService(relative, ""));
    try testing.expectEqualStrings(fallback_service, chooseService(relative, "../ryoku-shell"));
}

test "the target names the current user and the chosen service" {
    var settings = schema.Lock{};
    settings.pam_service = try schema.Name.of("surely-not-a-service");
    const target = try AuthTarget.fromSettings(&settings);
    const request = target.request();
    try testing.expectEqualStrings(fallback_service, request.service);
    try testing.expect(request.user.len > 0);
    try testing.expect(request.config_dir == null);
}
