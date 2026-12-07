// SPDX-License-Identifier: GPL-3.0-or-later
//! The version of the shell, kept here so no other source file repeats it.

const std = @import("std");

/// Keep equal to `.version` in `build.zig.zon`.
pub const shell_version = "0.1.0";

test "shell version is a valid semantic version" {
    _ = try std.SemanticVersion.parse(shell_version);
}
