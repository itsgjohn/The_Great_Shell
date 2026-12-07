// SPDX-License-Identifier: GPL-3.0-or-later
//! Build helper: generates the client code for one Wayland protocol XML.

const std = @import("std");

// Generates the client code for one protocol XML, compiles it into `module`
// and returns the generated header. Generating at build time keeps the output
// matched to the installed libwayland and out of the source tree.
/// Runs `wayland-scanner` on `xml`, compiles the code into `module`, returns the header.
pub fn addWaylandProtocol(
    b: *std.Build,
    module: *std.Build.Module,
    xml: std.Build.LazyPath,
    name: []const u8,
) std.Build.LazyPath {
    const header_run = b.addSystemCommand(&.{ "wayland-scanner", "client-header" });
    header_run.addFileArg(xml);
    const header = header_run.addOutputFileArg(b.fmt("{s}-client-protocol.h", .{name}));

    const code_run = b.addSystemCommand(&.{ "wayland-scanner", "private-code" });
    code_run.addFileArg(xml);
    const code = code_run.addOutputFileArg(b.fmt("{s}-protocol.c", .{name}));
    module.addCSourceFile(.{ .file = code });

    return header;
}
