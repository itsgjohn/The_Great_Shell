// SPDX-License-Identifier: GPL-3.0-or-later
//! Hooks the polkit agent into the loop: one slot for its system bus and one
//! for the helper of the shown request, open only while `[polkit] enabled`
//! is true. The prompt card is drawn by `prompt_feature.zig`; in debug builds the
//! `RYOKU_TEST_POLKIT_ANSWER` variable makes the source answer every
//! question with its value, so checks can drive the protocol without a
//! surface.

const std = @import("std");
const builtin = @import("builtin");
const posix = std.posix;
const schema = @import("../config/schema.zig");
const BarSet = @import("../bar/bar_set.zig").BarSet;
const Agent = @import("../polkit/agent.zig").Agent;
const subject = @import("../polkit/subject.zig");
const poll_slot = @import("poll_slot.zig");

const log = std.log.scoped(.polkit);

/// The variable a debug build reads its automatic answer from.
pub const test_answer_variable = "RYOKU_TEST_POLKIT_ANSWER";
/// The variable the session manager puts our login session id in.
pub const session_id_variable = "XDG_SESSION_ID";

/// What the source learnt from the environment at start.
pub const Environment = struct {
    /// Our login session; null means ask logind.
    session_id: ?[]const u8 = null,
    locale: []const u8 = subject.default_locale,
    /// Answer every question with this password; only ever set in debug
    /// builds (see `environmentFrom`).
    test_answer: ?[]const u8 = null,
};

/// Reads the environment. The test answer is taken only in a debug build,
/// so a shipped shell can never answer a polkit request by itself.
pub fn environmentFrom(environ: *const std.process.Environ.Map) Environment {
    var locale_values: [subject.locale_variables.len]?[]const u8 = undefined;
    for (subject.locale_variables, 0..) |name, index| locale_values[index] = environ.get(name);
    return .{
        .session_id = environ.get(session_id_variable),
        .locale = subject.chooseLocale(&locale_values),
        .test_answer = if (builtin.mode == .debug) environ.get(test_answer_variable) else null,
    };
}

/// The polkit agent as a loop source (see `sources.zig`).
pub const PolkitSource = struct {
    /// Poll slots this source needs: the bus and the helper.
    pub const slot_count = 2;
    const bus_slot = 0;
    const helper_slot = 1;

    allocator: std.mem.Allocator,
    environment: Environment,
    agent: ?*Agent = null,
    /// The `[polkit]` section the agent was opened with.
    opened_with: schema.Polkit = .{},
    /// Set by `setPollFds` when the bus has work due without a readable fd.
    work_due: bool = false,

    /// A closed source; `sync` opens it when the config enables polkit.
    pub fn init(allocator: std.mem.Allocator, environment: Environment) PolkitSource {
        return .{ .allocator = allocator, .environment = environment };
    }

    /// Opens or closes the agent to match `config`; a changed helper
    /// location opens it again. A failed start was logged by `Agent.open`;
    /// the next reload tries again.
    pub fn sync(self: *PolkitSource, config: *const schema.Config) void {
        const wanted = config.polkit;
        if (self.agent != null) {
            if (wanted.enabled and std.meta.eql(wanted, self.opened_with)) return;
            self.close();
        }
        if (!wanted.enabled) return;
        self.opened_with = wanted;
        self.agent = Agent.open(self.allocator, .{
            .config = wanted,
            .session_id = self.environment.session_id,
            .locale = self.environment.locale,
        }) catch null;
        if (self.agent != null and self.environment.test_answer != null) {
            log.warn("polkit: answering every request automatically ({s} is set)", .{test_answer_variable});
        }
    }

    /// Stops the agent, if open.
    pub fn close(self: *PolkitSource) void {
        if (self.agent) |agent| agent.stop();
        self.agent = null;
    }

    /// Points the slots at the bus and the helper and returns how long
    /// `poll` may wait.
    pub fn setPollFds(self: *PolkitSource, slots: *[slot_count]posix.pollfd) i32 {
        slots[bus_slot].fd = poll_slot.unused_fd;
        slots[helper_slot] = poll_slot.empty;
        self.work_due = false;
        const agent = self.agent orelse return poll_slot.wait_forever;
        if (agent.helperFd()) |fd| slots[helper_slot].fd = fd;
        // A failing bus is seen and handled by the next `process`.
        slots[bus_slot] = agent.busPollFd() catch return self.dueNow();
        const timeout_ms = agent.timeoutMs() catch return self.dueNow();
        self.work_due = timeout_ms >= 0;
        return timeout_ms;
    }

    fn dueNow(self: *PolkitSource) i32 {
        self.work_due = true;
        return 0;
    }

    /// Lets the agent handle its bus and helper. A broken bus or a refused
    /// registration stops it until the next reload. Returns false: the card
    /// follows the agent itself.
    pub fn process(self: *PolkitSource, slots: *const [slot_count]posix.pollfd) bool {
        const agent = self.agent orelse return false;
        if (slots[helper_slot].revents != 0) agent.processHelper();
        if (slots[bus_slot].revents != 0 or self.work_due) {
            agent.processBus() catch |err| {
                log.warn("polkit: stopped: {s}", .{@errorName(err)});
                self.close();
                return false;
            };
        }
        if (agent.registration == .refused) {
            self.close();
            return false;
        }
        agent.changed = false;
        self.answerForTest(agent);
        return false;
    }

    // Answers a waiting question with the test answer, when one is set.
    fn answerForTest(self: *PolkitSource, agent: *Agent) void {
        const secret = self.environment.test_answer orelse return;
        const prompt = agent.activePrompt() orelse return;
        if (!prompt.awaiting_answer) return;
        agent.answer(secret) catch |err| {
            log.warn("polkit: cannot answer: {s}", .{@errorName(err)});
        };
    }

    /// Nothing to show here: the card is `prompt_feature.zig`'s.
    pub fn show(_: *const PolkitSource, _: *BarSet) void {}
};

test "a closed source asks for nothing" {
    var source = PolkitSource.init(std.testing.allocator, .{});
    var slots: [PolkitSource.slot_count]posix.pollfd = @splat(poll_slot.empty);
    try std.testing.expectEqual(poll_slot.wait_forever, source.setPollFds(&slots));
    for (slots) |slot| try std.testing.expectEqual(poll_slot.unused_fd, slot.fd);
    try std.testing.expect(!source.process(&slots));
    // Off in the config: sync opens nothing.
    source.sync(&schema.Config{});
    try std.testing.expect(source.agent == null);
}

test "the environment gives the session, the locale and (debug only) the answer" {
    var environ: std.process.Environ.Map = .init(std.testing.allocator);
    defer environ.deinit();
    try environ.put(session_id_variable, "7");
    try environ.put("LANG", "de_DE.UTF-8");
    try environ.put(test_answer_variable, "ryoku-test");
    const environment = environmentFrom(&environ);
    try std.testing.expectEqualStrings("7", environment.session_id.?);
    try std.testing.expectEqualStrings("de_DE.UTF-8", environment.locale);
    const expected: ?[]const u8 = if (builtin.mode == .debug) "ryoku-test" else null;
    try std.testing.expectEqualDeep(expected, environment.test_answer);
}
