// SPDX-License-Identifier: GPL-3.0-or-later
//! How long each animation runs before `[animation] duration_scale` scales it. Kept
//! in one place so the shell's motion feels consistent and is easy to tune.

/// The popout card unrolling from the bar.
pub const popout_reveal_ms: u32 = 180;
/// The popout card rolling back up before its surface goes away.
pub const popout_hide_ms: u32 = 150;
/// The active-tag indicator moving to another tag.
pub const tag_slide_ms: u32 = 160;
/// A hover highlight fading in or out.
pub const hover_ms: u32 = 120;
/// A slider knob and fill gliding to a new value.
pub const slider_ms: u32 = 100;
/// A new notification card sliding and fading in.
pub const notification_in_ms: u32 = 200;
/// The on-screen display fading in.
pub const osd_in_ms: u32 = 150;
/// The launcher fading in.
pub const launcher_in_ms: u32 = 150;
/// The power menu fading in.
pub const power_in_ms: u32 = 150;
/// The lock screen fading in.
pub const lock_in_ms: u32 = 250;
/// The overview fading in.
pub const overview_in_ms: u32 = 150;
/// The control centre sliding in from its screen edge.
pub const controls_in_ms: u32 = 180;
/// The dock sliding off its edge or back.
pub const dock_slide_ms: u32 = 200;
/// The wallpaper crossfading to a new picture.
pub const wallpaper_fade_ms: u32 = 400;
