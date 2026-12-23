const std = @import("std");
const vaxis = @import("vaxis");
const keymap = @import("keymap.zig");
const Key = vaxis.Key;

pub const SaveKind = enum { pdf, json };
pub const AfterDiscard = enum { new, open };

pub const Question = union(enum) {
    quit,
    restore,
    overwrite: SaveKind,
    discard: AfterDiscard,
};

pub const PathPrompt = enum { save_pdf, save_json, open };

pub const Prompt = union(enum) {
    question: Question,
    path: PathPrompt,
};

pub const Pick = enum { next, previous };

pub const Effect = union(enum) {
    close,
    quit,
    save: SaveKind,
    keep_unsaved,
    restore_recovery,
    delete_recovery,
    discard: AfterDiscard,
    pick_draft: Pick,
    type_text,
    type_draft_name,
};

pub const Step = struct { next: ?Prompt, effect: Effect };

pub fn onKey(p: Prompt, key: Key) Step {
    return switch (p) {
        .question => |q| answer(q, key),
        .path => |kind| typePath(kind, key),
    };
}

fn answer(q: Question, key: Key) Step {
    const yes = keymap.isYes(key);
    const effect: Effect = switch (q) {
        .quit => if (yes or keymap.isQuit(key)) .quit else .close,
        .restore => if (yes) .restore_recovery else .delete_recovery,
        .overwrite => |kind| if (yes) .{ .save = kind } else .keep_unsaved,
        .discard => |then| if (yes) .{ .discard = then } else .close,
    };
    return .{ .next = null, .effect = effect };
}

fn typePath(kind: PathPrompt, key: Key) Step {
    const stay: Prompt = .{ .path = kind };
    if (key.matches(Key.escape, .{}) or keymap.isQuit(key)) return .{ .next = null, .effect = .close };
    return switch (kind) {
        .open => if (key.matches(Key.down, .{}) or key.matches(Key.tab, .{}))
            .{ .next = stay, .effect = .{ .pick_draft = .next } }
        else if (key.matches(Key.up, .{}) or key.matches(Key.tab, .{ .shift = true }))
            .{ .next = stay, .effect = .{ .pick_draft = .previous } }
        else
            .{ .next = stay, .effect = .type_draft_name },
        .save_pdf, .save_json => .{ .next = stay, .effect = .type_text },
    };
}

pub const Submit = union(enum) {
    open_draft,
    save: SaveKind,
};

pub fn onSubmit(kind: PathPrompt) Submit {
    return switch (kind) {
        .open => .open_draft,
        .save_pdf => .{ .save = .pdf },
        .save_json => .{ .save = .json },
    };
}

pub fn pickIndex(current: ?usize, count: usize, pick: Pick) usize {
    const i = current orelse return switch (pick) {
        .next => 0,
        .previous => count - 1,
    };
    return switch (pick) {
        .next => (i + 1) % count,
        .previous => (i + count - 1) % count,
    };
}

pub fn extension(kind: PathPrompt) []const u8 {
    return switch (kind) {
        .save_pdf => ".pdf",
        .save_json, .open => ".json",
    };
}

fn press(codepoint: u21, mods: Key.Modifiers) Key {
    return .{ .codepoint = codepoint, .mods = mods };
}

fn typed(comptime c: u8) Key {
    return .{ .codepoint = c, .text = &.{c} };
}

const ctrl: Key.Modifiers = .{ .ctrl = true };
const shift: Key.Modifiers = .{ .shift = true };

test "questions close on any key and act only on yes" {
    const cases = [_]struct { Question, Key, Effect }{
        .{ .quit, typed('j'), .quit },
        .{ .quit, press('c', ctrl), .quit },
        .{ .quit, typed('n'), .close },
        .{ .restore, typed('y'), .restore_recovery },
        .{ .restore, typed('n'), .delete_recovery },
        .{ .{ .overwrite = .pdf }, typed('Y'), .{ .save = .pdf } },
        .{ .{ .overwrite = .json }, typed('n'), .keep_unsaved },
        .{ .{ .discard = .open }, typed('j'), .{ .discard = .open } },
        .{ .{ .discard = .new }, press(Key.escape, .{}), .close },
    };
    for (cases) |c| try std.testing.expectEqual(Step{ .next = null, .effect = c[2] }, onKey(.{ .question = c[0] }, c[1]));
}

test "path prompts take text, close on Escape or Ctrl-C, and the open prompt picks drafts" {
    const open: Prompt = .{ .path = .open };
    const save: Prompt = .{ .path = .save_pdf };
    const cases = [_]struct { Prompt, Key, Step }{
        .{ save, typed('a'), .{ .next = save, .effect = .type_text } },
        .{ save, press(Key.tab, .{}), .{ .next = save, .effect = .type_text } },
        .{ save, press(Key.escape, .{}), .{ .next = null, .effect = .close } },
        .{ open, press('c', ctrl), .{ .next = null, .effect = .close } },
        .{ open, press(Key.down, .{}), .{ .next = open, .effect = .{ .pick_draft = .next } } },
        .{ open, press(Key.tab, .{}), .{ .next = open, .effect = .{ .pick_draft = .next } } },
        .{ open, press(Key.tab, shift), .{ .next = open, .effect = .{ .pick_draft = .previous } } },
        .{ open, typed('R'), .{ .next = open, .effect = .type_draft_name } },
    };
    for (cases) |c| try std.testing.expectEqual(c[2], onKey(c[0], c[1]));
}

test "picking walks the suggestions round, starting at either end" {
    try std.testing.expectEqual(@as(usize, 0), pickIndex(null, 3, .next));
    try std.testing.expectEqual(@as(usize, 2), pickIndex(null, 3, .previous));
    try std.testing.expectEqual(@as(usize, 0), pickIndex(2, 3, .next));
    try std.testing.expectEqual(@as(usize, 2), pickIndex(0, 3, .previous));
}

test "submitting a path saves or opens" {
    try std.testing.expectEqual(Submit.open_draft, onSubmit(.open));
    try std.testing.expectEqual(Submit{ .save = .pdf }, onSubmit(.save_pdf));
    try std.testing.expectEqualStrings(".json", extension(.save_json));
}
