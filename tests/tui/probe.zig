const std = @import("std");
const foo = @import("foo");
const core = @import("core");
const tui = @import("tui");

pub fn main(init: std.process.Init) !void {
    var arguments = try std.process.Args.Iterator.initAllocator(init.minimal.args, init.gpa);
    defer arguments.deinit();
    _ = arguments.skip();
    var fixture: Fixture = .{
        .marker = init.environ_map.get("FOO_TUI_TEST_MARKER"),
    };
    var models: Models = .{ .allocator = init.gpa };
    defer models.deinit();
    var logins: Logins = .{};
    var login: LoginFixture = .{
        .marker = init.environ_map.get("FOO_TUI_TEST_KEY_FILE"),
        .release = init.environ_map.get("FOO_TUI_TEST_LOGIN_RELEASE"),
    };
    var thinking: Thinking = .{ .models = &models };
    var servers: Servers = .{};
    var reloads: Reloads = .{};
    const cancellation: foo.io.Cancellation = .{};
    var clock = init.io;
    const context: foo.io.Context = .{
        .io = init.io,
        .cancellation = &cancellation,
        .clock = .{ .context = &clock, .now_fn = now },
    };
    var engine: core.Engine = .{};
    var options: tui.Options = .{
        .runner = engine.runner(),
        .input = .{
            .session = @fromBackingInt(@intCast(1)),
            .run = @fromBackingInt(@intCast(1)),
            .settings = .{
                .model = .{ .family = .openai_responses, .endpoint = "https://fixture.invalid", .id = "fixture" },
                .cwd = ".",
            },
            .messages = &.{},
            .tools = .{ .context = &fixture, .declarations = &declarations, .invoke_fn = Fixture.invoke },
            .services = .{ .provider = .{ .context = &fixture, .stream_fn = Fixture.reply } },
        },
        .environ = init.environ_map,
        .selected = "fixture/fixture",
        .models = models.interface(),
        .config = .{ .context = &fixture, .json_fn = configJson },
        .auth = logins.interface(),
        .login = login.interface(),
        .thinking = thinking.interface(),
        .mcp = servers.interface(),
        .reload = reloads.interface(),
    };
    while (arguments.next()) |argument| {
        if (std.mem.eql(u8, argument, "--keys")) {
            options.settings.keys = .{ .submit = .@"ctrl+enter", .newline = .enter, .cancel = .@"ctrl+d", .quit = .@"ctrl+c" };
            options.settings.colors = .{ .assistant = .green, .tool = .magenta, .@"error" = .bright_red, .status = .cyan };
        } else if (std.mem.eql(u8, argument, "--plain")) {
            options.plain = true;
        } else if (std.mem.eql(u8, argument, "--no-color")) {
            options.no_color = true;
        } else if (std.mem.eql(u8, argument, "--small-budget")) {
            options.input.settings.limits.transcript_bytes = 1024;
        } else if (std.mem.eql(u8, argument, "--anthropic")) {
            options.input.settings.model.family = .anthropic_messages;
        } else if (std.mem.eql(u8, argument, "--no-models")) {
            options.models = null;
        } else if (std.mem.eql(u8, argument, "--many-models")) {
            models.many = true;
        } else if (std.mem.eql(u8, argument, "--favorites-malformed")) {
            models.malformed = true;
        } else if (std.mem.eql(u8, argument, "--favorites-unwritable")) {
            models.unwritable = true;
        } else if (std.mem.eql(u8, argument, "--no-ready-models")) {
            models.none_ready = true;
        } else if (std.mem.eql(u8, argument, "--no-config")) {
            options.config = null;
        } else if (std.mem.eql(u8, argument, "--no-reload")) {
            options.reload = null;
        } else if (std.mem.eql(u8, argument, "--reload-fails")) {
            reloads.fails = true;
        } else if (std.mem.eql(u8, argument, "--no-mcp")) {
            options.mcp = null;
        } else if (std.mem.eql(u8, argument, "--no-mcp-servers")) {
            servers.none = true;
        } else if (std.mem.eql(u8, argument, "--no-auth")) {
            options.auth = null;
        } else if (std.mem.eql(u8, argument, "--no-login")) {
            options.login = null;
        } else if (std.mem.eql(u8, argument, "--no-thinking")) {
            options.thinking = null;
        } else if (std.mem.eql(u8, argument, "--thinking-journal-fails")) {
            thinking.fail = true;
        } else if (std.mem.eql(u8, argument, "--long-login")) {
            logins.stored[logins.count] = .{ .provider = &long_provider, .method = .api_key, .detail = "no expiry" };
            logins.count += 1;
        } else return error.InvalidArgument;
    }
    models.current = options.input.settings.model;
    const outcome = tui.run(init.gpa, context, options) catch |err| switch (err) {
        error.Cancelled => std.process.exit(130),
        error.LimitExceeded => std.process.exit(2),
        else => return err,
    };
    if (options.plain) {
        if (outcome) |result| {
            if (result.reason != .completed) std.process.exit(1);
        }
    }
}

fn now(context: *anyopaque) u64 {
    const io: *std.Io = @ptrCast(@alignCast(context));
    return @intCast(@max(0, std.Io.Clock.awake.now(io.*).toMilliseconds()));
}

fn configJson(_: *anyopaque, operation: foo.io.Context) foo.io.Error![]const u8 {
    try operation.check();
    return "{\n  \"selected\": {\n    \"provider\": \"fixture\",\n    \"model\": \"fixture\"\n  },\n  \"credential\": \"[redacted]\"\n}";
}

const declarations = [_]foo.tool.Declaration{.{
    .identity = .{ .backend = "fixture", .name = "fixture" },
    .spec = .{ .name = "fixture", .description = "Fixture tool", .schema_json = "{}" },
    .generation = 1,
}};

const Fixture = struct {
    marker: ?[]const u8,
    tool_number: usize = 0,

    fn note(self: *const Fixture, io: std.Io, bytes: []const u8) void {
        const path = self.marker orelse return;
        const protection = io.swapCancelProtection(.blocked);
        defer _ = io.swapCancelProtection(protection);
        std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = bytes }) catch @panic("fixture marker write failed");
    }

    fn reply(
        context: *anyopaque,
        a: std.mem.Allocator,
        operation: foo.io.Context,
        request: foo.provider.Request,
        sink: foo.provider.Sink,
        delivery: *foo.io.Delivery,
    ) foo.provider.Error!foo.provider.Response {
        const self: *Fixture = @ptrCast(@alignCast(context));
        delivery.* = .possibly_sent;
        const last = request.messages[request.messages.len - 1];
        if (last.role == .tool) return finish(a, operation, sink, "tool complete");
        const prompt = last.blocks[0].text;
        if (std.mem.eql(u8, prompt, "slow")) {
            self.note(operation.io, "started");
            const answer = slow(a, operation, sink) catch |err| {
                self.note(operation.io, "stopped");
                return err;
            };
            self.note(operation.io, "completed");
            return response(a, answer);
        }
        if (std.mem.eql(u8, prompt, "pressure")) {
            self.note(operation.io, "started");
            defer self.note(operation.io, "stopped");
            const chunk = "pressure: 0123456789abcdefghijklmnopqrstuvwxyz\n";
            while (true) {
                try sink.emit(operation, .{ .text = chunk });
                try sleep(operation, 2);
            }
        }
        if (std.mem.eql(u8, prompt, "tools")) {
            self.tool_number += 1;
            const id = if (self.tool_number == 1) "fixture-call" else try std.fmt.allocPrint(a, "fixture-call-{d}", .{self.tool_number});
            const blocks = try a.dupe(foo.provider.Block, &.{.{ .tool_call = .{
                .id = id,
                .name = "fixture",
                .arguments_json = "{}",
            } }});
            return .{ .message = .{ .role = .assistant, .blocks = blocks }, .stop = .tool_use };
        }
        if (std.mem.eql(u8, prompt, "failure")) {
            try sink.emit(operation, .{ .text = "provisional only" });
            try sleep(operation, 200);
            if (sink.failure) |failure| failure.status = 400;
            return error.Rejected;
        }
        if (std.mem.eql(u8, prompt, "controls"))
            return finish(a, operation, sink, "safe-start\x1b]2;fixture-title\x07\xc2\x9b31m\x1b[6nsafe-end");
        if (std.mem.eql(u8, prompt, "long")) {
            var answer: std.ArrayList(u8) = .empty;
            for (0..200) |index| {
                var buf: [40]u8 = undefined;
                const line = std.fmt.bufPrint(&buf, "line {d:0>3} 界 é 👩‍💻\n", .{index}) catch unreachable;
                try answer.appendSlice(a, line);
            }
            for (0..96) |_| try answer.appendSlice(a, "界é👩‍💻");
            try answer.appendSlice(a, "\nlong end");
            return finish(a, operation, sink, answer.items);
        }
        if (std.mem.eql(u8, prompt, "history")) {
            var user_count: usize = 0;
            var existing_tools: usize = 0;
            for (request.messages[0 .. request.messages.len - 1]) |message| {
                user_count += @intFromBool(message.role == .user);
                existing_tools += @intFromBool(message.role == .tool);
            }
            const answer = try std.fmt.allocPrint(a, "history: {d} previous prompts, {d} tool results", .{ user_count, existing_tools });
            return finish(a, operation, sink, answer);
        }
        if (std.mem.eql(u8, prompt, "which")) {
            var replay_count: usize = 0;
            for (request.messages) |message| for (message.blocks) |block| {
                replay_count += @intFromBool(block == .replay);
            };
            return finish(a, operation, sink, try std.fmt.allocPrint(a, "model: {s} at {s}, {d} replay blocks", .{ request.model.id, request.model.endpoint, replay_count }));
        }
        if (std.mem.eql(u8, prompt, "level")) {
            const level = if (request.model.reasoning) |value| @tagName(value) else "unset";
            return finish(a, operation, sink, try std.fmt.allocPrint(a, "level: {s} on {s}", .{ level, request.model.id }));
        }
        if (std.mem.eql(u8, prompt, "replay")) {
            const blocks = try a.dupe(foo.provider.Block, &.{
                .{ .text = "replayed" },
                .{ .replay = .{ .family = request.model.family, .endpoint = request.model.endpoint, .model = request.model.id, .bytes = "opaque" } },
            });
            try sink.emit(operation, .{ .text = "replayed" });
            return .{ .message = .{ .role = .assistant, .blocks = blocks }, .stop = .end_turn };
        }
        return finish(a, operation, sink, try std.fmt.allocPrint(a, "answer: {s}", .{prompt}));
    }

    fn invoke(_: *anyopaque, _: std.mem.Allocator, operation: foo.io.Context, call: foo.tool.Invocation) foo.io.Error!foo.tool.Result {
        try sleep(operation, 180);
        return .{
            .call_id = call.call.id,
            .status = .success,
            .effect = .observed,
            .content = "fixture output",
        };
    }
};

fn sleep(operation: foo.io.Context, milliseconds: u64) foo.io.Error!void {
    const until = operation.clock.now() +| milliseconds;
    while (operation.clock.now() < until) {
        try operation.check();
        std.Io.sleep(operation.io, .fromMilliseconds(5), .awake) catch return error.Cancelled;
    }
}

fn slow(a: std.mem.Allocator, operation: foo.io.Context, sink: foo.provider.Sink) foo.provider.Error![]const u8 {
    var message: std.ArrayList(u8) = .empty;
    for (1..21) |index| {
        var buf: [40]u8 = undefined;
        const chunk = std.fmt.bufPrint(&buf, "slow chunk {d}\n", .{index}) catch unreachable;
        try sink.emit(operation, .{ .text = chunk });
        try message.appendSlice(a, chunk);
        try sleep(operation, 150);
    }
    return message.items;
}

fn finish(a: std.mem.Allocator, operation: foo.io.Context, sink: foo.provider.Sink, answer: []const u8) foo.provider.Error!foo.provider.Response {
    try sink.emit(operation, .{ .text = answer });
    return response(a, answer);
}

fn response(a: std.mem.Allocator, answer: []const u8) foo.provider.Error!foo.provider.Response {
    const blocks = try a.dupe(foo.provider.Block, &.{.{ .text = answer }});
    return .{ .message = .{ .role = .assistant, .blocks = blocks }, .stop = .end_turn };
}

/// A scripted `tui.Models`: three ready models (one marked current), favorites kept in memory.
const Models = struct {
    allocator: std.mem.Allocator,
    arena: ?std.heap.ArenaAllocator = null,
    /// The last switch result, which the UI borrows until the next switch.
    retained: ?std.heap.ArenaAllocator = null,
    favorites: std.ArrayList([]const u8) = .empty,
    many: bool = false,
    malformed: bool = false,
    /// Toggles fail at save time, so the picker must not show them.
    unwritable: bool = false,
    none_ready: bool = false,
    selects: usize = 0,
    /// The model of the last switch, which `/thinking` changes as the host does.
    current: foo.config.Model = undefined,

    const catalog = [_]tui.Choice{
        .{ .provider = "fixture", .id = "fixture", .name = "Fixture model", .context = "200K" },
        .{ .provider = "fixture", .id = "fixture-mini", .name = "Fixture Mini", .context = "128K" },
        .{ .provider = "other", .id = "big", .name = "Other Big", .context = "1M" },
    };

    fn deinit(self: *Models) void {
        for (self.favorites.items) |item| self.allocator.free(item);
        self.favorites.deinit(self.allocator);
        if (self.arena) |*arena| arena.deinit();
        if (self.retained) |*arena| arena.deinit();
    }

    fn interface(self: *Models) tui.Models {
        return .{ .context = self, .list_fn = list, .select_fn = select, .favorite_fn = favorite };
    }

    fn liked(self: *const Models, provider: []const u8, id: []const u8) bool {
        for (self.favorites.items) |item| {
            if (item.len == provider.len + 1 + id.len and std.mem.startsWith(u8, item, provider) and std.mem.endsWith(u8, item, id)) return true;
        }
        return false;
    }

    fn scratch(self: *Models) std.mem.Allocator {
        if (self.arena) |*arena| arena.deinit();
        self.arena = .init(self.allocator);
        return self.arena.?.allocator();
    }

    fn list(raw: *anyopaque, operation: foo.io.Context) foo.io.Error![]const tui.Choice {
        const self: *Models = @ptrCast(@alignCast(raw));
        try operation.check();
        const a = self.scratch();
        var pinned: std.ArrayList(tui.Choice) = .empty;
        var rest: std.ArrayList(tui.Choice) = .empty;
        const count: usize = if (self.none_ready) 0 else if (self.many) 60 else catalog.len;
        for (0..count) |index| {
            var choice = catalog[index % catalog.len];
            if (index >= catalog.len) {
                choice.id = try std.fmt.allocPrint(a, "model-{d:0>2}", .{index});
                choice.name = try std.fmt.allocPrint(a, "Generated {d}", .{index});
            }
            choice.favorite = self.liked(choice.provider, choice.id);
            try (if (choice.favorite) &pinned else &rest).append(a, choice);
        }
        try pinned.appendSlice(a, rest.items);
        return pinned.items;
    }

    fn select(raw: *anyopaque, operation: foo.io.Context, text: []const u8) foo.io.Error!tui.Switch {
        const self: *Models = @ptrCast(@alignCast(raw));
        try operation.check();
        if (self.retained) |*arena| arena.deinit();
        self.retained = .init(self.allocator);
        const a = self.retained.?.allocator();
        self.selects += 1;
        const slash = std.mem.indexOfScalar(u8, text, '/');
        const provider = if (slash) |at| text[0..at] else "fixture";
        const id = if (slash) |at| text[at + 1 ..] else text;
        if (std.mem.eql(u8, provider, "locked")) return .{ .failed = "no credential for locked. Run foo auth login locked or set LOCKED_API_KEY" };
        for (catalog) |choice| {
            if (!std.mem.eql(u8, choice.provider, provider) or !std.mem.eql(u8, choice.id, id)) continue;
            const owned_provider = try a.dupe(u8, provider);
            const owned_id = try a.dupe(u8, id);
            self.current = .{
                .family = if (std.mem.eql(u8, provider, "other")) .anthropic_messages else .openai_responses,
                .endpoint = try std.fmt.allocPrint(a, "https://{s}.invalid", .{provider}),
                .id = owned_id,
                .reasoning = self.current.reasoning,
            };
            return .{ .model = .{
                .model = self.current,
                .provider = owned_provider,
                .id = owned_id,
            } };
        }
        return .{ .failed = try std.fmt.allocPrint(a, "unknown model {s}/{s}", .{ provider, id }) };
    }

    fn favorite(raw: *anyopaque, operation: foo.io.Context, provider: []const u8, id: []const u8) foo.io.Error!?[]const u8 {
        const self: *Models = @ptrCast(@alignCast(raw));
        try operation.check();
        if (self.malformed) return "favorites file is malformed: /fixture/favorites.json";
        if (self.unwritable) return "could not write: /fixture/favorites.json";
        for (self.favorites.items, 0..) |item, index| {
            if (item.len == provider.len + 1 + id.len and std.mem.startsWith(u8, item, provider) and std.mem.endsWith(u8, item, id)) {
                self.allocator.free(self.favorites.orderedRemove(index));
                return null;
            }
        }
        try self.favorites.append(self.allocator, try std.mem.concat(self.allocator, u8, &.{ provider, "/", id }));
        return null;
    }
};

/// A scripted `tui.Auth`: two stored logins, removed in memory.
const Logins = struct {
    stored: [3]tui.Login = .{
        .{ .provider = "fixture", .method = .api_key, .detail = "no expiry" },
        .{ .provider = "other", .method = .oauth, .detail = "expires in 3h" },
        undefined,
    },
    count: usize = 2,
    message: [300]u8 = undefined,

    fn interface(self: *Logins) tui.Auth {
        return .{ .context = self, .list_fn = list, .logout_fn = logout };
    }

    fn list(raw: *anyopaque, operation: foo.io.Context) foo.io.Error!tui.Logins {
        const self: *Logins = @ptrCast(@alignCast(raw));
        try operation.check();
        return .{ .logins = self.stored[0..self.count] };
    }

    fn logout(raw: *anyopaque, operation: foo.io.Context, provider: []const u8) foo.io.Error!tui.Logout {
        const self: *Logins = @ptrCast(@alignCast(raw));
        try operation.check();
        for (self.stored[0..self.count], 0..) |login, index| {
            if (!std.mem.eql(u8, login.provider, provider)) continue;
            std.mem.copyForwards(tui.Login, self.stored[index .. self.count - 1], self.stored[index + 1 .. self.count]);
            self.count -= 1;
            return .removed;
        }
        return .{ .failed = std.fmt.bufPrint(&self.message, "not logged in to {s}", .{provider}) catch "not logged in" };
    }
};

const long_provider: [300]u8 = @splat('x');

/// A scripted `tui.LoginHost`: `fixture` takes an API key, which goes to `marker` so a test can
/// check the bytes arrived; `locked` cannot be stored. `oauth` shows a URL, then logs in once the
/// `release` file exists (or after a short timer without one) unless cancelled first; `denied`
/// shows a device code and fails.
const LoginFixture = struct {
    marker: ?[]const u8,
    release: ?[]const u8,
    message: [300]u8 = undefined,

    fn interface(self: *LoginFixture) tui.LoginHost {
        return .{ .context = self, .providers_fn = providers, .plan_fn = plan, .put_key_fn = putKey, .oauth_fn = oauth };
    }

    fn providers(_: *anyopaque, operation: foo.io.Context) foo.io.Error![]const u8 {
        try operation.check();
        return "PROVIDER  LOGIN\nfixture   api-key\nlocked    api-key";
    }

    fn plan(raw: *anyopaque, operation: foo.io.Context, provider: []const u8) foo.io.Error!tui.LoginPlan {
        const self: *LoginFixture = @ptrCast(@alignCast(raw));
        try operation.check();
        if (std.mem.eql(u8, provider, "fixture") or std.mem.eql(u8, provider, "locked")) return .api_key;
        if (std.mem.eql(u8, provider, "oauth") or std.mem.eql(u8, provider, "denied")) return .oauth;
        return .{ .failed = std.fmt.bufPrint(&self.message, "unknown provider {s}. Run /login to list providers", .{provider}) catch "unknown provider" };
    }

    fn putKey(raw: *anyopaque, operation: foo.io.Context, provider: []const u8, key: []const u8) foo.io.Error!?[]const u8 {
        const self: *LoginFixture = @ptrCast(@alignCast(raw));
        try operation.check();
        if (std.mem.eql(u8, provider, "locked")) return "cannot use authentication store in /fixture: UnsafeStore";
        const path = self.marker orelse return null;
        std.Io.Dir.cwd().writeFile(operation.io, .{ .sub_path = path, .data = key }) catch return error.IoFailure;
        return null;
    }

    fn oauth(raw: *anyopaque, a: std.mem.Allocator, operation: foo.io.Context, provider: []const u8, notices: tui.LoginNotices) foo.io.Error!?[]const u8 {
        if (std.mem.eql(u8, provider, "denied")) {
            try notices.show(operation, "Open https://fixture.invalid/device and enter code ABCD-1234");
            return try std.fmt.allocPrint(a, "login for {s} was not completed", .{provider});
        }
        const self: *LoginFixture = @ptrCast(@alignCast(raw));
        try notices.show(operation, "Open this URL to log in:\n  https://fixture.invalid/authorize?state=1");
        const path = self.release orelse {
            try sleep(operation, 300);
            return null;
        };
        while (true) {
            try sleep(operation, 20);
            if (std.Io.Dir.cwd().access(operation.io, path, .{})) |_| return null else |_| {}
        }
    }
};

/// A scripted `tui.Thinking`: sets the level on the UI's current model, as the host does.
const Thinking = struct {
    models: *Models,
    fail: bool = false,

    fn interface(self: *Thinking) tui.Thinking {
        return .{ .context = self, .set_fn = set };
    }

    fn set(raw: *anyopaque, operation: foo.io.Context, level: foo.config.Reasoning) foo.io.Error!tui.Thought {
        const self: *Thinking = @ptrCast(@alignCast(raw));
        try operation.check();
        if (self.fail) return .{ .failed = "the journal rejected the reasoning record" };
        self.models.current.reasoning = level;
        return .{ .model = self.models.current };
    }
};

/// A scripted `tui.Mcp`: two servers that connect on reconnect, except `broken`, which fails.
const Servers = struct {
    none: bool = false,
    rows: [3]tui.McpServer = .{
        .{ .id = "pipe", .transport = .stdio, .state = .not_connected },
        .{ .id = "web", .transport = .http, .state = .not_connected },
        .{ .id = "broken", .transport = .stdio, .state = .not_connected },
    },

    fn interface(self: *Servers) tui.Mcp {
        return .{ .context = self, .list_fn = list, .control_fn = control };
    }

    fn list(raw: *anyopaque, operation: foo.io.Context) foo.io.Error![]const tui.McpServer {
        const self: *Servers = @ptrCast(@alignCast(raw));
        try operation.check();
        return if (self.none) &.{} else &self.rows;
    }

    fn control(raw: *anyopaque, operation: foo.io.Context, id: []const u8, action: tui.McpAction) foo.io.Error!?tui.McpState {
        const self: *Servers = @ptrCast(@alignCast(raw));
        try operation.check();
        const row = for (&self.rows) |*row| {
            if (std.mem.eql(u8, row.id, id)) break row;
        } else return null;
        row.state = switch (action) {
            .disable => .disabled,
            .enable => if (row.state == .disabled) .not_connected else row.state,
            .reconnect => if (row.state == .disabled) .disabled else if (std.mem.eql(u8, id, "broken")) .failed else .connected,
        };
        return row.state;
    }
};

/// A scripted `tui.Reload`: the files now say assistant yellow, status cyan, quit Ctrl+Q, and another
/// endpoint.
const Reloads = struct {
    fails: bool = false,

    fn interface(self: *Reloads) tui.Reload {
        return .{ .context = self, .reload_fn = reload };
    }

    fn reload(raw: *anyopaque, operation: foo.io.Context) foo.io.Error!tui.Reloaded {
        const self: *Reloads = @ptrCast(@alignCast(raw));
        try operation.check();
        if (self.fails) return .{ .failed = "config invalid_json from file at /fixture/.foo/config.json" };
        return .{ .settings = .{
            .runtime = .{
                .model = .{ .family = .openai_responses, .endpoint = "https://reloaded.invalid", .id = "fixture" },
                .cwd = ".",
            },
            .tui = .{ .keys = .{ .quit = .@"ctrl+q" }, .colors = .{ .assistant = .yellow, .status = .cyan } },
            .provider = "fixture",
            .id = "fixture",
        } };
    }
};
