// SPDX-License-Identifier: GPL-3.0-or-later
//! The plain types the settings window shares with its panel and tests:
//! commands, panes, outcomes, pointer input, a text edit and the view the
//! panel draws.

const schema = @import("../config/schema.zig");
const value_edit = @import("value_edit.zig");
const settings_stops = @import("settings_stops.zig");
const settings_layout = @import("settings_layout.zig");
const message_module = @import("settings_message.zig");
const writes = @import("settings_writes.zig");

const ValueText = value_edit.ValueText;
const Hit = settings_layout.Hit;
pub const Message = message_module.Message;

/// The `settings` window commands.
pub const Verb = enum { toggle, show, hide };

/// What a window command did.
pub const CommandResult = enum { done, disabled, unknown_section };

/// Where the keyboard is: the section list or the page's rows.
pub const Pane = enum { sections, rows };

/// How tall the two scrolled areas are on screen.
pub const Heights = settings_layout.Heights;

/// A value to write (or, with `value` null, a key to remove).
pub const Write = writes.Write;

/// What a key, click or scroll led to.
pub const Outcome = struct {
    /// The panel must be shown the window again.
    changed: bool = false,
    write: ?Write = null,
};

/// What the pointer did on the window's surface.
pub const PointerInput = union(enum) {
    hover: Hit,
    press: Hit,
    scroll: struct { hit: Hit, amount: f64 },
};

/// A text field being typed into.
pub const Edit = struct {
    stop: usize,
    text: ValueText,
};

/// Everything the panel draws.
pub const View = struct {
    config: *const schema.Config,
    section: usize,
    pane: Pane,
    focus: usize,
    stops: settings_stops.Stops,
    scroll: settings_layout.Scroll,
    hover: ?Hit,
    edit: ?Edit,
    /// Index into the module names of the focused add row.
    add_pick: usize,
    message: Message,
};
