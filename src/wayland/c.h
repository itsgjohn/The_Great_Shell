// SPDX-License-Identifier: GPL-3.0-or-later
// The C headers that the build translates into the `wayland_c` Zig module.
// Only the Wayland wrapper in this folder should import that module.

#include <wayland-client.h>

// Generated at build time by wayland-scanner from the XML in `protocols/`.
#include "wlr-layer-shell-unstable-v1-client-protocol.h"
#include "ext-session-lock-v1-client-protocol.h"
#include "ext-data-control-v1-client-protocol.h"
#include "wlr-data-control-unstable-v1-client-protocol.h"
#include "wlr-foreign-toplevel-management-unstable-v1-client-protocol.h"
#include "idle-inhibit-unstable-v1-client-protocol.h"
#include "ext-image-capture-source-v1-client-protocol.h"
#include "ext-image-copy-capture-v1-client-protocol.h"
#include "wlr-screencopy-unstable-v1-client-protocol.h"

// Turns the compositor's keymap and key codes into key symbols and text.
#include <xkbcommon/xkbcommon.h>
