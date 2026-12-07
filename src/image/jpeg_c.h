// SPDX-License-Identifier: GPL-3.0-or-later
// The small C shim over libjpeg (jpeg_shim.c), translated to Zig as
// `jpeg_c`. libjpeg reports errors by calling a handler that must not
// return, which Zig cannot do, so the shim catches them with setjmp and
// hands Zig plain return codes. Only src/image/jpeg.zig imports it.

#ifndef RYOKU_JPEG_C_H
#define RYOKU_JPEG_C_H

#include <stddef.h>
#include <stdint.h>

/// Reads the size of the JPEG in `bytes`. Returns 0, or -1 when the data is
/// not a JPEG libjpeg can read.
int ryoku_jpeg_read_size(const uint8_t *bytes, size_t length, uint32_t *width, uint32_t *height);

/// Decodes the JPEG in `bytes` into `rgba` (four bytes per pixel, alpha
/// 255). `capacity` must be at least width * height * 4. Returns 0, or -1 on
/// failure.
int ryoku_jpeg_decode_rgba(const uint8_t *bytes, size_t length, uint8_t *rgba, size_t capacity);

/// Compresses `rgba` (width * height pixels, alpha ignored) to a JPEG. On
/// success returns 0 and a buffer for `*out` that the caller releases with
/// `ryoku_jpeg_free`; returns -1 on failure.
int ryoku_jpeg_encode_rgba(const uint8_t *rgba, uint32_t width, uint32_t height, int quality, uint8_t **out, size_t *out_length);

/// Releases a buffer made by `ryoku_jpeg_encode_rgba`.
void ryoku_jpeg_free(uint8_t *buffer);

#endif
