// SPDX-License-Identifier: GPL-3.0-or-later
//! Which user the agent authenticates as. polkitd lists the identities that
//! may authorise an action (`a(sa{sv})`: a kind such as `unix-user` and its
//! details, here the `uid`). The agent prefers the user running the shell
//! when listed (the common "an app wants your password" case), else the
//! first unix user (usually root for admin actions), and names it with the
//! login name that polkit's helper expects.

const std = @import("std");
const Message = @import("../dbus/message.zig").Message;
const BoundedText = @import("../notifications/bounded_text.zig").BoundedText;

/// How many unix-user identities are looked at; polkitd sends a handful.
pub const max_identities = 16;
/// Longest login name kept; Linux allows 32 bytes.
const user_name_capacity = 64;

pub const UserName = BoundedText(user_name_capacity);

/// The unix-user uids of one identity list, in the order polkitd sent them.
pub const UidList = struct {
    uids: [max_identities]u32 = undefined,
    len: usize = 0,

    /// The uids read so far.
    pub fn slice(self: *const UidList) []const u32 {
        return self.uids[0..self.len];
    }

    /// Adds `uid` unless the list is full; later ones are ignored.
    pub fn add(self: *UidList, uid: u32) void {
        if (self.len == self.uids.len) return;
        self.uids[self.len] = uid;
        self.len += 1;
    }
};

/// The uid to authenticate as: `current_uid` when listed, else the first
/// one, else null when the list holds no unix user.
pub fn chooseUid(uids: []const u32, current_uid: u32) ?u32 {
    if (uids.len == 0) return null;
    for (uids) |uid| {
        if (uid == current_uid) return uid;
    }
    return uids[0];
}

/// Reads the `a(sa{sv})` identities the reader of `message` is positioned
/// on and keeps the uids of the `unix-user` ones. Other kinds (groups,
/// net groups) are skipped.
pub fn readUnixUsers(message: Message) !UidList {
    var list = UidList{};
    if (!try message.enterContainer(.array, "(sa{sv})")) return error.InvalidArgs;
    while (try message.enterContainer(.structure, "sa{sv}")) {
        const kind = try message.readString();
        if (std.mem.eql(u8, kind, "unix-user")) {
            if (try readUid(message)) |uid| list.add(uid);
        }
        try message.exitContainer();
    }
    try message.exitContainer();
    return list;
}

// The `uid` entry of the details dict, if it holds a `u`.
fn readUid(message: Message) !?u32 {
    var found: ?u32 = null;
    if (!try message.enterContainer(.array, "{sv}")) return null;
    while (try message.enterContainer(.dict_entry, "sv")) {
        const key = try message.readString();
        if (std.mem.eql(u8, key, "uid") and try message.enterContainer(.variant, null)) {
            const next = try message.peekType();
            if (next != null and next.?.type_char == 'u') found = try message.readUint32();
            try message.exitContainer();
        }
        try message.exitContainer();
    }
    try message.exitContainer();
    return found;
}

/// The login name of `uid` from the user database, or null when unknown.
pub fn userName(uid: u32) ?UserName {
    const entry = std.c.getpwuid(uid) orelse return null;
    const name = entry.name orelse return null;
    return UserName.of(std.mem.span(name));
}

/// The uid of the user running the shell.
pub fn currentUid() u32 {
    return std.c.getuid();
}

test "the current user wins when listed, else the first" {
    try std.testing.expectEqual(@as(?u32, 1000), chooseUid(&.{ 0, 1000 }, 1000));
    try std.testing.expectEqual(@as(?u32, 0), chooseUid(&.{ 0, 1001 }, 1000));
    try std.testing.expectEqual(@as(?u32, null), chooseUid(&.{}, 1000));
}

test "the uid list keeps a bounded number of uids" {
    var list = UidList{};
    for (0..max_identities + 4) |index| list.add(@intCast(index));
    try std.testing.expectEqual(@as(usize, max_identities), list.slice().len);
    try std.testing.expectEqual(@as(u32, 0), list.slice()[0]);
}

test "the running user has a name" {
    const name = userName(currentUid()) orelse return error.SkipZigTest;
    try std.testing.expect(name.slice().len > 0);
}
