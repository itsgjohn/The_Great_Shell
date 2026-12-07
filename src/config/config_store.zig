// SPDX-License-Identifier: GPL-3.0-or-later
//! Holds the current `Config` and (re)loads it from `shell.conf`. A broken
//! file never replaces a good config; the reason is logged once and handed
//! back to the caller for the IPC reply.

const std = @import("std");
const builtin = @import("builtin");
const apply = @import("apply.zig");
const ini_reader = @import("ini_reader.zig");
const schema = @import("schema.zig");

const log = std.log;

/// Largest config file we read; anything bigger is rejected.
pub const max_file_bytes = 64 * 1024;
const max_path_bytes = 512;
const max_message_bytes = 256;

/// What a call to `load` did.
pub const Outcome = union(enum) {
    /// The file was read and its config is now current.
    loaded,
    /// There is no file (or no place for one); defaults are current.
    missing,
    /// The file is bad; the previous config stays. Text is for the IPC reply
    /// and stays valid until the next `load`.
    rejected: []const u8,
};

/// The current config plus where it comes from.
pub const ConfigStore = struct {
    path_buffer: [max_path_bytes]u8 = undefined,
    /// Length of the path in `path_buffer`; null means no config file. A
    /// length (not a slice) so the store can be moved after `init`.
    path_length: ?usize = null,
    config: schema.Config = .{},
    /// True once a file was read successfully.
    has_loaded: bool = false,
    message_buffer: [max_message_bytes]u8 = undefined,

    /// Remembers `file_path` (copied). Null means there is no config file.
    /// A path longer than the buffer is treated as no file.
    pub fn init(file_path: ?[]const u8) ConfigStore {
        var store = ConfigStore{};
        const given = file_path orelse return store;
        if (given.len > max_path_bytes) return store;
        @memcpy(store.path_buffer[0..given.len], given);
        store.path_length = given.len;
        return store;
    }

    /// The config file path, if there is one.
    pub fn filePath(store: *const ConfigStore) ?[]const u8 {
        const length = store.path_length orelse return null;
        return store.path_buffer[0..length];
    }

    /// Reads and applies the file. `allocator` holds the file text only for
    /// the duration of the call.
    pub fn load(store: *ConfigStore, io: std.Io, allocator: std.mem.Allocator) Outcome {
        const path = store.filePath() orelse {
            log.info("config: no config file location, using defaults", .{});
            return .missing;
        };
        const text = std.Io.Dir.cwd().readFileAlloc(io, path, allocator, .limited(max_file_bytes)) catch |err| {
            return store.handleReadError(path, err);
        };
        defer allocator.free(text);
        return store.applyFileText(path, text);
    }

    fn handleReadError(store: *ConfigStore, path: []const u8, err: anyerror) Outcome {
        if (err == error.FileNotFound) {
            log.info("config: {s} not found, using defaults", .{path});
            return .missing;
        }
        return store.reject(path, 0, @errorName(err));
    }

    fn applyFileText(store: *ConfigStore, path: []const u8, text: []const u8) Outcome {
        var diagnostic = ini_reader.Diagnostic{};
        var collector = WarningLogger{ .path = path };
        const sink = apply.WarningSink{ .context = &collector, .report = WarningLogger.report };
        const config = apply.applyText(text, &diagnostic, sink) catch {
            return store.reject(path, diagnostic.line_number, diagnostic.message);
        };
        store.config = config;
        store.has_loaded = true;
        return .loaded;
    }

    fn reject(store: *ConfigStore, path: []const u8, line_number: usize, reason: []const u8) Outcome {
        // The test runner fails any test that logs an error, and the tests
        // below reject files on purpose.
        if (!builtin.is_test) log.err("config: {s}:{d}: {s}", .{ path, line_number, reason });
        const message = std.fmt.bufPrint(&store.message_buffer, "line {d}: {s}", .{ line_number, reason }) catch
            // The reason is cut off, which is fine for a message to a person.
            store.message_buffer[0..];
        return .{ .rejected = message };
    }
};

/// Logs each warning as one line.
const WarningLogger = struct {
    path: []const u8,

    fn report(context: *anyopaque, warning: apply.Warning) void {
        const logger: *WarningLogger = @ptrCast(@alignCast(context));
        if (warning.key.len == 0) {
            log.warn("config: {s}:{d}: unknown section [{s}]", .{ logger.path, warning.line_number, warning.section });
            return;
        }
        if (warning.value.len != 0) {
            log.warn("config: {s}:{d}: unknown name {s} in {s} of [{s}], skipped", .{ logger.path, warning.line_number, warning.value, warning.key, warning.section });
            return;
        }
        log.warn("config: {s}:{d}: unknown key {s} in [{s}]", .{ logger.path, warning.line_number, warning.key, warning.section });
    }
};

// A store for a file in a fresh temporary directory.
const TestFile = struct {
    tmp: std.testing.TmpDir,
    path_buffer: [128]u8,
    path: []const u8,

    fn init(test_file: *TestFile) !void {
        test_file.tmp = std.testing.tmpDir(.{});
        test_file.path = try std.fmt.bufPrint(
            &test_file.path_buffer,
            ".zig-cache/tmp/{s}/shell.conf",
            .{test_file.tmp.sub_path},
        );
    }

    fn write(test_file: *TestFile, text: []const u8) !void {
        try test_file.tmp.dir.writeFile(std.testing.io, .{ .sub_path = "shell.conf", .data = text });
    }
};

test "no path means defaults" {
    var store = ConfigStore.init(null);
    const outcome = store.load(std.testing.io, std.testing.allocator);
    try std.testing.expectEqual(Outcome.missing, outcome);
    try std.testing.expect(!store.has_loaded);
}

test "a missing file gives defaults" {
    var test_file: TestFile = undefined;
    try test_file.init();
    defer test_file.tmp.cleanup();
    var store = ConfigStore.init(test_file.path);
    try std.testing.expectEqual(Outcome.missing, store.load(std.testing.io, std.testing.allocator));
    try std.testing.expectEqual(schema.Config{}, store.config);
}

test "a good file is applied" {
    var test_file: TestFile = undefined;
    try test_file.init();
    defer test_file.tmp.cleanup();
    try test_file.write("[bar]\nheight = 50\n");
    var store = ConfigStore.init(test_file.path);
    try std.testing.expectEqual(Outcome.loaded, store.load(std.testing.io, std.testing.allocator));
    try std.testing.expectEqual(50, store.config.bar.height);
    try std.testing.expect(store.has_loaded);
}

test "a bad file keeps the previous config" {
    var test_file: TestFile = undefined;
    try test_file.init();
    defer test_file.tmp.cleanup();
    try test_file.write("[bar]\nheight = 50\n");
    var store = ConfigStore.init(test_file.path);
    _ = store.load(std.testing.io, std.testing.allocator);

    try test_file.write("[bar]\nheight = banana\n");
    const outcome = store.load(std.testing.io, std.testing.allocator);
    try std.testing.expect(outcome == .rejected);
    try std.testing.expect(std.mem.startsWith(u8, outcome.rejected, "line 2:"));
    try std.testing.expectEqual(50, store.config.bar.height);
}

test "a bad first load keeps the defaults" {
    var test_file: TestFile = undefined;
    try test_file.init();
    defer test_file.tmp.cleanup();
    try test_file.write("height = 50\n");
    var store = ConfigStore.init(test_file.path);
    const outcome = store.load(std.testing.io, std.testing.allocator);
    try std.testing.expect(outcome == .rejected);
    try std.testing.expectEqual(schema.Config{}, store.config);
    try std.testing.expect(!store.has_loaded);
}

test "unknown keys are warnings and the rest applies" {
    // This test makes the code warn on purpose; hide the expected warning so
    // test output stays empty unless something is really wrong.
    const saved_log_level = std.testing.log_level;
    std.testing.log_level = .err;
    defer std.testing.log_level = saved_log_level;
    var test_file: TestFile = undefined;
    try test_file.init();
    defer test_file.tmp.cleanup();
    try test_file.write("[bar]\nheight = 50\nbogus = 1\n");
    var store = ConfigStore.init(test_file.path);
    try std.testing.expectEqual(Outcome.loaded, store.load(std.testing.io, std.testing.allocator));
    try std.testing.expectEqual(50, store.config.bar.height);
}
