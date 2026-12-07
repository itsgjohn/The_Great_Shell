// SPDX-License-Identifier: GPL-3.0-or-later
//! Turns sd-bus return codes into Zig errors. sd-bus returns a negative errno
//! on failure and zero or a positive count on success.

const std = @import("std");

/// The one error every failed sd-bus call maps to. Callers decide what a
/// failure means for them, so finer errno detail is not passed on.
pub const Error = error{DbusFailed};

/// Returns `return_code` if it is not negative, else `error.DbusFailed`.
pub fn check(return_code: c_int) Error!c_int {
    if (return_code < 0) return error.DbusFailed;
    return return_code;
}

test "check passes counts through and fails on negative codes" {
    try std.testing.expectEqual(@as(c_int, 0), try check(0));
    try std.testing.expectEqual(@as(c_int, 3), try check(3));
    try std.testing.expectError(error.DbusFailed, check(-2));
}
