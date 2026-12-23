const std = @import("std");
const vaxis = @import("vaxis");
const layout = @import("layout.zig");
const Key = vaxis.Key;

pub const Section = enum { invoice, seller, buyer, items };

pub const Direction = enum { up, down };

pub const Command = union(enum) {
    help,
    move: layout.Move,
    move_item: Direction,
    jump_to: Section,
    next_problem,
    suggest,
    step_date: i32,
    add_item,
    delete_item,
    undo_delete,
    duplicate_item,
    save_draft,
    save_pdf,
    open_draft,
    new_invoice,
    save_seller_profile,
    quit,
};

const Chord = struct { codepoint: u21, mods: Key.Modifiers = .{} };

const Binding = struct { chord: Chord, command: Command };

const ctrl: Key.Modifiers = .{ .ctrl = true };
const alt: Key.Modifiers = .{ .alt = true };
const shift: Key.Modifiers = .{ .shift = true };

const bindings = [_]Binding{
    .{ .chord = .{ .codepoint = Key.f1 }, .command = .help },
    .{ .chord = .{ .codepoint = Key.tab }, .command = .{ .move = .next } },
    .{ .chord = .{ .codepoint = Key.enter }, .command = .{ .move = .next } },
    .{ .chord = .{ .codepoint = Key.tab, .mods = shift }, .command = .{ .move = .prev } },
    .{ .chord = .{ .codepoint = Key.up, .mods = alt }, .command = .{ .move_item = .up } },
    .{ .chord = .{ .codepoint = Key.down, .mods = alt }, .command = .{ .move_item = .down } },
    .{ .chord = .{ .codepoint = Key.up }, .command = .{ .move = .up } },
    .{ .chord = .{ .codepoint = Key.down }, .command = .{ .move = .down } },
    .{ .chord = .{ .codepoint = Key.page_up }, .command = .{ .move = .page_up } },
    .{ .chord = .{ .codepoint = Key.page_down }, .command = .{ .move = .page_down } },
    .{ .chord = .{ .codepoint = '1', .mods = alt }, .command = .{ .jump_to = .invoice } },
    .{ .chord = .{ .codepoint = '2', .mods = alt }, .command = .{ .jump_to = .seller } },
    .{ .chord = .{ .codepoint = '3', .mods = alt }, .command = .{ .jump_to = .buyer } },
    .{ .chord = .{ .codepoint = '4', .mods = alt }, .command = .{ .jump_to = .items } },
    .{ .chord = .{ .codepoint = Key.f8 }, .command = .next_problem },
    .{ .chord = .{ .codepoint = Key.space, .mods = ctrl }, .command = .suggest },
    .{ .chord = .{ .codepoint = '@', .mods = ctrl }, .command = .suggest },
    .{ .chord = .{ .codepoint = 'n', .mods = ctrl }, .command = .add_item },
    .{ .chord = .{ .codepoint = 'd', .mods = ctrl }, .command = .delete_item },
    .{ .chord = .{ .codepoint = 'z', .mods = ctrl }, .command = .undo_delete },
    .{ .chord = .{ .codepoint = 'c', .mods = alt }, .command = .duplicate_item },
    .{ .chord = .{ .codepoint = 's', .mods = ctrl }, .command = .save_draft },
    .{ .chord = .{ .codepoint = 'p', .mods = ctrl }, .command = .save_pdf },
    .{ .chord = .{ .codepoint = 'o', .mods = ctrl }, .command = .open_draft },
    .{ .chord = .{ .codepoint = 'n', .mods = alt }, .command = .new_invoice },
    .{ .chord = .{ .codepoint = 'p', .mods = alt }, .command = .save_seller_profile },
} ++ quit_bindings;

const quit_bindings = [_]Binding{
    .{ .chord = .{ .codepoint = 'c', .mods = ctrl }, .command = .quit },
    .{ .chord = .{ .codepoint = 'q', .mods = ctrl }, .command = .quit },
};

pub fn command(key: Key) ?Command {
    for (bindings) |b| {
        if (key.matches(b.chord.codepoint, b.chord.mods)) return b.command;
    }
    return switch (typedChar(key) orelse return null) {
        '+' => .{ .step_date = 1 },
        '-' => .{ .step_date = -1 },
        else => null,
    };
}

pub fn isQuit(key: Key) bool {
    for (quit_bindings) |b| {
        if (key.matches(b.chord.codepoint, b.chord.mods)) return true;
    }
    return false;
}

pub fn isYes(key: Key) bool {
    return key.matchesAny(&.{ 'y', 'Y', 'j', 'J' }, .{}) or key.matchesAny(&.{ 'y', 'j' }, shift);
}

pub fn typedChar(key: Key) ?u8 {
    if (key.mods.ctrl or key.mods.alt) return null;
    const t = key.text orelse return null;
    return if (t.len == 1) t[0] else null;
}

fn press(codepoint: u21, mods: Key.Modifiers) Key {
    return .{ .codepoint = codepoint, .mods = mods };
}

fn typed(comptime c: u8) Key {
    return .{ .codepoint = c, .text = &.{c} };
}

test "keys map to form commands" {
    const cases = [_]struct { Key, ?Command }{
        .{ press(Key.tab, .{}), .{ .move = .next } },
        .{ press(Key.enter, .{}), .{ .move = .next } },
        .{ press(Key.tab, shift), .{ .move = .prev } },
        .{ press(Key.up, .{}), .{ .move = .up } },
        .{ press(Key.up, alt), .{ .move_item = .up } },
        .{ press('3', alt), .{ .jump_to = .buyer } },
        .{ press('@', ctrl), .suggest },
        .{ press(Key.space, ctrl), .suggest },
        .{ press('q', ctrl), .quit },
        .{ press('c', ctrl), .quit },
        .{ press('c', alt), .duplicate_item },
        .{ typed('+'), .{ .step_date = 1 } },
        .{ typed('-'), .{ .step_date = -1 } },
        .{ typed('a'), null },
    };
    for (cases) |c| try std.testing.expectEqual(c[1], command(c[0]));
}

test "quit and yes in prompts" {
    try std.testing.expect(isQuit(press('q', ctrl)));
    try std.testing.expect(!isQuit(press('q', .{})));
    try std.testing.expect(isYes(typed('j')));
    try std.testing.expect(!isYes(typed('n')));
}
