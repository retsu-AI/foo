const std = @import("std");
const foo = @import("foo");
const config = @import("configuration");
const text = @import("text.zig");

pub const max_columns = 192;
pub const max_rows = 100;
/// A notice may take this many status rows so its meaning survives a narrow terminal.
pub const status_rows = 3;
pub const preview_bytes = 16 * 1024;
const row_bytes = max_columns * 8;
const scrollback = 384;
const entries_count = 256;
const entries_bytes = 256 * 1024;
const entry_bytes = 16 * 1024;

/// `host` is text the TUI writes itself. It is never sent to the model and never journaled.
pub const Style = enum { normal, assistant, tool, @"error", status, host };
const Row = struct {
    bytes: [row_bytes]u8 = undefined,
    length: usize = 0,
    columns: usize = 0,
    style: Style = .normal,

    const empty: Row = .{};

    fn visible(self: *const Row) []const u8 {
        return self.bytes[0..self.length];
    }

    fn same(self: *const Row, other: *const Row) bool {
        return self.style == other.style and std.mem.eql(u8, self.visible(), other.visible());
    }
};

const Layout = struct {
    rows: []Row,
    width: usize = 0,
    total: usize = 0,
    limit: usize = std.math.maxInt(usize),

    fn reset(self: *Layout, width: usize) void {
        self.width = width;
        self.total = 0;
        self.limit = std.math.maxInt(usize);
    }

    fn start(self: *Layout, style: Style) void {
        self.rows[self.total % self.rows.len] = .{ .style = style };
        self.total += 1;
    }

    fn row(self: Layout, index: usize) *Row {
        return &self.rows[index % self.rows.len];
    }

    fn cells(self: *Layout, bytes: []const u8, cursor: ?usize) ?Position {
        var at: usize = 0;
        var position: ?Position = null;
        while (at < bytes.len and self.total <= self.limit) {
            const cluster = text.cluster(bytes[at..]);
            const style = self.row(self.total - 1).style;
            const width = @min(cluster.width, self.width);
            if (self.row(self.total - 1).columns + width > self.width) self.start(style);
            if (cursor) |point| {
                if (point >= at and point < at + cluster.length)
                    position = .{ .line = self.total - 1, .column = self.row(self.total - 1).columns };
            }
            if (cluster.line_break) {
                self.start(style);
            } else if (width != 0) {
                const current = self.row(self.total - 1);
                const spare = self.width - current.columns - width;
                const display = if (width != cluster.width or cluster.display.len > row_bytes - current.length - spare)
                    "?"
                else
                    cluster.display;
                @memcpy(current.bytes[current.length..][0..display.len], display);
                current.length += display.len;
                current.columns += if (display.ptr == cluster.display.ptr) width else 1;
            }
            at += cluster.length;
        }
        if (cursor == bytes.len)
            position = .{ .line = self.total - 1, .column = self.row(self.total - 1).columns };
        return position;
    }
};

pub const Position = struct { line: usize, column: usize };

/// One pickable model. Slices belong to the host until its next listing.
pub const Choice = struct {
    provider: []const u8,
    id: []const u8,
    name: []const u8,
    /// The context window as the host shows it, for example "200K". Empty when unknown.
    context: []const u8 = "",
    favorite: bool = false,
};

/// One stored login, as `foo auth list` shows it. Slices belong to the host until its next listing.
pub const Login = struct {
    provider: []const u8,
    method: enum { api_key, oauth },
    /// For example "no expiry" or "expires in 3h".
    detail: []const u8,
};

/// What a picker lists. The tag is its purpose.
pub const Items = union(enum) { model: []const Choice, logout: []const Login };
pub const Purpose = std.meta.Tag(Items);

pub const PickerText = struct { prefix: []const u8, hint: []const u8, empty: []const u8, unmatched: []const u8 };
pub const picker_text: std.EnumArray(Purpose, PickerText) = .init(.{
    .model = .{
        .prefix = "Model: ",
        .hint = "Pick a model: type to filter, Enter selects, Ctrl+F favorites, Esc closes",
        .empty = "No model is ready. Run foo models --all to see what each provider needs",
        .unmatched = "No model matches the filter",
    },
    .logout = .{
        .prefix = "Provider: ",
        .hint = "Pick a login to remove: type to filter, Enter logs out, Esc closes",
        .empty = "No stored login. Run foo auth login to add one",
        .unmatched = "No login matches the filter",
    },
});

/// The status row. `text` then two spaces and `suffix` when both fit. When space is short the
/// suffix goes first; then a `wrap`ping text takes up to `status_rows` rows, a fixed one is clipped.
pub const StatusView = struct {
    text: []const u8,
    /// The current `provider/id`.
    suffix: []const u8 = "",
    failed: bool = false,
    wrap: bool = false,
};

/// What the picker pane shows in place of the transcript.
pub const PickerView = struct {
    items: Items,
    /// Indexes into `items` that pass the filter.
    rows: []const usize,
    filter: []const u8,
    cursor: usize,
    scroll: *usize,
    /// The `provider/id` behind the next run, marked `current`.
    current: []const u8,
};

/// One completion row: the matched name, the rest of its usage, and its summary.
pub const CompletionRow = struct { name: []const u8, argument: []const u8, summary: []const u8 };

/// The commands the editor text could complete to, drawn above the editor.
pub const CompletionView = struct {
    rows: []const CompletionRow,
    cursor: usize,
};

/// The longest prefix of `bytes` that fits `width` cells, so a pane row never wraps.
pub fn clip(bytes: []const u8, width: usize) []const u8 {
    var at: usize = 0;
    var used: usize = 0;
    while (at < bytes.len) {
        const cluster = text.cluster(bytes[at..]);
        if (cluster.line_break or used + cluster.width > width) break;
        used += cluster.width;
        at += cluster.length;
    }
    return bytes[0..at];
}

/// The cells `bytes` take on one row.
fn columns(bytes: []const u8) usize {
    var at: usize = 0;
    var used: usize = 0;
    while (at < bytes.len) {
        const cluster = text.cluster(bytes[at..]);
        if (cluster.line_break) break;
        used += cluster.width;
        at += cluster.length;
    }
    return used;
}

/// The next row of `bytes` at `width`, broken at the last space when a word would be cut. Words
/// longer than a row are cut. Returns the row and what follows it.
pub fn wrap(bytes: []const u8, width: usize) struct { row: []const u8, rest: []const u8 } {
    var row = clip(bytes, width);
    if (row.len < bytes.len and bytes[row.len] != ' ') {
        if (std.mem.lastIndexOfScalar(u8, row, ' ')) |space| {
            if (space != 0) row = row[0..space];
        }
    }
    return .{ .row = row, .rest = std.mem.trimStart(u8, bytes[row.len..], " ") };
}

test "wrap breaks at spaces and cuts words longer than a row" {
    var step = wrap("missing credential in LOCKED_API_KEY. Set LOCKED_API_KEY", 24);
    try std.testing.expectEqualStrings("missing credential in", step.row);
    step = wrap(step.rest, 24);
    try std.testing.expectEqualStrings("LOCKED_API_KEY. Set", step.row);
    step = wrap(step.rest, 24);
    try std.testing.expectEqualStrings("LOCKED_API_KEY", step.row);
    try std.testing.expectEqualStrings("", step.rest);
    step = wrap("abcdefghij", 4);
    try std.testing.expectEqualStrings("abcd", step.row);
    try std.testing.expectEqualStrings("efghij", step.rest);
    step = wrap("ab cd", 2);
    try std.testing.expectEqualStrings("ab", step.row);
    try std.testing.expectEqualStrings("cd", step.rest);
}

pub const Log = struct {
    allocator: std.mem.Allocator,
    entries: [entries_count]Entry = undefined,
    first: usize = 0,
    count: usize = 0,
    bytes: usize = 0,
    layout: Layout,

    const Entry = struct { style: Style, text: []const u8 };

    pub fn init(a: std.mem.Allocator) !Log {
        return .{ .allocator = a, .layout = .{ .rows = try a.alloc(Row, scrollback) } };
    }

    pub fn deinit(self: *Log) void {
        while (self.count != 0) self.evict();
        self.allocator.free(self.layout.rows);
    }

    fn evict(self: *Log) void {
        const oldest = self.entries[self.first];
        self.first = (self.first + 1) % entries_count;
        self.count -= 1;
        self.bytes -= oldest.text.len;
        self.allocator.free(oldest.text);
    }

    pub fn resize(self: *Log, width: usize) void {
        if (width == self.layout.width) return;
        self.layout.reset(width);
        for (0..self.count) |i| {
            const entry = self.entries[(self.first + i) % entries_count];
            self.layout.start(entry.style);
            _ = self.layout.cells(entry.text, null);
        }
    }

    pub fn add(self: *Log, style: Style, prefix: []const u8, body: []const u8) !void {
        const slice = recentText(body, entry_bytes - prefix.len);
        const entry = try std.mem.concat(self.allocator, u8, &.{ prefix, if (slice.len != body.len) "[…] " else "", slice });
        while (self.count == entries_count or entry.len > entries_bytes - self.bytes) self.evict();
        self.entries[(self.first + self.count) % entries_count] = .{ .style = style, .text = entry };
        self.count += 1;
        self.bytes += entry.len;
        self.layout.start(style);
        _ = self.layout.cells(entry, null);
    }

    pub fn message(self: *Log, value: foo.provider.Message) !void {
        for (value.blocks) |block| switch (block) {
            .text => |raw| try self.add(if (value.role == .assistant) .assistant else .normal, switch (value.role) {
                .user => "You: ",
                .assistant => "Assistant: ",
                .system => "System: ",
                .tool => "Tool: ",
            }, raw),
            .tool_call => |call| {
                var buffer: [260]u8 = undefined;
                const label = std.fmt.bufPrint(&buffer, "Tool: {s} (pending)", .{call.name[0..@min(call.name.len, 240)]}) catch unreachable;
                try self.add(.tool, label, "");
            },
            .tool_result => |item| try self.add(if (item.is_error) .@"error" else .tool, "Tool result: ", item.content),
            .reasoning, .replay => {},
        };
    }

    pub fn result(self: *Log, value: foo.tool.Result) !void {
        const id = value.call_id[0..@min(value.call_id.len, 48)];
        const status = if (value.status == .success) "ok" else @tagName(value.status);
        var buffer: [160]u8 = undefined;
        const label = std.fmt.bufPrint(&buffer, "Tool result: {s} ({s}){s}{s}", .{
            id,
            status,
            if (value.truncated) " [truncated]" else "",
            if (value.effect == .uncertain) " [uncertain]" else "",
        }) catch unreachable;
        try self.add(if (value.status == .success) .tool else .@"error", label, "");
        if (value.content.len != 0) try self.add(.tool, "", value.content);
    }
};

pub fn recentText(bytes: []const u8, limit: usize) []const u8 {
    if (bytes.len <= limit) return bytes;
    var offset = bytes.len - limit;
    while (offset < bytes.len and bytes[offset] & 0xc0 == 0x80) offset += 1;
    return bytes[offset..];
}

pub const Frame = struct {
    allocator: std.mem.Allocator,
    last: []Row,
    size: Size = .{ .columns = 0, .rows = 0 },
    last_cursor: ?Position = null,
    preview: Layout,
    editor: Layout,
    status: Layout,
    picker: Layout,
    scroll: usize = 0,
    /// Set by `invalidate`; the next render repaints as after a resize.
    stale: bool = false,

    pub const Size = struct { columns: usize, rows: usize };
    const View = struct { start: usize, padding: usize };
    const row_count = max_rows + scrollback + max_rows + status_rows + max_rows;

    pub fn init(a: std.mem.Allocator) !Frame {
        const rows = try a.alloc(Row, row_count);
        return .{
            .allocator = a,
            .last = rows[0..max_rows],
            .preview = .{ .rows = rows[max_rows..][0..scrollback] },
            .editor = .{ .rows = rows[max_rows + scrollback ..][0..max_rows] },
            .status = .{ .rows = rows[max_rows + scrollback + max_rows ..][0..status_rows] },
            .picker = .{ .rows = rows[rows.len - max_rows ..] },
        };
    }

    pub fn deinit(self: *Frame) void {
        self.allocator.free(self.last.ptr[0..row_count]);
    }

    /// The next render clears the screen and draws every row, as after a resize. The row cache
    /// compares content and style, not the colors a style maps to.
    pub fn invalidate(self: *Frame) void {
        self.stale = true;
    }

    pub fn render(
        self: *Frame,
        output: *std.ArrayList(u8),
        size: Size,
        log: *const Log,
        preview: []const u8,
        editor: []const u8,
        cursor: usize,
        status: StatusView,
        picker: ?PickerView,
        completion: ?CompletionView,
        colors: ?@FieldType(config.Tui, "colors"),
    ) !void {
        const a = self.allocator;
        const width = size.columns;
        const resized = self.stale or !std.meta.eql(self.size, size);
        self.stale = false;
        if (resized) try output.appendSlice(a, "\x1b[2J");
        self.preview.reset(width);
        if (preview.len != 0) {
            self.preview.start(.assistant);
            _ = self.preview.cells("Assistant: ", null);
            _ = self.preview.cells(preview, null);
        }
        self.editor.reset(width);
        self.editor.start(.normal);
        _ = self.editor.cells("> ", null);
        const point = self.editor.cells(editor, cursor).?;

        const editor_height = @min(self.editor.total, @min(4, @max(1, size.rows / 3)));
        const editor_start = @min(point.line -| (editor_height - 1), self.editor.total - editor_height);
        if (editor_start < self.editor.total -| self.editor.rows.len) {
            self.editor.reset(width);
            self.editor.limit = editor_start + editor_height;
            self.editor.start(.normal);
            _ = self.editor.cells("> ", null);
            _ = self.editor.cells(editor, null);
        }
        const status_height = self.layoutStatus(status, width, if (size.rows < 2) 0 else @min(status_rows, size.rows - editor_height - @intFromBool(size.rows >= 3)));
        const height = size.rows - editor_height - status_height;
        const available = @min(log.layout.total, scrollback) + @min(self.preview.total, scrollback);
        const pane = self.viewport(height, available);
        var editor_cursor: Position = .{ .line = height + point.line - editor_start, .column = point.column };
        if (picker) |list| {
            if (self.layoutPicker(list, width, height)) |filter_cursor| editor_cursor = filter_cursor;
        } else if (completion) |list| self.layoutCompletion(list, width, height);
        // The completion list takes the bottom rows of the pane, over the newest transcript rows.
        const completion_start = height - @min(height, self.picker.total);
        for (0..size.rows) |line| {
            const row: *const Row = if (line < height and picker != null)
                (if (line < self.picker.total) self.picker.row(line) else &Row.empty)
            else if (line < height and completion != null and line >= completion_start)
                self.picker.row(line - completion_start)
            else if (line < height)
                self.transcriptRow(log, pane, line)
            else if (line < height + editor_height)
                self.editor.row(editor_start + line - height)
            else
                self.status.row(line - height - editor_height);
            if (resized or !self.last[line].same(row)) {
                try cup(a, output, .{ .line = line, .column = 0 });
                try output.appendSlice(a, "\x1b[2K");
                if (row.length != 0) {
                    if (colors) |theme| {
                        const color = switch (row.style) {
                            .normal => .default,
                            .assistant => theme.assistant,
                            .tool => theme.tool,
                            .@"error" => theme.@"error",
                            .status, .host => theme.status,
                        };
                        if (color != .default) try print(a, output, "\x1b[{d}m", .{sgr(color)});
                        try output.appendSlice(a, row.visible());
                        if (color != .default) try output.appendSlice(a, "\x1b[0m");
                    } else try output.appendSlice(a, row.visible());
                }
                self.last[line] = row.*;
            }
        }
        if (output.items.len != 0 or self.last_cursor == null or !std.meta.eql(self.last_cursor.?, editor_cursor)) {
            try cup(a, output, editor_cursor);
            self.last_cursor = editor_cursor;
        }
        self.size = size;
    }

    /// Fills the status layout and returns its rows, at most `max`. One row holds text and suffix
    /// when they fit. When they do not, the suffix goes; a wrapping text then takes the rows it
    /// needs, a fixed one is clipped to one row.
    fn layoutStatus(self: *Frame, status: StatusView, width: usize, max: usize) usize {
        self.status.reset(width);
        if (max == 0) return 0;
        const style: Style = if (status.failed) .@"error" else .status;
        const text_width = columns(status.text);
        const suffix_width = if (status.suffix.len == 0) 0 else 2 + columns(status.suffix);
        if (text_width + suffix_width <= width or !status.wrap) {
            self.status.start(style);
            _ = self.status.cells(clip(status.text, width), null);
            if (text_width + suffix_width <= width and status.suffix.len != 0) {
                _ = self.status.cells("  ", null);
                _ = self.status.cells(status.suffix, null);
            }
            return 1;
        }
        return self.wrapped(&self.status, style, status.text, width, max);
    }

    /// Lays `bytes` out on up to `max` rows of `layout`, broken at spaces, and returns the rows.
    fn wrapped(_: *Frame, layout: *Layout, style: Style, bytes: []const u8, width: usize, max: usize) usize {
        var rest = bytes;
        var count: usize = 0;
        while (count < max) {
            const step = wrap(rest, width);
            layout.start(style);
            _ = layout.cells(step.row, null);
            count += 1;
            if (step.rest.len == 0 or step.row.len == 0) break;
            rest = step.rest;
        }
        return count;
    }

    /// Fills the picker layout: a filter line, then one clipped row per visible choice, with the
    /// cursor row kept in view. Returns where the terminal cursor goes on the filter line.
    fn layoutPicker(self: *Frame, list: PickerView, width: usize, height: usize) ?Position {
        self.picker.reset(width);
        if (height == 0) return null;
        const words = picker_text.get(list.items);
        self.picker.start(.status);
        _ = self.picker.cells(clip(words.prefix, width), null);
        _ = self.picker.cells(clip(list.filter, width -| self.picker.row(0).columns), null);
        const filter_cursor: Position = .{ .line = 0, .column = self.picker.row(0).columns };
        const body = height - 1;
        if (list.rows.len == 0) {
            _ = self.wrapped(&self.picker, .@"error", if (list.filter.len == 0) words.empty else words.unmatched, width, body);
            return filter_cursor;
        }
        var widths: [2]usize = .{ 0, 0 };
        for (list.rows) |item| switch (list.items) {
            .model => |all| {
                widths[0] = @max(widths[0], @min(48, all[item].provider.len + 1 + all[item].id.len));
                widths[1] = @max(widths[1], @min(32, all[item].name.len));
            },
            .logout => |all| widths[0] = @max(widths[0], @min(48, all[item].provider.len)),
        };
        if (body == 0) return filter_cursor;
        list.scroll.* = @min(list.scroll.*, list.rows.len -| body);
        if (list.cursor < list.scroll.*) list.scroll.* = list.cursor;
        if (list.cursor >= list.scroll.* + body) list.scroll.* = list.cursor + 1 - body;
        const end = @min(list.rows.len, list.scroll.* + body);
        for (list.rows[list.scroll.*..end], list.scroll.*..) |item, index| {
            var buffer: [row_bytes]u8 = undefined;
            var writer: std.Io.Writer = .fixed(&buffer);
            const marker: []const u8 = if (index == list.cursor) "> " else "  ";
            switch (list.items) {
                .model => |all| modelRow(&writer, all[item], marker, widths, list.current),
                .logout => |all| {
                    const login = all[item];
                    writer.print("{s}{s}", .{ marker, login.provider }) catch {};
                    writer.splatByteAll(' ', (widths[0] + 2) -| login.provider.len) catch {};
                    writer.print("{s:<9}{s}", .{ @tagName(login.method), login.detail }) catch {};
                },
            }
            self.picker.start(if (index == list.cursor) .tool else .normal);
            _ = self.picker.cells(clip(writer.buffered(), width), null);
        }
        return filter_cursor;
    }

    /// Fills the picker layout with up to `height` completion rows, the cursor row kept in view.
    fn layoutCompletion(self: *Frame, list: CompletionView, width: usize, height: usize) void {
        self.picker.reset(width);
        var usage: usize = 0;
        for (list.rows) |row| usage = @max(usage, columns(row.name) + columns(row.argument));
        const shown = @min(height, list.rows.len);
        const first = (list.cursor + 1) -| shown;
        for (list.rows[first..][0..shown], first..) |row, index| {
            var buffer: [row_bytes]u8 = undefined;
            var writer: std.Io.Writer = .fixed(&buffer);
            const marker: []const u8 = if (index == list.cursor) "> " else "  ";
            writer.print("{s}{s}{s}", .{ marker, row.name, row.argument }) catch {};
            writer.splatByteAll(' ', (usage + 2) -| (columns(row.name) + columns(row.argument))) catch {};
            writer.writeAll(row.summary) catch {};
            self.picker.start(if (index == list.cursor) .tool else .status);
            _ = self.picker.cells(clip(writer.buffered(), width), null);
        }
    }

    fn modelRow(writer: *std.Io.Writer, choice: Choice, marker: []const u8, widths: [2]usize, current: []const u8) void {
        const favorite: []const u8 = if (choice.favorite) "* " else "  ";
        writer.print("{s}{s}{s}/{s}", .{ marker, favorite, choice.provider, choice.id }) catch {};
        writer.splatByteAll(' ', (widths[0] + 2) -| (choice.provider.len + 1 + choice.id.len)) catch {};
        writer.print("{s}", .{choice.name}) catch {};
        writer.splatByteAll(' ', (widths[1] + 2) -| choice.name.len) catch {};
        writer.print("{s:<6}", .{choice.context}) catch {};
        const is_current = choice.provider.len + 1 + choice.id.len == current.len and
            std.mem.startsWith(u8, current, choice.provider) and current[choice.provider.len] == '/' and
            std.mem.endsWith(u8, current, choice.id);
        if (is_current) writer.writeAll(" current") catch {};
    }

    fn viewport(self: *Frame, height: usize, available: usize) View {
        self.scroll = @min(self.scroll, available -| height);
        return .{ .start = (available - self.scroll) -| height, .padding = height -| available };
    }

    fn transcriptRow(self: Frame, log: *const Log, pane: View, line: usize) *const Row {
        if (line < pane.padding) return &Row.empty;
        const index = pane.start + line - pane.padding;
        const committed = @min(log.layout.total, scrollback);
        if (index < committed) return log.layout.row(log.layout.total - committed + index);
        return self.preview.row((self.preview.total -| scrollback) + index - committed);
    }
};

fn cup(a: std.mem.Allocator, output: *std.ArrayList(u8), cursor: Position) !void {
    try print(a, output, "\x1b[{d};{d}H", .{ cursor.line + 1, cursor.column + 1 });
}

fn print(a: std.mem.Allocator, output: *std.ArrayList(u8), comptime format: []const u8, args: anytype) !void {
    var buffer: [48]u8 = undefined;
    try output.appendSlice(a, std.fmt.bufPrint(&buffer, format, args) catch unreachable);
}

fn sgr(color: config.Color) usize {
    const value = @backingInt(color);
    return if (value <= 8) 29 + @as(usize, value) else 81 + @as(usize, value);
}
