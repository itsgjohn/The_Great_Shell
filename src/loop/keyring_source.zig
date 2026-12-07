// SPDX-License-Identifier: GPL-3.0-or-later
//! Hooks the keyring prompter into the loop: one slot for its session bus,
//! open only while `[keyring] enabled` is true. The prompt card is drawn by
//! `prompt_feature.zig`; in debug builds the `RYOKU_TEST_KEYRING_ANSWER` variable makes the
//! source answer every prompt with its value, so checks can drive the
//! protocol without a surface.

const std = @import("std");
const builtin = @import("builtin");
const posix = std.posix;
const schema = @import("../config/schema.zig");
const BarSet = @import("../bar/bar_set.zig").BarSet;
const Prompter = @import("../keyring/prompter.zig").Prompter;
const poll_slot = @import("poll_slot.zig");

const log = std.log.scoped(.keyring);

/// The variable a debug build reads its automatic answer from.
pub const test_answer_variable = "RYOKU_TEST_KEYRING_ANSWER";

/// What the source learnt from the environment at start.
pub const Environment = struct {
    /// Answer every prompt with this password; only ever set in debug
    /// builds (see `testAnswerFrom`).
    test_answer: ?[]const u8 = null,
};

/// The automatic answer for `environ`: the variable's value in a debug
/// build, always null in a release build, so a shipped shell can never
/// answer a keyring prompt by itself.
pub fn testAnswerFrom(environ: *const std.process.Environ.Map) ?[]const u8 {
    if (builtin.mode != .debug) return null;
    return environ.get(test_answer_variable);
}

/// The keyring prompter as a loop source (see `sources.zig`).
pub const KeyringSource = struct {
    /// Poll slots this source needs: the bus.
    pub const slot_count = 1;

    io: std.Io,
    allocator: std.mem.Allocator,
    environment: Environment,
    prompter: ?*Prompter = null,
    /// Set by `setPollFds` when the bus has work due without a readable fd.
    work_due: bool = false,

    /// A closed source; `sync` opens it when the config enables the keyring.
    pub fn init(io: std.Io, allocator: std.mem.Allocator, environment: Environment) KeyringSource {
        return .{ .io = io, .allocator = allocator, .environment = environment };
    }

    /// Opens or closes the prompter to match `config`. A failed start was
    /// logged by `Prompter.open`; the next reload tries again.
    pub fn sync(self: *KeyringSource, config: *const schema.Config) void {
        const wanted = config.keyring.enabled;
        if (self.prompter != null) {
            if (!wanted) self.close();
            return;
        }
        if (!wanted) return;
        self.prompter = Prompter.open(self.allocator, self.io) catch null;
        if (self.prompter != null and self.environment.test_answer != null) {
            log.warn("keyring: answering every prompt automatically ({s} is set)", .{test_answer_variable});
        }
    }

    /// Stops the prompter, if open.
    pub fn close(self: *KeyringSource) void {
        if (self.prompter) |prompter| prompter.stop();
        self.prompter = null;
    }

    /// Points the slot at the bus and returns how long `poll` may wait.
    pub fn setPollFds(self: *KeyringSource, slots: *[slot_count]posix.pollfd) i32 {
        slots[0].fd = poll_slot.unused_fd;
        self.work_due = false;
        const prompter = self.prompter orelse return poll_slot.wait_forever;
        // A failing bus is seen and handled by the next `process`.
        slots[0] = prompter.pollFd() catch return self.dueNow();
        const timeout_ms = prompter.timeoutMs() catch return self.dueNow();
        self.work_due = timeout_ms >= 0;
        return timeout_ms;
    }

    fn dueNow(self: *KeyringSource) i32 {
        self.work_due = true;
        return 0;
    }

    /// Lets the prompter handle its bus. A broken bus stops it until the
    /// next reload. Returns false: the card follows the prompter itself.
    pub fn process(self: *KeyringSource, slots: *const [slot_count]posix.pollfd) bool {
        const prompter = self.prompter orelse return false;
        if (slots[0].revents == 0 and !self.work_due) return false;
        prompter.process() catch |err| {
            log.warn("keyring: stopped: {s}", .{@errorName(err)});
            self.close();
            return false;
        };
        self.answerForTest(prompter);
        return false;
    }

    // Answers a waiting prompt with the test answer, when one is set.
    fn answerForTest(self: *KeyringSource, prompter: *Prompter) void {
        const secret = self.environment.test_answer orelse return;
        if (prompter.activePrompt() == null) return;
        prompter.answer(.{ .accepted = true, .secret = secret }) catch |err| {
            log.warn("keyring: cannot answer: {s}", .{@errorName(err)});
        };
    }

    /// Nothing to show here: the card is `prompt_feature.zig`'s.
    pub fn show(_: *const KeyringSource, _: *BarSet) void {}
};

test "a closed source asks for nothing" {
    var source = KeyringSource.init(std.testing.io, std.testing.allocator, .{});
    var slots: [KeyringSource.slot_count]posix.pollfd = @splat(poll_slot.empty);
    try std.testing.expectEqual(poll_slot.wait_forever, source.setPollFds(&slots));
    try std.testing.expectEqual(poll_slot.unused_fd, slots[0].fd);
    try std.testing.expect(!source.process(&slots));
    // Off in the config: sync opens nothing.
    source.sync(&schema.Config{});
    try std.testing.expect(source.prompter == null);
}

test "only a debug build takes the test answer" {
    var environ: std.process.Environ.Map = .init(std.testing.allocator);
    defer environ.deinit();
    try environ.put(test_answer_variable, "ryoku-test");
    const expected: ?[]const u8 = if (builtin.mode == .debug) "ryoku-test" else null;
    try std.testing.expectEqualDeep(expected, testAnswerFrom(&environ));
}
