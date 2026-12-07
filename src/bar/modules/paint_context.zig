// SPDX-License-Identifier: GPL-3.0-or-later
//! What every bar module may use to measure and draw itself, so all modules
//! share one `width` and one `draw` signature and the painter calls them
//! the same way.

const theme = @import("../../theme.zig");
const Font = @import("../../text/font.zig").Font;
const IconSet = @import("../../draw/icon_set.zig").IconSet;

/// The bar's fonts, colours and size, borrowed for one paint.
pub const PaintContext = struct {
    /// The bar's text font; owned by the bar set.
    font: *Font,
    /// The icon font; null when the bar draws no icons.
    icons: ?IconSet,
    palette: *const theme.Palette,
    /// Bar height in pixels.
    height: u32,
    /// Where text sits so it looks centred in the bar.
    baseline: i32,
    /// The time of this paint; animated modules (the tag mark) use it.
    now_ms: i64 = 0,
};
