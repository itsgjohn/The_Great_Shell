// SPDX-License-Identifier: GPL-3.0-or-later
//! Easing curves: how an animation's progress over time turns into progress
//! of the value. Each curve is a CSS-style cubic Bézier from (0, 0) to
//! (1, 1) with two control points, the same numbers the reference shell's
//! `Appearance.animationCurves` uses (Material 3 motion).

const std = @import("std");

/// A cubic Bézier through (0, 0), (x1, y1), (x2, y2) and (1, 1).
pub const Curve = struct {
    x1: f32,
    y1: f32,
    x2: f32,
    y2: f32,

    /// The eased value for `time`, both from 0 to 1. Times outside that
    /// range are clamped, so a late frame lands exactly on the end.
    pub fn at(self: Curve, time: f32) f32 {
        if (time <= 0) return 0;
        if (time >= 1) return 1;
        const parameter = self.parameterForX(time);
        return bezier(self.y1, self.y2, parameter);
    }

    // The curve is given as x(t) and y(t); find the t whose x is `x` by
    // halving the interval, which always converges because x(t) only grows.
    fn parameterForX(self: Curve, x: f32) f32 {
        var low: f32 = 0;
        var high: f32 = 1;
        var step: u32 = 0;
        while (step < bisection_steps) : (step += 1) {
            const middle = (low + high) / 2;
            if (bezier(self.x1, self.x2, middle) < x) {
                low = middle;
            } else {
                high = middle;
            }
        }
        return (low + high) / 2;
    }
};

/// Halvings in `parameterForX`; 2^-20 is far below one pixel or colour step.
const bisection_steps = 20;

// One coordinate of the Bézier at `t`; the end points are 0 and 1.
fn bezier(first: f32, second: f32, t: f32) f32 {
    const rest = 1 - t;
    return 3 * rest * rest * t * first + 3 * rest * t * t * second + t * t * t;
}

/// Constant speed, for things that should not ease.
pub const linear: Curve = .{ .x1 = 0, .y1 = 0, .x2 = 1, .y2 = 1 };
/// Material "standard": for things that move within the screen.
pub const standard: Curve = .{ .x1 = 0.2, .y1 = 0, .x2 = 0, .y2 = 1 };
/// Material "standard accelerate": for things that leave the screen.
pub const standard_accel: Curve = .{ .x1 = 0.3, .y1 = 0, .x2 = 1, .y2 = 1 };
/// Material "emphasized decelerate": a lively entrance.
pub const emphasized_decel: Curve = .{ .x1 = 0.05, .y1 = 0.7, .x2 = 0.1, .y2 = 1 };
/// Material "emphasized accelerate": a quick exit.
pub const emphasized_accel: Curve = .{ .x1 = 0.3, .y1 = 0, .x2 = 0.8, .y2 = 0.15 };

const testing = std.testing;
const tolerance = 0.001;

test "every curve starts at 0 and ends at 1" {
    for ([_]Curve{ linear, standard, standard_accel, emphasized_decel, emphasized_accel }) |curve| {
        try testing.expectEqual(@as(f32, 0), curve.at(0));
        try testing.expectEqual(@as(f32, 1), curve.at(1));
        try testing.expectEqual(@as(f32, 1), curve.at(1.5));
        try testing.expectEqual(@as(f32, 0), curve.at(-0.5));
    }
}

test "the linear curve returns its input" {
    try testing.expectApproxEqAbs(@as(f32, 0.25), linear.at(0.25), tolerance);
    try testing.expectApproxEqAbs(@as(f32, 0.7), linear.at(0.7), tolerance);
}

test "a decelerating curve is ahead at half time, an accelerating one behind" {
    try testing.expect(standard.at(0.5) > 0.5);
    try testing.expect(emphasized_decel.at(0.5) > 0.5);
    try testing.expect(standard_accel.at(0.5) < 0.5);
    try testing.expect(emphasized_accel.at(0.5) < 0.5);
}

test "curves never go backwards" {
    var previous: f32 = 0;
    var step: u32 = 1;
    const steps = 100;
    while (step <= steps) : (step += 1) {
        const value = standard.at(@as(f32, @floatFromInt(step)) / steps);
        try testing.expect(value >= previous);
        previous = value;
    }
}
