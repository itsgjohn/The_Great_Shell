// SPDX-License-Identifier: GPL-3.0-or-later
//! The `[screenshot]` section: the opt-in screenshot tool. Off by default;
//! then the `screenshot` verbs reply `disabled` and no capture protocol is
//! bound.

const std = @import("std");
const common = @import("common.zig");

const Path = common.Path;

/// The screenshot tool.
pub const Screenshot = struct {
    enabled: bool = false,
    /// Where pictures are saved, made when missing. A leading `~` is the
    /// home folder.
    directory: Path = Path.of("~/Pictures/Screenshots") catch unreachable,
    /// The file name, a `strftime` pattern filled with the local time.
    filename: Path = Path.of("ryoshot-%Y%m%d-%H%M%S.png") catch unreachable,
    /// Put the picture on the clipboard as `image/png`.
    copy: bool = true,
    /// Post a notification when the picture is saved (needs
    /// `[notifications] enabled`).
    notify: bool = true,
};

test "the screenshot tool is off and saves to Pictures by default" {
    const screenshot = Screenshot{};
    try std.testing.expect(!screenshot.enabled);
    try std.testing.expectEqualStrings("~/Pictures/Screenshots", screenshot.directory.slice());
    try std.testing.expectEqualStrings("ryoshot-%Y%m%d-%H%M%S.png", screenshot.filename.slice());
    try std.testing.expect(screenshot.copy and screenshot.notify);
}
