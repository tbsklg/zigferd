//! The TUI's own texts in English and German. Field labels, help and
//! messages come from `zigferd.catalog`, shared with the other front ends.
const std = @import("std");
const zigferd = @import("zigferd");
const Allocator = std.mem.Allocator;

pub const Lang = zigferd.Lang;
pub const Text = zigferd.catalog.Text;

pub fn print(a: Allocator, lang: Lang, comptime t: Text, args: anytype) Allocator.Error![]u8 {
    return switch (lang) {
        inline else => |l| std.fmt.allocPrint(a, comptime t.in(l), args),
    };
}

/// Like `print`, cut off with "..." if it does not fit `buf`.
pub fn bufPrint(buf: []u8, lang: Lang, comptime t: Text, args: anytype) []const u8 {
    return switch (lang) {
        inline else => |l| std.fmt.bufPrint(buf, comptime t.in(l), args) catch blk: {
            @memcpy(buf[buf.len - 3 ..], "...");
            break :blk buf;
        },
    };
}

pub const title: Text = .{ .en = "zigferd · ZUGFeRD e-invoice", .de = "zigferd · E-Rechnung (ZUGFeRD)" };
pub const section_invoice: Text = .{ .en = "Invoice", .de = "Rechnung" };
pub const section_seller: Text = .{ .en = "Seller (you)", .de = "Verkäufer (Sie)" };
pub const section_buyer: Text = .{ .en = "Buyer", .de = "Käufer" };
pub const section_items: Text = .{ .en = "Items", .de = "Positionen" };
pub const net: Text = .{ .en = "Net", .de = "Netto" };
pub const period: Text = .{ .en = "Period", .de = "Zeitraum" };
pub const no_items: Text = .{ .en = "   No items. Press Ctrl-N to add one.", .de = "   Keine Positionen. Strg-N fügt eine hinzu." };

pub const required: Text = .{ .en = "required", .de = "Pflichtfeld" };
pub const recommended: Text = .{ .en = "recommended (§14 UStG)", .de = "empfohlen (§14 UStG)" };
/// Fits the narrowest table column.
pub const missing_short: Text = .{ .en = "needed", .de = "fehlt" };
pub const optional: Text = .{ .en = "optional", .de = "optional" };
pub const not_a_number: Text = .{ .en = "Not a number.", .de = "Keine Zahl." };

pub const weekdays = [7]Text{
    .{ .en = "Mon", .de = "Mo" }, .{ .en = "Tue", .de = "Di" }, .{ .en = "Wed", .de = "Mi" },
    .{ .en = "Thu", .de = "Do" }, .{ .en = "Fri", .de = "Fr" }, .{ .en = "Sat", .de = "Sa" },
    .{ .en = "Sun", .de = "So" },
};

pub const totals: Text = .{ .en = " Net {s}  ·  VAT {s}", .de = " Netto {s}  ·  USt {s}" };
pub const gross: Text = .{ .en = "  ·  Gross {s} {s}", .de = "  ·  Brutto {s} {s}" };
pub const problems_shown: Text = .{ .en = "  ·  ✗ {d} to fix (F8)", .de = "  ·  ✗ {d} zu korrigieren (F8)" };
pub const problems_hidden: Text = .{ .en = "  ·  so far, {d} to fill in", .de = "  ·  vorläufig, {d} offen" };
pub const item_n: Text = .{ .en = "Item {d}: ", .de = "Position {d}: " };

pub const prompt_save_pdf: Text = .{ .en = " Write PDF as: ", .de = " PDF speichern als: " };
pub const prompt_save_json: Text = .{ .en = " Save draft as: ", .de = " Entwurf speichern als: " };
pub const prompt_open: Text = .{ .en = " Open draft: ", .de = " Entwurf öffnen: " };
pub const prompt_quit: Text = .{ .en = " The draft has unsaved changes. Quit anyway? (y or Ctrl-C / n)", .de = " Ungespeicherte Änderungen im Entwurf. Trotzdem beenden? (j oder Strg-C / n)" };
pub const prompt_discard: Text = .{ .en = " The draft has unsaved changes. Discard them? (y/n)", .de = " Der Entwurf hat ungespeicherte Änderungen. Verwerfen? (j/n)" };
pub const prompt_overwrite: Text = .{ .en = " {s} exists. Overwrite? (y/n)", .de = " {s} existiert bereits. Überschreiben? (j/n)" };
pub const prompt_restore: Text = .{ .en = " An unsaved invoice from an earlier session was found. Restore it? (y/n)", .de = " Eine ungespeicherte Rechnung der letzten Sitzung wurde gefunden. Wiederherstellen? (j/n)" };

pub const not_saved: Text = .{ .en = "Not saved.", .de = "Nicht gespeichert." };
pub const not_saved_because: Text = .{ .en = "Not saved: {s}{s}", .de = "Nicht gespeichert: {s}{s}" };
pub const not_saved_nan: Text = .{ .en = "Not saved: a number field is not a number.", .de = "Nicht gespeichert: ein Zahlenfeld enthält keine Zahl." };
pub const out_of_memory: Text = .{ .en = "Out of memory.", .de = "Nicht genug Speicher." };
pub const write_failed: Text = .{ .en = "Could not write {s}: {s}", .de = "Konnte {s} nicht schreiben: {s}" };
pub const read_failed: Text = .{ .en = "Could not read {s}: {s}", .de = "Konnte {s} nicht lesen: {s}" };
pub const not_a_draft: Text = .{ .en = "{s} is not an invoice draft.", .de = "{s} ist kein Rechnungsentwurf." };
pub const wrote_pdf: Text = .{ .en = "Wrote {s} and {s}.", .de = "{s} und {s} gespeichert." };
pub const wrote: Text = .{ .en = "Wrote {s}.", .de = "{s} gespeichert." };
pub const opened: Text = .{ .en = "Opened {s}.", .de = "{s} geöffnet." };
pub const restored: Text = .{ .en = "Restored the unsaved invoice.", .de = "Ungespeicherte Rechnung wiederhergestellt." };
pub const recovery_damaged: Text = .{ .en = "The recovery file is damaged.", .de = "Die Wiederherstellungsdatei ist beschädigt." };
pub const deleted_item: Text = .{ .en = "Deleted item {d}. Ctrl-Z restores it.", .de = "Position {d} gelöscht. Strg-Z holt sie zurück." };
pub const profile_saved: Text = .{ .en = "Saved the seller as your profile; new invoices start with it.", .de = "Verkäufer als Profil gespeichert; neue Rechnungen beginnen damit." };
pub const profile_failed: Text = .{ .en = "Could not save the profile: {s}", .de = "Profil konnte nicht gespeichert werden: {s}" };
pub const new_invoice: Text = .{ .en = "New invoice.", .de = "Neue Rechnung." };
pub const no_choices: Text = .{ .en = "No suggestions for this field.", .de = "Keine Vorschläge für dieses Feld." };
pub const no_customers: Text = .{ .en = "No saved customer matches. Customers are saved with each PDF.", .de = "Kein gespeicherter Kunde passt. Kunden werden mit jedem PDF gespeichert." };
pub const no_problems: Text = .{ .en = "Nothing to fix.", .de = "Nichts zu korrigieren." };

pub const due_in: Text = .{ .en = "→ {s} {s}", .de = "→ {s} {s}" };
pub const customers_known: Text = .{ .en = "{d} saved: Ctrl-Space", .de = "{d} gespeichert: Strg-Leer" };

pub const drafts_title: Text = .{ .en = " Drafts here (↑↓ Tab: pick · Enter, click: open · Esc: cancel)", .de = " Entwürfe hier (↑↓ Tab: wählen · Enter, Klick: öffnen · Esc: Abbruch)" };
pub const drafts_none: Text = .{ .en = " No .json drafts in this folder; type a path.", .de = " Keine .json-Entwürfe in diesem Ordner; Pfad eingeben." };
pub const drafts_no_match: Text = .{ .en = " No draft in this folder starts with that.", .de = " Kein Entwurf in diesem Ordner beginnt so." };
pub const help_title: Text = .{ .en = " Keys (any key closes)", .de = " Tasten (beliebige Taste schließt)" };

/// Key and what it does, for the help screen and the key bar.
pub const KeyHelp = struct { key: Text, what: Text };

pub const key_help = [_]KeyHelp{
    .{ .key = .{ .en = "Tab Enter ↑ ↓", .de = "Tab Enter ↑ ↓" }, .what = .{ .en = "next / previous field", .de = "nächstes / vorheriges Feld" } },
    .{ .key = .{ .en = "PgUp PgDn", .de = "Bild↑ Bild↓" }, .what = .{ .en = "10 fields up / down", .de = "10 Felder hoch / runter" } },
    .{ .key = .{ .en = "Alt-1 … Alt-4", .de = "Alt-1 … Alt-4" }, .what = .{ .en = "jump to Invoice / Seller / Buyer / Items", .de = "springt zu Rechnung / Verkäufer / Käufer / Positionen" } },
    .{ .key = .{ .en = "F8", .de = "F8" }, .what = .{ .en = "next field to fix", .de = "nächstes zu korrigierendes Feld" } },
    .{ .key = .{ .en = "Mouse click", .de = "Mausklick" }, .what = .{ .en = "edit that field", .de = "dieses Feld bearbeiten" } },
    .{ .key = .{ .en = "Ctrl-Space", .de = "Strg-Leertaste" }, .what = .{ .en = "suggestion: today, +14 days, unit, VAT rate, customer, next number", .de = "Vorschlag: heute, +14 Tage, Einheit, USt-Satz, Kunde, nächste Nummer" } },
    .{ .key = .{ .en = "+ -", .de = "+ -" }, .what = .{ .en = "in a date: one day later / earlier", .de = "im Datum: einen Tag später / früher" } },
    .{ .key = .{ .en = "Ctrl-N  Ctrl-D", .de = "Strg-N  Strg-D" }, .what = .{ .en = "add / delete line item", .de = "Position hinzufügen / löschen" } },
    .{ .key = .{ .en = "Ctrl-Z", .de = "Strg-Z" }, .what = .{ .en = "restore the deleted item", .de = "gelöschte Position zurückholen" } },
    .{ .key = .{ .en = "Alt-↑ Alt-↓  Alt-C", .de = "Alt-↑ Alt-↓  Alt-C" }, .what = .{ .en = "move item up / down, duplicate it", .de = "Position nach oben / unten, duplizieren" } },
    .{ .key = .{ .en = "Ctrl-S", .de = "Strg-S" }, .what = .{ .en = "save the draft (JSON, opens again here and in the CLI)", .de = "Entwurf speichern (JSON, für TUI und CLI)" } },
    .{ .key = .{ .en = "Ctrl-P", .de = "Strg-P" }, .what = .{ .en = "write the PDF (and the draft next to it)", .de = "PDF erzeugen (und den Entwurf daneben)" } },
    .{ .key = .{ .en = "Ctrl-O  Alt-N", .de = "Strg-O  Alt-N" }, .what = .{ .en = "open a draft / start a new invoice", .de = "Entwurf öffnen / neue Rechnung" } },
    .{ .key = .{ .en = "Alt-P", .de = "Alt-P" }, .what = .{ .en = "save the seller as profile for new invoices", .de = "Verkäufer als Profil für neue Rechnungen speichern" } },
    .{ .key = .{ .en = "Ctrl-C  Ctrl-Q", .de = "Strg-C  Strg-Q" }, .what = .{ .en = "quit (twice: without saving)", .de = "beenden (zweimal: ohne Speichern)" } },
    .{ .key = .{ .en = "← → Home End", .de = "← → Pos1 Ende" }, .what = .{ .en = "move in the field (also Ctrl-A / Ctrl-E, Alt-B / Alt-F)", .de = "im Feld bewegen (auch Strg-A / Strg-E, Alt-B / Alt-F)" } },
    .{ .key = .{ .en = "Ctrl-K Ctrl-U Ctrl-W", .de = "Strg-K Strg-U Strg-W" }, .what = .{ .en = "delete to end / to start / word", .de = "löschen bis Ende / bis Anfang / Wort" } },
};

/// The key bar shows as many of these as fit, in this order.
pub const bar_help = Text{ .en = "F1 help", .de = "F1 Hilfe" };
pub const bar_save = Text{ .en = "^S save", .de = "^S speichern" };
pub const bar_pdf = Text{ .en = "^P PDF", .de = "^P PDF" };
// ^C, not ^Q: editors such as VS Code keep Ctrl-Q for themselves.
pub const bar_quit = Text{ .en = "^C quit", .de = "^C Ende" };
pub const bar_choose = Text{ .en = "^Space suggest", .de = "^Leer Vorschlag" };
pub const bar_add = Text{ .en = "^N add item", .de = "^N neue Pos." };
pub const bar_delete = Text{ .en = "^D delete item", .de = "^D Pos. löschen" };
pub const bar_step = Text{ .en = "+/- day", .de = "+/- Tag" };
pub const bar_open = Text{ .en = "^O open", .de = "^O öffnen" };
pub const bar_next = Text{ .en = "F8 next problem", .de = "F8 nächster Fehler" };

pub const payment_within: Text = .{ .en = "Payable within {d} days without deduction.", .de = "Zahlbar innerhalb von {d} Tagen ohne Abzug." };
pub const payment_until: Text = .{ .en = "Payable until {s} without deduction.", .de = "Zahlbar bis {s} ohne Abzug." };
