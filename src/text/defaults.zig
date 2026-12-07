// SPDX-License-Identifier: GPL-3.0-or-later
//! The font families the shell asks for until the config (task 10) can choose.

/// Family of the shell's interface text, as in the reference shell. Where it is
/// not installed, fontconfig picks a stand-in.
pub const ui_font_family = "Space Grotesk";
