// SPDX-License-Identifier: GPL-3.0-or-later
//! The description of every setting the shell has: one entry per
//! `shell.conf` section and key, with a label, a help line and the kind of
//! control that edits it. The settings window and the `settings` commands
//! read only this table; defaults and current values come from `schema`
//! (see `valueText`). `catalog_test.zig` checks that this table and the
//! schema never drift apart.

const std = @import("std");
const schema = @import("../config/schema.zig");
const theme = @import("../theme.zig");
const value_text = @import("value_text.zig");
const catalog_targets = @import("catalog_targets.zig");

pub const Target = catalog_targets.Target;

/// Bounds and step of a whole-number setting.
pub const IntRange = struct { min: u32, max: u32, step: u32 };

/// Bounds and step of a decimal setting.
pub const FloatRange = struct { min: f32, max: f32, step: f32 };

/// How a setting is edited.
pub const Kind = union(enum) {
    /// On or off (`true` / `false`).
    toggle,
    int: IntRange,
    float: FloatRange,
    /// One of a fixed set of names.
    choice: []const []const u8,
    /// Free text such as a font family or a command.
    text,
    /// A file or folder path.
    path,
    /// A colour written `#rrggbb`.
    colour,
    /// The name of a palette colour role.
    role,
    /// An ordered list taken from a fixed set of names (bar modules,
    /// control centre sections).
    module_list: []const []const u8,
    /// An ordered list of free names (desktop ids, output names).
    name_list,
};

/// One key of a section.
pub const Setting = struct {
    key: []const u8,
    label: []const u8,
    help: []const u8,
    kind: Kind,
    /// Where the loader sets the value; `.none` for hand-written keys.
    target: Target = .none,

    /// This setting, applied by the loader through `target`.
    fn at(self: Setting, target: Target) Setting {
        var copy = self;
        copy.target = target;
        return copy;
    }
};

/// One section of the file, shown as one page.
pub const Section = struct {
    name: []const u8,
    label: []const u8,
    settings: []const Setting,
};

/// The names of enum `T`, as the file spells them.
fn namesOf(comptime T: type) []const []const u8 {
    return comptime names: {
        const field_names = @typeInfo(T).@"enum".field_names;
        var names: [field_names.len][]const u8 = undefined;
        for (field_names, 0..) |name, index| names[index] = name;
        const final = names;
        break :names &final;
    };
}

fn toggle(key: []const u8, label: []const u8, help: []const u8) Setting {
    return .{ .key = key, .label = label, .help = help, .kind = .toggle };
}

fn int(key: []const u8, label: []const u8, help: []const u8, min: u32, max: u32, step: u32) Setting {
    return .{ .key = key, .label = label, .help = help, .kind = .{ .int = .{ .min = min, .max = max, .step = step } } };
}

fn choice(key: []const u8, label: []const u8, help: []const u8, comptime T: type) Setting {
    return .{ .key = key, .label = label, .help = help, .kind = .{ .choice = namesOf(T) } };
}

fn plain(key: []const u8, label: []const u8, help: []const u8, kind: Kind) Setting {
    return .{ .key = key, .label = label, .help = help, .kind = kind };
}

fn enabled(help: []const u8) Setting {
    return toggle("enabled", "Enabled", help);
}

const bar_modules = namesOf(schema.BarModule);

// One entry per palette role, so a new role needs no change here.
const role_settings = roles: {
    const role_names = @typeInfo(theme.Palette).@"struct".field_names;
    var settings: [role_names.len]Setting = undefined;
    for (role_names, 0..) |name, index| {
        settings[index] = plain(name, name, "Colour of this role; set it to pin it over generated colours.", .colour);
    }
    break :roles settings;
};

const theme_settings = [_]Setting{
    choice("source", "Colour source", "static keeps these colours; matugen reads the generated colours file.", schema.ThemeSource),
    plain("colors_file", "Colours file", "Where matugen colours are read; empty means the default cache file.", .path),
    plain("icon_font", "Icon font", "Font family of the ligature icons.", .text),
} ++ role_settings;

/// Every section, in the order the settings window lists them.
pub const sections = [_]Section{
    .{ .name = "bar", .label = "Bar", .settings = &.{
        enabled("Show the bar on every output.").at(.{ .toggle = catalog_targets.barEnabled }),
        choice("position", "Position", "Screen edge the bar sticks to.", schema.BarPosition).at(.{ .choice = catalog_targets.barPosition }),
        int("height", "Height", "Bar height in pixels.", 16, 128, 2).at(.{ .int = catalog_targets.barHeight }),
        plain("left", "Left modules", "Modules in the left area, in order.", .{ .module_list = bar_modules }),
        plain("center", "Centre modules", "Modules in the centre area, in order.", .{ .module_list = bar_modules }),
        plain("right", "Right modules", "Modules in the right area, in order.", .{ .module_list = bar_modules }),
        plain("label_icon", "Label icon", "Icon name drawn left of the bar label; empty for none.", .text).at(.{ .text = catalog_targets.barLabelIcon }),
        toggle("popouts", "Popouts", "Hovering a module opens a card with details.").at(.{ .toggle = catalog_targets.barPopouts }),
    } },
    .{ .name = "clock", .label = "Clock", .settings = &.{
        toggle("seconds", "Seconds", "Show seconds in the bar clock."),
    } },
    .{ .name = "tray", .label = "Tray", .settings = &.{
        plain("icon_theme", "Icon theme", "Icon theme searched for tray icons given by name.", .text),
    } },
    .{ .name = "theme", .label = "Theme", .settings = &theme_settings },
    .{ .name = "animation", .label = "Animation", .settings = &.{
        enabled("Animate popouts, tags and hovers."),
        plain("duration_scale", "Duration scale", "Multiplies every duration: 2 is slower, 0.5 faster.", .{ .float = .{
            .min = schema.min_animation_duration_scale,
            .max = schema.max_animation_duration_scale,
            .step = 0.25,
        } }),
    } },
    .{ .name = "launcher", .label = "Launcher", .settings = &.{
        enabled("App launcher opened by `launcher toggle`."),
        int("max_results", "Results", "Most result rows shown.", schema.min_launcher_results, schema.max_launcher_results, 1),
        plain("terminal", "Terminal", "Program that runs terminal apps.", .text),
        int("width", "Width", "Panel width in pixels.", schema.min_launcher_width, schema.max_launcher_width, 20),
    } },
    .{ .name = "notifications", .label = "Notifications", .settings = &.{
        enabled("Be the notification server."),
        choice("corner", "Corner", "Screen corner popups stack in.", schema.NotificationCorner),
        int("timeout_ms", "Timeout", "Milliseconds a popup stays when the app does not say.", schema.min_notification_timeout_ms, schema.max_notification_timeout_ms, 500),
        int("max_popups", "Popups", "Most popups shown at once.", schema.min_notification_popups, schema.max_notification_popups, 1),
        int("history_size", "History", "Most notifications kept.", schema.min_notification_history, schema.max_notification_history, 10),
        toggle("dnd", "Do not disturb", "Hide popups; the history still fills."),
    } },
    .{ .name = "osd", .label = "On-screen display", .settings = &.{
        enabled("Show volume and brightness changes."),
        int("timeout_ms", "Timeout", "Milliseconds it stays after a change.", schema.min_osd_timeout_ms, schema.max_osd_timeout_ms, 100),
        choice("position", "Position", "Where the panel sits.", schema.OsdPosition),
        plain("backlight", "Backlight", "Backlight to follow; empty means the first one.", .text),
        plain("backlight_dir", "Backlight folder", "Where backlights are listed.", .path),
    } },
    .{ .name = "power", .label = "Power menu", .settings = &.{
        enabled("Lock, suspend, log out, restart and shut down menu."),
        toggle("confirm", "Confirm", "Ask before log out, restart and shut down."),
        plain("lock_command", "Lock command", "Locks the screen while the lock screen is off.", .text),
        plain("logout_command", "Log out command", "Ends the session; empty asks Mango to quit.", .text),
    } },
    .{ .name = "lock", .label = "Lock screen", .settings = &.{
        enabled("The shell's own lock screen."),
        plain("pam_service", "PAM service", "Service that checks the password.", .text),
        toggle("lock_before_suspend", "Lock before suspend", "Lock first when the power menu suspends."),
        plain("pam_config_dir", "PAM folder", "For checks only: PAM files used instead of the system's.", .path),
    } },
    .{ .name = "overview", .label = "Overview", .settings = &.{
        enabled("Grid of tags and their windows."),
        int("columns", "Columns", "Tag cells per row.", schema.min_overview_columns, schema.max_overview_columns, 1),
        toggle("show_empty", "Show empty tags", "Draw tags without windows, dimmed."),
    } },
    .{ .name = "clipboard", .label = "Clipboard", .settings = &.{
        enabled("Keep a clipboard history."),
        int("max_entries", "Entries", "Most unstarred entries kept.", schema.min_clipboard_entries, schema.max_clipboard_entries, 10),
        int("max_entry_bytes", "Entry size", "Largest selection kept, in bytes.", schema.min_clipboard_entry_bytes, schema.max_clipboard_entry_bytes, 1024 * 1024),
        toggle("images", "Images", "Keep PNG images as well as text."),
        toggle("persist_starred", "Keep starred", "Starred entries survive restarts."),
    } },
    .{ .name = "controls", .label = "Control centre", .settings = &.{
        enabled("Panel with toggles, levels and notifications."),
        choice("edge", "Edge", "Screen edge the panel slides from.", schema.ControlsEdge),
        int("width", "Width", "Panel width in pixels.", schema.min_controls_width, schema.max_controls_width, 20),
        plain("sections", "Sections", "Blocks shown, top to bottom.", .{ .module_list = namesOf(schema.ControlsSection) }),
        plain("toggles", "Quick toggles", "Toggles shown, in order.", .{ .module_list = namesOf(schema.QuickToggle) }),
        plain("settings_command", "Settings command", "Program the settings button runs; empty hides it.", .text),
    } },
    .{ .name = "dock", .label = "Dock", .settings = &.{
        enabled("Bar of app icons at a screen edge."),
        choice("edge", "Edge", "Screen edge the dock sits on.", schema.DockEdge),
        int("icon_size", "Icon size", "Icon edge in pixels.", schema.min_dock_icon_size, schema.max_dock_icon_size, 4),
        plain("pinned", "Pinned apps", "Desktop ids pinned at the start.", .name_list),
        toggle("reserve", "Reserve space", "Keep windows clear of the dock."),
        toggle("auto_hide", "Auto-hide", "Slide away when the pointer leaves."),
    } },
    .{ .name = "desktop_clock", .label = "Desktop clock", .settings = &.{
        enabled("A clock drawn on the desktop."),
        choice("face", "Face", "How the clock looks.", schema.ClockFace),
        choice("position", "Position", "Where the clock sits.", schema.ClockPosition),
        int("margin", "Margin", "Pixels between the clock and the edge.", 0, schema.max_clock_margin, 8),
        int("size", "Size", "Height of the main glyphs in pixels.", schema.min_clock_size, schema.max_clock_size, 8),
        toggle("date", "Date", "Show the date under the time."),
        toggle("seconds", "Seconds hand", "Analog face only: draw a seconds hand."),
        toggle("format_12h", "12-hour time", "Use a 12-hour clock."),
        plain("outputs", "Outputs", "Outputs that show it; empty means all.", .name_list),
        plain("color", "Colour", "Palette role of the clock.", .role),
    } },
    .{ .name = "wallpaper", .label = "Wallpaper", .settings = &.{
        enabled("Draw a picture behind the windows."),
        plain("path", "Picture", "Picture shown on every output; empty draws a solid colour.", .path),
        choice("fill", "Fill", "How the picture fits the output.", schema.WallpaperFill),
        toggle("retheme", "Colours from picture", "Make the theme colours from the picture with matugen."),
        choice("matugen_mode", "Scheme", "Dark or light generated colours.", schema.MatugenMode),
    } },
    .{ .name = "screenshot", .label = "Screenshot", .settings = &.{
        enabled("Region, output and window screenshots."),
        plain("directory", "Folder", "Where pictures are saved; ~ is the home folder.", .path),
        plain("filename", "File name", "A strftime pattern filled with the local time.", .text),
        toggle("copy", "Copy", "Put the picture on the clipboard."),
        toggle("notify", "Notify", "Post a notification when saved."),
    } },
    .{ .name = "polkit", .label = "Polkit agent", .settings = &.{
        enabled("Answer PolicyKit password requests."),
        plain("helper", "Helper", "polkit's helper binary.", .path),
        plain("helper_socket", "Helper socket", "The helper's socket on newer polkit.", .path),
    } },
    .{ .name = "keyring", .label = "Keyring prompter", .settings = &.{
        enabled("Answer GNOME keyring password prompts."),
    } },
    .{ .name = "settings", .label = "Settings", .settings = &.{
        enabled("This settings window and the settings commands."),
    } },
};

/// The section called `name`, or null.
pub fn findSection(name: []const u8) ?*const Section {
    for (&sections) |*section| {
        if (std.mem.eql(u8, section.name, name)) return section;
    }
    return null;
}

/// The setting `key` of section `section_name`, or null.
pub fn find(section_name: []const u8, key: []const u8) ?*const Setting {
    const section = findSection(section_name) orelse return null;
    for (section.settings) |*setting| {
        if (std.mem.eql(u8, setting.key, key)) return setting;
    }
    return null;
}

/// Writes the value of `[section_name] key` in `config` as file text. False
/// (and nothing written) when the schema has no such key.
pub fn valueText(config: *const schema.Config, section_name: []const u8, key: []const u8, writer: *std.Io.Writer) std.Io.Writer.Error!bool {
    inline for (@typeInfo(schema.Config).@"struct".field_names) |name| {
        if (std.mem.eql(u8, name, section_name)) return fieldText(&@field(config, name), key, writer);
    }
    return false;
}

fn fieldText(section: anytype, key: []const u8, writer: *std.Io.Writer) std.Io.Writer.Error!bool {
    const SectionFields = @TypeOf(section.*);
    if (SectionFields == schema.Theme) {
        if (section.palette.colourOf(key)) |colour| {
            try value_text.writeColour(writer, colour);
            return true;
        }
    }
    inline for (@typeInfo(SectionFields).@"struct".field_names) |name| {
        if (comptime isHiddenField(SectionFields, name)) continue;
        if (std.mem.eql(u8, name, key)) {
            try value_text.write(writer, @field(section, name));
            return true;
        }
    }
    return false;
}

/// True for schema fields that are not file keys themselves: the theme's
/// palette (its roles are the keys) and the set of pinned roles.
pub fn isHiddenField(comptime SectionFields: type, comptime name: []const u8) bool {
    if (SectionFields != schema.Theme) return false;
    return std.mem.eql(u8, name, "palette") or std.mem.eql(u8, name, "pinned_roles");
}

test "settings are found by section and key" {
    try std.testing.expectEqualStrings("Right modules", find("bar", "right").?.label);
    try std.testing.expect(find("theme", "primary").?.kind == .colour);
    try std.testing.expectEqual(null, find("bar", "colour"));
    try std.testing.expectEqual(null, find("mystery", "enabled"));
}

test "values are written from the config given" {
    var buffer: [64]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    var config = schema.Config{};
    config.bar.right = schema.ModuleList.of(&.{ .clock, .tray });
    try std.testing.expect(try valueText(&config, "bar", "right", &writer));
    try std.testing.expectEqualStrings("clock, tray", writer.buffered());
    writer.end = 0;
    try std.testing.expect(try valueText(&config, "theme", "surface", &writer));
    try std.testing.expectEqualStrings("#17161d", writer.buffered());
    try std.testing.expect(!try valueText(&config, "theme", "pinned_roles", &writer));
    try std.testing.expect(!try valueText(&config, "nothing", "enabled", &writer));
}
