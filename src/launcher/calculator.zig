// SPDX-License-Identifier: GPL-3.0-or-later
//! The launcher's calculator: evaluates arithmetic typed in the search field
//! (`+ - * / % ^`, parentheses, decimals). Text that is not arithmetic gives
//! an error, so the launcher then shows only apps.

const std = @import("std");

/// Why a text is not shown as a calculation.
pub const CalcError = error{
    /// Not arithmetic, or arithmetic with a syntax error.
    NotArithmetic,
    DivideByZero,
    /// The result is infinite or not a number.
    NotFinite,
};

/// Deepest nesting of parentheses and unary signs; keeps recursion bounded.
const max_depth = 64;

/// Digits kept after the decimal point when a result is printed.
const result_decimals = 10;

/// Results at or above this size are printed in scientific form.
const plain_limit = 1e15;

/// Largest text `format` can produce.
pub const max_result_bytes = 64;

/// Evaluates `text`. A bare number such as `42` or `(42)` is not a calculation (it
/// needs an operator), so searching for "7zip" or "42" still
/// shows apps first.
pub fn evaluate(text: []const u8) CalcError!f64 {
    var parser = Parser{ .text = text };
    const value = try parser.expression(0);
    parser.skipSpaces();
    if (parser.position != text.len) return error.NotArithmetic;
    if (!parser.saw_operator) return error.NotArithmetic;
    if (!std.math.isFinite(value)) return error.NotFinite;
    return value;
}

/// Writes `value` for display into `buffer` (at least `max_result_bytes`):
/// whole numbers without decimals, others with trailing zeros trimmed.
pub fn format(buffer: []u8, value: f64) []const u8 {
    if (@abs(value) >= plain_limit) {
        return std.fmt.bufPrint(buffer, "{e}", .{value}) catch buffer[0..0];
    }
    const printed = std.fmt.bufPrint(buffer, "{d:.[1]}", .{ value, result_decimals }) catch return buffer[0..0];
    const trimmed = std.mem.trimEnd(u8, printed, "0");
    const without_point = std.mem.trimEnd(u8, trimmed, ".");
    if (std.mem.eql(u8, without_point, "-0") or without_point.len == 0) return buffer[0..1];
    return without_point;
}

const Parser = struct {
    text: []const u8,
    position: usize = 0,
    saw_operator: bool = false,

    fn skipSpaces(self: *Parser) void {
        while (self.position < self.text.len and self.text[self.position] == ' ') self.position += 1;
    }

    fn peek(self: *Parser) ?u8 {
        self.skipSpaces();
        if (self.position >= self.text.len) return null;
        return self.text[self.position];
    }

    // expression := term (('+' | '-') term)*
    fn expression(self: *Parser, depth: usize) CalcError!f64 {
        if (depth > max_depth) return error.NotArithmetic;
        var value = try self.term(depth);
        while (self.peek()) |char| {
            if (char != '+' and char != '-') break;
            self.position += 1;
            self.saw_operator = true;
            const right = try self.term(depth);
            value = if (char == '+') value + right else value - right;
        }
        return value;
    }

    // term := unary (('*' | '/' | '%') unary)*
    fn term(self: *Parser, depth: usize) CalcError!f64 {
        var value = try self.unary(depth);
        while (self.peek()) |char| {
            if (char != '*' and char != '/' and char != '%') break;
            self.position += 1;
            self.saw_operator = true;
            const right = try self.unary(depth);
            value = try applyTermOperator(char, value, right);
        }
        return value;
    }

    // unary := ('-' | '+') unary | power
    // Unary minus binds weaker than '^', so -2^2 is -4.
    fn unary(self: *Parser, depth: usize) CalcError!f64 {
        if (depth > max_depth) return error.NotArithmetic;
        const char = self.peek() orelse return error.NotArithmetic;
        if (char == '-' or char == '+') {
            self.position += 1;
            self.saw_operator = true;
            const value = try self.unary(depth + 1);
            return if (char == '-') -value else value;
        }
        return self.power(depth);
    }

    // power := atom ('^' unary)?   (right associative)
    fn power(self: *Parser, depth: usize) CalcError!f64 {
        const base = try self.atom(depth);
        if (self.peek() != '^') return base;
        self.position += 1;
        self.saw_operator = true;
        const exponent = try self.unary(depth + 1);
        return std.math.pow(f64, base, exponent);
    }

    // atom := number | '(' expression ')'
    fn atom(self: *Parser, depth: usize) CalcError!f64 {
        const char = self.peek() orelse return error.NotArithmetic;
        if (char == '(') {
            self.position += 1;
            const value = try self.expression(depth + 1);
            if (self.peek() != ')') return error.NotArithmetic;
            self.position += 1;
            return value;
        }
        return self.number();
    }

    fn number(self: *Parser) CalcError!f64 {
        const start = self.position;
        var seen_digit = false;
        var seen_point = false;
        while (self.position < self.text.len) : (self.position += 1) {
            const char = self.text[self.position];
            if (std.ascii.isDigit(char)) {
                seen_digit = true;
            } else if (char == '.' and !seen_point) {
                seen_point = true;
            } else break;
        }
        if (!seen_digit) return error.NotArithmetic;
        return std.fmt.parseFloat(f64, self.text[start..self.position]) catch error.NotArithmetic;
    }
};

fn applyTermOperator(operator: u8, left: f64, right: f64) CalcError!f64 {
    if (operator == '*') return left * right;
    if (right == 0) return error.DivideByZero;
    if (operator == '/') return left / right;
    return @rem(left, right);
}

fn expectResult(text: []const u8, expected: []const u8) !void {
    var buffer: [max_result_bytes]u8 = undefined;
    const value = try evaluate(text);
    try std.testing.expectEqualStrings(expected, format(&buffer, value));
}

test "operators follow the usual precedence" {
    try expectResult("2+3*4", "14");
    try expectResult("(2+3)*4", "20");
    try expectResult("10-4-3", "3");
    try expectResult("100/8", "12.5");
    try expectResult("10%4", "2");
    try expectResult("2 * 3 + 1", "7");
}

test "power is right associative and binds tighter than a minus sign" {
    try expectResult("2^3^2", "512");
    try expectResult("-2^2", "-4");
    try expectResult("2^-1", "0.5");
}

test "signs, decimals and nested parentheses work" {
    try expectResult("2*-3", "-6");
    try expectResult("+4-+1", "3");
    try expectResult("1.5+1.25", "2.75");
    try expectResult(".5*4", "2");
    try expectResult("((1+2)*(3+4))", "21");
}

test "floating point noise is trimmed" {
    try expectResult("0.1+0.2", "0.3");
    try expectResult("1/3", "0.3333333333");
    try expectResult("5-5", "0");
}

test "big results use scientific form" {
    var buffer: [max_result_bytes]u8 = undefined;
    const value = try evaluate("10^20+1");
    try std.testing.expect(std.mem.indexOfScalar(u8, format(&buffer, value), 'e') != null);
}

test "text that is not arithmetic is refused" {
    try std.testing.expectError(error.NotArithmetic, evaluate(""));
    try std.testing.expectError(error.NotArithmetic, evaluate("42"));
    try std.testing.expectError(error.NotArithmetic, evaluate("(42)"));
}

test "syntax errors are refused" {
    try std.testing.expectError(error.NotArithmetic, evaluate("firefox"));
    try std.testing.expectError(error.NotArithmetic, evaluate("2+"));
    try std.testing.expectError(error.NotArithmetic, evaluate("2 3"));
    try std.testing.expectError(error.NotArithmetic, evaluate("(2+3"));
    try std.testing.expectError(error.NotArithmetic, evaluate("2+3)"));
    try std.testing.expectError(error.NotArithmetic, evaluate("1.2.3+1"));
    try std.testing.expectError(error.NotArithmetic, evaluate("7zip+1"));
}

test "division by zero and overflow are errors" {
    try std.testing.expectError(error.DivideByZero, evaluate("1/0"));
    try std.testing.expectError(error.DivideByZero, evaluate("5%0"));
    try std.testing.expectError(error.NotFinite, evaluate("10^400+1"));
}

test "deep nesting is refused instead of overflowing the stack" {
    var deep: [401]u8 = undefined;
    @memset(deep[0..200], '(');
    deep[200] = '1';
    @memset(deep[201..], ')');
    try std.testing.expectError(error.NotArithmetic, evaluate(&deep));
}
