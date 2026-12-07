// SPDX-License-Identifier: GPL-3.0-or-later
//! The D-Bus wrapper as one import, for test tools built outside the shell
//! (`tools/fake_tray_item.zig`). The shell itself imports the files directly.

pub const Bus = @import("bus.zig").Bus;
pub const Message = @import("message.zig").Message;
pub const Interface = @import("interface.zig").Interface;
pub const ExportedObject = @import("object.zig").ExportedObject;
pub const callbacks = @import("callbacks.zig");
