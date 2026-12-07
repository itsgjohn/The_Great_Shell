// SPDX-License-Identifier: GPL-3.0-or-later
//! Opens and closes the popout card for the bar set, and says what it shows.
//! Kept apart from `bar_set.zig` so that the set only manages bars.

const std = @import("std");
const BarSet = @import("../bar/bar_set.zig").BarSet;
const Bar = @import("../bar/bar.zig").Bar;
const IconSet = @import("../draw/icon_set.zig").IconSet;
const popout_kind = @import("popout_kind.zig");
const popout_surface = @import("popout_surface.zig");
const PopoutSurface = popout_surface.PopoutSurface;
const popout_content = @import("popout_content.zig");

/// What a card on `bar` shows, taken from what the bar shows.
pub fn cardData(bars: *const BarSet, bar: *const Bar) popout_content.Data {
    return .{
        .battery = bar.battery.reading,
        .audio = bar.audio.reading,
        .network = bar.network.reading,
        .wifi = bars.wifi,
        .bluetooth = bar.bluetooth.reading,
        .bluetooth_details = bars.bluetooth_details,
        .music = bar.music.reading,
        .music_cover = bars.music_cover,
    };
}

/// Opens the popout of `wanted`, closing any other one, or closes the
/// open one when `wanted` is null; with animation on that card first
/// rolls up. Logs each open and close. A card that cannot be made is
/// logged and left closed.
pub fn show(bars: *BarSet, wanted: ?popout_kind.Trigger) void {
    if (bars.popout) |*card| {
        if (wanted) |trigger| {
            if (card.trigger.same(trigger)) return card.reopen();
        } else if (card.closing or card.startClosing()) return;
    }
    bars.closePopout();
    const trigger = wanted orelse return;
    if (trigger.bar_index >= bars.bars.items.len) return;
    const bar = &bars.bars.items[trigger.bar_index];
    const bar_width = bar.width() orelse return;
    const placement: popout_surface.Placement = .{
        .output_index = trigger.bar_index,
        .bar_position = bars.bar_position,
        .centre_x = trigger.centre_x,
        .output_width = bar_width,
    };
    bars.popout = PopoutSurface.open(bars.allocator, bars.connection, trigger, placement, openBigIcons(bars), bars.animation) catch |err| {
        std.log.warn("popout: cannot open {s}: {s}", .{ trigger.kind.name(), @errorName(err) });
        return;
    };
    std.log.info("popout: open {s}", .{trigger.kind.name()});
}

// The large icons of a card, from the same family as the bar's; null
// when the bar has no icon font or it cannot be opened at that size.
fn openBigIcons(bars: *const BarSet) ?IconSet {
    if (bars.icons == null) return null;
    const family = bars.icon_family.slice();
    return IconSet.open(bars.allocator, bars.library, family, popout_surface.big_icon_pixel_size) catch |err| {
        std.log.warn("popout: no large icons ({s})", .{@errorName(err)});
        return null;
    };
}
