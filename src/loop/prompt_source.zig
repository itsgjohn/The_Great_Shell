// SPDX-License-Identifier: GPL-3.0-or-later
//! The prompt card and the two things that ask for a password, which it
//! owns: the polkit agent and the keyring prompter. It polls their buses;
//! after they did their work, `follow` looks at what they wait for and
//! shows the card for it (polkit first). Keys and clicks on the card are
//! turned into answers (`handleKey`, `handlePress`) that go back to the
//! backend that asked. The typed password lives only in the card's state
//! and is wiped as soon as it is sent. Nothing here logs a password.

const std = @import("std");
const posix = std.posix;
const schema = @import("../config/schema.zig");
const BarSet = @import("../bar/bar_set.zig").BarSet;
const BoundedText = @import("../notifications/bounded_text.zig").BoundedText;
const KeyEvent = @import("../wayland/keyboard.zig").KeyEvent;
const prompt_state = @import("../prompt/prompt_state.zig");
const prompt_layout = @import("../prompt/prompt_layout.zig");
const prompt_painter = @import("../prompt/prompt_painter.zig");
const prompt_props = @import("../keyring/prompt_props.zig");
const polkit_agent = @import("../polkit/agent.zig");
const keyring_prompter = @import("../keyring/prompter.zig");
const poll_slot = @import("poll_slot.zig");
const polkit_source = @import("polkit_source.zig");
const PolkitSource = polkit_source.PolkitSource;
const keyring_source = @import("keyring_source.zig");
const KeyringSource = keyring_source.KeyringSource;

const log = std.log.scoped(.prompt);

const text_capacity = 256;
const Text = BoundedText(text_capacity);
const polkit_title = "Authentication required";
const keyring_title = "Password required";
const user_line_format = "Password for {s}";

/// Who the card is for.
const Owner = enum { none, polkit, keyring };

/// The words on the card.
const Texts = struct {
    title: Text = .{},
    message: Text = .{},
    detail: Text = .{},
    error_text: Text = .{},
    choice_label: Text = .{},
    ok_label: Text = .{},
    cancel_label: Text = .{},

    fn same(self: *const Texts, other: *const Texts) bool {
        inline for (@typeInfo(Texts).@"struct".field_names) |name| {
            if (!@field(self, name).eql(&@field(other, name))) return false;
        }
        return true;
    }
};

/// The prompt card and its backends as a loop source (see `sources.zig`).
pub const PromptSource = struct {
    /// Poll slots this source needs: the polkit agent's, then the keyring's.
    pub const slot_count = PolkitSource.slot_count + KeyringSource.slot_count;

    polkit: PolkitSource,
    keyring: KeyringSource,
    owner: Owner = .none,
    /// The backend's serial of the prompt shown, to tell a new prompt from
    /// the same one changing.
    serial: u32 = 0,
    state: prompt_state.State = .{},
    texts: Texts = .{},

    /// Both backends closed; `sync` opens the ones the config enables.
    pub fn init(io: std.Io, allocator: std.mem.Allocator, polkit: polkit_source.Environment, keyring: keyring_source.Environment) PromptSource {
        return .{
            .polkit = PolkitSource.init(allocator, polkit),
            .keyring = KeyringSource.init(io, allocator, keyring),
        };
    }

    /// Opens or closes the backends to match `config`; the card follows,
    /// so a closed backend takes its prompt away.
    pub fn sync(self: *PromptSource, config: *const schema.Config) void {
        self.polkit.sync(config);
        self.keyring.sync(config);
        _ = self.follow();
    }

    /// Stops both backends, forgets the prompt and wipes what was typed.
    pub fn close(self: *PromptSource) void {
        self.polkit.close();
        self.keyring.close();
        self.forget();
    }

    fn forget(self: *PromptSource) void {
        self.owner = .none;
        self.state.wipe();
    }

    /// Fills the backends' slots and returns the shorter of their timeouts.
    pub fn setPollFds(self: *PromptSource, slots: *[slot_count]posix.pollfd) i32 {
        const polkit_timeout = self.polkit.setPollFds(slots[0..PolkitSource.slot_count]);
        const keyring_timeout = self.keyring.setPollFds(slots[PolkitSource.slot_count..]);
        return poll_slot.shorterTimeout(polkit_timeout, keyring_timeout);
    }

    /// Lets the backends handle their buses, then follows what they wait
    /// for. True when the card must be shown again.
    pub fn process(self: *PromptSource, slots: *const [slot_count]posix.pollfd) bool {
        _ = self.polkit.process(slots[0..PolkitSource.slot_count]);
        _ = self.keyring.process(slots[PolkitSource.slot_count..]);
        return self.follow();
    }

    /// Hands the panel what the card shows (nothing while no one asks).
    pub fn show(self: *const PromptSource, bars: *BarSet) void {
        bars.showOverlay(.prompt, self.view());
    }

    /// What the card shows, or null while no one asks. Borrows from `self`.
    pub fn view(self: *const PromptSource) ?prompt_painter.View {
        if (self.owner == .none) return null;
        return .{
            .title = self.texts.title.slice(),
            .message = self.texts.message.slice(),
            .detail = self.texts.detail.slice(),
            .error_text = self.texts.error_text.slice(),
            .kind = self.state.kind,
            .dot_counts = .{ self.state.fields[0].characterCount(), self.state.fields[1].characterCount() },
            .focus = self.state.focus,
            .choice_label = self.texts.choice_label.slice(),
            .choice_on = self.state.choice,
            .ok_label = self.texts.ok_label.slice(),
            .cancel_label = self.texts.cancel_label.slice(),
        };
    }

    // Looks at what the backends wait for and updates the card to match.
    // True when the card must be shown again.
    fn follow(self: *PromptSource) bool {
        if (self.polkit.agent) |agent| {
            if (agent.activePrompt()) |prompt| return self.adoptPolkit(prompt);
        }
        if (self.keyring.prompter) |prompter| {
            if (prompter.activePrompt()) |prompt| return self.adoptKeyring(prompt);
        }
        if (self.owner == .none) return false;
        self.forget();
        return true;
    }

    fn adoptPolkit(self: *PromptSource, prompt: polkit_agent.ActivePrompt) bool {
        var texts = Texts{};
        texts.title = Text.of(polkit_title);
        texts.message = Text.of(prompt.message);
        var line: [text_capacity]u8 = undefined;
        const user_line = std.fmt.bufPrint(&line, user_line_format, .{prompt.user}) catch "";
        texts.detail = Text.of(user_line);
        texts.error_text = Text.of(prompt.error_text);
        return self.adopt(.polkit, prompt.serial, .password, false, texts);
    }

    fn adoptKeyring(self: *PromptSource, prompt: keyring_prompter.ActivePrompt) bool {
        const props = prompt.props;
        var texts = Texts{};
        texts.title = Text.of(if (props.title.len > 0) props.title.slice() else keyring_title);
        texts.message = Text.of(props.message.slice());
        texts.detail = Text.of(props.description.slice());
        texts.error_text = Text.of(props.warning.slice());
        texts.choice_label = Text.of(props.choice_label.slice());
        texts.ok_label = Text.of(props.continue_label.slice());
        texts.cancel_label = Text.of(props.cancel_label.slice());
        const kind: prompt_state.Kind = switch (prompt.prompt_type) {
            .confirm => .yes_no,
            .password => if (props.password_new) .new_password else .password,
        };
        return self.adopt(.keyring, prompt.serial, kind, props.choice_chosen, texts);
    }

    // Shows `texts` for a prompt of `owner`. A different prompt starts with
    // empty fields. True when anything shown changed.
    fn adopt(self: *PromptSource, owner: Owner, serial: u32, kind: prompt_state.Kind, choice: bool, texts: Texts) bool {
        const is_new = self.owner != owner or self.serial != serial;
        const changed = is_new or !self.texts.same(&texts);
        self.owner = owner;
        self.serial = serial;
        self.texts = texts;
        if (is_new) self.state.begin(kind, choice);
        return changed;
    }

    /// Handles one pressed or repeated key. True when the card must be shown again.
    pub fn handleKey(self: *PromptSource, key: KeyEvent.Key) bool {
        if (key.state == .repeated and isDecisionKey(key.symbol)) return false;
        const input = prompt_state.KeyInput{
            .symbol = key.symbol,
            .text = key.text.slice(),
            .ctrl = key.modifiers.ctrl,
            .alt = key.modifiers.alt,
            .caps_lock = key.modifiers.caps_lock,
        };
        return self.carryOut(self.state.handleKey(input));
    }

    /// Handles a click on the card. True when the card must be shown again.
    pub fn handlePress(self: *PromptSource, hit: prompt_layout.Hit) bool {
        return self.carryOut(self.state.handleHit(hit));
    }

    /// The compositor closed the card's surface: that cancels the prompt.
    pub fn surfaceGone(self: *PromptSource) bool {
        return self.carryOut(.cancel);
    }

    // Sends the answer or the cancel to the backend that asked, then looks
    // at what it waits for next.
    fn carryOut(self: *PromptSource, effect: prompt_state.Effect) bool {
        if (self.owner == .none) return false;
        switch (effect) {
            .none => return false,
            .redraw => return true,
            .submit => if (!self.submit()) return false,
            .cancel => self.cancel(),
        }
        _ = self.follow();
        return true;
    }

    // False when the answer cannot be sent yet, so what was typed stays.
    fn submit(self: *PromptSource) bool {
        switch (self.owner) {
            .none => return false,
            .polkit => {
                const agent = self.polkit.agent orelse return false;
                const prompt = agent.activePrompt() orelse return false;
                if (!prompt.awaiting_answer) return false;
                agent.answer(self.state.secret()) catch |err| log.warn("prompt: cannot answer polkit: {s}", .{@errorName(err)});
            },
            .keyring => {
                const prompter = self.keyring.prompter orelse return false;
                prompter.answer(.{ .accepted = true, .secret = self.state.secret(), .choice = self.state.choice }) catch |err| {
                    log.warn("prompt: cannot answer the keyring: {s}", .{@errorName(err)});
                };
            },
        }
        self.state.wipe();
        return true;
    }

    fn cancel(self: *PromptSource) void {
        self.state.wipe();
        switch (self.owner) {
            .none => {},
            .polkit => if (self.polkit.agent) |agent| agent.cancel(),
            .keyring => if (self.keyring.prompter) |prompter| {
                prompter.answer(.{ .accepted = false }) catch |err| {
                    log.warn("prompt: cannot cancel the keyring prompt: {s}", .{@errorName(err)});
                };
            },
        }
    }
};

fn isDecisionKey(symbol: u32) bool {
    return symbol == prompt_state.symbols.return_key or symbol == prompt_state.symbols.keypad_enter or symbol == prompt_state.symbols.escape;
}

test "with no backend open nothing is shown and keys do nothing" {
    var source = PromptSource.init(std.testing.io, std.testing.allocator, .{}, .{});
    defer source.close();
    try std.testing.expect(!source.follow());
    try std.testing.expect(source.view() == null);
    const key = KeyEvent.Key{ .symbol = 'a', .text = .{}, .modifiers = .{}, .state = .pressed };
    try std.testing.expect(!source.handleKey(key));
    try std.testing.expect(!source.handlePress(.cancel));
}

test "the card goes away when its backend has nothing to ask" {
    var source = PromptSource.init(std.testing.io, std.testing.allocator, .{}, .{});
    defer source.close();
    _ = source.adopt(.keyring, 1, .password, false, .{});
    try std.testing.expect(source.view() != null);
    try std.testing.expect(source.follow());
    try std.testing.expect(source.view() == null);
}

test "a new serial starts with empty fields, the same one keeps them" {
    var source = PromptSource.init(std.testing.io, std.testing.allocator, .{}, .{});
    _ = source.adopt(.polkit, 1, .password, false, .{});
    _ = source.state.handleKey(.{ .symbol = 'a', .text = "a" });
    try std.testing.expect(!source.adopt(.polkit, 1, .password, false, .{}));
    try std.testing.expectEqualStrings("a", source.state.secret());
    try std.testing.expect(source.adopt(.polkit, 2, .password, false, .{}));
    try std.testing.expectEqual(@as(usize, 0), source.state.secret().len);
}

test "a closed card cancels: what was typed is wiped and the card is gone" {
    var source = PromptSource.init(std.testing.io, std.testing.allocator, .{}, .{});
    defer source.close();
    _ = source.adopt(.keyring, 1, .password, false, .{});
    _ = source.state.handleKey(.{ .symbol = 'a', .text = "a" });
    try std.testing.expect(source.surfaceGone());
    try std.testing.expectEqual(@as(usize, 0), source.state.secret().len);
    try std.testing.expect(source.view() == null);
}
