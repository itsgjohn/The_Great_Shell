// SPDX-License-Identifier: GPL-3.0-or-later
//! Keyboard and pointer input of the overlays, for the overlay set. Only
//! one keyboard is open at a time, so the keys come from whichever keyboard
//! overlay holds it, and the one key-repeat timer follows that overlay. The
//! pointer goes to the overlay that owns the surface under it. Each overlay
//! answers in its own feature's terms; this file wraps the answer in a
//! union named after the overlay, so the loop routes it with one switch.
//! The helpers are generic over the set so tests can use stand-in overlays.

const std = @import("std");
const keyboard_module = @import("../wayland/keyboard.zig");
const KeyEvent = keyboard_module.KeyEvent;
const pointer_gesture = @import("pointer_gesture.zig");
const overlayNames = @import("overlay_set.zig").overlayNames;
const IconSet = @import("../draw/icon_set.zig").IconSet;
const Screen = @import("overlay_screen.zig").Screen;
const PointerState = @import("../bar/pointer_router.zig").PointerState;
const SurfaceId = @import("../wayland/pointer.zig").SurfaceId;
const settings_window = @import("../settings/settings_window.zig");
const LauncherInput = @import("../launcher/launcher.zig").PointerInput;
const ClipboardInput = @import("../clipboard/picker.zig").PointerInput;
const PowerInput = @import("../power/power_menu.zig").PointerInput;
const PromptHit = @import("../prompt/prompt_layout.zig").Hit;
const OverviewInput = @import("../overview/overview_model.zig").PointerInput;
const ControlsInput = @import("../controls/control_centre.zig").PointerInput;
const DockInput = @import("../dock/dock_input.zig").PointerInput;
const SettingsPointer = @import("../settings/settings_panel.zig").PointerInput;
const NotificationClick = @import("../notifications/popup_view.zig").Click;
const ScreenshotPointer = @import("../screenshot/screenshot_overlay.zig").PointerInput;

/// A key with what its overlay's logic needs alongside it.
pub fn WithContext(comptime Context: type) type {
    return struct { key: KeyEvent.Key, context: Context };
}

/// One pressed or repeated key, named after the keyboard overlay that has
/// the keyboard. Each field is a keyboard overlay of the set.
pub const OverlayKey = union(enum) {
    launcher: KeyEvent.Key,
    clipboard: KeyEvent.Key,
    power: KeyEvent.Key,
    overview: KeyEvent.Key,
    lock: KeyEvent.Key,
    prompt: KeyEvent.Key,
    /// With the panel's height, once known.
    controls: WithContext(?u32),
    screenshot: KeyEvent.Key,
    /// With the window's scrolled heights.
    settings: WithContext(settings_window.Heights),
};

/// The overlay field of the lock screen, which locking never closes.
const lock_field = "lock";

/// The keyboard overlays, as named in `OverlayKey`.
pub const KeyOverlay = std.meta.Tag(OverlayKey);

/// The keyboard overlays whose keys asked for a new show.
pub const ChangedByKeys = std.EnumSet(KeyOverlay);

/// What the pointer did on an overlay, in that overlay's terms. Each field
/// is an overlay of the set that takes the pointer.
pub const OverlayInput = union(enum) {
    /// A click on a notification popup.
    notifications: NotificationClick,
    launcher: LauncherInput,
    clipboard: ClipboardInput,
    power: PowerInput,
    overview: OverviewInput,
    /// A click on the password prompt.
    prompt: PromptHit,
    controls: ControlsInput,
    dock: DockInput,
    screenshot: ScreenshotPointer,
    settings: SettingsPointer,
};

/// Hands `shown` to `overlay`. When the pointer was on one of its surfaces
/// and that surface is gone now, the pointer lets go: a destroyed surface
/// sends no leave event. Generic so a test can use a stand-in overlay.
pub fn showReleasing(overlay: anytype, screen: Screen, pointer: *PointerState, shown: anytype) void {
    const held = pointer.surface orelse return overlay.show(screen, shown);
    const was_ours = overlay.isSurface(held);
    overlay.show(screen, shown);
    if (was_ours and !overlay.isSurface(held)) pointer.releaseFrom(held);
}

/// A pressed or repeated key and the overlay of `Set` it is for.
pub fn FocusedKey(comptime Set: type) type {
    return struct { overlay: std.meta.FieldEnum(Set), key: KeyEvent.Key };
}

// The names of the overlays of `Set` that take the keyboard.
fn keyboardNames(comptime Set: type) []const []const u8 {
    comptime {
        var names: []const []const u8 = &.{};
        for (overlayNames(Set)) |name| {
            if (@FieldType(Set, name).takes_keyboard) names = names ++ .{name};
        }
        return names;
    }
}

/// The keyboard overlay that has the keyboard open now, or null.
pub fn keyboardHolder(set: anytype) ?std.meta.FieldEnum(@TypeOf(set.*)) {
    const Set = @TypeOf(set.*);
    inline for (comptime keyboardNames(Set)) |name| {
        if (@field(set, name).keyboardInUse() != null) return @field(std.meta.FieldEnum(Set), name);
    }
    return null;
}

/// The keyboard overlays that have the keyboard open now, except the lock
/// screen: the session lock may only end by unlocking, never by closing.
pub fn openKeyboardOverlays(set: anytype) LostSurfaces(@TypeOf(set.*)) {
    const Set = @TypeOf(set.*);
    var open: LostSurfaces(Set) = .empty;
    inline for (comptime keyboardNames(Set)) |name| {
        if (comptime !std.mem.eql(u8, name, lock_field)) {
            if (@field(set, name).keyboardInUse() != null) open.insert(@field(std.meta.FieldEnum(Set), name));
        }
    }
    return open;
}

/// The next pressed or repeated key of the overlay holding the keyboard,
/// or null when none is queued. Focus changes and releases are dropped
/// here: no overlay acts on them.
pub fn nextFocusedKey(set: anytype) ?FocusedKey(@TypeOf(set.*)) {
    const Set = @TypeOf(set.*);
    inline for (comptime keyboardNames(Set)) |name| {
        if (@field(set, name).keyboardInUse()) |keyboard| {
            while (keyboard.nextEvent()) |event| {
                const key = pressedKey(event) orelse continue;
                return .{ .overlay = @field(std.meta.FieldEnum(Set), name), .key = key };
            }
            // Only one keyboard is open, so no other overlay has keys.
            return null;
        }
    }
    return null;
}

// The key of `event` when it was pressed or repeated.
fn pressedKey(event: KeyEvent) ?KeyEvent.Key {
    const key = switch (event) {
        .key => |key| key,
        .enter, .leave => return null,
    };
    if (key.state == .released) return null;
    return key;
}

/// Queues the due repeats of the held key into the keyboard that has it;
/// call when the repeat timer is ready.
pub fn repeatHeldKey(set: anytype) void {
    const Set = @TypeOf(set.*);
    inline for (comptime keyboardNames(Set)) |name| {
        if (@field(set, name).keyboardInUse()) |keyboard| return keyboard.handleRepeatTimer();
    }
}

/// The next key for the overlays of `set`, with the context its overlay's
/// logic needs (`keyContext`), or null when none is queued.
pub fn nextKey(set: anytype) ?OverlayKey {
    const Set = @TypeOf(set.*);
    const focused = nextFocusedKey(set) orelse return null;
    inline for (comptime keyboardNames(Set)) |name| {
        if (focused.overlay == @field(std.meta.FieldEnum(Set), name)) {
            const overlay = &@field(set, name);
            if (comptime @hasDecl(@TypeOf(overlay.*), "keyContext")) {
                return @unionInit(OverlayKey, name, .{ .key = focused.key, .context = overlay.keyContext() });
            }
            return @unionInit(OverlayKey, name, focused.key);
        }
    }
    return null;
}

/// Hands every queued key to `handler.handleOverlayKey(key) bool` and
/// returns the overlays for which it answered true (shown again once,
/// after the drain, however many keys changed them).
pub fn drainKeys(set: anytype, handler: anytype) ChangedByKeys {
    var changed: ChangedByKeys = .empty;
    while (nextKey(set)) |key| {
        if (handler.handleOverlayKey(key)) changed.insert(std.meta.activeTag(key));
    }
    return changed;
}

/// What `gesture` at `at` means to the overlay that owns the surface, or
/// null when no overlay owns it or the gesture means nothing there.
pub fn pointerInput(set: anytype, at: pointer_gesture.PointerAt, gesture: pointer_gesture.Gesture) ?OverlayInput {
    const Set = @TypeOf(set.*);
    inline for (comptime overlayNames(Set)) |name| {
        if (comptime @hasDecl(@FieldType(Set, name), "pointerInput")) {
            if (@field(set, name).pointerInput(at, gesture)) |input| return @unionInit(OverlayInput, name, input);
        }
    }
    return null;
}

/// The overlays of a set whose surface the compositor closed.
pub fn LostSurfaces(comptime Set: type) type {
    return std.EnumSet(std.meta.FieldEnum(Set));
}

/// The overlays whose surface the compositor closed since the last call;
/// their owners mark them closed too.
pub fn takeLost(set: anytype) LostSurfaces(@TypeOf(set.*)) {
    const Set = @TypeOf(set.*);
    var lost: LostSurfaces(Set) = .empty;
    inline for (comptime overlayNames(Set)) |name| {
        if (comptime @hasDecl(@FieldType(Set, name), "takeCompositorClosed")) {
            if (@field(set, name).takeCompositorClosed()) lost.insert(@field(std.meta.FieldEnum(Set), name));
        }
    }
    return lost;
}

// Stand-ins for the tests: a keyboard that only queues, and overlays that
// hold one while shown.
const FakeKeyboard = struct {
    queue: keyboard_module.EventQueue = .{},
    repeats_handled: usize = 0,

    pub fn nextEvent(self: *FakeKeyboard) ?KeyEvent {
        return self.queue.pop();
    }

    pub fn handleRepeatTimer(self: *FakeKeyboard) void {
        self.repeats_handled += 1;
    }
};

const FakeKeyboardOverlay = struct {
    pub const takes_keyboard = true;
    keyboard: FakeKeyboard = .{},
    shown: bool = false,

    pub fn keyboardInUse(self: *FakeKeyboardOverlay) ?*FakeKeyboard {
        return if (self.shown) &self.keyboard else null;
    }
};

const FakePlainOverlay = struct {
    pub const takes_keyboard = false;
};

const FakeSet = struct {
    power: FakeKeyboardOverlay = .{},
    lock: FakeKeyboardOverlay = .{},
    controls: FakeKeyboardOverlay = .{},
    settings: FakeKeyboardOverlay = .{},
    dock: FakePlainOverlay = .{},
    overlay_icons: ?IconSet = null,
};

fn fakeKey(symbol: u32, state: KeyEvent.State) KeyEvent {
    return .{ .key = .{ .symbol = symbol, .text = .{}, .modifiers = .{}, .state = state } };
}

test "keys and repeats follow the keyboard from the power menu to the lock" {
    var set: FakeSet = .{};
    try std.testing.expect(keyboardHolder(&set) == null);
    try std.testing.expect(nextFocusedKey(&set) == null);

    set.power.shown = true;
    set.power.keyboard.queue.push(fakeKey('p', .pressed));
    try std.testing.expectEqual(.power, keyboardHolder(&set).?);
    const first = nextFocusedKey(&set).?;
    try std.testing.expectEqual(.power, first.overlay);
    try std.testing.expectEqual(@as(u32, 'p'), first.key.symbol);
    repeatHeldKey(&set);
    try std.testing.expectEqual(@as(usize, 1), set.power.keyboard.repeats_handled);

    // Locking closes the power menu and the lock screen takes the keyboard.
    set.power.shown = false;
    set.lock.shown = true;
    set.lock.keyboard.queue.push(fakeKey('l', .pressed));
    try std.testing.expectEqual(.lock, keyboardHolder(&set).?);
    const second = nextFocusedKey(&set).?;
    try std.testing.expectEqual(.lock, second.overlay);
    try std.testing.expectEqual(@as(u32, 'l'), second.key.symbol);
    repeatHeldKey(&set);
    try std.testing.expectEqual(@as(usize, 1), set.lock.keyboard.repeats_handled);
    try std.testing.expectEqual(@as(usize, 1), set.power.keyboard.repeats_handled);
}

test "keys follow the keyboard from the control centre to the settings window" {
    var set: FakeSet = .{};
    set.controls.shown = true;
    set.controls.keyboard.queue.push(fakeKey('c', .pressed));
    try std.testing.expectEqual(.controls, nextFocusedKey(&set).?.overlay);

    set.controls.shown = false;
    set.settings.shown = true;
    set.settings.keyboard.queue.push(fakeKey('s', .repeated));
    const key = nextFocusedKey(&set).?;
    try std.testing.expectEqual(.settings, key.overlay);
    try std.testing.expectEqual(KeyEvent.State.repeated, key.key.state);
    try std.testing.expect(nextFocusedKey(&set) == null);
}

test "locking would close every keyboard overlay but the lock screen" {
    var set: FakeSet = .{};
    try std.testing.expectEqual(@as(usize, 0), openKeyboardOverlays(&set).count());
    set.power.shown = true;
    set.controls.shown = true;
    set.settings.shown = true;
    set.lock.shown = true;
    const open = openKeyboardOverlays(&set);
    try std.testing.expectEqual(@as(usize, 3), open.count());
    try std.testing.expect(open.contains(.power));
    try std.testing.expect(open.contains(.controls));
    try std.testing.expect(open.contains(.settings));
    try std.testing.expect(!open.contains(.lock));
    try std.testing.expect(!open.contains(.dock));
}

test "focus changes and releases never reach an overlay" {
    var set: FakeSet = .{};
    set.power.shown = true;
    const surface: keyboard_module.SurfaceId = @fromBackingInt(@intCast(3));
    set.power.keyboard.queue.push(.{ .enter = surface });
    set.power.keyboard.queue.push(fakeKey('a', .released));
    set.power.keyboard.queue.push(fakeKey('b', .pressed));
    set.power.keyboard.queue.push(.{ .leave = surface });
    try std.testing.expectEqual(@as(u32, 'b'), nextFocusedKey(&set).?.key.symbol);
    try std.testing.expect(nextFocusedKey(&set) == null);
}

test "every keyboard overlay of the set has a key variant" {
    const OverlaySet = @import("overlay_set.zig").OverlaySet;
    const names = comptime keyboardNames(OverlaySet);
    try std.testing.expectEqual(@as(usize, 9), names.len);
    inline for (names) |name| try std.testing.expect(@hasField(OverlayKey, name));
}

test "a set with nothing shown has no keys, no repeat timer and no lost surfaces" {
    const NoHandler = struct {
        fn handleOverlayKey(_: @This(), _: OverlayKey) bool {
            return true;
        }
    };
    var set: @import("overlay_set.zig").OverlaySet = .{};
    defer set.deinit();
    try std.testing.expectEqual(@as(usize, 0), set.drainKeys(NoHandler{}).count());
    try std.testing.expect(set.keyRepeatFd() == null);
    try std.testing.expectEqual(@as(usize, 0), set.takeLost().count());
    const at: pointer_gesture.PointerAt = .{ .surface = @fromBackingInt(@intCast(5)), .x = 1, .y = 1 };
    try std.testing.expect(set.pointerInput(at, .hover) == null);
}

// A stand-in overlay for the pointer tests: one surface while shown.
const FakeSurfaceOverlay = struct {
    const own_surface: SurfaceId = @fromBackingInt(@intCast(7));
    shown: bool = false,

    pub fn show(self: *FakeSurfaceOverlay, screen: Screen, view: ?bool) void {
        _ = screen;
        self.shown = view != null;
    }

    pub fn isSurface(self: *const FakeSurfaceOverlay, surface: SurfaceId) bool {
        return self.shown and surface == own_surface;
    }
};

// The fake overlays never touch Wayland or fonts, so those stay undefined.
const test_screen: Screen = .{
    .allocator = std.testing.allocator,
    .io = std.testing.io,
    .connection = undefined,
    .font = undefined,
    .library = undefined,
    .animation = .{},
};

test "a surface that disappears releases the pointer" {
    var overlay: FakeSurfaceOverlay = .{ .shown = true };
    var pointer: PointerState = .{ .surface = FakeSurfaceOverlay.own_surface };
    showReleasing(&overlay, test_screen, &pointer, @as(?bool, true));
    try std.testing.expectEqual(@as(?SurfaceId, FakeSurfaceOverlay.own_surface), pointer.surface);
    showReleasing(&overlay, test_screen, &pointer, @as(?bool, null));
    try std.testing.expectEqual(@as(?SurfaceId, null), pointer.surface);
}

test "hiding an overlay keeps the pointer on another surface" {
    const other_surface: SurfaceId = @fromBackingInt(@intCast(8));
    var overlay: FakeSurfaceOverlay = .{ .shown = true };
    var pointer: PointerState = .{ .surface = other_surface };
    showReleasing(&overlay, test_screen, &pointer, @as(?bool, null));
    try std.testing.expectEqual(@as(?SurfaceId, other_surface), pointer.surface);
}
