// SPDX-License-Identifier: GPL-3.0-or-later
// The C declarations PNG decoding uses, translated to Zig as `png_c`. Only
// libpng's "simplified" API is used: it needs no setjmp error handling.

#include <png.h>
