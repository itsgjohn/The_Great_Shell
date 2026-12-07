// SPDX-License-Identifier: GPL-3.0-or-later
//! Writes one setting into `shell.conf`: checks the value the way loading
//! would, edits the text with `config_edit` (other lines stay as they are)
//! and replaces the file through a temporary file and a rename, so the
//! config watcher never sees half a file. A missing file (and folder) is
//! created. Nothing is logged here; the caller reports the outcome.

const std = @import("std");
const apply = @import("apply.zig");
const config_edit = @import("config_edit.zig");
const config_store = @import("config_store.zig");
const ini_reader = @import("ini_reader.zig");

const Diagnostic = ini_reader.Diagnostic;

const temporary_suffix = ".tmp";
/// Room for the one-entry text a value is checked with.
const max_check_bytes = 1024;

/// Why a write did not happen. `Refused` means the value or name is wrong;
/// the diagnostic's message says why. Other errors come from the file system.
pub const RefuseError = error{Refused};

/// Fails with `error.Refused` (message in `diagnostic`) unless loading
/// `[section] key = value` would accept it without a warning.
pub fn checkValue(section: []const u8, key: []const u8, value: []const u8, diagnostic: *Diagnostic) RefuseError!void {
    if (!isPlainName(section) or !isPlainName(key)) return refuse(diagnostic, "unknown setting");
    if (std.mem.indexOfAny(u8, value, "\r\n") != null) return refuse(diagnostic, "value must be one line");
    var buffer: [max_check_bytes]u8 = undefined;
    const text = std.fmt.bufPrint(&buffer, "[{s}]\n{s} = {s}\n", .{ section, key, value }) catch
        return refuse(diagnostic, "value is too long");
    var warnings = WarningCheck{};
    const sink = apply.WarningSink{ .context = &warnings, .report = WarningCheck.report };
    var apply_diagnostic = Diagnostic{};
    _ = apply.applyText(text, &apply_diagnostic, sink) catch
        return refuse(diagnostic, apply_diagnostic.message);
    if (warnings.message) |message| return refuse(diagnostic, message);
}

/// Sets `[section] key = value` in the file at `path` after checking it.
/// The value is trimmed as the reader would trim it. `allocator` holds the
/// file text only while this runs.
pub fn setInFile(io: std.Io, allocator: std.mem.Allocator, path: []const u8, section: []const u8, key: []const u8, value: []const u8, diagnostic: *Diagnostic) !void {
    const trimmed = std.mem.trim(u8, value, " \t");
    try checkValue(section, key, trimmed, diagnostic);
    const text = try readOrEmpty(io, allocator, path);
    defer allocator.free(text);
    const edited = try config_edit.setValue(allocator, text, section, key, trimmed);
    defer allocator.free(edited);
    try replaceFile(io, allocator, path, edited);
}

/// Removes `[section] key` from the file at `path`, so its default applies.
/// A missing file or key is not an error and leaves the file untouched.
pub fn resetInFile(io: std.Io, allocator: std.mem.Allocator, path: []const u8, section: []const u8, key: []const u8, diagnostic: *Diagnostic) !void {
    if (!isPlainName(section) or !isPlainName(key)) return refuse(diagnostic, "unknown setting");
    const text = try readOrEmpty(io, allocator, path);
    defer allocator.free(text);
    const edited = try config_edit.removeKey(allocator, text, section, key);
    defer allocator.free(edited);
    if (edited.len == text.len) return;
    try replaceFile(io, allocator, path, edited);
}

// The file's text, or an empty text when there is no file yet. The caller
// frees it.
fn readOrEmpty(io: std.Io, allocator: std.mem.Allocator, path: []const u8) ![]u8 {
    return std.Io.Dir.cwd().readFileAlloc(io, path, allocator, .limited(config_store.max_file_bytes)) catch |err| switch (err) {
        error.FileNotFound => try allocator.alloc(u8, 0),
        else => return err,
    };
}

fn replaceFile(io: std.Io, allocator: std.mem.Allocator, path: []const u8, text: []const u8) !void {
    const cwd = std.Io.Dir.cwd();
    if (std.fs.path.dirname(path)) |directory| try cwd.createDirPath(io, directory);
    const temporary_path = try std.fmt.allocPrint(allocator, "{s}{s}", .{ path, temporary_suffix });
    defer allocator.free(temporary_path);
    try cwd.writeFile(io, .{ .sub_path = temporary_path, .data = text });
    try std.Io.Dir.rename(cwd, temporary_path, cwd, path, io);
}

// Section and key names are lower-case words with digits and underscores;
// anything else could break the file's syntax when written.
fn isPlainName(name: []const u8) bool {
    if (name.len == 0) return false;
    for (name) |character| {
        const plain = std.ascii.isLower(character) or std.ascii.isDigit(character) or character == '_';
        if (!plain) return false;
    }
    return true;
}

fn refuse(diagnostic: *Diagnostic, message: []const u8) RefuseError {
    diagnostic.message = message;
    return error.Refused;
}

// Turns the first warning of a checked entry into a refusal message: when
// writing, an unknown name is a mistake, not something to skip.
const WarningCheck = struct {
    message: ?[]const u8 = null,

    fn report(context: *anyopaque, warning: apply.Warning) void {
        const self: *WarningCheck = @ptrCast(@alignCast(context));
        if (self.message != null) return;
        self.message = if (warning.key.len == 0)
            "unknown section"
        else if (warning.value.len == 0)
            "unknown key"
        else
            "unknown name in the list";
    }
};

const testing = std.testing;

fn expectRefused(section: []const u8, key: []const u8, value: []const u8, message: []const u8) !void {
    var diagnostic = Diagnostic{};
    try testing.expectError(error.Refused, checkValue(section, key, value, &diagnostic));
    try testing.expectEqualStrings(message, diagnostic.message);
}

test "good values pass the check" {
    var diagnostic = Diagnostic{};
    try checkValue("bar", "right", "clock, tray", &diagnostic);
    try checkValue("animation", "duration_scale", "2.5", &diagnostic);
    try checkValue("theme", "primary", "#102030", &diagnostic);
    try checkValue("bar", "center", "", &diagnostic);
}

test "bad values are refused with the loader's message" {
    try expectRefused("animation", "duration_scale", "9", "number is out of range");
    try expectRefused("bar", "height", "tall", "expected a whole number");
    try expectRefused("bar", "right", "clock, bogus", "unknown bar module name");
    try expectRefused("osd", "enabled", "yes", "expected true or false");
}

test "unknown names and unsafe text are refused" {
    try expectRefused("bar", "colour", "blue", "unknown key");
    try expectRefused("mystery", "a", "1", "unknown section");
    try expectRefused("controls", "sections", "header, vitals", "unknown name in the list");
    try expectRefused("bar]\n[x", "a", "1", "unknown setting");
    try expectRefused("bar", "", "1", "unknown setting");
    try expectRefused("bar", "height", "40\n[osd]", "value must be one line");
    const long_value: [max_check_bytes]u8 = @splat('x');
    try expectRefused("bar", "label_icon", &long_value, "value is too long");
}

const TestDir = struct {
    tmp: testing.TmpDir,
    path_buffer: [160]u8 = undefined,
    path: []const u8 = "",

    fn init(self: *TestDir) !void {
        self.tmp = testing.tmpDir(.{});
        self.path = try std.fmt.bufPrint(&self.path_buffer, ".zig-cache/tmp/{s}/ryoku/shell.conf", .{self.tmp.sub_path});
    }

    fn read(self: *TestDir) ![]u8 {
        return std.Io.Dir.cwd().readFileAlloc(testing.io, self.path, testing.allocator, .limited(config_store.max_file_bytes));
    }
};

test "a set rewrites the file keeping comments, and a missing file is created" {
    var dir = TestDir{ .tmp = undefined };
    try dir.init();
    defer dir.tmp.cleanup();
    var diagnostic = Diagnostic{};
    try setInFile(testing.io, testing.allocator, dir.path, "bar", "right", " clock, tray ", &diagnostic);
    const created = try dir.read();
    defer testing.allocator.free(created);
    try testing.expectEqualStrings("[bar]\nright = clock, tray\n", created);

    try dir.tmp.dir.writeFile(testing.io, .{ .sub_path = "ryoku/shell.conf", .data = "# mine\n[bar]\nright = clock\n[odd]\nx = 1\n" });
    try setInFile(testing.io, testing.allocator, dir.path, "bar", "right", "tray", &diagnostic);
    const edited = try dir.read();
    defer testing.allocator.free(edited);
    try testing.expectEqualStrings("# mine\n[bar]\nright = tray\n[odd]\nx = 1\n", edited);
}

test "a refused set leaves the file untouched" {
    var dir = TestDir{ .tmp = undefined };
    try dir.init();
    defer dir.tmp.cleanup();
    try dir.tmp.dir.createDirPath(testing.io, "ryoku");
    try dir.tmp.dir.writeFile(testing.io, .{ .sub_path = "ryoku/shell.conf", .data = "[animation]\nduration_scale = 2\n" });
    var diagnostic = Diagnostic{};
    try testing.expectError(error.Refused, setInFile(testing.io, testing.allocator, dir.path, "animation", "duration_scale", "9", &diagnostic));
    const text = try dir.read();
    defer testing.allocator.free(text);
    try testing.expectEqualStrings("[animation]\nduration_scale = 2\n", text);
}

test "a reset removes the key line and a missing file stays missing" {
    var dir = TestDir{ .tmp = undefined };
    try dir.init();
    defer dir.tmp.cleanup();
    var diagnostic = Diagnostic{};
    try resetInFile(testing.io, testing.allocator, dir.path, "bar", "height", &diagnostic);
    try testing.expectError(error.FileNotFound, dir.read());

    try dir.tmp.dir.createDirPath(testing.io, "ryoku");
    try dir.tmp.dir.writeFile(testing.io, .{ .sub_path = "ryoku/shell.conf", .data = "[bar]\n# h\nheight = 40\n" });
    try resetInFile(testing.io, testing.allocator, dir.path, "bar", "height", &diagnostic);
    const text = try dir.read();
    defer testing.allocator.free(text);
    try testing.expectEqualStrings("[bar]\n# h\n", text);
}
