// SPDX-License-Identifier: GPL-3.0-or-later
//! What one keyring prompt shows: its type and the gcr prompt properties
//! (`title`, `message`, `warning`, the choice checkbox, button labels...).
//! gnome-keyring sends only the properties that changed since the last
//! `PerformPrompt`, so a prompt's properties are merged, not replaced.

const std = @import("std");
const Message = @import("../dbus/message.zig").Message;
const BoundedText = @import("../notifications/bounded_text.zig").BoundedText;

/// Room for a label (title, button text, checkbox text).
const label_capacity = 128;
/// Room for a paragraph (message, description, warning).
const paragraph_capacity = 1024;

pub const Label = BoundedText(label_capacity);
pub const Paragraph = BoundedText(paragraph_capacity);

/// The prompt kinds gcr asks for: a password (with an optional confirm
/// field for a new one), or a plain yes/no question.
pub const PromptType = enum {
    password,
    confirm,

    /// The type named `text` on the bus, or null for one we do not know.
    pub fn fromName(text: []const u8) ?PromptType {
        return std.meta.stringToEnum(PromptType, text);
    }
};

/// The properties a prompt shows. Text the sender controls is cut to the
/// named capacities.
pub const Props = struct {
    title: Label = .{},
    message: Paragraph = .{},
    description: Paragraph = .{},
    /// An error line, such as "The password was wrong".
    warning: Paragraph = .{},
    /// Text of an optional checkbox; empty means no checkbox.
    choice_label: Label = .{},
    choice_chosen: bool = false,
    /// A new password is being set, so the prompt also asks to confirm it.
    password_new: bool = false,
    continue_label: Label = .{},
    cancel_label: Label = .{},

    /// True when the prompt shows a checkbox, whose state goes back with
    /// the answer.
    pub fn hasChoice(self: *const Props) bool {
        return self.choice_label.len > 0;
    }

    /// Merges the `a{sv}` the reader is positioned on into these props.
    /// Unknown keys, and values of an unexpected type, are skipped.
    pub fn merge(self: *Props, message: Message) !void {
        if (!try message.enterContainer(.array, "{sv}")) return error.InvalidArgs;
        while (try message.enterContainer(.dict_entry, "sv")) {
            const key = try message.readString();
            try self.mergeValue(message, key);
            try message.exitContainer();
        }
        try message.exitContainer();
    }

    fn mergeValue(self: *Props, message: Message, key: []const u8) !void {
        if (!try message.enterContainer(.variant, null)) return;
        const next = (try message.peekType()) orelse return message.exitContainer();
        switch (next.type_char) {
            's' => self.setText(key, try message.readString()),
            'b' => self.setFlag(key, try message.readBool()),
            else => {},
        }
        try message.exitContainer();
    }

    /// Sets the text property called `key`; other keys are ignored.
    pub fn setText(self: *Props, key: []const u8, text: []const u8) void {
        if (std.mem.eql(u8, key, "title")) self.title = .of(text);
        if (std.mem.eql(u8, key, "message")) self.message = .of(text);
        if (std.mem.eql(u8, key, "description")) self.description = .of(text);
        if (std.mem.eql(u8, key, "warning")) self.warning = .of(text);
        if (std.mem.eql(u8, key, "choice-label")) self.choice_label = .of(text);
        if (std.mem.eql(u8, key, "continue-label")) self.continue_label = .of(text);
        if (std.mem.eql(u8, key, "cancel-label")) self.cancel_label = .of(text);
    }

    /// Sets the flag property called `key`; other keys are ignored.
    pub fn setFlag(self: *Props, key: []const u8, value: bool) void {
        if (std.mem.eql(u8, key, "choice-chosen")) self.choice_chosen = value;
        if (std.mem.eql(u8, key, "password-new")) self.password_new = value;
    }
};

test "prompt types are read by name" {
    try std.testing.expectEqual(PromptType.password, PromptType.fromName("password").?);
    try std.testing.expectEqual(PromptType.confirm, PromptType.fromName("confirm").?);
    try std.testing.expect(PromptType.fromName("other") == null);
}

test "properties merge: later values replace, others stay" {
    var props = Props{};
    props.setText("title", "Unlock keyring");
    props.setText("message", "Enter the password");
    props.setFlag("password-new", true);
    props.setText("warning", "Wrong password");
    props.setText("caller-window", "x11:1");
    try std.testing.expectEqualStrings("Unlock keyring", props.title.slice());
    try std.testing.expectEqualStrings("Wrong password", props.warning.slice());
    try std.testing.expect(props.password_new);
    try std.testing.expect(!props.hasChoice());
    props.setText("choice-label", "Unlock automatically");
    props.setFlag("choice-chosen", true);
    try std.testing.expect(props.hasChoice());
    try std.testing.expect(props.choice_chosen);
    try std.testing.expectEqualStrings("Enter the password", props.message.slice());
}
