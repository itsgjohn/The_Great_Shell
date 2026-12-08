// SPDX-License-Identifier: GPL-3.0-or-later
//! Applies the `directory` and `filename` keys of `[screenshot]`; its other
//! keys come from the catalog. Returns false for a key it does not handle.

const std = @import("std");
const ini_reader = @import("../ini_reader.zig");
const schema = @import("../schema.zig");
const value_parser = @import("../value_parser.zig");
const apply = @import("../apply.zig");
const test_kit = @import("test_kit.zig");

const Entry = ini_reader.Entry;
const Diagnostic = ini_reader.Diagnostic;
const ValueError = value_parser.ValueError;

/// Applies the `directory` and `filename` keys of `[screenshot]`; they refuse
/// empty text, which the catalog's plain path and text kinds would accept. The
/// other keys come from the catalog.
pub fn applyScreenshot(target: *schema.Screenshot, entry: Entry, diagnostic: *Diagnostic) ValueError!bool {
    if (std.mem.eql(u8, entry.key, "directory")) {
        if (entry.value.len == 0) return value_parser.fail(diagnostic, "directory must not be empty");
        target.directory = try value_parser.parsePath(entry.value, diagnostic);
    } else if (std.mem.eql(u8, entry.key, "filename")) {
        target.filename = try parseFilename(entry.value, diagnostic);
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
    var diagnostic = Diagnostic{};
    var collector = test_kit.WarningCollector{};
    _ = try apply.applyText("[screenshot]\nformat = jpeg\n", &diagnostic, collector.sink());
    try std.testing.expectEqual(@as(usize, 1), collector.count);
}
