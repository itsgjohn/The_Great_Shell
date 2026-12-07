// SPDX-License-Identifier: GPL-3.0-or-later
//! How the loop hands what an overlay shows to the bar set's overlays. These
//! live here, not in `bar_set.zig`, so the bar set only manages bars; each
//! function also lets go of the pointer if the overlay's surface was destroyed.

const std = @import("std");
const schema = @import("../config/schema.zig");
const BarSet = @import("../bar/bar_set.zig").BarSet;
const OverlaySet = @import("overlay_set.zig").OverlaySet;
const popup_stack = @import("../notifications/popup_stack.zig");
const osd_model = @import("../osd/osd_model.zig");
const ClipboardView = @import("../clipboard/picker.zig").View;
const LauncherView = @import("../launcher/launcher_painter.zig").View;
const PowerView = @import("../power/power_painter.zig").View;
const PromptView = @import("../prompt/prompt_painter.zig").View;
const ControlsView = @import("../controls/sections/section_content.zig").View;
const SettingsView = @import("../settings/settings_window.zig").View;

/// Shows the notification popups `popups`, making, resizing or closing
/// their surface to match.
pub fn showNotifications(bars: *BarSet, popups: popup_stack.Popups) void {
    bars.pointer.releaseFrom(bars.overlays.showNotifications(bars.allocator, bars.connection, bars.font, popups, bars.animation));
}

/// Shows the volume or brightness panel `display` at `position`, or
/// hides it when `display` is null.
pub fn showOsd(bars: *BarSet, display: ?osd_model.Display, position: schema.OsdPosition) void {
    bars.overlays.showOsd(bars.allocator, bars.connection, display, position, bars.animation);
}

/// Shows the launcher's `view`, or hides it when null.
pub fn showLauncher(bars: *BarSet, view: ?LauncherView) void {
    bars.pointer.releaseFrom(bars.overlays.showLauncher(bars.allocator, bars.connection, view, bars.animation, iconContext(bars)));
}

/// Shows the clipboard panel's `view`, or hides it when null.
pub fn showClipboard(bars: *BarSet, view: ?ClipboardView) void {
    bars.pointer.releaseFrom(bars.overlays.showClipboard(bars.allocator, bars.connection, view, bars.animation, iconContext(bars)));
}

/// Shows the power menu's `view`, or hides it when null.
pub fn showPower(bars: *BarSet, view: ?PowerView) void {
    bars.pointer.releaseFrom(bars.overlays.showPower(bars.allocator, bars.connection, view, bars.animation, iconContext(bars)));
}

/// Shows the password prompt's `view`, or hides it when null.
pub fn showPrompt(bars: *BarSet, view: ?PromptView) void {
    bars.pointer.releaseFrom(bars.overlays.showPrompt(bars.allocator, bars.connection, view, iconContext(bars)));
}

/// Shows the control centre's `view`, or hides it when null.
pub fn showControls(bars: *BarSet, view: ?ControlsView) void {
    const gone = bars.overlays.showControls(bars.allocator, bars.connection, view, bars.animation, iconContext(bars));
    for (gone) |surface| bars.pointer.releaseFrom(surface);
}

/// Shows the settings window's `view`, or hides it when null.
pub fn showSettings(bars: *BarSet, view: ?SettingsView) void {
    bars.pointer.releaseFrom(bars.overlays.showSettings(bars.allocator, bars.connection, view));
}

// Without the bars' icon font the overlays open their own.
fn iconContext(bars: *const BarSet) OverlaySet.IconContext {
    return .{ .library = bars.library, .bars_have_icons = bars.icons != null, .family = bars.icon_font.slice() };
}
