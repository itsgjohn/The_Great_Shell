// SPDX-License-Identifier: GPL-3.0-or-later
//! Applies the `[screenshot]` section. The function returns false for a key
//! the section lacks.

const std = @import("std");
const ini_reader = @import("../ini_reader.zig");
const schema = @import("../schema.zig");
const value_parser = @import("../value_parser.zig");
const apply = @import("../apply.zig");
const test_kit = @import("test_kit.zig");

const Entry = ini_reader.Entry;
const Diagnostic = ini_reader.Diagnostic;
const ValueError = value_parser.ValueError;

/// Applies one `[screenshot]` key.
pub fn applyScreenshot(target: *schema.Screenshot, entry: Entry, diagnostic: *Diagnostic) ValueError!bool {
    const key = entry.key;
    const value = entry.value;
    if (std.mem.eql(u8, key, "enabled")) {
        target.enabled = try value_parser.parseBool(value, diagnostic);
    } else if (std.mem.eql(u8, key, "directory")) {
        if (value.len == 0) return value_parser.fail(diagnostic, "directory must not be empty");
        target.directory = try value_parser.parsePath(value, diagnostic);
    } else if (std.mem.eql(u8, key, "filename")) {
        target.filename = try parseFilename(value, diagnostic);
    } else if (std.mem.eql(u8, key, "copy")) {
        target.copy = try value_parser.parseBool(value, diagnostic);
    } else if (std.mem.eql(u8, key, "notify")) {
        target.notify = try value_parser.parseBool(value, diagnostic);
    } else return false;
    return true;
}

// A file name, not a path: the folder is `directory`'s job.
fn parseFilename(value: []const u8, diagnostic: *Diagnostic) ValueError!schema.Path {
    if (value.len == 0) return value_parser.fail(diagnostic, "filename must not be empty");
    if (std.mem.indexOfScalar(u8, value, '/') != null) return value_parser.fail(diagnostic, "filename must not contain '/'");
    return value_parser.parsePath(value, diagnostic);
}

test "every screenshot key is applied" {
    var diagnostic = Diagnostic{};
    var collector = test_kit.WarningCollector{};
    const config = try apply.applyText(
        "[screenshot]\nenabled = true\ndirectory = ~/Shots\nfilename = shot-%H%M.png\ncopy = false\nnotify = false\n",
        &diagnostic,
        collector.sink(),
    );
    const screenshot = config.screenshot;
    try std.testing.expect(screenshot.enabled and !screenshot.copy and !screenshot.notify);
    try std.testing.expectEqualStrings("~/Shots", screenshot.directory.slice());
    try std.testing.expectEqualStrings("shot-%H%M.png", screenshot.filename.slice());
    try std.testing.expectEqual(@as(usize, 0), collector.count);
}

test "bad screenshot values reject the file and an unknown key warns" {
    try test_kit.expectRejected("[screenshot]\nfilename = a/b.png\n", 2);
    try test_kit.expectRejected("[screenshot]\nfilename =\n", 2);
    try test_kit.expectRejected("[screenshot]\ndirectory =\n", 2);
    try test_kit.expectRejected("[screenshot]\ncopy = maybe\n", 2);
    var diagnostic = Diagnostic{};
    var collector = test_kit.WarningCollector{};
    _ = try apply.applyText("[screenshot]\nformat = jpeg\n", &diagnostic, collector.sink());
    try std.testing.expectEqual(@as(usize, 1), collector.count);
}
