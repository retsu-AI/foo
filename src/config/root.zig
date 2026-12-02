const std = @import("std");
const foo = @import("foo");
const builtins = @import("builtins");
const wire = foo.wire;
const Parse = @import("parse.zig");
const cfg = foo.config;

pub const max_config_bytes = 1024 * 1024;
pub const max_total_config_bytes = 8 * 1024 * 1024;
pub const max_prompt_bytes = 1024 * 1024;
pub const max_effective_bytes = 16 * 1024 * 1024;
pub const max_layers = 64;
pub const max_json_depth = 64;
pub const Error = foo.io.Error || error{ InvalidConfiguration, InvalidJson, UnsupportedVersion };
pub const Diagnostic = struct {
    path: []const u8,
    source: cfg.Source,
    location: ?[]const u8 = null,
    message: ?[]const u8 = null,
    reason: enum { invalid_value, unknown_key, missing_value, invalid_json, unsupported_version, limit_exceeded, file_io, invalid_layer },
};
pub const Layer = struct {
    source: cfg.Source,
    location: ?[]const u8 = null,
    data: union(enum) { json: []const u8, file: []const u8, optional_file: []const u8 },
};
pub const ModelPatch = struct {
    selection: ?[]const u8 = null,
    /// Whether `selection` may name a model its user provider does not list. `--model` allows an
    /// ad hoc id under an existing provider; the TUI switch requires a listed one.
    ad_hoc: bool = true,
    provider: ?[]const u8 = null,
    /// The bare PROVIDER of `foo models`. Selects like `provider` and must agree with it.
    filter: ?[]const u8 = null,
    endpoint: ?[]const u8 = null,
    family: ?cfg.Family = null,
    credential_env: ?[]const u8 = null,
    /// `--thinking`, or a level the TUI carries, which overrides the configured `thinking`.
    thinking: ?Thinking = null,
};
/// A chosen reasoning level and where it was chosen, for provenance: `--thinking`, `/thinking`, or
/// `journal`.
pub const Thinking = struct { level: cfg.Reasoning, location: []const u8 = "--thinking" };
/// Lets the resolver ask whether a provider has a credential without importing auth. It is
/// consulted only when nothing selects a model. An error ends resolution; the caller reports it.
pub const Readiness = struct {
    context: *anyopaque,
    ready_fn: *const fn (*anyopaque, cfg.SecretRef) foo.io.Error!bool,
};
pub const Input = struct {
    cwd: []const u8,
    preset: enum { none, coding } = .none,
    layers: []const Layer = &.{},
    model_patch: ModelPatch = .{},
    readiness: ?Readiness = null,
    /// `foo models` lists providers whether or not anything selects a model. With this set,
    /// a missing selection leaves `runtime.model` empty and `selected` blank instead of failing.
    model_optional: bool = false,
    /// A resume without `--model` or `--provider` runs the journal's model, not the configured
    /// one, so the launch resolution accepts a reasoning level the configured model's family does
    /// not take; `cli.models.prepare` clears this and checks the model the session runs.
    defer_reasoning_check: bool = false,
};
pub const Process = struct {
    file_bytes: usize = 8 * 1024 * 1024,
    environment: []const cfg.Environment = &.{},
    inherit_environment: bool = false,
    timeout_ms: u64 = 30_000,
    cleanup_ms: u64 = 2_000,
};
pub const SessionLimits = struct {
    max_record_bytes: usize = 8 * 1024 * 1024,
    max_journal_bytes: u64 = 256 * 1024 * 1024,
    max_context_bytes: usize = 32 * 1024 * 1024,
    max_artifact_bytes: u64 = 64 * 1024 * 1024,
    max_artifacts: usize = 1024,
};
pub const Session = struct { directory: ?[]const u8 = null, limits: SessionLimits = .{} };
pub const Key = enum { enter, @"alt+enter", @"ctrl+enter", @"ctrl+c", @"ctrl+d", @"ctrl+j", @"ctrl+q", escape };
pub const Color = enum { default, black, red, green, yellow, blue, magenta, cyan, white, bright_black, bright_red, bright_green, bright_yellow, bright_blue, bright_magenta, bright_cyan, bright_white };
pub const Tui = struct {
    keys: struct { submit: Key = .enter, newline: Key = .@"alt+enter", cancel: Key = .@"ctrl+c", quit: Key = .@"ctrl+d" } = .{},
    colors: struct { assistant: Color = .default, tool: Color = .cyan, @"error": Color = .red, status: Color = .bright_black } = .{},
};
pub const CustomTool = struct {
    name: []const u8,
    description: []const u8,
    schema_json: []const u8,
    argv: []const []const u8,
    environment: []const cfg.Environment = &.{},
    inherit_environment: bool = false,
    timeout_ms: u64 = 30_000,
};
pub const Launch = struct { process: Process = .{}, session: Session = .{}, tui: Tui = .{}, custom_tools: []const CustomTool = &.{} };
pub const ProviderMap = std.StringArrayHashMapUnmanaged(cfg.Provider);
pub const Selected = struct { provider: []const u8, model: []const u8 };
pub const Effective = struct {
    providers: ProviderMap = .empty,
    runtime: cfg.Resolved,
    /// The provider and model id behind `runtime.model`.
    selected: Selected = .{ .provider = "", .model = "" },
    launch: Launch = .{},
    prompt_files: []const []const u8 = &.{},
};
pub const coding_prompt = "Help with the requested coding task. Inspect relevant files before editing, keep changes focused, and report what you verified.";
pub const coding_tools: []const []const u8 = &.{ "read", "edit", "write", "exec" };

/// Whether a request for `model_id` carries the provider's credential and headers: yes unless the
/// model has its own endpoint on another origin. The one rule behind `runtime.model` and a listing.
pub fn inheritsAuth(provider: cfg.Provider, model_id: []const u8) bool {
    for (provider.models) |model| {
        if (!std.mem.eql(u8, model.id, model_id)) continue;
        const endpoint = model.endpoint orelse break;
        return Parse.sameOrigin(provider.base_url, endpoint);
    }
    return true;
}

pub fn modelCredential(provider: cfg.Provider, model_id: []const u8) cfg.SecretRef {
    return if (inheritsAuth(provider, model_id)) provider.credential else .none;
}

pub fn resolve(a: std.mem.Allocator, operation: foo.io.Context, input: Input, diagnostic: *?Diagnostic) Error!Effective {
    diagnostic.* = null;
    try operation.check();
    var state: Parse = .{ .a = a, .operation = operation, .diagnostic = diagnostic, .base = input.cwd, .settings = .{
        .runtime = .{ .model = .{ .family = .openai_responses, .endpoint = "", .id = "" }, .cwd = "" },
    } };
    if (!validPath(input.cwd) or !std.fs.path.isAbsolute(input.cwd)) return state.fail("cwd", .invalid_value);
    state.settings.runtime.cwd = try std.fs.path.resolve(a, &.{input.cwd});
    state.base = state.settings.runtime.cwd;
    if (input.layers.len > max_layers) return state.limit("layers");
    try state.defaults();
    try state.catalog.seed(&state, builtins.all);
    if (input.preset == .coding) {
        state.source = .preset;
        state.settings.runtime.system_prompt = coding_prompt;
        state.settings.runtime.enabled_tools = coding_tools;
        try state.mark("system_prompt");
        try state.mark("enabled_tools");
    }
    for (input.layers) |layer| {
        if (layer.source == .defaults or layer.source == .preset or (layer.source != .file and layer.data != .json)) {
            state.source = layer.source;
            state.location = if (layer.location) |v| try a.dupe(u8, v) else null;
            return state.fail("layers", .invalid_layer);
        }
    }
    var total_bytes: usize = 0;
    for (cfg.precedence[2..]) |source| {
        for (input.layers) |layer| {
            if (layer.source != source) continue;
            try operation.check();
            state.source = source;
            state.location = if (layer.location) |v| try a.dupe(u8, v) else null;
            state.base = input.cwd;
            const bytes = switch (layer.data) {
                .json => |bytes| blk: {
                    if (source == .file) {
                        if (layer.location) |path| {
                            const absolute = try state.path(path, "$file");
                            state.base = std.fs.path.dirname(absolute) orelse input.cwd;
                        }
                    }
                    break :blk bytes;
                },
                .file, .optional_file => |path| blk: {
                    const absolute = try state.path(path, "$file");
                    state.location = absolute;
                    state.base = std.fs.path.dirname(absolute) orelse input.cwd;
                    break :blk state.readFile(absolute, "$", max_config_bytes) catch |err| switch (err) {
                        error.FileNotFound => {
                            if (layer.data == .optional_file) continue;
                            return state.fileError("$", err);
                        },
                        else => |shared| return shared,
                    };
                },
            };
            if (bytes.len > max_config_bytes or bytes.len > max_total_config_bytes - total_bytes) return state.limit("$");
            total_bytes += bytes.len;
            wire.json.validate(bytes, .{ .max_bytes = max_config_bytes, .max_depth = max_json_depth }) catch |err| switch (err) {
                error.MessageTooLarge, error.NestingTooDeep => return state.limit("$"),
                error.InvalidJson => {
                    state.report("$", .invalid_json);
                    return error.InvalidJson;
                },
            };
            const tree = std.json.parseFromSliceLeaky(std.json.Value, a, bytes, .{ .allocate = .alloc_always, .duplicate_field_behavior = .@"error", .parse_numbers = false }) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                else => {
                    state.report("$", .invalid_json);
                    return error.InvalidJson;
                },
            };
            try state.apply(tree);
        }
    }
    try state.finish(input);
    try operation.check();
    return state.settings;
}

pub fn effectiveJson(a: std.mem.Allocator, settings: Effective) Error![]const u8 {
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const scratch = arena.allocator();
    var safe = settings;
    safe.runtime.model.credential = redactedCredential(safe.runtime.model.credential);
    safe.runtime.model.endpoint = try redactedUrl(scratch, safe.runtime.model.endpoint);
    safe.runtime.model.headers = try redactedHeaders(scratch, safe.runtime.model.headers);
    safe.runtime.model.options_json = redactedOptions(safe.runtime.model.options_json);
    const servers = try scratch.dupe(cfg.McpServer, safe.runtime.mcp_servers);
    for (servers) |*server| switch (server.transport) {
        .stdio => |*v| v.environment = try redactedEnvironment(scratch, v.environment),
        .http => |*v| {
            v.headers = try redactedHeaders(scratch, v.headers);
            v.url = try redactedUrl(scratch, v.url);
        },
    };
    safe.runtime.mcp_servers = servers;
    safe.launch.process.environment = try redactedEnvironment(scratch, safe.launch.process.environment);
    const custom_tools = try scratch.dupe(CustomTool, safe.launch.custom_tools);
    for (custom_tools) |*tool| tool.environment = try redactedEnvironment(scratch, tool.environment);
    safe.launch.custom_tools = custom_tools;
    const output = .{
        .providers = ProviderObject{ .providers = try redactedProviders(scratch, settings.providers) },
        .selected = settings.selected,
        .runtime = safe.runtime,
        .launch = safe.launch,
        .prompt_files = safe.prompt_files,
    };
    var counting_buffer: [256]u8 = undefined;
    var counter = std.Io.Writer.Discarding.init(&counting_buffer);
    std.json.Stringify.value(output, .{ .whitespace = .indent_2 }, &counter.writer) catch return error.LimitExceeded;
    const size = std.math.cast(usize, counter.fullCount()) orelse return error.LimitExceeded;
    if (size > max_effective_bytes) return error.LimitExceeded;
    const buffer = try a.alloc(u8, size);
    errdefer a.free(buffer);
    var writer: std.Io.Writer = .fixed(buffer);
    std.json.Stringify.value(output, .{ .whitespace = .indent_2 }, &writer) catch return error.LimitExceeded;
    return writer.buffered();
}

const ProviderObject = struct {
    providers: ProviderMap,

    pub fn jsonStringify(self: ProviderObject, json: *std.json.Stringify) std.json.Stringify.Error!void {
        try json.beginObject();
        for (self.providers.keys(), self.providers.values()) |id, provider| {
            try json.objectField(id);
            try json.write(.{
                .family = provider.family,
                .base_url = provider.base_url,
                .credential = provider.credential,
                .headers = provider.headers,
                .options_json = provider.options_json,
                .models = ModelObject{ .models = provider.models },
                .catalog = provider.catalog.len,
                .default_model = provider.default_model,
            });
        }
        try json.endObject();
    }
};

const ModelObject = struct {
    models: []const cfg.ModelEntry,

    pub fn jsonStringify(self: ModelObject, json: *std.json.Stringify) std.json.Stringify.Error!void {
        try json.beginObject();
        for (self.models) |model| {
            try json.objectField(model.id);
            try json.write(.{
                .name = model.name,
                .options_json = model.options_json,
                .max_output_tokens = model.max_output_tokens,
                .endpoint = model.endpoint,
                .thinking = model.reasoning,
            });
        }
        try json.endObject();
    }
};

fn redactedProviders(a: std.mem.Allocator, providers: ProviderMap) Error!ProviderMap {
    var safe: ProviderMap = .empty;
    try safe.ensureTotalCapacity(a, providers.count());
    for (providers.keys(), providers.values()) |id, provider| {
        var copy = provider;
        copy.base_url = try redactedUrl(a, copy.base_url);
        copy.credential = redactedCredential(copy.credential);
        copy.headers = try redactedHeaders(a, copy.headers);
        copy.options_json = redactedOptions(copy.options_json);
        const models = try a.dupe(cfg.ModelEntry, copy.models);
        for (models) |*model| {
            model.endpoint = if (model.endpoint) |endpoint| try redactedUrl(a, endpoint) else null;
            model.options_json = redactedOptions(model.options_json);
        }
        copy.models = models;
        safe.putAssumeCapacity(id, copy);
    }
    return safe;
}

fn redactedCredential(credential: cfg.SecretRef) cfg.SecretRef {
    return if (credential == .literal) .{ .literal = "<redacted>" } else credential;
}

fn redactedOptions(options_json: []const u8) []const u8 {
    return if (std.mem.eql(u8, options_json, "{}")) "{}" else "\"<redacted>\"";
}

fn redactedHeaders(a: std.mem.Allocator, entries: []const cfg.Header) Error![]const cfg.Header {
    const result = try a.dupe(cfg.Header, entries);
    for (result) |*entry| if (entry.value == .literal) {
        entry.value = .{ .literal = "<redacted>" };
    };
    return result;
}
fn redactedEnvironment(a: std.mem.Allocator, entries: []const cfg.Environment) Error![]const cfg.Environment {
    const result = try a.dupe(cfg.Environment, entries);
    for (result) |*entry| if (entry.value == .literal) {
        entry.value = .{ .literal = "<redacted>" };
    };
    return result;
}
pub fn validPath(value: []const u8) bool {
    return value.len != 0 and std.mem.indexOfScalar(u8, value, 0) == null;
}

fn redactedUrl(a: std.mem.Allocator, url: []const u8) Error![]const u8 {
    const query = std.mem.indexOfScalar(u8, url, '?') orelse return url;
    return std.fmt.allocPrint(a, "{s}?<redacted>", .{url[0..query]});
}
