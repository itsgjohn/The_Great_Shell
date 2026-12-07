// SPDX-License-Identifier: GPL-3.0-or-later
//! What the pointer did on the dock's surfaces, as the bars' pointer router
//! hands it to the dock source: which surface, what part of it, and which
//! button.

/// The dock's surfaces that take the pointer.
pub const Place = enum { dock, menu, trigger };

/// The part of a dock surface under the pointer.
pub const Hit = union(enum) {
    /// The dock's item at this index.
    item: usize,
    /// The dock's plate between items.
    plate,
    /// The menu row at this index.
    menu_row: usize,
    /// The menu box away from its rows.
    menu,
    /// The thin strip that brings a hidden dock back.
    trigger,

    /// Which surface the hit is on.
    pub fn place(self: Hit) Place {
        return switch (self) {
            .item, .plate => .dock,
            .menu_row, .menu => .menu,
            .trigger => .trigger,
        };
    }
};

/// The mouse buttons the dock acts on.
pub const Button = enum { left, middle, right };

/// One pointer event on the dock.
pub const PointerInput = union(enum) {
    /// The pointer came over or moved on a dock surface.
    hover: Hit,
    /// A button went down.
    press: struct { hit: Hit, button: Button },
    /// The pointer left a dock surface.
    leave: Place,
};
