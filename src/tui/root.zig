const std = @import("std");
const foo = @import("foo");
const config = @import("configuration");
const terminal = @import("terminal");
const keys = @import("input.zig");
const text = @import("text.zig");
const view = @import("view.zig");
const runtime = @import("runtime.zig");

const prompt_capacity = 16 * 1024;
const poll_ms = 12;
const frame_interval_ms = 16;

pub const Streams = struct {
    input: std.Io.File,
    output: std.Io.File,
};

pub const Choice = view.Choice;

/// The outcome of `/model`. `failed` is the status row sentence.
pub const Switch = union(enum) {
    model: struct { model: foo.config.Model, provider: []const u8, id: []const u8 },
    failed: []const u8,
};

/// The host side of `/model`. Returned slices stay valid until the next call on the same context.
pub const Models = struct {
    context: *anyopaque,
    /// Models the user can run now, favorites first.
    list_fn: *const fn (*anyopaque, foo.io.Context) foo.io.Error![]const Choice,
    /// Resolves `provider/id` or `id` and makes it the model of the next run.
    select_fn: *const fn (*anyopaque, foo.io.Context, []const u8) foo.io.Error!Switch,
    /// Toggles a favorite and persists it. A sentence when that was not possible.
    favorite_fn: *const fn (*anyopaque, foo.io.Context, []const u8, []const u8) foo.io.Error!?[]const u8,
};

pub const Login = view.Login;

/// The stored logins `/logout` offers, or the status row sentence when the store is unusable.
pub const Logins = union(enum) {
    logins: []const Login,
    failed: []const u8,
};

pub const Logout = union(enum) { removed, failed: []const u8 };

/// The host side of `/logout`. Returned slices stay valid until the next call on the same context.
pub const Auth = struct {
    context: *anyopaque,
    /// Stored logins only: foo cannot remove a credential that comes from an environment variable.
    list_fn: *const fn (*anyopaque, foo.io.Context) foo.io.Error!Logins,
    logout_fn: *const fn (*anyopaque, foo.io.Context, []const u8) foo.io.Error!Logout,
};

/// The host side of `/config`.
pub const Config = struct {
    context: *anyopaque,
    /// The effective configuration with secrets redacted.
    json_fn: *const fn (*anyopaque, foo.io.Context) foo.io.Error![]const u8,
};

/// How `/login PROVIDER` logs in, or the status row sentence when it cannot.
pub const LoginPlan = union(enum) { api_key, oauth, failed: []const u8 };
pub const LoginNotices = runtime.Notices;

/// The host side of `/login`. Returned slices stay valid until the next call on the same context.
pub const LoginHost = struct {
    context: *anyopaque,
    /// The providers and their login methods, as `foo auth login` lists them.
    providers_fn: *const fn (*anyopaque, foo.io.Context) foo.io.Error![]const u8,
    plan_fn: *const fn (*anyopaque, foo.io.Context, []const u8) foo.io.Error!LoginPlan,
    /// Stores `key` for the provider. Null when stored, else the sentence.
    put_key_fn: *const fn (*anyopaque, foo.io.Context, []const u8, []const u8) foo.io.Error!?[]const u8,
    /// Runs the provider's OAuth flow and stores the token, off the render loop. It shows each URL
    /// or device code through the notices and returns when stored (null), failed (the sentence),
    /// or cancelled. The allocator is thread-safe.
    oauth_fn: *const fn (*anyopaque, std.mem.Allocator, foo.io.Context, []const u8, LoginNotices) foo.io.Error!?[]const u8,
};

/// The outcome of `/thinking LEVEL`. `failed` is the status row sentence.
pub const Thought = union(enum) { model: foo.config.Model, failed: []const u8 };

/// The host side of `/thinking`. Returned slices stay valid until the next call on the same context.
pub const Thinking = struct {
    context: *anyopaque,
    /// Sets `level` on the current model, journals it, and makes it the model of the next run.
    set_fn: *const fn (*anyopaque, foo.io.Context, foo.config.Reasoning) foo.io.Error!Thought,
};

pub const McpState = enum { not_connected, connected, failed, disabled };
pub const McpAction = enum { reconnect, enable, disable };
pub const McpServer = struct { id: []const u8, transport: enum { stdio, http }, state: McpState };

/// The host side of `/mcp`. Returned slices stay valid until the next call on the same context.
pub const Mcp = struct {
    context: *anyopaque,
    /// Every configured server in configuration order.
    list_fn: *const fn (*anyopaque, foo.io.Context) foo.io.Error![]const McpServer,
    /// The server's state after the action, or null when no configured server has the id.
    control_fn: *const fn (*anyopaque, foo.io.Context, []const u8, McpAction) foo.io.Error!?McpState,
};

/// The outcome of `/reload`. `failed` is the status row sentence.
pub const Reloaded = union(enum) {
    settings: struct { runtime: foo.config.Resolved, tui: config.Tui, provider: []const u8, id: []const u8 },
    failed: []const u8,
};

/// The host side of `/reload`. Returned slices stay valid until the next call on the same context.
pub const Reload = struct {
    context: *anyopaque,
    /// Resolves the configuration again, keeping the current model, and rebinds the session.
    reload_fn: *const fn (*anyopaque, foo.io.Context) foo.io.Error!Reloaded,
};

pub const Options = struct {
    runner: foo.host.Runner,
    input: foo.host.RunInput,
    settings: config.Tui = .{},
    streams: ?Streams = null,
    environ: ?*const std.process.Environ.Map = null,
    plain: bool = false,
    no_color: bool = false,
    /// `provider/id` behind `input.settings.model`, shown in the status row.
    selected: []const u8 = "",
    models: ?Models = null,
    config: ?Config = null,
    auth: ?Auth = null,
    login: ?LoginHost = null,
    thinking: ?Thinking = null,
    mcp: ?Mcp = null,
    reload: ?Reload = null,
};

const selected_capacity = 256;
const secret_capacity = 16 * 1024;

const Command = enum { model, quit, hotkeys, config, logout, login, copy, thinking, mcp, reload };

const Spec = struct {
    command: Command,
    /// The name, then its aliases.
    names: []const []const u8,
    /// The name and its argument, as the usage notice and `/hotkeys` show it.
    usage: []const u8,
    summary: []const u8,
    busy: enum { allow, refuse },
    argument: enum { none, one_token, two_tokens },

    fn accepts(self: Spec, rest: []const u8) bool {
        return switch (self.argument) {
            .none => rest.len == 0,
            .one_token => std.mem.indexOfAny(u8, rest, whitespace) == null,
            .two_tokens => rest.len == 0 or tokens(rest) != null,
        };
    }
};

const commands = [_]Spec{
    .{ .command = .model, .names = &.{"/model"}, .usage = "/model [PROVIDER/MODEL]", .summary = "switch models, or pick one", .busy = .refuse, .argument = .one_token },
    .{ .command = .quit, .names = &.{ "/quit", "/exit" }, .usage = "/quit", .summary = "leave foo", .busy = .allow, .argument = .none },
    .{ .command = .hotkeys, .names = &.{"/hotkeys"}, .usage = "/hotkeys", .summary = "list keys and commands", .busy = .allow, .argument = .none },
    .{ .command = .config, .names = &.{"/config"}, .usage = "/config", .summary = "show the effective configuration, secrets redacted", .busy = .allow, .argument = .none },
    .{ .command = .logout, .names = &.{"/logout"}, .usage = "/logout [PROVIDER]", .summary = "remove a stored login, or pick one", .busy = .refuse, .argument = .one_token },
    .{ .command = .login, .names = &.{"/login"}, .usage = "/login [PROVIDER]", .summary = "log in to a provider, or list providers", .busy = .refuse, .argument = .one_token },
    .{ .command = .copy, .names = &.{"/copy"}, .usage = "/copy", .summary = "copy the last answer to the clipboard", .busy = .allow, .argument = .none },
    .{ .command = .thinking, .names = &.{"/thinking"}, .usage = "/thinking [LEVEL]", .summary = "show or set the reasoning level", .busy = .refuse, .argument = .one_token },
    .{ .command = .reload, .names = &.{"/reload"}, .usage = "/reload", .summary = "read the configuration files again", .busy = .refuse, .argument = .none },
    .{ .command = .mcp, .names = &.{"/mcp"}, .usage = "/mcp [reconnect|enable|disable SERVER]", .summary = "list MCP servers, or control one", .busy = .refuse, .argument = .two_tokens },
};

const whitespace = " \t\r\n";

/// Exactly two whitespace-separated tokens.
fn tokens(rest: []const u8) ?[2][]const u8 {
    var iterator = std.mem.tokenizeAny(u8, rest, whitespace);
    const first = iterator.next() orelse return null;
    const second = iterator.next() orelse return null;
    if (iterator.next() != null) return null;
    return .{ first, second };
}

comptime {
    for (std.enums.values(Command)) |command| _ = spec(command);
    // The completion list shows an alias with the primary name's argument after it.
    for (commands) |entry| std.debug.assert(std.mem.startsWith(u8, entry.usage, entry.names[0]));
}

fn spec(command: Command) Spec {
    for (commands) |entry| {
        if (entry.command == command) return entry;
    }
    unreachable;
}

const Parsed = struct { command: Command, rest: []const u8 };

/// A line whose first token is a registered name. Anything else is a prompt.
fn parseCommand(line: []const u8) ?Parsed {
    const trimmed = std.mem.trim(u8, line, whitespace);
    const end = std.mem.indexOfAny(u8, trimmed, whitespace) orelse trimmed.len;
    for (commands) |entry| for (entry.names) |name| {
        if (std.mem.eql(u8, trimmed[0..end], name))
            return .{ .command = entry.command, .rest = std.mem.trimStart(u8, trimmed[end..], whitespace) };
    };
    return null;
}

const Match = struct { spec: usize, name: []const u8 };
const Matches = struct {
    items: [commands.len]Match = undefined,
    len: usize = 0,

    fn slice(self: *const Matches) []const Match {
        return self.items[0..self.len];
    }
};

/// The commands a partly typed first token could become: per registry entry, the first of its
/// names that starts with the text, in table order. Only a lone `/token` with no whitespace after
/// it completes, so a prompt that mentions a path or a command never does.
fn completions(line: []const u8) Matches {
    var found: Matches = .{};
    const typed = std.mem.trimStart(u8, line, " ");
    if (!std.mem.startsWith(u8, typed, "/") or std.mem.indexOfAny(u8, typed, " \t\r\n") != null) return found;
    for (commands, 0..) |entry, index| {
        for (entry.names) |name| {
            if (!std.mem.startsWith(u8, name, typed)) continue;
            found.items[found.len] = .{ .spec = index, .name = name };
            found.len += 1;
            break;
        }
    }
    return found;
}

/// Borrows the supplied session, settings, history and services through teardown.
/// Uses input.run as the first run ID. Initial messages are the committed history.
pub fn run(a: std.mem.Allocator, operation: foo.io.Context, options: Options) foo.io.Error!?foo.events.Outcome {
    try operation.check();
    const environment = options.environ;
    const plain = options.plain or if (environment) |env|
        std.mem.eql(u8, env.get("TERM") orelse "", "dumb")
    else
        false;
    const streams = options.streams orelse Streams{ .input = .stdin(), .output = .stdout() };
    if (plain) return runPlain(a, operation, options, streams);

    var native = (terminal.Terminal.open(operation.io, streams.input, streams.output) catch return error.IoFailure) orelse
        return runPlain(a, operation, options, streams);
    defer native.restore();
    const no_color = options.no_color or if (environment) |env| env.get("NO_COLOR") != null else false;
    return interactive(a, operation, options, &native, no_color);
}

const History = struct {
    messages: std.ArrayList(foo.provider.Message) = .empty,
    /// One arena per message of `messages` that this history holds. At launch `messages` borrows
    /// the recovered history from the caller instead; the first conversion copies it.
    owned: std.ArrayList(runtime.Stored) = .empty,
    budget: foo.io.Budget,

    fn deinit(self: *History, a: std.mem.Allocator) void {
        for (self.owned.items) |*stored| stored.deinit();
        self.owned.deinit(a);
        self.messages.deinit(a);
    }

    fn commit(self: *History, a: std.mem.Allocator, value: runtime.Stored) !void {
        try self.messages.ensureUnusedCapacity(a, 1);
        try self.owned.append(a, value);
        self.messages.appendAssumeCapacity(value.message);
    }

    /// Drops the replay blocks another model cannot take. Every kept message moves to a fresh
    /// arena and the old ones are freed, so the budget charges exactly what stays allocated.
    fn convert(self: *History, a: std.mem.Allocator, model: foo.config.Model) !void {
        var scratch = std.heap.ArenaAllocator.init(a);
        defer scratch.deinit();
        const kept = try foo.provider.convert(scratch.allocator(), self.messages.items, model);
        var owned: std.ArrayList(runtime.Stored) = .empty;
        errdefer {
            for (owned.items) |*stored| stored.deinit();
            owned.deinit(a);
        }
        try owned.ensureTotalCapacity(a, kept.len);
        var messages: std.ArrayList(foo.provider.Message) = .empty;
        errdefer messages.deinit(a);
        try messages.ensureTotalCapacity(a, kept.len);
        var used: usize = 0;
        for (kept) |message| {
            var arena = std.heap.ArenaAllocator.init(a);
            errdefer arena.deinit();
            const copied = try foo.provider.copyMessage(arena.allocator(), message);
            owned.appendAssumeCapacity(.{ .arena = arena, .message = copied });
            messages.appendAssumeCapacity(copied);
            used +|= runtime.messageBytes(copied);
        }
        for (self.owned.items) |*stored| stored.deinit();
        self.owned.deinit(a);
        self.messages.deinit(a);
        self.owned = owned;
        self.messages = messages;
        self.budget.used = used;
    }
};

const Picker = struct {
    items: view.Items,
    /// Indexes into `items` that pass the filter.
    rows: std.ArrayList(usize) = .empty,
    filter: std.ArrayList(u8) = .empty,
    cursor: usize = 0,
    scroll: usize = 0,

    fn deinit(self: *Picker, a: std.mem.Allocator) void {
        self.rows.deinit(a);
        self.filter.deinit(a);
    }

    fn refilter(self: *Picker, a: std.mem.Allocator) !void {
        self.rows.clearRetainingCapacity();
        switch (self.items) {
            inline else => |all| for (all, 0..) |item, index| {
                if (matches(item, self.filter.items)) try self.rows.append(a, index);
            },
        }
        self.cursor = @min(self.cursor, self.rows.items.len -| 1);
    }

    fn matches(item: anytype, filter: []const u8) bool {
        if (filter.len == 0) return true;
        if (@TypeOf(item) == view.Login) return std.ascii.findIgnoreCase(item.provider, filter) != null;
        if (std.ascii.findIgnoreCase(item.name, filter) != null) return true;
        var qualified: [512]u8 = undefined;
        const label = std.fmt.bufPrint(&qualified, "{s}/{s}", .{ item.provider, item.id }) catch return false;
        return std.ascii.findIgnoreCase(label, filter) != null;
    }

    fn highlighted(self: *const Picker) ?usize {
        return if (self.cursor < self.rows.items.len) self.rows.items[self.cursor] else null;
    }

    /// Keeps the cursor on the model `provider/id` after the rows change, or at the top.
    fn seek(self: *Picker, provider: []const u8, id: []const u8) void {
        for (self.rows.items, 0..) |item, index| {
            const choice = self.items.model[item];
            if (std.mem.eql(u8, choice.provider, provider) and std.mem.eql(u8, choice.id, id)) {
                self.cursor = index;
                return;
            }
        }
        self.cursor = 0;
    }
};

const Ui = struct {
    allocator: std.mem.Allocator,
    options: Options,
    operation: foo.io.Context,
    history: History,
    log: view.Log,
    frame: view.Frame,
    editor: std.ArrayList(u8) = .empty,
    cursor: usize = 0,
    preview: std.ArrayList(u8) = .empty,
    active: ?*runtime.Run = null,
    /// An OAuth `/login` in progress. Prompts and refused commands are busy meanwhile.
    login: ?*runtime.Login = null,
    last: ?foo.events.Outcome = null,
    history_incomplete: bool = false,
    next_run: ?u64,
    quit: bool = false,
    dirty: bool = true,
    notice: ?Notice = null,
    reason: [1024]u8 = undefined,
    picker: ?Picker = null,
    completion: struct { cursor: usize = 0, dismissed: bool = false } = .{},
    selected_bytes: [selected_capacity]u8 = undefined,
    selected_len: usize = 0,
    /// Set while `/login PROVIDER` reads an API key. Its bytes never reach the log, history, or terminal.
    secret: ?*Secret = null,
    /// The OSC 52 bytes of `/copy`, held until the writer is idle and then until it is done.
    clipboard: ?[]u8 = null,
    clipboard_sent: bool = false,

    const Notice = struct { text: []const u8, failed: bool = true };

    const Secret = struct {
        provider: [selected_capacity]u8 = undefined,
        provider_len: usize,
        bytes: [secret_capacity]u8 = undefined,
        len: usize = 0,
        prompt: [selected_capacity + 64]u8 = undefined,
        prompt_len: usize = 0,

        fn name(self: *const Secret) []const u8 {
            return self.provider[0..self.provider_len];
        }
    };

    /// Wipes the key before the memory goes back to the allocator.
    fn closeSecret(self: *Ui) void {
        const secret = self.secret orelse return;
        std.crypto.secureZero(u8, &secret.bytes);
        self.allocator.destroy(secret);
        self.secret = null;
    }

    fn closeRun(self: *Ui) void {
        const active = self.active orelse return;
        active.end(self.allocator, self.operation.io);
        self.active = null;
    }

    fn closeLogin(self: *Ui) void {
        const login = self.login orelse return;
        login.end(self.allocator, self.operation.io);
        self.login = null;
    }

    fn busy(self: *const Ui) bool {
        return self.active != null or self.login != null;
    }

    fn warn(self: *Ui, message: []const u8) void {
        self.notice = .{ .text = message };
    }

    fn submit(self: *Ui) foo.io.Error!void {
        if (self.editor.items.len == 0) return;
        if (parseCommand(self.editor.items)) |parsed| {
            const entry = spec(parsed.command);
            if (!entry.accepts(parsed.rest))
                return self.warn(std.fmt.bufPrint(&self.reason, "usage: {s}", .{entry.usage}) catch entry.usage);
            if (entry.busy == .refuse and self.busy()) return self.warn("busy");
            switch (parsed.command) {
                .model => return self.runModelCommand(parsed.rest),
                .logout => return self.runLogoutCommand(parsed.rest),
                .login => return self.runLoginCommand(parsed.rest),
                .thinking => return self.runThinkingCommand(parsed.rest),
                .mcp => return self.runMcpCommand(parsed.rest),
                .reload => try self.reload(),
                .quit => self.quit = true,
                .hotkeys => try self.hotkeys(),
                .config => try self.showConfig(),
                .copy => if (!try self.copyLast()) return,
            }
            self.clearEditor();
            return;
        }
        if (self.active != null) return;
        if (self.login != null) return self.warn("busy");
        if (self.history_incomplete) {
            self.warn("Conversation interrupted");
            return;
        }
        if (runtime.promptBytes(self.editor.items.len) > self.history.budget.limit - self.history.budget.used) {
            self.warn("Conversation limit reached");
            return;
        }
        const run_id = self.next_run orelse {
            self.warn("Run ID limit reached");
            return;
        };
        var invocation = self.options.input;
        invocation.run = @fromBackingInt(run_id);
        invocation.messages = self.history.messages.items;
        self.active = try runtime.Run.start(self.allocator, self.operation, self.options.runner, invocation, self.editor.items, self.history.budget);
        self.next_run = std.math.add(u64, run_id, 1) catch null;
        self.clearEditor();
        self.frame.scroll = 0;
    }

    pub fn input(self: *Ui, action: keys.Action) foo.io.Error!void {
        self.notice = null;
        self.dirty = true;
        if (self.secret != null) return self.typeSecret(action);
        if (self.picker != null) return self.pick(action);
        const shown = self.completing();
        if (shown.len != 0 and try self.complete(action, shown.slice())) return;
        switch (action) {
            .key => |key| {
                const bindings = self.options.settings.keys;
                if (key == bindings.submit) return self.submit();
                if (key == bindings.newline) return self.insert("\n");
                if (key == bindings.quit) self.quit = true;
                if (key == bindings.cancel) {
                    if (self.active) |active| active.cancellation.request();
                    if (self.login) |login| login.cancellation.request();
                }
            },
            .literal => |bytes| try self.insert(bytes),
            .edit => |command| self.edit(command),
            .complete => try self.insert(" "),
            .favorite => {},
        }
    }

    /// The completion list, empty unless it is shown: no picker, the cursor at the end of the
    /// text, and not dismissed since the text last changed.
    fn completing(self: *const Ui) Matches {
        if (self.picker != null or self.secret != null or self.completion.dismissed or self.cursor != self.editor.items.len) return .{};
        return completions(self.editor.items);
    }

    /// Applies `action` to the shown completion list. False when the action is not one the list
    /// takes, so it edits the prompt as usual.
    fn complete(self: *Ui, action: keys.Action, matches: []const Match) foo.io.Error!bool {
        const bindings = self.options.settings.keys;
        const cursor = @min(self.completion.cursor, matches.len - 1);
        switch (action) {
            .edit => |command| switch (command) {
                .up => self.completion.cursor = cursor -| 1,
                .down => self.completion.cursor = @min(cursor + 1, matches.len - 1),
                else => return false,
            },
            .complete => {
                const entry = commands[matches[cursor].spec];
                try self.replaceEditor(matches[cursor].name);
                if (entry.argument != .none) try self.insert(" ");
            },
            .key => |key| {
                if (key == bindings.submit) {
                    try self.replaceEditor(matches[cursor].name);
                    try self.submit();
                } else if (key == .escape and key != bindings.quit) {
                    self.completion.dismissed = true;
                } else return false;
            },
            .literal, .favorite => return false,
        }
        return true;
    }

    fn replaceEditor(self: *Ui, bytes: []const u8) foo.io.Error!void {
        self.clearEditor();
        try self.insert(bytes);
    }

    fn clearEditor(self: *Ui) void {
        self.editor.clearRetainingCapacity();
        self.cursor = 0;
        self.completion = .{};
    }

    /// Text for the transcript pane only. History, the journal, and the model never see it.
    fn hostText(self: *Ui, bytes: []const u8) foo.io.Error!void {
        try self.log.add(.host, "", bytes);
        self.frame.scroll = 0;
    }

    fn hotkeys(self: *Ui) foo.io.Error!void {
        var out: std.Io.Writer.Allocating = .init(self.allocator);
        defer out.deinit();
        writeHotkeys(&out.writer, self.options.settings.keys) catch return error.OutOfMemory;
        try self.hostText(out.written());
    }

    /// Queues the last assistant message's text for the clipboard. False when there is none,
    /// so the editor keeps the command.
    fn copyLast(self: *Ui) foo.io.Error!bool {
        if (self.clipboard != null) {
            self.warn("a copy is still being written");
            return false;
        }
        const messages = self.history.messages.items;
        const last = for (0..messages.len) |offset| {
            const message = messages[messages.len - 1 - offset];
            if (message.role == .assistant and hasText(message)) break message;
        } else {
            self.warn("nothing to copy");
            return false;
        };
        var joined: std.ArrayList(u8) = .empty;
        defer joined.deinit(self.allocator);
        for (last.blocks) |block| if (block == .text) try joined.appendSlice(self.allocator, block.text);
        self.clipboard = try terminal.clipboard(self.allocator, joined.items);
        self.clipboard_sent = false;
        return true;
    }

    fn hasText(message: foo.provider.Message) bool {
        for (message.blocks) |block| if (block == .text and block.text.len != 0) return true;
        return false;
    }

    /// The writer finished the clipboard write. Terminals never confirm OSC 52, so `copied`
    /// means only that every byte reached the terminal.
    fn copied(self: *Ui, written: bool) void {
        self.allocator.free(self.clipboard.?);
        self.clipboard = null;
        self.clipboard_sent = false;
        self.dirty = true;
        self.notice = if (written)
            .{ .text = "copied", .failed = false }
        else
            .{ .text = "copy failed: the terminal did not take the clipboard write" };
    }

    fn showConfig(self: *Ui) foo.io.Error!void {
        const host = self.options.config orelse return self.warn("configuration is unavailable");
        try self.hostText(try host.json_fn(host.context, self.operation));
    }

    /// `/logout` with no argument opens the picker on the stored logins; with one it logs out.
    /// `/thinking` with no argument shows the level of the next run; with one it sets it.
    fn runThinkingCommand(self: *Ui, argument: []const u8) foo.io.Error!void {
        const host = self.options.thinking orelse return self.warn("thinking is unavailable");
        const model = self.options.input.settings.model;
        if (argument.len == 0) {
            self.clearEditor();
            const current = if (model.reasoning) |level| @tagName(level) else "not set, the model options decide";
            self.notice = .{ .text = std.fmt.bufPrint(&self.reason, "thinking: {s}", .{current}) catch "thinking", .failed = false };
            return;
        }
        const level = std.meta.stringToEnum(foo.config.Reasoning, argument) orelse
            return self.warn(std.fmt.bufPrint(&self.reason, "unknown thinking level {s}; use one of {s}", .{ argument, foo.config.Reasoning.accepted(model.family) }) catch "unknown thinking level");
        if (!level.supports(model.family)) return self.warn(level.refusal(&self.reason, model.family));
        self.clearEditor();
        switch (try host.set_fn(host.context, self.operation, level)) {
            .failed => |message| self.warn(message),
            .model => |updated| {
                self.options.input.settings.model = updated;
                self.notice = .{ .text = std.fmt.bufPrint(&self.reason, "thinking set to {s}", .{@tagName(level)}) catch "thinking", .failed = false };
            },
        }
    }

    fn runLogoutCommand(self: *Ui, argument: []const u8) foo.io.Error!void {
        const host = self.options.auth orelse return self.warn("logout is unavailable");
        var provider: [selected_capacity]u8 = undefined;
        if (argument.len > provider.len) return self.warn("provider name is too long");
        @memcpy(provider[0..argument.len], argument);
        self.clearEditor();
        if (argument.len != 0) return self.logout(host, provider[0..argument.len]);
        switch (try host.list_fn(host.context, self.operation)) {
            .failed => |message| self.warn(message),
            .logins => |all| {
                var picker: Picker = .{ .items = .{ .logout = all } };
                errdefer picker.deinit(self.allocator);
                try picker.refilter(self.allocator);
                self.picker = picker;
            },
        }
    }

    /// `/login` with no argument lists the providers; with one it starts that provider's login.
    fn runLoginCommand(self: *Ui, argument: []const u8) foo.io.Error!void {
        const host = self.options.login orelse return self.warn("login is unavailable");
        var provider: [selected_capacity]u8 = undefined;
        if (argument.len > provider.len) return self.warn("provider name is too long");
        @memcpy(provider[0..argument.len], argument);
        const name = provider[0..argument.len];
        self.clearEditor();
        if (name.len == 0) return self.hostText(try host.providers_fn(host.context, self.operation));
        switch (try host.plan_fn(host.context, self.operation, name)) {
            .failed => |message| self.warn(message),
            .api_key => {
                const secret = try self.allocator.create(Secret);
                secret.* = .{ .provider_len = name.len };
                @memcpy(secret.provider[0..name.len], name);
                secret.prompt_len = (std.fmt.bufPrint(&secret.prompt, "API key for {s}: Enter saves, Esc cancels", .{name}) catch unreachable).len;
                self.secret = secret;
            },
            .oauth => self.login = try runtime.Login.start(self.allocator, self.operation, .{ .context = host.context, .run_fn = host.oauth_fn }, name),
        }
    }

    /// Keys while `/login` reads an API key: they edit the hidden buffer, never the editor.
    fn typeSecret(self: *Ui, action: keys.Action) foo.io.Error!void {
        const secret = self.secret.?;
        const bindings = self.options.settings.keys;
        switch (action) {
            .key => |key| {
                if (key == bindings.quit) {
                    self.quit = true;
                } else if (key == bindings.submit) {
                    if (secret.len == 0) return self.warn("type the API key, or press Esc to cancel");
                    var provider: [selected_capacity]u8 = undefined;
                    const name = provider[0..secret.provider_len];
                    @memcpy(name, secret.name());
                    const host = self.options.login.?;
                    const failure = host.put_key_fn(host.context, self.operation, name, secret.bytes[0..secret.len]);
                    self.closeSecret();
                    if (try failure) |message| return self.warn(message);
                    const label = std.fmt.bufPrint(&self.reason, "logged in to {s}", .{name}) catch &self.reason;
                    self.notice = .{ .text = label, .failed = false };
                } else if (key == .escape or key == bindings.cancel) {
                    self.closeSecret();
                    self.notice = .{ .text = "login cancelled", .failed = false };
                }
            },
            .literal => |bytes| {
                // A pasted key often ends in a newline.
                if (std.mem.indexOfScalar(u8, bytes, '\n') != null) return;
                if (bytes.len > secret.bytes.len - secret.len) return self.warn("API key is too long");
                @memcpy(secret.bytes[secret.len..][0..bytes.len], bytes);
                secret.len += bytes.len;
            },
            .edit => |command| if (command == .backspace) {
                const previous = text.previous(secret.bytes[0..secret.len], secret.len);
                std.crypto.secureZero(u8, secret.bytes[previous..secret.len]);
                secret.len = previous;
            },
            .complete, .favorite => {},
        }
    }

    /// What the editor row shows: the prompt, or one bullet per key byte while `/login` reads a key.
    fn shownEditor(self: *const Ui, mask: *[masked_bullets * bullet.len]u8) struct { bytes: []const u8, cursor: usize } {
        const secret = self.secret orelse return .{ .bytes = self.editor.items, .cursor = self.cursor };
        const count = @min(secret.len, masked_bullets);
        for (0..count) |index| @memcpy(mask[index * bullet.len ..][0..bullet.len], bullet);
        return .{ .bytes = mask[0 .. count * bullet.len], .cursor = count * bullet.len };
    }

    const bullet = "•";
    const masked_bullets = 64;

    fn logout(self: *Ui, host: Auth, provider: []const u8) foo.io.Error!void {
        switch (try host.logout_fn(host.context, self.operation, provider)) {
            .failed => |message| self.warn(message),
            .removed => {
                const label = std.fmt.bufPrint(&self.reason, "logged out of {s}", .{provider}) catch &self.reason;
                self.notice = .{ .text = label, .failed = false };
            },
        }
    }

    /// `/mcp` with no argument lists the servers as host text; `/mcp ACTION SERVER` controls one.
    fn runMcpCommand(self: *Ui, argument: []const u8) foo.io.Error!void {
        const host = self.options.mcp orelse return self.warn("MCP is unavailable");
        if (argument.len == 0) {
            const servers = try host.list_fn(host.context, self.operation);
            self.clearEditor();
            if (servers.len == 0) {
                self.notice = .{ .text = "no MCP servers configured", .failed = false };
                return;
            }
            var out: std.Io.Writer.Allocating = .init(self.allocator);
            defer out.deinit();
            writeMcp(&out.writer, servers) catch return error.OutOfMemory;
            return self.hostText(out.written());
        }
        const pair = tokens(argument).?;
        const action = std.meta.stringToEnum(McpAction, pair[0]) orelse
            return self.warn(std.fmt.bufPrint(&self.reason, "usage: {s}", .{spec(.mcp).usage}) catch "usage");
        var id: [selected_capacity]u8 = undefined;
        if (pair[1].len > id.len) return self.warn("server name is too long");
        const server = id[0..pair[1].len];
        @memcpy(server, pair[1]);
        self.clearEditor();
        const result = try host.control_fn(host.context, self.operation, server, action) orelse {
            const label = std.fmt.bufPrint(&self.reason, "unknown MCP server {s}", .{server}) catch "unknown MCP server";
            return self.warn(label);
        };
        const label = std.fmt.bufPrint(&self.reason, "{s}: {s}", .{ server, mcpStateText(result) }) catch &self.reason;
        self.notice = .{ .text = label, .failed = result == .failed };
    }

    fn reload(self: *Ui) foo.io.Error!void {
        const host = self.options.reload orelse return self.warn("reload is unavailable");
        switch (try host.reload_fn(host.context, self.operation)) {
            .failed => |message| self.warn(message),
            .settings => |next| {
                // The host may have freed the previous settings, so nothing reads them from here.
                self.options.input.settings = next.runtime;
                self.options.settings = next.tui;
                self.frame.invalidate();
                self.history.budget.limit = @max(next.runtime.limits.transcript_bytes, self.history.budget.used);
                var qualified: [selected_capacity]u8 = undefined;
                self.setSelected(std.fmt.bufPrint(&qualified, "{s}/{s}", .{ next.provider, next.id }) catch &qualified);
                // Keeps every block when the model is the same one.
                try self.history.convert(self.allocator, next.runtime.model);
                self.notice = .{ .text = "configuration reloaded", .failed = false };
            },
        }
    }

    /// `/model` with no argument opens the picker; with one it switches directly.
    fn runModelCommand(self: *Ui, argument: []const u8) foo.io.Error!void {
        const models = self.options.models orelse {
            self.warn("model switching is unavailable");
            return;
        };
        // `argument` points into the editor, which is cleared before the switch.
        var selection: [selected_capacity]u8 = undefined;
        if (argument.len > selection.len) {
            self.warn("model name is too long");
            return;
        }
        @memcpy(selection[0..argument.len], argument);
        self.clearEditor();
        if (argument.len != 0) return self.switchModel(models, selection[0..argument.len]);
        const all = try models.list_fn(models.context, self.operation);
        var picker: Picker = .{ .items = .{ .model = all } };
        errdefer picker.deinit(self.allocator);
        try picker.refilter(self.allocator);
        picker.seek(self.selectedProvider(), self.selectedId());
        self.picker = picker;
    }

    fn switchModel(self: *Ui, models: Models, selection: []const u8) foo.io.Error!void {
        switch (try models.select_fn(models.context, self.operation, selection)) {
            .failed => |message| self.warn(message),
            .model => |switched| {
                self.options.input.settings.model = switched.model;
                var qualified: [selected_capacity]u8 = undefined;
                self.setSelected(std.fmt.bufPrint(&qualified, "{s}/{s}", .{ switched.provider, switched.id }) catch &qualified);
                try self.history.convert(self.allocator, switched.model);
                const label = std.fmt.bufPrint(&self.reason, "model: {s}", .{self.selected()}) catch &self.reason;
                self.notice = .{ .text = label, .failed = false };
            },
        }
    }

    fn setSelected(self: *Ui, qualified: []const u8) void {
        self.selected_len = @min(qualified.len, selected_capacity);
        @memcpy(self.selected_bytes[0..self.selected_len], qualified[0..self.selected_len]);
    }

    fn selected(self: *const Ui) []const u8 {
        return self.selected_bytes[0..self.selected_len];
    }

    fn selectedProvider(self: *const Ui) []const u8 {
        const qualified = self.selected();
        return qualified[0 .. std.mem.indexOfScalar(u8, qualified, '/') orelse qualified.len];
    }

    fn selectedId(self: *const Ui) []const u8 {
        const qualified = self.selected();
        const slash = std.mem.indexOfScalar(u8, qualified, '/') orelse return "";
        return qualified[slash + 1 ..];
    }

    fn closePicker(self: *Ui) void {
        if (self.picker) |*picker| picker.deinit(self.allocator);
        self.picker = null;
    }

    fn pick(self: *Ui, action: keys.Action) foo.io.Error!void {
        const picker = &self.picker.?;
        const bindings = self.options.settings.keys;
        switch (action) {
            .key => |key| {
                if (key == bindings.quit) {
                    self.quit = true;
                } else if (key == bindings.submit) {
                    const item = picker.highlighted() orelse return;
                    switch (picker.items) {
                        .model => |all| {
                            var qualified: [512]u8 = undefined;
                            const selection = std.fmt.bufPrint(&qualified, "{s}/{s}", .{ all[item].provider, all[item].id }) catch return;
                            self.closePicker();
                            try self.switchModel(self.options.models.?, selection);
                        },
                        .logout => |all| {
                            var provider: [selected_capacity]u8 = undefined;
                            if (all[item].provider.len > provider.len) return self.warn("provider name is too long");
                            const copy = provider[0..all[item].provider.len];
                            @memcpy(copy, all[item].provider);
                            self.closePicker();
                            try self.logout(self.options.auth.?, copy);
                        },
                    }
                } else if (key == .escape or key == bindings.cancel) {
                    self.closePicker();
                }
            },
            .literal => |bytes| {
                if (std.mem.indexOfScalar(u8, bytes, '\n') != null) return;
                if (picker.filter.items.len + bytes.len > 256) return;
                try picker.filter.appendSlice(self.allocator, bytes);
                try picker.refilter(self.allocator);
                picker.cursor = 0;
            },
            .edit => |command| switch (command) {
                .backspace => {
                    const previous = text.previous(picker.filter.items, picker.filter.items.len);
                    picker.filter.shrinkRetainingCapacity(previous);
                    try picker.refilter(self.allocator);
                    picker.cursor = 0;
                },
                .up => picker.cursor -|= 1,
                .down => picker.cursor = @min(picker.cursor + 1, picker.rows.items.len -| 1),
                .page_up => picker.cursor -|= @max(1, self.frame.size.rows -| 3),
                .page_down => picker.cursor = @min(picker.cursor +| @max(1, self.frame.size.rows -| 3), picker.rows.items.len -| 1),
                .home => picker.cursor = 0,
                .end => picker.cursor = picker.rows.items.len -| 1,
                .left, .right, .delete => {},
            },
            .favorite => {
                if (picker.items != .model) return;
                const choice = picker.items.model[picker.highlighted() orelse return];
                const models = self.options.models.?;
                if (try models.favorite_fn(models.context, self.operation, choice.provider, choice.id)) |message| {
                    self.warn(message);
                    return;
                }
                // Relisting replaces the slices `choice` borrows, so keep the key to seek by.
                var provider: [256]u8 = undefined;
                var id: [256]u8 = undefined;
                const provider_copy = provider[0..@min(provider.len, choice.provider.len)];
                const id_copy = id[0..@min(id.len, choice.id.len)];
                @memcpy(provider_copy, choice.provider[0..provider_copy.len]);
                @memcpy(id_copy, choice.id[0..id_copy.len]);
                picker.items = .{ .model = try models.list_fn(models.context, self.operation) };
                try picker.refilter(self.allocator);
                picker.seek(provider_copy, id_copy);
            },
            .complete => {},
        }
    }

    fn insert(self: *Ui, bytes: []const u8) foo.io.Error!void {
        const limit = @min(prompt_capacity, self.history.budget.limit -| runtime.promptBytes(0));
        if (bytes.len > limit - self.editor.items.len) {
            self.warn("Input limit reached");
            return;
        }
        try self.editor.insertSlice(self.allocator, self.cursor, bytes);
        self.cursor += bytes.len;
        self.completion = .{};
    }

    fn edit(self: *Ui, command: keys.Edit) void {
        const bytes = self.editor.items;
        if (self.cursor != 0 and self.cursor < bytes.len) {
            const previous = text.previous(bytes, self.cursor);
            self.cursor = @max(self.cursor, previous + text.cluster(bytes[previous..]).length);
        }
        const start = lineStart(bytes, self.cursor);
        switch (command) {
            .left => self.cursor = text.previous(bytes, self.cursor),
            .right => if (self.cursor < bytes.len) {
                self.cursor += text.cluster(bytes[self.cursor..]).length;
            },
            .home => self.cursor = start,
            .end => self.cursor = lineEnd(bytes, self.cursor),
            .backspace => {
                const previous = text.previous(bytes, self.cursor);
                self.editor.replaceRangeAssumeCapacity(previous, self.cursor - previous, "");
                self.cursor = previous;
                self.completion = .{};
            },
            .delete => if (self.cursor < bytes.len) {
                self.editor.replaceRangeAssumeCapacity(self.cursor, text.cluster(bytes[self.cursor..]).length, "");
                self.completion = .{};
            },
            .up => if (start != 0) {
                const before = lineStart(bytes, start - 1);
                self.cursor = sameColumn(bytes, before, start - 1, self.cursor - start);
            },
            .down => {
                const end = lineEnd(bytes, self.cursor);
                if (end < bytes.len)
                    self.cursor = sameColumn(bytes, end + 1, lineEnd(bytes, end + 1), self.cursor - start);
            },
            .page_up => self.frame.scroll +|= @max(1, self.frame.size.rows -| 3),
            .page_down => self.frame.scroll -|= @max(1, self.frame.size.rows -| 3),
        }
    }

    fn receive(self: *Ui) foo.io.Error!void {
        const active = self.active orelse return;
        const done = active.done.load(.acquire);
        for (0..active.buffer.len) |_| {
            var update: runtime.Update = undefined;
            const count = active.queue.getUncancelable(self.operation.io, (&update)[0..1], 0) catch unreachable;
            if (count == 0) break;
            self.dirty = true;
            switch (update) {
                .text => |*chunk| try self.appendPreview(chunk.bytes[0..chunk.length]),
                .committed => |*stored| {
                    if (stored.message.role == .assistant) self.preview.clearRetainingCapacity();
                    const before = self.log.layout.total;
                    self.project(stored.*) catch |err| {
                        stored.deinit();
                        return err;
                    };
                    if (self.frame.scroll != 0) self.frame.scroll +|= self.log.layout.total - before;
                },
            }
        }
        if (done) {
            self.last = active.outcome;
            self.history.budget = active.budget;
            self.history_incomplete = active.receive_error != null or active.outcome.uncertain_effects or
                active.outcome.reason == .storage_error or active.outcome.reason == .interrupted;
            self.preview.clearRetainingCapacity();
            self.dirty = true;
            self.closeRun();
        }
    }

    /// Shows the flow's URLs and device codes as host text and reports how it ended.
    fn receiveLogin(self: *Ui) foo.io.Error!void {
        const login = self.login orelse return;
        const done = login.done.load(.acquire);
        while (true) {
            var notice: []const u8 = undefined;
            const count = login.queue.getUncancelable(self.operation.io, (&notice)[0..1], 0) catch unreachable;
            if (count == 0) break;
            defer std.heap.smp_allocator.free(notice);
            try self.hostText(notice);
            self.dirty = true;
        }
        if (!done) return;
        switch (login.result) {
            .stored => {
                const label = std.fmt.bufPrint(&self.reason, "logged in to {s}", .{login.name()}) catch &self.reason;
                self.notice = .{ .text = label, .failed = false };
            },
            .cancelled => self.notice = .{ .text = "login cancelled", .failed = false },
            .failed => {
                const message = login.sentence();
                @memcpy(self.reason[0..message.len], message);
                self.warn(self.reason[0..message.len]);
            },
        }
        self.dirty = true;
        self.closeLogin();
    }

    fn project(self: *Ui, stored: runtime.Stored) !void {
        if (stored.result) |result| {
            try self.log.result(result);
        } else try self.log.message(stored.message);
        try self.history.commit(self.allocator, stored);
    }

    fn appendPreview(self: *Ui, bytes: []const u8) !void {
        const remaining = view.preview_bytes - bytes.len;
        if (self.preview.items.len > remaining) {
            const keep = view.recentText(self.preview.items, remaining);
            std.mem.copyForwards(u8, self.preview.items, keep);
            self.preview.shrinkRetainingCapacity(keep.len);
        }
        try self.preview.appendSlice(self.allocator, bytes);
    }

    const Status = struct { label: []const u8, failed: bool = false };

    /// The state label with the current `provider/id` as its suffix, unless the label already
    /// names it. A notice may wrap onto more rows; the ordinary states keep one.
    fn status(self: *Ui) view.StatusView {
        const current = self.state();
        const suffix = if (self.notice != null and !self.notice.?.failed) "" else self.selected();
        return .{ .text = current.label, .suffix = suffix, .failed = current.failed, .wrap = self.notice != null or self.picker != null or self.secret != null or self.completing().len != 0 };
    }

    fn state(self: *Ui) Status {
        if (self.notice) |notice| return .{ .label = notice.text, .failed = notice.failed };
        if (self.secret) |secret| return .{ .label = secret.prompt[0..secret.prompt_len] };
        if (self.picker) |picker| return .{ .label = view.picker_text.get(picker.items).hint };
        if (self.completing().len != 0) return .{ .label = "Tab completes, Enter runs, Esc dismisses" };
        if (self.active) |active| return .{ .label = if (active.cancellation.requested.load(.acquire)) "Cancelling" else "Running" };
        if (self.login) |login| return .{ .label = if (login.cancellation.requested.load(.acquire)) "Cancelling login" else "waiting for login" };
        const outcome = self.last orelse return .{ .label = "Ready" };
        if (outcome.uncertain_effects) return .{ .label = "Interrupted (uncertain tool effects)", .failed = true };
        if (outcome.detail) |detail| {
            if (std.fmt.bufPrint(&self.reason, "{f}", .{detail.reason(self.options.input.settings.model.credential)})) |label|
                return .{ .label = label, .failed = true }
            else |_| {}
        }
        return switch (outcome.reason) {
            .completed => .{ .label = "Completed" },
            .cancelled => .{ .label = "Cancelled" },
            .interrupted => .{ .label = "Interrupted", .failed = true },
            .limit_reached => .{ .label = if (outcome.provider_stop == .output_limit) "Output limit reached" else "Limit reached", .failed = true },
            .provider_error => .{ .label = if (outcome.provider_stop == .refusal) "Provider error (refusal)" else "Provider error", .failed = true },
            .storage_error => .{ .label = "Storage error", .failed = true },
            .host_error => .{ .label = "Host error", .failed = true },
        };
    }
};

/// The `/hotkeys` text: the configured keys, the fixed ones, then the registry.
fn writeHotkeys(writer: *std.Io.Writer, bindings: @FieldType(config.Tui, "keys")) std.Io.Writer.Error!void {
    const keys_shown = [_][2][]const u8{
        .{ @tagName(bindings.submit), "submit the prompt" },
        .{ @tagName(bindings.newline), "insert a newline" },
        .{ @tagName(bindings.cancel), "cancel the run" },
        .{ @tagName(bindings.quit), "quit" },
        .{ "page up, page down", "scroll the transcript" },
        .{ "tab", "complete a command" },
        .{ "arrows, home, end", "move in the editor or the picker" },
        .{ "ctrl+f", "toggle a favorite in the model picker" },
        .{ "escape", "close the picker or the completion list" },
    };
    var labels: [commands.len][64]u8 = undefined;
    var names: [commands.len][]const u8 = undefined;
    var width: usize = 0;
    for (keys_shown) |row| width = @max(width, row[0].len);
    for (commands, 0..) |entry, index| {
        var label: std.Io.Writer = .fixed(&labels[index]);
        try label.writeAll(entry.usage);
        for (entry.names[1..]) |alias| try label.print(", {s}", .{alias});
        names[index] = label.buffered();
        width = @max(width, names[index].len);
    }
    try writer.writeAll("Keys");
    for (keys_shown) |row| {
        try writer.print("\n  {s}", .{row[0]});
        try writer.splatByteAll(' ', width + 2 - row[0].len);
        try writer.writeAll(row[1]);
    }
    try writer.writeAll("\nCommands");
    for (commands, names) |entry, name| {
        try writer.print("\n  {s}", .{name});
        try writer.splatByteAll(' ', width + 2 - name.len);
        try writer.writeAll(entry.summary);
    }
}

fn mcpStateText(state: McpState) []const u8 {
    return switch (state) {
        .not_connected => "not connected",
        .connected => "connected",
        .failed => "failed",
        .disabled => "disabled",
    };
}

/// The `/mcp` text: one row per server with its transport and state.
fn writeMcp(writer: *std.Io.Writer, servers: []const McpServer) std.Io.Writer.Error!void {
    var width: usize = 0;
    for (servers) |server| width = @max(width, server.id.len);
    try writer.writeAll("MCP servers");
    for (servers) |server| {
        try writer.print("\n  {s}", .{server.id});
        try writer.splatByteAll(' ', width + 2 - server.id.len);
        try writer.print("{s:<7}{s}", .{ @tagName(server.transport), mcpStateText(server.state) });
    }
}

fn expectCommand(line: []const u8, command: Command, rest: []const u8) !void {
    const parsed = parseCommand(line) orelse return error.TestExpectedCommand;
    try std.testing.expectEqual(command, parsed.command);
    try std.testing.expectEqualStrings(rest, parsed.rest);
}

test "a command is the first token when it is a registered name" {
    try expectCommand("/model", .model, "");
    try expectCommand("  /model   \n", .model, "");
    try expectCommand("/model pb/m2 ", .model, "pb/m2");
    try expectCommand("/model\tm2", .model, "m2");
    try expectCommand("/model a b", .model, "a b");
    try std.testing.expectEqual(null, parseCommand("/modelx"));
    try std.testing.expectEqual(null, parseCommand("say /model"));
    try std.testing.expectEqual(null, parseCommand("/usr/bin/env is a path"));
    try expectCommand("/quit", .quit, "");
    try expectCommand("/exit", .quit, "");
    try expectCommand(" /hotkeys", .hotkeys, "");
    try expectCommand("/config now", .config, "now");
    try expectCommand("/logout other", .logout, "other");
    try expectCommand("/login anthropic", .login, "anthropic");
    try expectCommand("/mcp disable  work", .mcp, "disable  work");
    try std.testing.expectEqual(null, parseCommand("/exits"));
    try std.testing.expectEqual(null, parseCommand("/"));
}

fn expectCompletions(line: []const u8, expected: []const []const u8) !void {
    const found = completions(line);
    try std.testing.expectEqual(expected.len, found.len);
    for (expected, found.slice()) |name, match| try std.testing.expectEqualStrings(name, match.name);
}

test "a typed command prefix completes to every entry with a name it starts" {
    try expectCompletions("/", &.{ "/model", "/quit", "/hotkeys", "/config", "/logout", "/login", "/copy", "/thinking", "/reload", "/mcp" });
    try expectCompletions("/r", &.{"/reload"});
    try expectCompletions("/mc", &.{"/mcp"});
    try expectCompletions("/m", &.{ "/model", "/mcp" });
    try expectCompletions("/e", &.{"/exit"});
    try expectCompletions("/lo", &.{ "/logout", "/login" });
    try expectCompletions("/logi", &.{"/login"});
    try expectCompletions("/c", &.{ "/config", "/copy" });
    try expectCompletions("/model", &.{"/model"});
    try expectCompletions("  /mo", &.{"/model"});
    try expectCompletions("/model ", &.{});
    try expectCompletions("/zzz", &.{});
    try expectCompletions("say /m", &.{});
    try expectCompletions("", &.{});
}

test "the registry decides which arguments a command takes" {
    try std.testing.expect(spec(.model).accepts(""));
    try std.testing.expect(spec(.model).accepts("pb/m2"));
    try std.testing.expect(!spec(.model).accepts("a b"));
    try std.testing.expect(spec(.quit).accepts(""));
    try std.testing.expect(!spec(.quit).accepts("now"));
    try std.testing.expect(!spec(.config).accepts("x"));
    try std.testing.expect(!spec(.reload).accepts("now"));
    try std.testing.expect(spec(.logout).accepts(""));
    try std.testing.expect(!spec(.logout).accepts("a b"));
    try std.testing.expect(spec(.mcp).accepts(""));
    try std.testing.expect(spec(.mcp).accepts("reconnect work"));
    try std.testing.expect(spec(.mcp).accepts("disable\twork "));
    try std.testing.expect(!spec(.mcp).accepts("work"));
    try std.testing.expect(!spec(.mcp).accepts("disable work now"));
}

test "the mcp text lists each server with its transport and state" {
    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    try writeMcp(&out.writer, &.{
        .{ .id = "pipe", .transport = .stdio, .state = .not_connected },
        .{ .id = "web-search", .transport = .http, .state = .connected },
    });
    try std.testing.expectEqualStrings(
        \\MCP servers
        \\  pipe        stdio  not connected
        \\  web-search  http   connected
    , out.written());
}

test "every command and alias appears in the hotkeys text" {
    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    try writeHotkeys(&out.writer, .{ .submit = .@"ctrl+enter" });
    const written = out.written();
    try std.testing.expect(std.mem.indexOf(u8, written, "ctrl+enter") != null);
    for (commands) |entry| {
        try std.testing.expect(std.mem.indexOf(u8, written, entry.usage) != null);
        for (entry.names) |name| try std.testing.expect(std.mem.indexOf(u8, written, name) != null);
    }
}

fn lineStart(bytes: []const u8, cursor: usize) usize {
    return if (std.mem.lastIndexOfScalar(u8, bytes[0..cursor], '\n')) |newline| newline + 1 else 0;
}

fn lineEnd(bytes: []const u8, cursor: usize) usize {
    return if (std.mem.findScalar(u8, bytes[cursor..], '\n')) |newline| cursor + newline else bytes.len;
}

fn sameColumn(bytes: []const u8, start: usize, end: usize, offset: usize) usize {
    var position = start;
    while (position < end) {
        const next = position + text.cluster(bytes[position..end]).length;
        if (next - start > offset) break;
        position = next;
    }
    return position;
}

fn interactive(a: std.mem.Allocator, operation: foo.io.Context, options: Options, native: *terminal.Terminal, no_color: bool) foo.io.Error!?foo.events.Outcome {
    var frame = try view.Frame.init(a);
    const log = view.Log.init(a) catch |err| {
        frame.deinit();
        return err;
    };
    var ui: Ui = .{
        .allocator = a,
        .options = options,
        .operation = operation,
        .history = .{ .budget = .{ .limit = options.input.settings.limits.transcript_bytes } },
        .log = log,
        .frame = frame,
        .next_run = @backingInt(options.input.run),
    };
    defer ui.history.deinit(a);
    defer ui.log.deinit();
    defer ui.frame.deinit();
    defer ui.editor.deinit(a);
    defer ui.preview.deinit(a);
    defer ui.closeRun();
    defer ui.closePicker();
    defer ui.closeSecret();
    defer ui.closeLogin();
    defer if (ui.clipboard) |bytes| a.free(bytes);
    ui.setSelected(options.selected);
    for (options.input.messages) |message| {
        try ui.history.budget.take(runtime.messageBytes(message));
        try ui.log.message(message);
    }
    try ui.history.messages.appendSlice(a, options.input.messages);

    var writer: runtime.Writer = .{};
    var output: std.ArrayList(u8) = .empty;
    defer output.deinit(a);
    var writing = try writer.start(operation.io, native);
    defer {
        writer.queue.close(operation.io);
        writing.cancel(operation.io);
    }

    var parser: keys.Parser = .{};
    var bytes: [4096]u8 = undefined;
    var next_frame: u64 = 0;
    var next_size: u64 = 0;
    var size: view.Frame.Size = .{ .columns = 0, .rows = 1 };
    while (!ui.quit) {
        try operation.check();
        const now = operation.clock.now();
        if (now >= next_size) {
            const measured = native.size() catch return error.IoFailure;
            const actual: view.Frame.Size = .{
                .columns = @min(view.max_columns, measured.columns -| 1),
                .rows = std.math.clamp(measured.rows, 1, view.max_rows),
            };
            if (!std.meta.eql(actual, size)) {
                size = actual;
                ui.log.resize(size.columns);
                ui.dirty = true;
            }
            next_size = now +| 30;
        }
        try ui.receive();
        try ui.receiveLogin();
        switch (writer.status.load(.acquire)) {
            .failed => return error.IoFailure,
            .pending => {},
            .idle, .rejected => |written| if (ui.clipboard_sent) {
                ui.copied(written == .idle);
            } else if (ui.clipboard) |sequence| {
                writer.sendClipboard(operation.io, sequence);
                ui.clipboard_sent = true;
            } else if (ui.dirty and now >= next_frame) {
                const status = ui.status();
                output.clearRetainingCapacity();
                const picker: ?view.PickerView = if (ui.picker) |*picker| .{
                    .items = picker.items,
                    .rows = picker.rows.items,
                    .filter = picker.filter.items,
                    .cursor = picker.cursor,
                    .scroll = &picker.scroll,
                    .current = ui.selected(),
                } else null;
                const matches = ui.completing();
                var completion_rows: [commands.len]view.CompletionRow = undefined;
                for (matches.slice(), completion_rows[0..matches.len]) |match, *row| {
                    const entry = commands[match.spec];
                    row.* = .{ .name = match.name, .argument = entry.usage[entry.names[0].len..], .summary = entry.summary };
                }
                const completion: ?view.CompletionView = if (matches.len != 0) .{
                    .rows = completion_rows[0..matches.len],
                    .cursor = @min(ui.completion.cursor, matches.len - 1),
                } else null;
                var mask: [Ui.masked_bullets * Ui.bullet.len]u8 = undefined;
                const shown = ui.shownEditor(&mask);
                try ui.frame.render(&output, size, &ui.log, ui.preview.items, shown.bytes, shown.cursor, status, picker, completion, if (no_color) null else ui.options.settings.colors);
                if (output.items.len != 0) writer.send(operation.io, output.items);
                ui.dirty = false;
                next_frame = now +| frame_interval_ms;
            },
        }
        switch (native.read(&bytes, poll_ms) catch return error.IoFailure) {
            .bytes => |count| for (bytes[0..count]) |byte| {
                if (ui.quit) break;
                try parser.feed(byte, operation.clock.now(), &ui);
            },
            .timeout => try parser.idle(operation.clock.now(), &ui),
            .eof => break,
            .terminated => return error.Cancelled,
        }
    }
    try ui.receive();
    if (ui.active != null) return .{ .reason = .cancelled };
    return ui.last;
}

const Plain = struct {
    output: std.Io.File,
    last: ?u8 = null,

    fn emit(context: *anyopaque, operation: foo.io.Context, event: foo.events.Event) foo.io.Error!void {
        const self: *Plain = @ptrCast(@alignCast(context));
        if (event.data != .message_committed) return;
        const message = event.data.message_committed.message;
        if (message.role != .assistant) return;
        var buffer: [4096]u8 = undefined;
        var length: usize = 0;
        for (message.blocks) |block| {
            if (block != .text) continue;
            var bytes = block.text;
            while (bytes.len != 0) {
                const cluster = text.cluster(bytes);
                bytes = bytes[cluster.length..];
                const safe = if (cluster.line_break) "\n" else cluster.display;
                if (safe.len == 0) continue;
                if (safe.len > buffer.len - length) {
                    try write(self.output, operation, buffer[0..length]);
                    length = 0;
                }
                @memcpy(buffer[length..][0..safe.len], safe);
                length += safe.len;
                self.last = safe[safe.len - 1];
            }
        }
        try write(self.output, operation, buffer[0..length]);
    }
};

fn runPlain(a: std.mem.Allocator, operation: foo.io.Context, options: Options, streams: Streams) foo.io.Error!?foo.events.Outcome {
    var limits: foo.io.Budget = .{ .limit = options.input.settings.limits.transcript_bytes };
    for (options.input.messages) |message| try limits.take(runtime.messageBytes(message));
    const limit = limits.limit - limits.used -| runtime.promptBytes(0);
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(a);
    var buffer: [4096]u8 = undefined;
    while (true) {
        try operation.check();
        const capacity = @min(buffer.len, (limit - bytes.items.len) +| 1);
        const count = streams.input.readStreaming(operation.io, &.{buffer[0..capacity]}) catch |err| switch (err) {
            error.EndOfStream => break,
            error.Canceled => return error.Cancelled,
            else => return error.IoFailure,
        };
        if (count > limit - bytes.items.len) return error.LimitExceeded;
        try bytes.appendSlice(a, buffer[0..count]);
    }
    if (bytes.items.len == 0 or !std.unicode.utf8ValidateSlice(bytes.items)) return error.InvalidInput;
    var invocation = options.input;
    const block: foo.provider.Block = .{ .text = bytes.items };
    const messages = try a.alloc(foo.provider.Message, invocation.messages.len + 1);
    defer a.free(messages);
    @memcpy(messages[0..invocation.messages.len], invocation.messages);
    messages[invocation.messages.len] = .{ .role = .user, .blocks = (&block)[0..1] };
    invocation.messages = messages;
    var projection: Plain = .{ .output = streams.output };
    const outcome = try options.runner.run_fn(options.runner.context, a, operation, invocation, .{ .context = &projection, .emit_fn = Plain.emit });
    if (projection.last) |last| {
        if (last != '\n') try write(projection.output, operation, "\n");
    }
    return outcome;
}

fn write(output: std.Io.File, operation: foo.io.Context, bytes: []const u8) foo.io.Error!void {
    try operation.check();
    output.writeStreamingAll(operation.io, bytes) catch |err| switch (err) {
        error.BrokenPipe => return error.Disconnected,
        error.Canceled => return error.Cancelled,
        else => return error.IoFailure,
    };
}

test "a conversion frees the replay payloads it drops and charges what stays" {
    var counting = std.testing.FailingAllocator.init(std.testing.allocator, .{});
    const a = counting.allocator();
    const model: foo.config.Model = .{ .family = .openai_chat, .endpoint = "https://a.invalid/v1", .id = "a" };
    const other: foo.config.Model = .{ .family = .openai_chat, .endpoint = "https://b.invalid/v1", .id = "b" };
    var history: History = .{ .budget = .{ .limit = 1 << 20 } };
    defer history.deinit(a);
    const payload: [4096]u8 = @splat('r');
    for (0..3) |_| {
        var arena = std.heap.ArenaAllocator.init(a);
        errdefer arena.deinit();
        const message = try foo.provider.copyMessage(arena.allocator(), .{ .role = .assistant, .blocks = &.{
            .{ .text = "visible" },
            .{ .replay = .{ .family = model.family, .endpoint = model.endpoint, .model = model.id, .bytes = &payload } },
        } });
        try history.budget.take(runtime.messageBytes(message));
        try history.commit(a, .{ .arena = arena, .message = message });
    }
    const before_live = counting.allocated_bytes - counting.freed_bytes;
    const before_used = history.budget.used;

    try history.convert(a, other);
    try std.testing.expectEqual(@as(usize, 3), history.messages.items.len);
    for (history.messages.items) |message| try std.testing.expectEqual(@as(usize, 1), message.blocks.len);
    var used: usize = 0;
    for (history.messages.items) |message| used += runtime.messageBytes(message);
    try std.testing.expectEqual(used, history.budget.used);
    try std.testing.expect(history.budget.used + 3 * payload.len <= before_used);
    // The dropped payloads are gone from memory, not only from the budget.
    const after_live = counting.allocated_bytes - counting.freed_bytes;
    try std.testing.expect(after_live + 3 * payload.len <= before_live);
}

test {
    _ = keys;
}
