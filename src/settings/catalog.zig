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
const targets_bar = @import("targets/bar.zig");
const targets_appearance = @import("targets/appearance.zig");
const targets_overlays = @import("targets/overlays.zig");
const targets_controls = @import("targets/controls.zig");
const targets_dock = @import("targets/dock.zig");
const targets_desktop_clock = @import("targets/desktop_clock.zig");
const targets_wallpaper = @import("targets/wallpaper.zig");
const targets_screenshot = @import("targets/screenshot.zig");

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
    choice("source", "Colour source", "static keeps these colours; matugen reads the generated colours file.", schema.ThemeSource).at(.{ .choice = targets_appearance.themeSource }),
    plain("colors_file", "Colours file", "Where matugen colours are read; empty means the default cache file.", .path).at(.{ .path = targets_appearance.themeColorsFile }),
    plain("icon_font", "Icon font", "Font family of the ligature icons.", .text).at(.{ .text = targets_appearance.themeIconFont }),
} ++ role_settings;

/// Every section, in the order the settings window lists them.
pub const sections = [_]Section{
    .{ .name = "bar", .label = "Bar", .settings = &.{
        enabled("Show the bar on every output.").at(.{ .toggle = targets_bar.barEnabled }),
        choice("position", "Position", "Screen edge the bar sticks to.", schema.BarPosition).at(.{ .choice = targets_bar.barPosition }),
        int("height", "Height", "Bar height in pixels.", 16, 128, 2).at(.{ .int = targets_bar.barHeight }),
        plain("left", "Left modules", "Modules in the left area, in order.", .{ .module_list = bar_modules }),
        plain("center", "Centre modules", "Modules in the centre area, in order.", .{ .module_list = bar_modules }),
        plain("right", "Right modules", "Modules in the right area, in order.", .{ .module_list = bar_modules }),
        plain("label_icon", "Label icon", "Icon name drawn left of the bar label; empty for none.", .text).at(.{ .text = targets_bar.barLabelIcon }),
        toggle("popouts", "Popouts", "Hovering a module opens a card with details.").at(.{ .toggle = targets_bar.barPopouts }),
    } },
    .{ .name = "clock", .label = "Clock", .settings = &.{
        toggle("seconds", "Seconds", "Show seconds in the bar clock.").at(.{ .toggle = targets_bar.clockSeconds }),
    } },
    .{ .name = "tray", .label = "Tray", .settings = &.{
        plain("icon_theme", "Icon theme", "Icon theme searched for tray icons given by name.", .text).at(.{ .text = targets_bar.trayIconTheme }),
    } },
    .{ .name = "theme", .label = "Theme", .settings = &theme_settings },
    .{ .name = "animation", .label = "Animation", .settings = &.{
        enabled("Animate popouts, tags and hovers.").at(.{ .toggle = targets_appearance.animationEnabled }),
        plain("duration_scale", "Duration scale", "Multiplies every duration: 2 is slower, 0.5 faster.", .{ .float = .{ .min = 0.25, .max = 4, .step = 0.25 } })
            .at(.{ .float = targets_appearance.animationDurationScale }),
    } },
    .{ .name = "launcher", .label = "Launcher", .settings = &.{
        enabled("App launcher opened by `launcher toggle`.").at(.{ .toggle = targets_overlays.launcherEnabled }),
        int("max_results", "Results", "Most result rows shown.", 1, 20, 1).at(.{ .int = targets_overlays.launcherMaxResults }),
        plain("terminal", "Terminal", "Program that runs terminal apps.", .text).at(.{ .text = targets_overlays.launcherTerminal }),
        int("width", "Width", "Panel width in pixels.", 240, 1600, 20).at(.{ .int = targets_overlays.launcherWidth }),
    } },
    .{ .name = "notifications", .label = "Notifications", .settings = &.{
        enabled("Be the notification server.").at(.{ .toggle = targets_overlays.notificationsEnabled }),
        choice("corner", "Corner", "Screen corner popups stack in.", schema.NotificationCorner).at(.{ .choice = targets_overlays.notificationsCorner }),
        int("timeout_ms", "Timeout", "Milliseconds a popup stays when the app does not say.", 500, 120_000, 500).at(.{ .int = targets_overlays.notificationsTimeoutMs }),
        int("max_popups", "Popups", "Most popups shown at once.", 1, 10, 1).at(.{ .int = targets_overlays.notificationsMaxPopups }),
        int("history_size", "History", "Most notifications kept.", 1, 500, 10).at(.{ .int = targets_overlays.notificationsHistorySize }),
        toggle("dnd", "Do not disturb", "Hide popups; the history still fills.").at(.{ .toggle = targets_overlays.notificationsDnd }),
    } },
    .{ .name = "osd", .label = "On-screen display", .settings = &.{
        enabled("Show volume and brightness changes.").at(.{ .toggle = targets_overlays.osdEnabled }),
        int("timeout_ms", "Timeout", "Milliseconds it stays after a change.", 200, 10_000, 100).at(.{ .int = targets_overlays.osdTimeoutMs }),
        choice("position", "Position", "Where the panel sits.", schema.OsdPosition).at(.{ .choice = targets_overlays.osdPosition }),
        plain("backlight", "Backlight", "Backlight to follow; empty means the first one.", .text).at(.{ .text = targets_overlays.osdBacklight }),
        plain("backlight_dir", "Backlight folder", "Where backlights are listed.", .path).at(.{ .path = targets_overlays.osdBacklightDir }),
    } },
    .{ .name = "power", .label = "Power menu", .settings = &.{
        enabled("Lock, suspend, log out, restart and shut down menu.").at(.{ .toggle = targets_overlays.powerEnabled }),
        toggle("confirm", "Confirm", "Ask before log out, restart and shut down.").at(.{ .toggle = targets_overlays.powerConfirm }),
        plain("lock_command", "Lock command", "Locks the screen while the lock screen is off.", .text).at(.{ .path = targets_overlays.powerLockCommand }),
        plain("logout_command", "Log out command", "Ends the session; empty asks Mango to quit.", .text).at(.{ .path = targets_overlays.powerLogoutCommand }),
    } },
    .{ .name = "lock", .label = "Lock screen", .settings = &.{
        enabled("The shell's own lock screen.").at(.{ .toggle = targets_overlays.lockEnabled }),
        plain("pam_service", "PAM service", "Service that checks the password.", .text).at(.{ .text = targets_overlays.lockPamService }),
        toggle("lock_before_suspend", "Lock before suspend", "Lock first when the power menu suspends.").at(.{ .toggle = targets_overlays.lockLockBeforeSuspend }),
        plain("pam_config_dir", "PAM folder", "For checks only: PAM files used instead of the system's.", .path).at(.{ .path = targets_overlays.lockPamConfigDir }),
    } },
    .{ .name = "overview", .label = "Overview", .settings = &.{
        enabled("Grid of tags and their windows.").at(.{ .toggle = targets_overlays.overviewEnabled }),
        int("columns", "Columns", "Tag cells per row.", 1, 9, 1).at(.{ .int = targets_overlays.overviewColumns }),
        toggle("show_empty", "Show empty tags", "Draw tags without windows, dimmed.").at(.{ .toggle = targets_overlays.overviewShowEmpty }),
    } },
    .{ .name = "clipboard", .label = "Clipboard", .settings = &.{
        enabled("Keep a clipboard history.").at(.{ .toggle = targets_overlays.clipboardEnabled }),
        int("max_entries", "Entries", "Most unstarred entries kept.", 1, 1000, 10).at(.{ .int = targets_overlays.clipboardMaxEntries }),
        int("max_entry_bytes", "Entry size", "Largest selection kept, in bytes.", 1024, 64 * 1024 * 1024, 1024 * 1024).at(.{ .int = targets_overlays.clipboardMaxEntryBytes }),
        toggle("images", "Images", "Keep PNG images as well as text.").at(.{ .toggle = targets_overlays.clipboardImages }),
        toggle("persist_starred", "Keep starred", "Starred entries survive restarts.").at(.{ .toggle = targets_overlays.clipboardPersistStarred }),
    } },
    .{ .name = "controls", .label = "Control centre", .settings = &.{
        enabled("Panel with toggles, levels and notifications.").at(.{ .toggle = targets_controls.controlsEnabled }),
        choice("edge", "Edge", "Screen edge the panel slides from.", schema.ControlsEdge).at(.{ .choice = targets_controls.controlsEdge }),
        int("width", "Width", "Panel width in pixels.", 280, 800, 20).at(.{ .int = targets_controls.controlsWidth }),
        plain("sections", "Sections", "Blocks shown, top to bottom.", .{ .module_list = namesOf(schema.ControlsSection) }),
        plain("toggles", "Quick toggles", "Toggles shown, in order.", .{ .module_list = namesOf(schema.QuickToggle) }),
        plain("settings_command", "Settings command", "Program the settings button runs; empty hides it.", .text).at(.{ .path = targets_controls.controlsSettingsCommand }),
    } },
    .{ .name = "dock", .label = "Dock", .settings = &.{
        enabled("Bar of app icons at a screen edge.").at(.{ .toggle = targets_dock.dockEnabled }),
        choice("edge", "Edge", "Screen edge the dock sits on.", schema.DockEdge).at(.{ .choice = targets_dock.dockEdge }),
        int("icon_size", "Icon size", "Icon edge in pixels.", 16, 128, 4).at(.{ .int = targets_dock.dockIconSize }),
        plain("pinned", "Pinned apps", "Desktop ids pinned at the start.", .name_list),
        toggle("reserve", "Reserve space", "Keep windows clear of the dock.").at(.{ .toggle = targets_dock.dockReserve }),
        toggle("auto_hide", "Auto-hide", "Slide away when the pointer leaves.").at(.{ .toggle = targets_dock.dockAutoHide }),
    } },
    .{ .name = "desktop_clock", .label = "Desktop clock", .settings = &.{
        enabled("A clock drawn on the desktop.").at(.{ .toggle = targets_desktop_clock.desktopClockEnabled }),
        choice("face", "Face", "How the clock looks.", schema.ClockFace).at(.{ .choice = targets_desktop_clock.desktopClockFace }),
        choice("position", "Position", "Where the clock sits.", schema.ClockPosition).at(.{ .choice = targets_desktop_clock.desktopClockPosition }),
        int("margin", "Margin", "Pixels between the clock and the edge.", 0, 1000, 8).at(.{ .int = targets_desktop_clock.desktopClockMargin }),
        int("size", "Size", "Height of the main glyphs in pixels.", 24, 400, 8).at(.{ .int = targets_desktop_clock.desktopClockSize }),
        toggle("date", "Date", "Show the date under the time.").at(.{ .toggle = targets_desktop_clock.desktopClockDate }),
        toggle("seconds", "Seconds hand", "Analog face only: draw a seconds hand.").at(.{ .toggle = targets_desktop_clock.desktopClockSeconds }),
        toggle("format_12h", "12-hour time", "Use a 12-hour clock.").at(.{ .toggle = targets_desktop_clock.desktopClockFormat12h }),
        plain("outputs", "Outputs", "Outputs that show it; empty means all.", .name_list),
        plain("color", "Colour", "Palette role of the clock.", .role),
    } },
    .{ .name = "wallpaper", .label = "Wallpaper", .settings = &.{
        enabled("Draw a picture behind the windows.").at(.{ .toggle = targets_wallpaper.wallpaperEnabled }),
        plain("path", "Picture", "Picture shown on every output; empty draws a solid colour.", .path).at(.{ .path = targets_wallpaper.wallpaperPath }),
        choice("fill", "Fill", "How the picture fits the output.", schema.WallpaperFill).at(.{ .choice = targets_wallpaper.wallpaperFill }),
        toggle("retheme", "Colours from picture", "Make the theme colours from the picture with matugen.").at(.{ .toggle = targets_wallpaper.wallpaperRetheme }),
        choice("matugen_mode", "Scheme", "Dark or light generated colours.", schema.MatugenMode).at(.{ .choice = targets_wallpaper.wallpaperMatugenMode }),
    } },
    .{ .name = "screenshot", .label = "Screenshot", .settings = &.{
        enabled("Region, output and window screenshots.").at(.{ .toggle = targets_screenshot.screenshotEnabled }),
        plain("directory", "Folder", "Where pictures are saved; ~ is the home folder.", .path),
        plain("filename", "File name", "A strftime pattern filled with the local time.", .text),
        toggle("copy", "Copy", "Put the picture on the clipboard.").at(.{ .toggle = targets_screenshot.screenshotCopy }),
        toggle("notify", "Notify", "Post a notification when saved.").at(.{ .toggle = targets_screenshot.screenshotNotify }),
    } },
    .{ .name = "polkit", .label = "Polkit agent", .settings = &.{
        enabled("Answer PolicyKit password requests.").at(.{ .toggle = targets_overlays.polkitEnabled }),
        plain("helper", "Helper", "polkit's helper binary.", .path).at(.{ .path = targets_overlays.polkitHelper }),
        plain("helper_socket", "Helper socket", "The helper's socket on newer polkit.", .path).at(.{ .path = targets_overlays.polkitHelperSocket }),
    } },
    .{ .name = "keyring", .label = "Keyring prompter", .settings = &.{
        enabled("Answer GNOME keyring password prompts.").at(.{ .toggle = targets_overlays.keyringEnabled }),
    } },
    .{ .name = "settings", .label = "Settings", .settings = &.{
        enabled("This settings window and the settings commands.").at(.{ .toggle = targets_overlays.settingsEnabled }),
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
