// SPDX-License-Identifier: GPL-3.0-or-later
//! The image encoders that `tools/make_test_image.zig` may use, as the module
//! `shell_images`. A module can only import files below its root, so the tool
//! reaches the JPEG and WebP wrappers through this file.

/// PNG decoding, for `tools/png_probe.zig`.
pub const png = @import("image/png.zig");
/// JPEG encoding (and decoding).
pub const jpeg = @import("image/jpeg.zig");
/// Lossless WebP encoding (and decoding).
pub const webp = @import("image/webp.zig");
