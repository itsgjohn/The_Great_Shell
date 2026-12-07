// SPDX-License-Identifier: GPL-3.0-or-later
//! Test helpers shared by the `shell.conf` apply tests: a warning collector
//! and a check that a text is rejected at the right line.

const std = @import("std");
const apply = @import("../apply.zig");
const ini_reader = @import("../ini_reader.zig");

/// Most warnings one test text may produce.
const max_warnings = 8;

/// Remembers warnings in a fixed array.
pub const WarningCollector = struct {
    items: [max_warnings]apply.Warning = undefined,
    count: usize = 0,

    /// A sink that reports into this collector.
    pub fn sink(self: *WarningCollector) apply.WarningSink {
        return .{ .context = self, .report = collect };
    }

    fn collect(context: *anyopaque, warning: apply.Warning) void {
        const self: *WarningCollector = @ptrCast(@alignCast(context));
        self.items[self.count] = warning;
        self.count += 1;
    }
};

/// Fails the test unless `text` is rejected with a message at `line_number`.
pub fn expectRejected(text: []const u8, line_number: usize) !void {
    var diagnostic = ini_reader.Diagnostic{};
    var collector = WarningCollector{};
    const result = apply.applyText(text, &diagnostic, collector.sink());
    try std.testing.expect(std.meta.isError(result));
    try std.testing.expectEqual(line_number, diagnostic.line_number);
    try std.testing.expect(diagnostic.message.len > 0);
}
