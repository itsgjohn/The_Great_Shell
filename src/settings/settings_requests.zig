// SPDX-License-Identifier: GPL-3.0-or-later
//! Answers `settings get|set|reset <section>.<key> [value]` (the window
//! verbs `toggle|show|hide` go to `settings_source.zig`): reads a value
//! from the loaded config, or writes one into `shell.conf` through the
//! config writer. The file watcher then reloads the shell, so nothing here
//! changes the running config. Off (`[settings] enabled = false`) every
//! verb replies `disabled`.

const std = @import("std");
const catalog = @import("catalog.zig");
const schema = @import("../config/schema.zig");
const config_writer = @import("../config/config_writer.zig");
const ini_reader = @import("../config/ini_reader.zig");
const protocol = @import("../ipc/protocol.zig");

const usage_reply = "err usage: settings get|set|reset <section>.<key> [value] | settings toggle|show|hide [section]\n";
const disabled_reply = "disabled\n";
const ok_reply = "ok\n";
const target_separator = '.';

/// The verbs of the `settings` command.
pub const Verb = enum { get, set, reset };

/// The words of one `settings` line.
pub const Words = struct {
    verb: ?[]const u8,
    /// `section.key`.
    target: ?[]const u8,
    /// Everything after the target; null when nothing follows it.
    value: ?[]const u8,
};

/// What a request needs from the shell: the loaded config and the file.
pub const Context = struct {
    io: std.Io,
    /// Holds the file text only while a write runs.
    allocator: std.mem.Allocator,
    config: *const schema.Config,
    /// Null when there is no config file location at all.
    file_path: ?[]const u8,
};

/// Runs one `settings` request and returns the reply line, built in
/// `buffer` (`protocol.max_reply_length` bytes are enough) or a constant.
pub fn reply(context: Context, words: Words, buffer: []u8) []const u8 {
    if (!context.config.settings.enabled) return disabled_reply;
    const verb = std.meta.stringToEnum(Verb, words.verb orelse return usage_reply) orelse return usage_reply;
    const target = words.target orelse return usage_reply;
    const split = std.mem.indexOfScalar(u8, target, target_separator) orelse return usage_reply;
    const section = target[0..split];
    const key = target[split + 1 ..];
    if (catalog.find(section, key) == null) return errorLine(buffer, "unknown setting");
    return switch (verb) {
        .get => getReply(context.config, section, key, buffer),
        .set => setReply(context, section, key, words.value orelse "", buffer),
        .reset => resetReply(context, section, key, buffer),
    };
}

// `section.key = value`, so an empty value still reads clearly.
fn getReply(config: *const schema.Config, section: []const u8, key: []const u8, buffer: []u8) []const u8 {
    var writer: std.Io.Writer = .fixed(buffer);
    writeGetLine(&writer, config, section, key) catch return errorLine(buffer, "value is too long");
    return writer.buffered();
}

fn writeGetLine(writer: *std.Io.Writer, config: *const schema.Config, section: []const u8, key: []const u8) std.Io.Writer.Error!void {
    try writer.print("{s}.{s} = ", .{ section, key });
    // The catalog test makes sure every listed key has a schema field.
    _ = try catalog.valueText(config, section, key, writer);
    try writer.writeByte('\n');
}

fn setReply(context: Context, section: []const u8, key: []const u8, value: []const u8, buffer: []u8) []const u8 {
    return replyOf(writeSetting(context.io, context.allocator, context.file_path, section, key, value), buffer);
}

fn resetReply(context: Context, section: []const u8, key: []const u8, buffer: []u8) []const u8 {
    return replyOf(writeSetting(context.io, context.allocator, context.file_path, section, key, null), buffer);
}

fn replyOf(result: WriteResult, buffer: []u8) []const u8 {
    return switch (result) {
        .written => ok_reply,
        .failed => |reason| errorLine(buffer, reason),
    };
}

/// How a write went; a failure carries a constant reason.
pub const WriteResult = union(enum) {
    written,
    failed: []const u8,
};

/// Sets `[section] key = value` in the file at `file_path`, or removes the
/// key when `value` is null, and logs the outcome (this is where it is
/// handled). Used by the `settings` command and the settings window.
pub fn writeSetting(io: std.Io, allocator: std.mem.Allocator, file_path: ?[]const u8, section: []const u8, key: []const u8, value: ?[]const u8) WriteResult {
    const path = file_path orelse return .{ .failed = "no config file location" };
    var diagnostic = ini_reader.Diagnostic{};
    if (value) |text| {
        config_writer.setInFile(io, allocator, path, section, key, text, &diagnostic) catch |err| {
            return .{ .failed = failureReason(err, diagnostic, section, key) };
        };
        std.log.info("settings: set {s}.{s} = {s}", .{ section, key, std.mem.trim(u8, text, " \t") });
    } else {
        config_writer.resetInFile(io, allocator, path, section, key, &diagnostic) catch |err| {
            return .{ .failed = failureReason(err, diagnostic, section, key) };
        };
        std.log.info("settings: reset {s}.{s}", .{ section, key });
    }
    return .written;
}

// Logs why a write did not happen and returns the reason.
fn failureReason(err: anyerror, diagnostic: ini_reader.Diagnostic, section: []const u8, key: []const u8) []const u8 {
    const reason = if (err == error.Refused) diagnostic.message else @errorName(err);
    if (err == error.Refused) {
        std.log.info("settings: refused {s}.{s} ({s})", .{ section, key, reason });
    } else {
        std.log.err("settings: cannot write {s}.{s}: {s}", .{ section, key, reason });
    }
    return reason;
}

// `max_reply_length` is more than any message here needs.
fn errorLine(buffer: []u8, message: []const u8) []const u8 {
    return protocol.errorReply(buffer, message) catch usage_reply;
}

const testing = std.testing;

fn testContext(config: *const schema.Config, path: ?[]const u8) Context {
    return .{ .io = testing.io, .allocator = testing.allocator, .config = config, .file_path = path };
}

test "every verb replies disabled while settings are off" {
    var buffer: [protocol.max_reply_length]u8 = undefined;
    const config = schema.Config{};
    const words = Words{ .verb = "get", .target = "bar.height", .value = null };
    try testing.expectEqualStrings(disabled_reply, reply(testContext(&config, null), words, &buffer));
}

test "get replies the loaded value and bad targets are refused" {
    var buffer: [protocol.max_reply_length]u8 = undefined;
    var config = schema.Config{};
    config.settings.enabled = true;
    config.bar.right = schema.ModuleList.of(&.{ .clock, .tray });
    const context = testContext(&config, null);
    try testing.expectEqualStrings("bar.right = clock, tray\n", reply(context, .{ .verb = "get", .target = "bar.right", .value = null }, &buffer));
    try testing.expectEqualStrings("bar.label_icon = \n", reply(context, .{ .verb = "get", .target = "bar.label_icon", .value = null }, &buffer));
    try testing.expectEqualStrings("err unknown setting\n", reply(context, .{ .verb = "get", .target = "bar.colour", .value = null }, &buffer));
    try testing.expectEqualStrings(usage_reply, reply(context, .{ .verb = "get", .target = "bar", .value = null }, &buffer));
    try testing.expectEqualStrings(usage_reply, reply(context, .{ .verb = "fly", .target = "bar.height", .value = null }, &buffer));
    try testing.expectEqualStrings("err no config file location\n", reply(context, .{ .verb = "set", .target = "bar.height", .value = "40" }, &buffer));
}

test "set writes the file, a bad value is refused, reset removes the line" {
    const saved_log_level = testing.log_level;
    testing.log_level = .err;
    defer testing.log_level = saved_log_level;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var path_buffer: [128]u8 = undefined;
    const path = try std.fmt.bufPrint(&path_buffer, ".zig-cache/tmp/{s}/shell.conf", .{tmp.sub_path});
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "shell.conf", .data = "# keep\n[settings]\nenabled = true\n" });
    var config = schema.Config{};
    config.settings.enabled = true;
    const context = testContext(&config, path);
    var buffer: [protocol.max_reply_length]u8 = undefined;

    try testing.expectEqualStrings(ok_reply, reply(context, .{ .verb = "set", .target = "bar.right", .value = "clock, tray" }, &buffer));
    try testing.expectEqualStrings("err number is out of range\n", reply(context, .{ .verb = "set", .target = "animation.duration_scale", .value = "9" }, &buffer));
    try testing.expectEqualStrings(ok_reply, reply(context, .{ .verb = "set", .target = "bar.height", .value = "40" }, &buffer));
    try testing.expectEqualStrings(ok_reply, reply(context, .{ .verb = "reset", .target = "bar.height", .value = null }, &buffer));
    const text = try tmp.dir.readFileAlloc(testing.io, "shell.conf", testing.allocator, .limited(4096));
    defer testing.allocator.free(text);
    try testing.expectEqualStrings("# keep\n[settings]\nenabled = true\n\n[bar]\nright = clock, tray\n", text);
}
