// SPDX-License-Identifier: GPL-3.0-or-later
//! The control centre's behaviour: opening and closing on the `controls`
//! commands, moving the keyboard focus, turning keys and clicks into a
//! close or a request for the caller (open the power menu, run the settings
//! command), and saying what the panel shows. It does no I/O: what the
//! header shows about the machine and what the other sections show is handed
//! in. While `[controls] enabled`
//! is false it never opens.

const std = @import("std");
const schema = @import("../config/schema.zig");
const section_layout = @import("section_layout.zig");
const section_content = @import("sections/section_content.zig");
const header_section = @import("sections/header_section.zig");
const system_info = @import("system_info.zig");
const Demand = @import("reader_demand.zig").Demand;
const panel_data = @import("panel_data.zig");
const control_action = @import("control_action.zig");

pub const View = section_content.View;
pub const Hit = section_content.Hit;
pub const Action = control_action.Action;
const FocusTarget = section_layout.FocusTarget;

/// What a `controls` command did.
pub const CommandResult = enum { done, disabled };

/// The three `controls` commands.
pub const Verb = enum { toggle, show, hide };

/// What the pointer did on the panel or around it.
pub const PointerInput = union(enum) {
    hover: Hit,
    press: Hit,
};

/// What the caller must do after a key or click; the panel has closed.
pub const Request = enum { open_power_menu, run_settings };

/// What a key or click led to.
pub const Outcome = struct {
    /// The panel must be shown the view again.
    changed: bool = false,
    request: ?Request = null,
    /// A control asked the shell to do something; the panel stays open.
    action: ?Action = null,
};

/// What the header shows about the machine, read when the panel opens.
pub const HeaderFacts = struct {
    user: schema.Name = .{},
    /// Seconds since boot; null when unknown.
    uptime_seconds: ?u64 = null,
};

/// Panel height used for focus moves before the compositor gave a size:
/// tall enough that every section counts as shown.
const unknown_height = std.math.maxInt(u32);

/// The `XKB_KEY_*` symbols the panel reacts to.
pub const symbols = struct {
    pub const escape: u32 = 0xff1b;
    pub const return_key: u32 = 0xff0d;
    pub const keypad_enter: u32 = 0xff8d;
    pub const space: u32 = 0x20;
    pub const tab: u32 = 0xff09;
    pub const shift_tab: u32 = 0xfe20;
    pub const left: u32 = 0xff51;
    pub const right: u32 = 0xff53;
};

/// True for the keys that move the focus or a slider; only these repeat
/// while held.
pub fn isMovementKey(symbol: u32) bool {
    return switch (symbol) {
        symbols.tab, symbols.shift_tab, symbols.left, symbols.right => true,
        else => false,
    };
}

/// The control centre. Stays at one address once used.
pub const ControlCentre = struct {
    settings: schema.Controls = .{},
    is_open: bool = false,
    header: header_section.Content = .{},
    /// What the readers know, kept current by `setData` while open.
    data: panel_data.Data = .{},
    /// The connections list that is folded open, if any.
    expanded: ?section_content.Expanded = null,
    focus: ?FocusTarget = null,
    hover: ?FocusTarget = null,

    /// Takes the `[controls]` and `[power]` settings; turning the panel
    /// off closes it.
    pub fn sync(self: *ControlCentre, config: *const schema.Config) void {
        self.settings = config.controls;
        self.header.power = config.power.enabled;
        // The button opens the shell's own settings window when it is on.
        self.header.settings = config.controls.settings_command.len != 0 or config.settings.enabled;
        if (!self.settings.enabled) self.hide();
        self.dropLostFocus();
    }

    /// True when `verb` would open the panel now, so the caller reads the
    /// header's facts only then.
    pub fn wouldOpen(self: *const ControlCentre, verb: Verb) bool {
        if (!self.settings.enabled or self.is_open) return false;
        return verb != .hide;
    }

    /// Runs one `controls` command; `facts` are used when it opens the
    /// panel. Nothing happens while disabled.
    pub fn command(self: *ControlCentre, verb: Verb, facts: HeaderFacts) CommandResult {
        if (!self.settings.enabled) return .disabled;
        switch (verb) {
            .show => self.open(facts),
            .hide => self.hide(),
            .toggle => if (self.is_open) self.hide() else self.open(facts),
        }
        return .done;
    }

    /// What the panel shows, or null while closed.
    pub fn view(self: *const ControlCentre) ?View {
        if (!self.is_open) return null;
        return .{
            .sections = self.settings.sections,
            .toggles = self.settings.toggles,
            .edge = self.settings.edge,
            .width = self.settings.width,
            .header = self.header,
            .data = self.data,
            .expanded = self.expanded,
            .focus = self.focus,
            .hover = self.hover,
        };
    }

    /// The readers the panel needs open now: none while closed.
    pub fn demand(self: *const ControlCentre) Demand {
        if (!self.is_open) return .{};
        return Demand.forOpenPanel(&self.settings);
    }

    /// True when the panel is open and shows the uptime, so it is
    /// refreshed when the minute turns.
    pub fn showsUptime(self: *const ControlCentre) bool {
        return self.is_open and self.settings.sections.contains(.header);
    }

    /// Takes a new uptime; true when the text shown changed.
    pub fn setUptime(self: *ControlCentre, seconds: ?u64) bool {
        var buffer: [system_info.uptime_text_capacity]u8 = undefined;
        const text = if (seconds) |known| system_info.formatUptime(known, &buffer) else "";
        const uptime = header_section.UptimeText.of(text);
        if (std.meta.eql(uptime, self.header.uptime)) return false;
        self.header.uptime = uptime;
        return true;
    }

    /// Takes what the readers know now; true when the panel must be shown
    /// again. Does nothing while closed.
    pub fn setData(self: *ControlCentre, data: panel_data.Data) bool {
        if (!self.is_open) return false;
        if (std.meta.eql(data, self.data)) return false;
        self.data = data;
        self.dropLostFocus();
        return true;
    }

    /// Handles one key press or repeat. `panel_height` is the panel's
    /// height when known, to know which sections are on it.
    pub fn handleKey(self: *ControlCentre, symbol: u32, panel_height: ?u32) Outcome {
        if (!self.is_open) return .{};
        switch (symbol) {
            symbols.escape => return self.close(),
            symbols.tab, symbols.shift_tab => return self.moveFocus(symbol == symbols.tab, panel_height),
            symbols.left, symbols.right => return self.stepFocused(symbol == symbols.right),
            symbols.return_key, symbols.keypad_enter, symbols.space => {
                const target = self.focus orelse return .{};
                return self.activate(target, null);
            },
            else => return .{},
        }
    }

    /// Hovering a control lights it; clicking one uses it; clicking off
    /// the panel closes it.
    pub fn handlePointer(self: *ControlCentre, input: PointerInput) Outcome {
        if (!self.is_open) return .{};
        switch (input) {
            .hover => |hit| {
                const over: ?FocusTarget = switch (hit) {
                    .control => |control| control.target,
                    .outside, .panel => null,
                };
                if (std.meta.eql(over, self.hover)) return .{};
                self.hover = over;
                return .{ .changed = true };
            },
            .press => |hit| switch (hit) {
                .control => |control| return self.activate(control.target, control.percent),
                .outside => return self.close(),
                .panel => return .{},
            },
        }
    }

    /// The compositor closed a surface of the panel, so it is closed too.
    pub fn surfaceGone(self: *ControlCentre) void {
        self.hide();
    }

    fn moveFocus(self: *ControlCentre, forward: bool, panel_height: ?u32) Outcome {
        const shown = self.view().?;
        const layout = section_content.layoutFor(&shown, self.settings.width, panel_height orelse unknown_height);
        const next = section_layout.stepFocus(self.focus, &layout, section_content.focusCounts(&shown), forward);
        if (std.meta.eql(next, self.focus)) return .{};
        self.focus = next;
        return .{ .changed = true };
    }

    // Left and Right step the focused slider; other controls ignore them.
    fn stepFocused(self: *ControlCentre, forward: bool) Outcome {
        const target = self.focus orelse return .{};
        const shown = self.view().?;
        const activation = section_content.step(&shown, target, forward) orelse return .{};
        return self.carryOut(activation);
    }

    // Uses the control `target`; `percent` is the value a click on a slider
    // stands for.
    fn activate(self: *ControlCentre, target: FocusTarget, percent: ?u8) Outcome {
        if (target.section == .header) return self.activateHeader(target.index);
        const shown = self.view().?;
        return self.carryOut(section_content.activate(&shown, target, percent));
    }

    fn carryOut(self: *ControlCentre, activation: section_content.Activation) Outcome {
        switch (activation) {
            .none => return .{},
            .action => |action| return .{ .action = action },
            .expand => |list| {
                self.expanded = if (self.expanded == list) null else list;
                self.dropLostFocus();
                return .{ .changed = true };
            },
        }
    }

    fn activateHeader(self: *ControlCentre, index: u8) Outcome {
        const button = self.header.buttonOf(index) orelse return .{};
        const request: Request = switch (button) {
            .settings => .run_settings,
            .power => .open_power_menu,
        };
        var outcome = self.close();
        outcome.request = request;
        return outcome;
    }

    // A control that went away (a button turned off by a reload) loses the
    // focus and the hover.
    fn dropLostFocus(self: *ControlCentre) void {
        const shown = self.view() orelse return;
        const layout = section_content.layoutFor(&shown, self.settings.width, unknown_height);
        const counts = section_content.focusCounts(&shown);
        self.focus = section_layout.keepFocus(self.focus, &layout, counts);
        self.hover = section_layout.keepFocus(self.hover, &layout, counts);
    }

    fn open(self: *ControlCentre, facts: HeaderFacts) void {
        if (self.is_open) return;
        self.header.user = facts.user;
        _ = self.setUptime(facts.uptime_seconds);
        self.focus = null;
        self.hover = null;
        self.expanded = null;
        self.is_open = true;
        std.log.info("controls: open", .{});
    }

    fn close(self: *ControlCentre) Outcome {
        self.hide();
        return .{ .changed = true };
    }

    fn hide(self: *ControlCentre) void {
        if (!self.is_open) return;
        self.is_open = false;
        std.log.info("controls: closed", .{});
    }
};
