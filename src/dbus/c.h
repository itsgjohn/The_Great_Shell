// SPDX-License-Identifier: GPL-3.0-or-later
// The sd-bus declarations the D-Bus wrapper needs, translated to Zig as
// `dbus_c`. Only files in src/dbus/ import it.

#include <errno.h>
#include <systemd/sd-bus.h>
#include <time.h>
