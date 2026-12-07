// SPDX-License-Identifier: GPL-3.0-or-later
//! The small types every section shares for answering the panel: which of
//! its controls is under the pointer, and what using a control does.

const control_action = @import("../control_action.zig");

/// A control of one section under the pointer.
pub const Pointed = struct {
    /// The control's number within its section (its focus number).
    index: u8,
    /// For a slider, the value the pointer's column stands for.
    percent: ?u8 = null,
};

/// The two lists of the connections section that can fold open.
pub const Expanded = enum { wifi, bluetooth };

/// What using a control leads to.
pub const Activation = union(enum) {
    /// Nothing (a control that is off, or a slider used by Enter).
    none,
    /// The shell must carry out an action.
    action: control_action.Action,
    /// Fold the connections list open or shut.
    expand: Expanded,
};
