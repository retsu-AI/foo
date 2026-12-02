//! Rows for `foo models`. Merges user `models` over the built-in catalog in one place, so the TUI
//! `/model` picker can reuse it.
const std = @import("std");
const foo = @import("foo");
const auth = @import("auth");
const config = @import("configuration");
const builtins = @import("builtins");
const root = @import("root.zig");
const cfg = foo.config;
const missingCredential = root.missingCredential;
const missingCredentialMessage = root.missingCredentialMessage;
const describe = root.describeDiagnostic;

pub const Status = union(enum) {
    ready,
    needs_login,
    needs_env: []const u8,
    needs_login_or_env: []const u8,
    /// The model's endpoint is on another origin, so a run sends it without the provider credential.
    no_credential,

    pub fn format(self: Status, writer: *std.Io.Writer) std.Io.Writer.Error!void {
        switch (self) {
            .ready => try writer.writeAll("ready"),
            .needs_login => try writer.writeAll("needs login"),
            .needs_env => |name| try writer.print("needs {s}", .{name}),
            .needs_login_or_env => |name| try writer.print("needs login or {s}", .{name}),
            .no_credential => try writer.writeAll("no credential"),
        }
    }
};

pub const Row = struct {
    provider: []const u8,
    id: []const u8,
    name: []const u8,
    context: ?u32,
    status: Status,
    selected: bool,
};

pub const Filter = struct { provider: ?[]const u8 = null, all: bool = false };

pub const Listing = struct {
    rows: []const Row,
    /// Providers hidden because they have no credential. Zero when `all` or a provider is given.
    hidden_providers: usize,
};

pub const Error = auth.Error;

/// Built-ins in registry order, then user providers in layer order. Within a provider, catalog
/// models by id with any user name applied, then user declared models that are not in the
/// catalog. A provider without a credential is hidden unless `all` or `provider` names it, or
/// it holds the selected model. Each row's status follows the credential a run of that model
/// would send, so a model routed to another origin never claims the provider's credential.
pub fn list(a: std.mem.Allocator, operation: foo.io.Context, effective: config.Effective, resolver: *const auth.Resolver, filter: Filter) Error!Listing {
    var rows: std.ArrayList(Row) = .empty;
    var hidden: usize = 0;
    var order: std.ArrayList([]const u8) = .empty;
    for (builtins.all) |builtin| if (effective.providers.contains(builtin.record.id)) try order.append(a, builtin.record.id);
    for (effective.providers.keys()) |id| if (builtins.find(id) == null) try order.append(a, id);
    if (filter.provider) |id| {
        order.clearRetainingCapacity();
        try order.append(a, id);
    }
    for (order.items) |id| {
        const provider = effective.providers.get(id).?;
        const status = try statusOf(a, operation, resolver, provider.credential);
        const selected_here = std.mem.eql(u8, id, effective.selected.provider);
        if (status != .ready and !filter.all and filter.provider == null and !selected_here) {
            hidden += 1;
            continue;
        }
        for (provider.catalog) |model| {
            const declared = declaredName(provider, model.id);
            try rows.append(a, .{
                .provider = id,
                .id = model.id,
                .name = declared orelse model.name,
                .context = model.context_limit,
                .status = try rowStatus(a, operation, resolver, effective, provider, id, model.id, status),
                .selected = selected_here and std.mem.eql(u8, model.id, effective.selected.model),
            });
        }
        for (provider.models) |model| {
            if (builtins.model(provider.catalog, model.id) != null) continue;
            try rows.append(a, .{
                .provider = id,
                .id = model.id,
                .name = model.name orelse model.id,
                .context = null,
                .status = try rowStatus(a, operation, resolver, effective, provider, id, model.id, status),
                .selected = selected_here and std.mem.eql(u8, model.id, effective.selected.model),
            });
        }
    }
    return .{ .rows = rows.items, .hidden_providers = hidden };
}

fn declaredName(provider: cfg.Provider, id: []const u8) ?[]const u8 {
    for (provider.models) |model| if (std.mem.eql(u8, model.id, id)) return model.name;
    return null;
}

/// The provider's status applies to a model only when a run of it would send the provider's
/// credential. The selected model reads the credential the run resolved, which includes
/// `--credential-env`. A model with `credential: none` on its provider is `ready` either way.
fn rowStatus(a: std.mem.Allocator, operation: foo.io.Context, resolver: *const auth.Resolver, effective: config.Effective, provider: cfg.Provider, provider_id: []const u8, id: []const u8, provider_status: Status) Error!Status {
    const selected = std.mem.eql(u8, provider_id, effective.selected.provider) and std.mem.eql(u8, id, effective.selected.model);
    const credential = if (selected) effective.runtime.model.credential else config.modelCredential(provider, id);
    if (credential == .none) return if (provider.credential == .none) .ready else .no_credential;
    if (!selected) return provider_status;
    return statusOf(a, operation, resolver, credential);
}

fn statusOf(a: std.mem.Allocator, operation: foo.io.Context, resolver: *const auth.Resolver, credential: cfg.SecretRef) auth.Error!Status {
    switch (try resolver.availability(a, operation, credential)) {
        .stored_key, .oauth, .environment => return .ready,
        .missing => {},
    }
    return switch (credential) {
        .none => .ready,
        .literal => .ready,
        .environment => |name| .{ .needs_env = name },
        .auth => |id| blk: {
            const variables = auth.fallbackVariables(id);
            break :blk if (variables.len == 0) .needs_login else .{ .needs_login_or_env = variables[0] };
        },
    };
}

/// 1048576 -> "1M", 200000 -> "200K", 32768 -> "32K".
pub fn humanize(buffer: []u8, tokens: u32) []const u8 {
    if (tokens >= 1_000_000) return std.fmt.bufPrint(buffer, "{d}M", .{(tokens + 500_000) / 1_000_000}) catch unreachable;
    if (tokens >= 1_000) return std.fmt.bufPrint(buffer, "{d}K", .{(tokens + 500) / 1_000}) catch unreachable;
    return std.fmt.bufPrint(buffer, "{d}", .{tokens}) catch unreachable;
}

test "context windows are humanized" {
    var buffer: [16]u8 = undefined;
    try std.testing.expectEqualStrings("1M", humanize(&buffer, 1_048_576));
    try std.testing.expectEqualStrings("1M", humanize(&buffer, 1_000_000));
    try std.testing.expectEqualStrings("200K", humanize(&buffer, 200_000));
    try std.testing.expectEqualStrings("33K", humanize(&buffer, 32_768));
    try std.testing.expectEqualStrings("512", humanize(&buffer, 512));
}

pub const Switch = union(enum) {
    /// The resolved launch for the new model. `runtime.model` is what the next run sends.
    model: config.Effective,
    failed: Failure,
};

/// The status row sentence, and how a command-line frontend exits on it.
pub const Failure = struct { message: []const u8, exit: root.Exit };

pub const SwitchError = std.mem.Allocator.Error || error{ Cancelled, DeadlineExceeded };

/// Who selects. A TUI `switched` model must be one its user provider lists, and the launch's
/// command-line model flags described the launch model, so they are dropped. A `restored`
/// selection from the journal accepts an ad hoc id as `--model` did, and keeps this invocation's
/// explicit `--endpoint`, `--family` and `--credential-env`, which describe how to reach whatever
/// model the session runs. A built-in accepts any id either way. Both keep `launch`'s chosen
/// `thinking`, so a level the user picked follows the session across switches.
pub const Rule = enum { switched, restored };

/// Resolves `text` (`provider/id`, or `id` against `current`) with the launch's configuration
/// layers, then checks the credential as the CLI does. The one rule behind the TUI `/model`
/// switch and the recorded selection that `--resume` restores.
pub fn select(a: std.mem.Allocator, operation: foo.io.Context, launch: config.Input, resolver: *const auth.Resolver, text: []const u8, current: []const u8, rule: Rule) SwitchError!Switch {
    const qualified = if (std.mem.indexOfScalar(u8, text, '/') == null) try std.mem.concat(a, u8, &.{ current, "/", text }) else text;
    if (std.mem.indexOfAny(u8, text, " \t\r\n") != null or !foo.config.validId(text, .model))
        return .{ .failed = .{ .message = try std.fmt.allocPrint(a, "unknown model {s}", .{qualified}), .exit = .usage } };
    var input = launch;
    input.model_optional = false;
    input.defer_reasoning_check = false;
    input.readiness = null;
    input.model_patch = switch (rule) {
        .switched => .{ .ad_hoc = false },
        .restored => .{ .endpoint = launch.model_patch.endpoint, .family = launch.model_patch.family, .credential_env = launch.model_patch.credential_env },
    };
    input.model_patch.thinking = launch.model_patch.thinking;
    input.model_patch.selection = text;
    if (std.mem.indexOfScalar(u8, text, '/') == null) input.model_patch.provider = current;
    return resolveLaunch(a, operation, input, resolver, qualified);
}

/// The fresh run's failure for a launch that selects nothing, in its words.
fn required(a: std.mem.Allocator, operation: foo.io.Context, launch: config.Input, resolver: *const auth.Resolver) SwitchError!Switch {
    var input = launch;
    input.model_optional = false;
    input.defer_reasoning_check = false;
    input.readiness = null;
    return resolveLaunch(a, operation, input, resolver, null);
}

/// Resolves and checks the credential as the CLI does. With `qualified`, a command-line `model`
/// or `provider` rejection is an unknown model.
fn resolveLaunch(a: std.mem.Allocator, operation: foo.io.Context, input: config.Input, resolver: *const auth.Resolver, qualified: ?[]const u8) SwitchError!Switch {
    var diagnostic: ?config.Diagnostic = null;
    const effective = config.resolve(a, operation, input, &diagnostic) catch |err| switch (err) {
        error.OutOfMemory, error.Cancelled, error.DeadlineExceeded => |shared| return shared,
        else => {
            const detail = diagnostic orelse return .{ .failed = .{ .message = @errorName(err), .exit = .usage } };
            if (qualified) |name| if (detail.source == .command_line and detail.message == null and (std.mem.eql(u8, detail.path, "model") or std.mem.eql(u8, detail.path, "provider")))
                return .{ .failed = .{ .message = try std.fmt.allocPrint(a, "unknown model {s}", .{name}), .exit = .usage } };
            return .{ .failed = .{ .message = try describe(a, detail), .exit = .usage } };
        },
    };
    if (try credentialFailure(a, operation, effective.runtime.model, resolver)) |failure| return .{ .failed = failure };
    return .{ .model = effective };
}

/// The CLI's sentence and exit for a model whose credential is missing or whose store is broken.
pub fn credentialFailure(a: std.mem.Allocator, operation: foo.io.Context, model: foo.config.Model, resolver: *const auth.Resolver) SwitchError!?Failure {
    const missing = missingCredential(a, operation, model, resolver) catch |err| return switch (err) {
        error.OutOfMemory, error.Cancelled, error.DeadlineExceeded => |shared| shared,
        else => root.authFailureMessage(a, resolver.store, err) catch |shared| switch (shared) {
            error.OutOfMemory, error.Cancelled, error.DeadlineExceeded => |e| return e,
            else => Failure{ .message = @errorName(shared), .exit = .storage },
        },
    };
    const reference = missing orelse return null;
    return .{
        .message = try missingCredentialMessage(a, reference),
        .exit = if (reference == .auth) .provider else .usage,
    };
}

pub const Prepared = union(enum) {
    /// The launch to run with. `recovery` is the journal's state when the session resumed.
    /// `thinking` is the level `--thinking` chose or the journal restored, which a later model
    /// switch carries.
    ready: struct { settings: config.Effective, recovery: ?foo.session.Recovery, thinking: ?config.Thinking },
    failed: Failure,
};

/// The one order every frontend follows before its first run: on resume, restore the journal's
/// recorded selection unless the command line named `--model` or `--provider`; check the
/// credential of the model the runs will send; then journal that model when the journal does not
/// already hold it, so a later resume never falls back to the configuration default. A recorded
/// model that can no longer be used is a failure in the switch's words. A resume resolves its
/// launch with `model_optional`, so a journal without a model record leaves nothing selected; that
/// fails as a fresh run without a selection does. The journal's reasoning level is restored the
/// same way unless the command line named `--thinking`, and a `--thinking` the journal does not
/// already hold is recorded.
pub fn prepare(a: std.mem.Allocator, operation: foo.io.Context, launch: config.Input, resolver: *const auth.Resolver, effective: config.Effective, store: ?foo.session.Store, mode: root.SessionMode) SwitchError!Prepared {
    var settings = effective;
    var recovery: ?foo.session.Recovery = null;
    var input = launch;
    if (mode == .@"resume") {
        const journal = store orelse return .{ .failed = .{ .message = "configured session store is unavailable", .exit = .storage } };
        const recovered = journal.load_fn(journal.context, a, operation) catch |err| return switch (err) {
            error.Cancelled, error.DeadlineExceeded, error.OutOfMemory => |shared| shared,
            else => .{ .failed = .{ .message = "run ended with storage_error", .exit = .storage } },
        };
        recovery = recovered;
        const journal_level = launch.model_patch.thinking == null and recovered.reasoning != null;
        if (journal_level) input.model_patch.thinking = .{ .level = recovered.reasoning.?, .location = "journal" };
        const overridden = launch.model_patch.selection != null or launch.model_patch.provider != null;
        if (recovered.model != null and !overridden) {
            const selection = recovered.model.?;
            const text = try std.mem.concat(a, u8, &.{ selection.provider, "/", selection.id });
            switch (try select(a, operation, input, resolver, text, effective.selected.provider, .restored)) {
                .failed => |failure| return .{ .failed = failure },
                .model => |restored| settings = restored,
            }
        } else if ((journal_level or launch.defer_reasoning_check) and settings.selected.provider.len != 0) switch (try required(a, operation, input, resolver)) {
            .failed => |failure| return .{ .failed = failure },
            .model => |selected| settings = selected,
        };
    }
    if (settings.selected.provider.len == 0) switch (try required(a, operation, input, resolver)) {
        .failed => |failure| return .{ .failed = failure },
        .model => |selected| settings = selected,
    };
    if (try credentialFailure(a, operation, settings.runtime.model, resolver)) |failure| return .{ .failed = failure };
    // A resume with unresolved tool effects is refused before any run, so it leaves the journal
    // as it is; a model record inside an open tool batch would be rejected anyway.
    const refused = if (recovery) |recovered| recovered.uncertain_call_ids.len != 0 else false;
    if (store != null and !refused) {
        const recorded = if (recovery) |recovered| recovered.model else null;
        const same = if (recorded) |selection|
            std.mem.eql(u8, selection.provider, settings.selected.provider) and std.mem.eql(u8, selection.id, settings.selected.model)
        else
            false;
        if (!same) record(store.?, operation, settings) catch |err| return switch (err) {
            error.Cancelled, error.DeadlineExceeded, error.OutOfMemory => |shared| shared,
            else => .{ .failed = .{ .message = "the journal rejected the model record", .exit = .storage } },
        };
        const recorded_level = if (recovery) |recovered| recovered.reasoning else null;
        if (launch.model_patch.thinking) |chosen| if (recorded_level != chosen.level) recordReasoning(store.?, operation, chosen.level) catch |err| return switch (err) {
            error.Cancelled, error.DeadlineExceeded, error.OutOfMemory => |shared| shared,
            else => .{ .failed = .{ .message = "the journal rejected the reasoning record", .exit = .storage } },
        };
    }
    return .{ .ready = .{ .settings = settings, .recovery = recovery, .thinking = input.model_patch.thinking } };
}

/// Commits the `model` record that a later `--resume` restores.
pub fn record(store: foo.session.Store, operation: foo.io.Context, settings: config.Effective) foo.session.Error!void {
    _ = try store.commit_fn(store.context, operation, .{ .model = .{ .provider = settings.selected.provider, .id = settings.selected.model } });
}

/// Commits the `reasoning` record that a later `--resume` restores.
pub fn recordReasoning(store: foo.session.Store, operation: foo.io.Context, level: cfg.Reasoning) foo.session.Error!void {
    _ = try store.commit_fn(store.context, operation, .{ .reasoning = level });
}

const testing = std.testing;

fn testNow(_: *anyopaque) u64 {
    return 0;
}

test "select resolves the switch and names unknown or uncredentialed models" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var cancellation: foo.io.Cancellation = .{};
    const operation: foo.io.Context = .{ .io = testing.io, .cancellation = &cancellation, .clock = .{ .context = &cancellation, .now_fn = testNow } };
    const cwd = if (@import("builtin").os.tag == .windows) "C:\\fixture" else "/fixture";
    const layers = [_]config.Layer{.{ .source = .file, .data = .{ .json =
        \\{"providers":{"local":{"family":"openai_chat","base_url":"https://local.invalid/v1","models":{"fixture":{},"other":{"name":"Other"}}}},"model":"local/fixture"}
    } }};
    var environment: std.process.Environ.Map = .init(a);
    try environment.put("DEEPSEEK_API_KEY", "fixture");
    const resolver: auth.Resolver = .{ .environment = &environment };
    const launch: config.Input = .{ .cwd = cwd, .layers = &layers, .model_patch = .{ .selection = "other", .endpoint = "https://ignored.invalid/x" } };

    const switched = try select(a, operation, launch, &resolver, "local/other", "local", .switched);
    try testing.expectEqualStrings("other", switched.model.runtime.model.id);
    try testing.expectEqualStrings("https://local.invalid/v1/chat/completions", switched.model.runtime.model.endpoint);
    try testing.expectEqualStrings("local", switched.model.selected.provider);
    const bare = try select(a, operation, launch, &resolver, "fixture", "local", .switched);
    try testing.expectEqualStrings("fixture", bare.model.runtime.model.id);
    const builtin = try select(a, operation, launch, &resolver, "deepseek/deepseek-flash", "local", .switched);
    try testing.expectEqualStrings("deepseek-flash", builtin.model.runtime.model.id);
    try testing.expectEqualStrings("deepseek", builtin.model.selected.provider);
    // A built-in accepts any id with either rule, the same as `--model`.
    try testing.expectEqualStrings("deepseek-next", (try select(a, operation, launch, &resolver, "deepseek/deepseek-next", "local", .switched)).model.runtime.model.id);

    try testing.expectEqualStrings("unknown model nope/nope", (try select(a, operation, launch, &resolver, "nope/nope", "local", .switched)).failed.message);
    try testing.expectEqualStrings("unknown model nope/fixture", (try select(a, operation, launch, &resolver, "fixture", "nope", .switched)).failed.message);
    // A user provider lists its models: the switch rejects an unlisted id, `--model` and a
    // recorded selection accept it.
    try testing.expectEqualStrings("unknown model local/unlisted", (try select(a, operation, launch, &resolver, "local/unlisted", "local", .switched)).failed.message);
    try testing.expectEqualStrings("unknown model local/unlisted", (try select(a, operation, launch, &resolver, "unlisted", "local", .switched)).failed.message);
    const restored = (try select(a, operation, launch, &resolver, "local/unlisted", "local", .restored)).model;
    try testing.expectEqualStrings("unlisted", restored.runtime.model.id);
    // A restored selection keeps the invocation's explicit endpoint; a switch drops it.
    try testing.expectEqualStrings("https://ignored.invalid/x", restored.runtime.model.endpoint);
    // An id is one token.
    try testing.expectEqualStrings("unknown model local/is a command", (try select(a, operation, launch, &resolver, "is a command", "local", .restored)).failed.message);
    try testing.expectEqualStrings("unknown model local/a b", (try select(a, operation, launch, &resolver, "local/a b", "local", .restored)).failed.message);
    const uncredentialed = (try select(a, operation, launch, &resolver, "xai/grok-5", "local", .switched)).failed;
    try testing.expectEqualStrings("no credential for xai. Run foo auth login xai or set XAI_API_KEY", uncredentialed.message);
    try testing.expectEqual(root.Exit.provider, uncredentialed.exit);
}

/// A scripted journal: the recovered selection in, the committed records out.
const ScriptedStore = struct {
    recovered: ?foo.session.ModelSelection,
    reasoning: ?cfg.Reasoning = null,
    committed: std.ArrayList(foo.session.ModelSelection) = .empty,
    levels: std.ArrayList(cfg.Reasoning) = .empty,
    a: std.mem.Allocator,

    fn interface(self: *ScriptedStore) foo.session.Store {
        return .{ .context = self, .commit_fn = commit, .load_fn = load };
    }

    fn commit(raw: *anyopaque, _: foo.io.Context, entry: foo.session.Record) foo.session.Error!u64 {
        const self: *ScriptedStore = @ptrCast(@alignCast(raw));
        switch (entry) {
            .model => |selection| try self.committed.append(self.a, .{ .provider = try self.a.dupe(u8, selection.provider), .id = try self.a.dupe(u8, selection.id) }),
            .reasoning => |level| try self.levels.append(self.a, level),
            else => return error.CommitFailed,
        }
        return self.committed.items.len + self.levels.items.len;
    }

    fn load(raw: *anyopaque, _: std.mem.Allocator, _: foo.io.Context) foo.session.Error!foo.session.Recovery {
        const self: *ScriptedStore = @ptrCast(@alignCast(raw));
        return .{ .messages = &.{}, .uncertain_call_ids = &.{}, .last_sequence = 1, .interrupted = false, .model = self.recovered, .reasoning = self.reasoning };
    }
};

test "prepare records the launch model, restores before checking the credential, and records an override" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var cancellation: foo.io.Cancellation = .{};
    const operation: foo.io.Context = .{ .io = testing.io, .cancellation = &cancellation, .clock = .{ .context = &cancellation, .now_fn = testNow } };
    const cwd = if (@import("builtin").os.tag == .windows) "C:\\fixture" else "/fixture";
    const layers = [_]config.Layer{.{ .source = .file, .data = .{ .json =
        \\{"providers":{"local":{"family":"openai_chat","base_url":"https://local.invalid/v1","credential":{"environment":"LOCAL_KEY"},"models":{"fixture":{},"other":{}}},
        \\"open":{"family":"openai_chat","base_url":"https://open.invalid/v1","credential":null,"models":{"free":{}}}},"model":"local/fixture"}
    } }};
    var environment: std.process.Environ.Map = .init(a);
    const resolver: auth.Resolver = .{ .environment = &environment };
    const launch: config.Input = .{ .cwd = cwd, .layers = &layers };
    var diagnostic: ?config.Diagnostic = null;
    const effective = try config.resolve(a, operation, launch, &diagnostic);

    // Fresh: the launch model is journaled once the credential is present, and never without it.
    var fresh: ScriptedStore = .{ .recovered = null, .a = a };
    const refused = try prepare(a, operation, launch, &resolver, effective, fresh.interface(), .fresh);
    try testing.expectEqualStrings("missing or invalid credential in environment variable LOCAL_KEY. Set LOCAL_KEY", refused.failed.message);
    try testing.expectEqual(@as(usize, 0), fresh.committed.items.len);
    try environment.put("LOCAL_KEY", "secret");
    const started = try prepare(a, operation, launch, &resolver, effective, fresh.interface(), .fresh);
    try testing.expectEqualStrings("fixture", started.ready.settings.runtime.model.id);
    try testing.expectEqual(@as(usize, 1), fresh.committed.items.len);
    try testing.expectEqualStrings("local", fresh.committed.items[0].provider);
    try testing.expectEqualStrings("fixture", fresh.committed.items[0].id);
    try testing.expectEqual(@as(usize, 0), (try prepare(a, operation, launch, &resolver, effective, null, .fresh)).ready.settings.prompt_files.len);

    // Resume: the recorded model is restored first, so the launch model's missing key does not matter,
    // and a selection the journal already holds is not recorded again.
    _ = environment.swapRemove("LOCAL_KEY");
    var resumed: ScriptedStore = .{ .recovered = .{ .provider = "open", .id = "free" }, .a = a };
    const restored = try prepare(a, operation, launch, &resolver, effective, resumed.interface(), .@"resume");
    try testing.expectEqualStrings("free", restored.ready.settings.runtime.model.id);
    try testing.expectEqualStrings("open", restored.ready.settings.selected.provider);
    try testing.expectEqualStrings("free", restored.ready.recovery.?.model.?.id);
    try testing.expectEqual(@as(usize, 0), resumed.committed.items.len);

    // Resume with `--model`: the override wins and is recorded, so the next plain resume keeps it.
    var overriding = launch;
    overriding.model_patch = .{ .selection = "local/other" };
    const overridden = try config.resolve(a, operation, overriding, &diagnostic);
    try environment.put("LOCAL_KEY", "secret");
    const kept = try prepare(a, operation, overriding, &resolver, overridden, resumed.interface(), .@"resume");
    try testing.expectEqualStrings("other", kept.ready.settings.runtime.model.id);
    try testing.expectEqual(@as(usize, 1), resumed.committed.items.len);
    try testing.expectEqualStrings("other", resumed.committed.items[0].id);

    // Resume with `--credential-env` and no `--model`: the recorded model is restored and read
    // with the invocation's credential, not the provider's default.
    _ = environment.swapRemove("LOCAL_KEY");
    try environment.put("MY_KEY", "secret");
    var with_env = launch;
    with_env.model_patch = .{ .credential_env = "MY_KEY" };
    const env_effective = try config.resolve(a, operation, with_env, &diagnostic);
    var recorded_local: ScriptedStore = .{ .recovered = .{ .provider = "local", .id = "other" }, .a = a };
    const credentialed = try prepare(a, operation, with_env, &resolver, env_effective, recorded_local.interface(), .@"resume");
    try testing.expectEqualStrings("other", credentialed.ready.settings.runtime.model.id);
    try testing.expectEqualStrings("MY_KEY", credentialed.ready.settings.runtime.model.credential.environment);
    try testing.expectEqual(@as(usize, 0), recorded_local.committed.items.len);

    // A recorded model that can no longer be used fails in the switch's words.
    _ = environment.swapRemove("LOCAL_KEY");
    var locked: ScriptedStore = .{ .recovered = .{ .provider = "local", .id = "other" }, .a = a };
    const failure = (try prepare(a, operation, launch, &resolver, effective, locked.interface(), .@"resume")).failed;
    try testing.expectEqualStrings("missing or invalid credential in environment variable LOCAL_KEY. Set LOCAL_KEY", failure.message);
    try testing.expectEqual(root.Exit.usage, failure.exit);
    var unknown: ScriptedStore = .{ .recovered = .{ .provider = "nope", .id = "nope" }, .a = a };
    try testing.expectEqualStrings("unknown model nope/nope", (try prepare(a, operation, launch, &resolver, effective, unknown.interface(), .@"resume")).failed.message);
}

test "prepare restores the recorded model when the launch has no selection" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var cancellation: foo.io.Cancellation = .{};
    const operation: foo.io.Context = .{ .io = testing.io, .cancellation = &cancellation, .clock = .{ .context = &cancellation, .now_fn = testNow } };
    const cwd = if (@import("builtin").os.tag == .windows) "C:\\fixture" else "/fixture";
    // A custom provider, no `model`, and no built-in credential: only the journal can select.
    const layers = [_]config.Layer{.{ .source = .file, .data = .{ .json =
        \\{"providers":{"local":{"family":"openai_chat","base_url":"https://local.invalid/v1","models":{"fixture":{}}}}}
    } }};
    var environment: std.process.Environ.Map = .init(a);
    const resolver: auth.Resolver = .{ .environment = &environment };
    const launch: config.Input = .{ .cwd = cwd, .layers = &layers, .model_optional = true };
    var diagnostic: ?config.Diagnostic = null;
    const effective = try config.resolve(a, operation, launch, &diagnostic);
    try testing.expectEqualStrings("", effective.selected.provider);

    var recorded: ScriptedStore = .{ .recovered = .{ .provider = "local", .id = "fixture" }, .a = a };
    const restored = try prepare(a, operation, launch, &resolver, effective, recorded.interface(), .@"resume");
    try testing.expectEqualStrings("fixture", restored.ready.settings.runtime.model.id);
    try testing.expectEqualStrings("https://local.invalid/v1/chat/completions", restored.ready.settings.runtime.model.endpoint);
    try testing.expectEqual(@as(usize, 0), recorded.committed.items.len);

    // Nothing recorded: the fresh run's error, and no record is written.
    var empty: ScriptedStore = .{ .recovered = null, .a = a };
    const unselected = (try prepare(a, operation, launch, &resolver, effective, empty.interface(), .@"resume")).failed;
    try testing.expectEqualStrings("config missing_value from defaults at model: no model selected and no provider has a credential. Run foo auth login PROVIDER or set \"model\" in config", unselected.message);
    try testing.expectEqual(root.Exit.usage, unselected.exit);
    try testing.expectEqual(@as(usize, 0), empty.committed.items.len);
}

test "prepare restores the journal's reasoning level unless --thinking names one, and records a new one" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var cancellation: foo.io.Cancellation = .{};
    const operation: foo.io.Context = .{ .io = testing.io, .cancellation = &cancellation, .clock = .{ .context = &cancellation, .now_fn = testNow } };
    const cwd = if (@import("builtin").os.tag == .windows) "C:\\fixture" else "/fixture";
    const layers = [_]config.Layer{.{ .source = .file, .data = .{ .json =
        \\{"providers":{"local":{"family":"openai_chat","base_url":"https://local.invalid/v1","credential":null,"models":{"fixture":{},"other":{}}},
        \\"claude":{"family":"anthropic_messages","base_url":"https://claude.invalid/v1","credential":null,"models":{"c":{}}}},
        \\"model":"local/fixture","thinking":"low"}
    } }};
    var environment: std.process.Environ.Map = .init(a);
    const resolver: auth.Resolver = .{ .environment = &environment };
    const launch: config.Input = .{ .cwd = cwd, .layers = &layers };
    var diagnostic: ?config.Diagnostic = null;
    const effective = try config.resolve(a, operation, launch, &diagnostic);
    try testing.expectEqual(cfg.Reasoning.low, effective.runtime.model.reasoning.?);

    // Fresh without --thinking: the configured level runs and nothing about it is journaled.
    var fresh: ScriptedStore = .{ .recovered = null, .a = a };
    const started = (try prepare(a, operation, launch, &resolver, effective, fresh.interface(), .fresh)).ready;
    try testing.expectEqual(cfg.Reasoning.low, started.settings.runtime.model.reasoning.?);
    try testing.expectEqual(@as(?config.Thinking, null), started.thinking);
    try testing.expectEqual(@as(usize, 0), fresh.levels.items.len);

    // Resume: the journal's level wins over the configured one, with and without a model record.
    var resumed: ScriptedStore = .{ .recovered = .{ .provider = "local", .id = "other" }, .reasoning = .xhigh, .a = a };
    const restored = (try prepare(a, operation, launch, &resolver, effective, resumed.interface(), .@"resume")).ready;
    try testing.expectEqualStrings("other", restored.settings.runtime.model.id);
    try testing.expectEqual(cfg.Reasoning.xhigh, restored.settings.runtime.model.reasoning.?);
    try testing.expectEqual(cfg.Reasoning.xhigh, restored.thinking.?.level);
    try testing.expectEqual(@as(usize, 0), resumed.levels.items.len);
    var level_only: ScriptedStore = .{ .recovered = null, .reasoning = .none, .a = a };
    try testing.expectEqual(cfg.Reasoning.none, (try prepare(a, operation, launch, &resolver, effective, level_only.interface(), .@"resume")).ready.settings.runtime.model.reasoning.?);

    // Resume with --thinking: the flag wins and is journaled once.
    var flagged = launch;
    flagged.model_patch = .{ .thinking = .{ .level = .high } };
    const flagged_effective = try config.resolve(a, operation, flagged, &diagnostic);
    const overridden = (try prepare(a, operation, flagged, &resolver, flagged_effective, resumed.interface(), .@"resume")).ready;
    try testing.expectEqual(cfg.Reasoning.high, overridden.settings.runtime.model.reasoning.?);
    try testing.expectEqualSlices(cfg.Reasoning, &.{.high}, resumed.levels.items);
    resumed.reasoning = .high;
    _ = try prepare(a, operation, flagged, &resolver, flagged_effective, resumed.interface(), .@"resume");
    try testing.expectEqual(@as(usize, 1), resumed.levels.items.len);

    // A carried level the next model's family does not take fails with the levels it takes.
    var carried = launch;
    carried.model_patch.thinking = .{ .level = .xhigh, .location = "/thinking" };
    const refused = (try select(a, operation, carried, &resolver, "claude/c", "local", .switched)).failed;
    try testing.expectEqualStrings("config invalid_value from command_line at thinking: anthropic_messages does not take thinking level xhigh; use one of none, low, medium, high, max", refused.message);
    carried.model_patch.thinking = .{ .level = .max, .location = "/thinking" };
    try testing.expectEqual(cfg.Reasoning.max, (try select(a, operation, carried, &resolver, "claude/c", "local", .switched)).model.runtime.model.reasoning.?);

    // A resume whose configured model refuses --thinking runs the journal's model, which takes it;
    // a journal that restores the refusing model fails with the same sentence.
    const claude_layers = [_]config.Layer{
        layers[0],
        .{ .source = .file, .data = .{ .json =
        \\{"model":"claude/c"}
        } },
    };
    var deferred: config.Input = .{ .cwd = cwd, .layers = &claude_layers, .model_optional = true, .defer_reasoning_check = true };
    deferred.model_patch.thinking = .{ .level = .xhigh };
    const deferred_effective = try config.resolve(a, operation, deferred, &diagnostic);
    var on_local: ScriptedStore = .{ .recovered = .{ .provider = "local", .id = "fixture" }, .a = a };
    try testing.expectEqual(cfg.Reasoning.xhigh, (try prepare(a, operation, deferred, &resolver, deferred_effective, on_local.interface(), .@"resume")).ready.settings.runtime.model.reasoning.?);
    var on_claude: ScriptedStore = .{ .recovered = .{ .provider = "claude", .id = "c" }, .a = a };
    try testing.expectEqualStrings(refused.message, (try prepare(a, operation, deferred, &resolver, deferred_effective, on_claude.interface(), .@"resume")).failed.message);
    var unrecorded: ScriptedStore = .{ .recovered = null, .a = a };
    try testing.expectEqualStrings(refused.message, (try prepare(a, operation, deferred, &resolver, deferred_effective, unrecorded.interface(), .@"resume")).failed.message);
}
