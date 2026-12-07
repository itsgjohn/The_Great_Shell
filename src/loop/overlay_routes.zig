// SPDX-License-Identifier: GPL-3.0-or-later
//! Hands the overlays' input to the sources that own them: keys, what the
//! pointer did, and surfaces the compositor closed. The overlay set decides
//! which overlay an input is for; this file only knows which source owns
//! that overlay, with one switch per kind of input.

const std = @import("std");
const BarSet = @import("../bar/bar_set.zig").BarSet;
const Sources = @import("sources.zig").Sources;
const overlay_input = @import("../overlays/overlay_input.zig");
const OverlayKey = overlay_input.OverlayKey;
const OverlayInput = overlay_input.OverlayInput;
const OverlaySet = @import("../overlays/overlay_set.zig").OverlaySet;

/// The sources and the bars they show on, for one turn of the loop.
pub const OverlayRoutes = struct {
    sources: *Sources,
    bars: *BarSet,

    /// Hands one key to the source of its overlay. True when that overlay
    /// must be shown again (once the queued keys are all handled).
    pub fn handleOverlayKey(self: OverlayRoutes, key: OverlayKey) bool {
        const sources = self.sources;
        return switch (key) {
            .launcher => |pressed| sources.launcher.handleKey(pressed),
            .clipboard => |pressed| sources.clipboard.handleKey(pressed),
            .power => |pressed| sources.power.handleKey(pressed),
            .overview => |pressed| sources.overview.handleKey(pressed),
            .lock => |pressed| sources.lock.handleKey(pressed),
            .prompt => |pressed| sources.prompt.handleKey(pressed, &sources.polkit, &sources.keyring),
            .controls => |keyed| sources.controls.handleKey(keyed.key, keyed.context),
            .settings => |keyed| sources.settings.handleKey(keyed.key, keyed.context),
            // The screenshot tool shows its change itself, as it may also end.
            .screenshot => |pressed| blk: {
                sources.screenshot.handleKey(pressed, self.bars);
                break :blk false;
            },
        };
    }

    /// Shows again each overlay whose keys changed it.
    pub fn showChanged(self: OverlayRoutes, changed: overlay_input.ChangedByKeys) void {
        const sources = self.sources;
        var iterator = changed.iterator();
        while (iterator.next()) |which| switch (which) {
            .launcher => sources.launcher.show(self.bars),
            .clipboard => sources.clipboard.show(self.bars),
            .power => sources.power.show(self.bars),
            .overview => sources.overview.show(self.bars),
            .lock => sources.lock.show(self.bars),
            .prompt => sources.prompt.show(self.bars),
            .controls => sources.controls.show(self.bars),
            .settings => sources.settings.show(self.bars),
            .screenshot => sources.screenshot.show(self.bars),
        };
    }

    /// Hands what the pointer did on an overlay to the source of that
    /// overlay, which shows what changed.
    pub fn handlePointer(self: OverlayRoutes, input: OverlayInput) void {
        const sources = self.sources;
        const bars = self.bars;
        switch (input) {
            .notifications => |click| sources.notifications.click(click),
            .launcher => |launcher_input| {
                if (sources.launcher.handlePointer(launcher_input)) sources.launcher.show(bars);
            },
            .clipboard => |clipboard_input| {
                if (sources.clipboard.handlePointer(clipboard_input)) sources.clipboard.show(bars);
            },
            .power => |power_input| {
                if (sources.power.handlePointer(power_input)) sources.power.show(bars);
            },
            .overview => |overview_input| {
                if (sources.overview.handlePointer(overview_input)) sources.overview.show(bars);
            },
            .prompt => |hit| {
                if (sources.prompt.handlePress(hit, &sources.polkit, &sources.keyring)) sources.prompt.show(bars);
            },
            .controls => |controls_input| {
                if (sources.controls.handlePointer(controls_input)) sources.controls.show(bars);
            },
            .dock => |dock_input| {
                if (sources.dock.handlePointer(dock_input)) sources.dock.show(bars);
            },
            .settings => |settings_input| {
                if (sources.settings.handlePointer(settings_input.input, settings_input.heights)) sources.settings.show(bars);
            },
            .screenshot => |screenshot_input| sources.screenshot.handlePointer(screenshot_input, bars),
        }
    }

    /// Tells the source of each overlay whose surface the compositor closed,
    /// so it marks that overlay closed too.
    pub fn surfacesGone(self: OverlayRoutes, lost: OverlaySet.Lost) void {
        const sources = self.sources;
        const bars = self.bars;
        var iterator = lost.iterator();
        while (iterator.next()) |which| switch (which) {
            .launcher => sources.launcher.surfaceGone(bars),
            .clipboard => sources.clipboard.surfaceGone(bars),
            .power => sources.power.surfaceGone(bars),
            .overview => sources.overview.surfaceGone(bars),
            .controls => sources.controls.surfaceGone(bars),
            .screenshot => sources.screenshot.surfaceGone(bars),
            .settings => sources.settings.surfaceGone(bars),
            // A closed prompt cancels its request; the next one may show.
            .prompt => {
                _ = sources.prompt.surfaceGone(&sources.polkit, &sources.keyring);
                sources.prompt.show(bars);
            },
            // These overlays never report a closed surface, and the last
            // two fields of the set are not overlays.
            .notifications, .osd, .lock, .dock, .desktop_clock, .wallpaper, .overlay_icons, .key_repeat => {},
        };
    }
};

test "every keyboard overlay and every pointer overlay has a route" {
    // The switches above name each variant, so this compiles only when
    // the routes cover the overlay set's input.
    std.testing.refAllDecls(OverlayRoutes);
}
