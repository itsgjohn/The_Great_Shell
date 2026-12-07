// SPDX-License-Identifier: GPL-3.0-or-later
//! The settings window's behaviour: opening on a page, moving between the
//! section list and the page's rows, and turning keys, clicks and the wheel
//! into a new focus, a scroll, a text edit or a write for the caller to do.
//! It keeps no copy of the values: they are read from the loaded config,
//! which the file watcher reloads after each write. No I/O here. While
//! `[settings] enabled` is false it never opens.

const std = @import("std");
const schema = @import("../config/schema.zig");
const catalog = @import("catalog.zig");
const value_edit = @import("value_edit.zig");
const settings_stops = @import("settings_stops.zig");
const settings_layout = @import("settings_layout.zig");
const keys = @import("settings_keys.zig");
const writes = @import("settings_writes.zig");

const ValueText = value_edit.ValueText;
const Direction = value_edit.Direction;
const Hit = settings_layout.Hit;
const RowPart = settings_layout.RowPart;

const types = @import("settings_types.zig");

pub const Message = types.Message;
pub const Verb = types.Verb;
pub const CommandResult = types.CommandResult;
pub const Pane = types.Pane;
pub const Heights = types.Heights;
pub const Write = types.Write;
pub const Outcome = types.Outcome;
pub const PointerInput = types.PointerInput;
pub const Edit = types.Edit;
pub const View = types.View;

/// The settings window. Stays at one address once used.
pub const SettingsWindow = struct {
    enabled: bool = false,
    is_open: bool = false,
    /// The loaded config; set by `sync`, it outlives the window.
    config: *const schema.Config = &default_config,
    section: usize = 0,
    pane: Pane = .sections,
    focus: usize = 0,
    stops: settings_stops.Stops = .{},
    scroll: settings_layout.Scroll = .{},
    hover: ?Hit = null,
    edit: ?Edit = null,
    /// The text field last committed, so a refused value can be fixed.
    committed: ?Edit = null,
    add_pick: usize = 0,
    message: Message = .{},

    const default_config = schema.Config{};

    /// Takes the loaded config: `[settings] enabled` and the values shown.
    /// Turning the window off closes it.
    pub fn sync(self: *SettingsWindow, config: *const schema.Config) void {
        self.config = config;
        self.enabled = config.settings.enabled;
        if (!self.enabled) self.hide();
        self.rebuildStops();
    }

    /// Runs one window command; `section_name` picks the page to open on.
    pub fn command(self: *SettingsWindow, verb: Verb, section_name: ?[]const u8) CommandResult {
        if (!self.enabled) return .disabled;
        const wanted = if (section_name) |name| sectionIndex(name) orelse return .unknown_section else null;
        switch (verb) {
            .show => self.open(wanted),
            .hide => self.hide(),
            .toggle => if (self.is_open) self.hide() else self.open(wanted),
        }
        return .done;
    }

    /// What the panel shows, or null while closed.
    pub fn view(self: *const SettingsWindow) ?View {
        if (!self.is_open) return null;
        return .{
            .config = self.config,
            .section = self.section,
            .pane = self.pane,
            .focus = self.focus,
            .stops = self.stops,
            .scroll = self.scroll,
            .hover = self.hover,
            .edit = self.edit,
            .add_pick = self.add_pick,
            .message = self.message,
        };
    }

    /// The page shown now.
    pub fn currentSection(self: *const SettingsWindow) *const catalog.Section {
        return &catalog.sections[self.section];
    }

    /// Shows the outcome of the last write: the refusal `reason`, or
    /// nothing when it was written.
    /// A refused text field opens again with what was typed.
    pub fn setWriteResult(self: *SettingsWindow, reason: ?[]const u8) void {
        self.message = if (reason) |text| Message.refused(text) else .{};
        const committed = self.committed orelse return;
        self.committed = null;
        if (reason != null and committed.stop < self.stops.len) self.edit = committed;
    }

    /// The compositor closed the surface, so the window is closed as well.
    pub fn surfaceGone(self: *SettingsWindow) void {
        self.hide();
    }

    /// Handles one key press or repeat.
    pub fn handleKey(self: *SettingsWindow, key: keys.Key, heights: Heights) Outcome {
        if (!self.is_open) return .{};
        const command_wanted = keys.commandOf(key);
        var outcome = if (self.edit != null) self.editKey(command_wanted) else switch (self.pane) {
            .sections => self.sectionKey(command_wanted),
            .rows => self.rowKey(command_wanted),
        };
        if (self.is_open) self.keepFocusVisible(heights);
        outcome.changed = outcome.changed or outcome.write != null;
        return outcome;
    }

    /// Handles a hover, click or wheel turn over `hit`.
    pub fn handlePointer(self: *SettingsWindow, input: PointerInput, heights: Heights) Outcome {
        if (!self.is_open) return .{};
        switch (input) {
            .hover => |hit| {
                if (std.meta.eql(self.hover, hit)) return .{};
                self.hover = hit;
                return .{ .changed = true };
            },
            .press => |hit| {
                var outcome = self.press(hit);
                outcome.changed = true;
                return outcome;
            },
            .scroll => |wheel| return .{ .changed = self.scrollBy(wheel.hit, wheel.amount, heights) },
        }
    }

    // Naming a page starts again from its section in the list.
    fn open(self: *SettingsWindow, wanted: ?usize) void {
        if (wanted) |index| {
            self.goToSection(index);
            self.pane = .sections;
        }
        if (self.is_open) return;
        self.is_open = true;
        self.pane = .sections;
        self.edit = null;
        self.hover = null;
        std.log.info("settings: open {s}", .{self.currentSection().name});
    }

    /// Closes the window, if open.
    pub fn hide(self: *SettingsWindow) void {
        if (!self.is_open) return;
        self.is_open = false;
        self.edit = null;
        std.log.info("settings: closed", .{});
    }

    fn goToSection(self: *SettingsWindow, index: usize) void {
        if (index == self.section and self.is_open) return;
        self.section = index;
        self.focus = 0;
        self.scroll.rows = 0;
        self.edit = null;
        self.message = .{};
        self.rebuildStops();
        if (self.is_open) std.log.info("settings: open {s}", .{self.currentSection().name});
    }

    fn rebuildStops(self: *SettingsWindow) void {
        self.stops = settings_stops.build(self.currentSection(), self.config);
        if (self.focus >= self.stops.len) self.focus = self.stops.len -| 1;
        if (self.edit) |edit| {
            if (edit.stop >= self.stops.len) self.edit = null;
        }
    }

    fn sectionKey(self: *SettingsWindow, command_wanted: keys.Command) Outcome {
        switch (command_wanted) {
            .close => self.hide(),
            .up => if (self.section > 0) self.goToSection(self.section - 1),
            .down => if (self.section + 1 < catalog.sections.len) self.goToSection(self.section + 1),
            .next, .right, .activate => self.enterRows(),
            .space => return .{ .write = writes.sectionSwitchWrite(self.config, self.section) },
            else => return .{},
        }
        return .{ .changed = true };
    }

    fn enterRows(self: *SettingsWindow) void {
        if (self.stops.len > 0) self.focusRow(self.focus);
    }

    fn rowKey(self: *SettingsWindow, command_wanted: keys.Command) Outcome {
        switch (command_wanted) {
            .close => self.hide(),
            .next, .down => self.moveFocus(.up),
            .previous, .up => self.moveFocus(.down),
            .left => return .{ .changed = true, .write = self.step(.down) },
            .right => return .{ .changed = true, .write = self.step(.up) },
            .activate, .space => return .{ .changed = true, .write = self.activate() },
            .delete => return .{ .write = self.deleteFocused() },
            .backspace, .text, .clear => return self.startTyping(command_wanted),
            .none => return .{},
        }
        return .{ .changed = true };
    }

    // `up` goes down the page (to the next row); from the first row, going
    // back returns to the section list.
    fn moveFocus(self: *SettingsWindow, direction: Direction) void {
        self.message = .{};
        switch (direction) {
            .up => if (self.focus + 1 < self.stops.len) self.focusRow(self.focus + 1),
            .down => if (self.focus > 0) self.focusRow(self.focus - 1) else {
                self.pane = .sections;
            },
        }
    }

    fn focusRow(self: *SettingsWindow, index: usize) void {
        const moved = index != self.focus or self.pane != .rows;
        self.focus = index;
        self.pane = .rows;
        if (moved and self.stops.items[index].part == .add) {
            self.add_pick = writes.firstMissing(self.config, self.currentSection().name, self.settingAt(index));
        }
    }

    fn editKey(self: *SettingsWindow, command_wanted: keys.Command) Outcome {
        const edit = &self.edit.?;
        switch (command_wanted) {
            .close => self.edit = null,
            .activate => return .{ .write = self.commitEdit() },
            .backspace => edit.text.len = value_edit.lastCharacterStart(edit.text.slice()),
            .clear => edit.text.len = 0,
            .space => value_edit.appendText(&edit.text, " "),
            .text => |typed| value_edit.appendText(&edit.text, typed),
            .next, .previous, .up, .down => {
                self.edit = null;
                return self.rowKey(command_wanted);
            },
            .left, .right, .delete, .none => return .{},
        }
        return .{ .changed = true };
    }

    fn commitEdit(self: *SettingsWindow) ?Write {
        const edit = self.edit orelse return null;
        self.edit = null;
        self.committed = edit;
        return writes.writeOf(self.currentSection().name, self.settingAt(edit.stop), edit.text);
    }

    // Typing into a text row starts editing its current value.
    fn startTyping(self: *SettingsWindow, command_wanted: keys.Command) Outcome {
        if (!self.focusIsText()) return .{};
        self.beginEdit();
        return self.editKey(command_wanted);
    }

    fn beginEdit(self: *SettingsWindow) void {
        self.edit = .{ .stop = self.focus, .text = self.currentValue(self.settingAt(self.focus).key) };
    }

    fn focusIsText(self: *const SettingsWindow) bool {
        if (self.stops.len == 0) return false;
        if (self.stops.items[self.focus].part != .value) return false;
        return writes.isTextKind(self.settingAt(self.focus).kind);
    }

    // Space or Enter on the focused row.
    fn activate(self: *SettingsWindow) ?Write {
        if (self.stops.len == 0) return null;
        const setting = self.settingAt(self.focus);
        const section = self.currentSection().name;
        switch (self.stops.items[self.focus].part) {
            .item => return null,
            .add => return writes.addWrite(self.config, section, setting, self.add_pick),
            .value => {},
        }
        switch (setting.kind) {
            .toggle => return writes.flipWrite(self.config, section, setting),
            .choice, .role => return self.step(.up),
            .text, .path, .colour, .name_list => {
                self.beginEdit();
                return null;
            },
            .int, .float, .module_list => return null,
        }
    }

    // Left or Right on the focused row; on an add row it picks the name.
    fn step(self: *SettingsWindow, direction: Direction) ?Write {
        if (self.stops.len == 0) return null;
        const part = self.stops.items[self.focus].part;
        const setting = self.settingAt(self.focus);
        if (part == .add) {
            self.add_pick = writes.nextPick(self.add_pick, setting.kind.module_list.len, direction);
            return null;
        }
        return writes.stepWrite(self.config, self.currentSection().name, setting, part, direction);
    }

    // Delete resets a setting row and removes a list item.
    fn deleteFocused(self: *SettingsWindow) ?Write {
        if (self.stops.len == 0) return null;
        return writes.deleteWrite(self.config, self.currentSection().name, self.settingAt(self.focus), self.stops.items[self.focus].part);
    }

    fn press(self: *SettingsWindow, hit: Hit) Outcome {
        switch (hit) {
            .outside => self.hide(),
            .window => {},
            .section => |index| {
                self.goToSection(index);
                self.pane = .sections;
            },
            .section_switch => |index| return .{ .write = writes.sectionSwitchWrite(self.config, index) },
            .row => |row| return .{ .write = self.pressRow(row.stop, row.part) },
        }
        return .{};
    }

    fn pressRow(self: *SettingsWindow, index: usize, part: RowPart) ?Write {
        if (index >= self.stops.len) return null;
        const same_field = if (self.edit) |edit| edit.stop == index else false;
        if (!same_field) self.edit = null;
        self.focusRow(index);
        const kind = self.settingAt(index).kind;
        const steps = writes.isStepper(kind) or self.stops.items[index].part == .add;
        return switch (part) {
            .body => null,
            .decrease => if (steps) self.step(.down) else self.activateUnlessEditing(same_field),
            .increase => if (steps) self.step(.up) else self.activateUnlessEditing(same_field),
            .field => if (writes.isStepper(kind)) null else self.activateUnlessEditing(same_field),
            .reset, .remove => self.deleteFocused(),
            .move_up => self.step(.down),
            .move_down => self.step(.up),
            .add_item => self.activate(),
        };
    }

    // A click on the field being typed into keeps the typing going.
    fn activateUnlessEditing(self: *SettingsWindow, editing_here: bool) ?Write {
        if (editing_here) return null;
        return self.activate();
    }

    fn scrollBy(self: *SettingsWindow, hit: Hit, amount: f64, heights: Heights) bool {
        const on_sections = hit == .section or hit == .section_switch;
        const next = settings_layout.wheelScroll(self.scroll, on_sections, amount, self.stops.slice(), catalog.sections.len, heights);
        if (std.meta.eql(next, self.scroll)) return false;
        self.scroll = next;
        return true;
    }

    fn keepFocusVisible(self: *SettingsWindow, heights: Heights) void {
        self.scroll = settings_layout.focusScroll(self.scroll, self.section, self.stops.slice(), self.focus, heights);
    }

    fn settingAt(self: *const SettingsWindow, stop_index: usize) *const catalog.Setting {
        return &self.currentSection().settings[self.stops.items[stop_index].setting];
    }

    fn currentValue(self: *const SettingsWindow, key: []const u8) ValueText {
        return writes.textOf(self.config, self.currentSection().name, key);
    }
};

fn sectionIndex(name: []const u8) ?usize {
    for (catalog.sections, 0..) |section, index| {
        if (std.mem.eql(u8, section.name, name)) return index;
    }
    return null;
}

test {
    _ = @import("settings_window_test.zig");
}
