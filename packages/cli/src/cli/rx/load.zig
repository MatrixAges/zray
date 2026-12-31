const std = @import("std");
const rx_exports = @import("cli_source").rx_exports;
const rx = @import("rx");
const compiler = @import("compiler");
const project = @import("../project.zig");
const graph = @import("rx_analysis").project.source_graph;
const zx = @import("zx");
const project_sources = @import("../sources.zig");
const named = @import("rx_analysis").call.named;
const Libraries = @import("../library/inputs.zig");
const std_bundle = @import("../std_bundle/root.zig");
const collection = @import("collection.zig");
const checking_native = @import("cli_abi").native.@"zig:rx_checking_host";
const SelectedCall = checking_native.SelectedCall;
const rule = zx.facade.Operation(@import("cli_source").rx_check_ops, "CheckProject", "check_project");
const Input = rule.Input;
const SignatureCheck = std.meta.Child(@FieldType(Input, "signatures"));
const ModuleCalls = std.meta.Child(@FieldType(Input, "calls"));
const DocumentRows = std.meta.Child(@FieldType(Input, "documents"));
const call_edge_fields = .{ .kinds = "reference", .named = "named" };

pub const State = struct {
    io: std.Io,
    allocator: std.mem.Allocator,
    result_allocator: std.mem.Allocator,
    scratch: ?std.heap.ArenaAllocator = null,
    backing: std.mem.Allocator,
    entry: []const u8,
    config_path: ?[]const u8,
    std_bundle: bool = true,
    env: ?*const std.process.Environ.Map = null,
    writer: *std.Io.Writer,
    project: compiler.project.Options = undefined,
    loaded_project: ?project.Loaded = null,
    root: []const u8 = undefined,
    owner: []const u8 = undefined,
    loaded: ?collection.Result = null,
    regular_functions: []const compiler.project.Source = &.{},
    app_states: []const compiler.project.Source = &.{},
    module_paths: zx.memory.TextColumn = undefined,
    documents: DocumentRows = undefined,
    graph_result: ?graph.Result = null,
    call_edges: zx.memory.ReadFields(call_edge_fields) = undefined,
    call_sources: []u64 = &.{},
    call_view: @FieldType(ModuleCalls, "edges") = undefined,
    call_references: @FieldType(ModuleCalls, "references") = undefined,
    module_calls: ModuleCalls = undefined,
    snapshot: ?WorkspaceSnapshot = null,
    function: ?Function = null,
    fn closeGraph(self: *State) void {
        if (self.graph_result) |*result| result.deinit();

        self.graph_result = null;

        self.allocator.free(self.call_sources);

        self.call_sources = &.{};
    }
    fn closeFunctions(self: *State) void {
        if (self.snapshot) |*snapshot| snapshot.deinit();
        if (self.scratch) |*scratch| scratch.deinit();

        self.function = null;
        self.snapshot = null;
        self.scratch = null;
    }

    fn deinit(self: *State) void {
        self.closeFunctions();
        self.closeGraph();
        if (self.loaded) |*loaded| loaded.deinit();
    }
};

pub fn check(io: std.Io, allocator: std.mem.Allocator, result_allocator: std.mem.Allocator, backing: std.mem.Allocator, entry_path: []const u8, config_path: ?[]const u8, std_bundle_enabled: bool, env: ?*const std.process.Environ.Map, writer: *std.Io.Writer) !bool {
    var state: State = .{
        .io = io,
        .allocator = allocator,
        .result_allocator = result_allocator,
        .backing = backing,
        .scratch = std.heap.ArenaAllocator.init(backing),
        .entry = entry_path,
        .config_path = config_path,
        .std_bundle = std_bundle_enabled,
        .env = env,
        .writer = writer,
    };

    defer state.deinit();

    return execute(&state);
}

fn execute(state: *State) !bool {
    var input = try rx_exports.initial_rx_check(state.allocator, {});

    while (true) {
        const step = try rule.executeIn(state.allocator, input);

        input = step.next;

        switch (step.phase) {
            .Load => {
                var loaded = try project.load(state.io, state.allocator, state.entry, state.config_path);

                input.load_issue = loaded.diagnostic;

                if (loaded.diagnostic == null) {
                    _ = try std_bundle.apply(state.io, state.allocator, &loaded.project, state.std_bundle, state.env);
                    state.loaded_project = loaded;
                    state.project = loaded.project;
                    input.root = loaded.project.root_dir;
                    input.path = state.entry;
                    input.cwd = try std.Io.Dir.cwd().realPathFileAlloc(state.io, ".", state.allocator);
                }
            },
            .Documents => {
                const paths = step.project_paths.?;
                state.root = paths.root;
                state.owner = paths.owner;
                input.documents = try collectCheckDocuments(state);
            },
            .Graph => input.valid = try buildCheckGraph(state, step.entry.?, input.check.?.roots),
            .CallRow => input.calls = try readCheckCallModule(state, input.index),
            .Store => input.valid = try checkStoreTypes(state),
            .FunctionProject => {
                input.path = try prepareCheckFunction(state, input.index, step.selected.?);

                try loadFunctionProject(state, &input);
            },
            .FunctionSources => try loadFunctionSources(state, &input),
            .FunctionSignatures => input.signatures = try analyzeFunctionSignatures(state),
            .FunctionAnalyze => input.valid = try analyzeCheckedFunction(state),
            .Paths => input.valid = try checkModulePaths(state),
            .Done => {
                const outcome = step.result.?;

                if (outcome.diagnostic) |message| try state.writer.writeAll(message);

                return outcome.valid;
            },
            .Start => unreachable,
        }
    }
}

fn isAppStatePath(path: []const u8) bool {
    return std.mem.endsWith(u8, path, ".state.zx") or std.mem.endsWith(u8, path, ".listener.zx");
}

fn collectCheckDocuments(self: *State) !?DocumentRows {
    var libraries: Libraries = .{ .allocator = self.allocator };

    defer libraries.deinit();

    self.loaded = try collection.load(self.allocator, .{
        .io = self.io,
        .root = self.root,
        .entry = self.owner,
        .writer = self.writer,
        .project = self.project,
        .libraries = &libraries,
    });

    const loaded = if (self.loaded) |*result| &result.data else return null;
    var state_count: usize = 0;

    for (loaded.functions) |item| state_count += @intFromBool(isAppStatePath(item.path));

    if (state_count == 0) {
        self.regular_functions = loaded.functions;
        self.app_states = &.{};
    } else {
        const regular = try self.allocator.alloc(compiler.project.Source, loaded.functions.len - state_count);
        const app_states = try self.allocator.alloc(compiler.project.Source, state_count);
        var reg_i: usize = 0;
        var state_i: usize = 0;

        for (loaded.functions) |item| {
            if (isAppStatePath(item.path)) {
                app_states[state_i] = item;
                state_i += 1;
            } else {
                regular[reg_i] = item;
                reg_i += 1;
            }
        }

        self.regular_functions = regular;
        self.app_states = app_states;
    }

    self.module_paths = zx.memory.borrowTextColumn("path", loaded.modules);
    self.documents = .{ .source_count = self.regular_functions.len, .gateway = loaded.gateway != null, .owner = self.owner, .paths = zx.columns.columns(@FieldType(DocumentRows, "paths"), self.module_paths) };

    return self.documents;
}

fn buildCheckGraph(self: *State, entry_path: []const u8, roots: []const []const u8) !bool {
    const loaded = &self.loaded.?.data;

    self.graph_result = try graph.build(self.allocator, .{
        .entry = entry_path,
        .additional_roots = roots,
        .sources = self.regular_functions,
        .modules = loaded.modules,
        .stores = loaded.stores,
        .app_states = self.app_states,
        .project = self.project,
        .scratch_allocator = self.backing,
    });

    const result = &self.graph_result.?.value;

    if (result.* != .diagnostic) return true;

    const issue = result.diagnostic;

    return writeDiag(self.allocator, self.writer, &DiagnosticRequest{
        .path = issue.path,
        .code = issue.code,
        .message = issue.message,
        .source = null,
        .position = .{ .line = issue.location.line, .column = issue.location.column },
    });
}

fn readCheckCallModule(self: *State, index: u64) !ModuleCalls {
    const row: usize = @intCast(index);
    const graph_value = &self.graph_result.?.value.graph;
    const raw_edges = graph_value.modules.items(.dependencies)[graph_value.sources.zx_count + row];
    const raw_references = self.loaded.?.data.modules[row].indexedReferences() orelse unreachable;
    const Reference = std.meta.Elem(@TypeOf(raw_references));
    const Attribute = std.meta.Child(@typeInfo(@FieldType(Reference, "attribute")).optional.child);
    const Location = @FieldType(Attribute, "value_location");
    const call_sources = try self.allocator.realloc(self.call_sources, raw_edges.len);

    self.call_sources = call_sources;

    for (raw_edges, call_sources) |edge, *target| {
        target.* = switch (edge.target) {
            .source => |source| source,
            else => 0,
        };
    }

    self.call_edges = zx.memory.borrowReadFields(call_edge_fields, raw_edges);
    self.call_view = self.call_edges.bind(@TypeOf(self.call_view));

    self.call_references = .{
        .bytes = std.mem.sliceAsBytes(raw_references),
        .count = raw_references.len,
        .stride = @sizeOf(Reference),
        .role = @offsetOf(Reference, "role"),
        .target = @offsetOf(Reference, "target"),
        .call_role = @backingInt(@as(@FieldType(Reference, "role"), .Call)),
        .function_target = @backingInt(@as(@FieldType(Reference, "target"), .Function)),
        .attribute = @offsetOf(Reference, "attribute"),
        .attribute_size = @sizeOf(Attribute),
        .value = @offsetOf(Attribute, "value"),
        .line = @offsetOf(Attribute, "value_location") + @offsetOf(Location, "line"),
        .column = @offsetOf(Attribute, "value_location") + @offsetOf(Location, "column"),
    };

    self.module_calls = .{
        .edges = self.call_view,
        .sources = call_sources,
        .call_kind = @backingInt(@as(graph.Reference, .call)),
        .references = self.call_references,
    };

    return self.module_calls;
}

fn checkStoreTypes(self: *State) !bool {
    self.closeGraph();

    const stores = self.loaded.?.data.stores;

    if (stores.len == 0) return true;

    const location = stores[0].node.location;

    return writeDiag(self.allocator, self.writer, &DiagnosticRequest{
        .path = stores[0].path,
        .code = "module",
        .message = ".store.rx has been removed; use .state.zx with createState and <State>",
        .position = .{ .line = location.line, .column = location.column },
        .source = null,
    });
}

fn prepareCheckFunction(self: *State, index: u64, calls: []const SelectedCall) ![]const u8 {
    if (self.snapshot == null) {
        self.snapshot = WorkspaceSnapshot.init(self.backing);

        try self.snapshot.?.initializeStore();
    }

    const scratch = &self.scratch.?;

    if (self.function != null) {
        self.function = null;
        _ = scratch.reset(.retain_capacity);
    }

    const allocator = scratch.allocator();
    const function = self.regular_functions[@intCast(index)];
    const path = try std.fs.path.resolve(allocator, &.{ self.root, function.path });

    self.function = .{
        .allocator = allocator,
        .path = path,
        .source = function.source,
        .calls = try allocator.dupe(Selection, calls),
    };

    return path;
}

fn checkModulePaths(self: *State) !bool {
    self.closeFunctions();

    const modules = self.loaded.?.data.modules;
    var result = try rx.validateModulePaths(self.result_allocator, modules);

    defer result.deinit();

    if (result.value != .diagnostic) return true;

    const diagnostic = result.value.diagnostic;

    return reportRx(self.allocator, self.writer, modules[diagnostic.source_index].path, diagnostic.issue);
}

const WorkspaceSnapshot = struct {
    arena: std.heap.ArenaAllocator,
    parse_cache: compiler.project.ParseCache,
    libraries: Libraries,
    texts: project_sources.RetainedTexts,
    store_initialized: bool = false,
    fn init(backing: std.mem.Allocator) WorkspaceSnapshot {
        return .{
            .arena = std.heap.ArenaAllocator.init(backing),
            .parse_cache = .{ .allocator = backing },
            .libraries = .{ .allocator = backing },
            .texts = .{ .store = .{ .arena = undefined } },
        };
    }
    fn initializeStore(self: *WorkspaceSnapshot) !void {
        self.texts.store.arena = &self.arena;

        try self.texts.store.initialize();

        self.store_initialized = true;
    }

    fn deinit(self: *WorkspaceSnapshot) void {
        if (self.store_initialized) self.texts.store.deinit();

        self.libraries.deinit();
        self.parse_cache.deinit();
        self.arena.deinit();
    }
};

const Function = struct {
    allocator: std.mem.Allocator,
    path: []const u8,
    source: []const u8,
    calls: []const Selection,
    loaded: project.Loaded = undefined,
    detected: project_sources.Detected = undefined,
};

fn loadFunctionProject(state: *State, input: *Input) !void {
    const self = &state.function.?;
    const scope_roots = zx.memory.borrowTextColumn("root", state.project.package_scopes);
    const reuse_root = rx_exports.rx_reuse_root;
    const Param = @typeInfo(@TypeOf(reuse_root)).@"fn".param_types[1].?;
    const Request = zx.facade.DerefOne(Param);

    const request: Request = .{
        .loaded = state.loaded_project != null,
        .has_config = state.config_path != null,
        .root = state.root,
        .path = self.path,
        .scope_roots = zx.columns.pointer(@FieldType(Request, "scope_roots"), &scope_roots),
    };

    if (try reuse_root(self.allocator, zx.facade.ref(Param, &request))) {
        self.loaded = state.loaded_project.?;
        self.loaded.project.entry = self.path;
    } else {
        self.loaded = project.load(state.io, self.allocator, self.path, state.config_path) catch |err| {
            if (err == error.OutOfMemory or err == error.InternalOverflow) return err;

            input.config_path = state.config_path;
            input.function_error = @errorName(err);

            return;
        };

        if (self.loaded.diagnostic == null) _ = try std_bundle.apply(state.io, self.allocator, &self.loaded.project, state.std_bundle, state.env);
    }

    input.load_issue = self.loaded.diagnostic;
    input.root = if (input.load_issue == null) self.loaded.project.root_dir else null;
}

fn loadFunctionSources(state: *State, input: *Input) !void {
    const self = &state.function.?;
    const snapshot = &state.snapshot.?;

    self.detected = project_sources.readDetectingRxCached(state.io, self.allocator, self.source, self.loaded.project, &snapshot.parse_cache, null, &snapshot.libraries, &snapshot.texts) catch |err| {
        if (err == error.OutOfMemory or err == error.InternalOverflow) return err;

        input.function_error = @errorName(err);

        return;
    };

    try std_bundle.ensureLoaded(state.io, &snapshot.libraries, self.loaded.project, self.detected.sources, &.{});

    self.loaded.project.compiled_libraries = snapshot.libraries.libraries.items;
    input.has_rx = self.detected.has_rx;
}

fn analyzeFunctionSignatures(state: *State) !?SignatureCheck {
    const self = &state.function.?;
    const inputs = self.detected.sources;
    var signed = try compiler.project.analyzeSignaturesWithCache(self.allocator, inputs, &.{self.path}, self.loaded.project, &state.snapshot.?.parse_cache);

    defer signed.deinit();

    if (signed.value == .diagnostic) {
        _ = try report(self.allocator, state.writer, inputs, signed.value.diagnostic);

        return null;
    }

    const modules = signed.value.data.modules;
    const checked = named.inspect(self.calls, modules, self.path);
    const flags = zx.memory.borrowNestedColumn(bool, &.{ "signature", "has_deferred_source" }, modules);
    const paths = zx.memory.borrowNestedColumn([]const u8, &.{ "signature", "deferred_source" }, modules);
    const delegate = rx_exports.rx_signature_delegate;
    const Param = @typeInfo(@TypeOf(delegate)).@"fn".param_types[1].?;
    const Request = zx.facade.DerefOne(Param);
    const View = @FieldType(Request, "deferred");

    const request: Request = .{
        .default_call = checked.default_call,
        .rejected = checked.rejected,
        .deferred = .{
            .flags = zx.columns.pointer(@FieldType(View, "flags"), &flags),
            .paths = zx.columns.pointer(@FieldType(View, "paths"), &paths),
        },
    };

    return try delegate(self.allocator, zx.facade.ref(Param, &request));
}

fn analyzeCheckedFunction(state: *State) !bool {
    const self = &state.function.?;
    const inputs = self.detected.sources;
    var analyzed = try compiler.analyzeProjectWithCache(self.allocator, inputs, self.loaded.project, &state.snapshot.?.parse_cache);

    defer analyzed.deinit();

    if (analyzed.value == .diagnostic) return report(self.allocator, state.writer, inputs, analyzed.value.diagnostic);

    const checked = named.inspect(self.calls, analyzed.modules, self.path);
    const diagnostic = try rx_exports.rx_function_analysis_diagnostic(self.allocator, &.{ .path = self.path, .default_call = checked.default_call, .rejected = if (checked.rejected) |index| self.calls[@intCast(index)] else null, .type_only = analyzed.value.ir.type_only });

    if (diagnostic) |message| try state.writer.writeAll(message);

    return diagnostic == null;
}

fn report(allocator: std.mem.Allocator, writer: *std.Io.Writer, inputs: []const compiler.project.Source, issue: anytype) !bool {
    const input = inputs[issue.source_index orelse 0];

    return writeDiag(allocator, writer, &DiagnosticRequest{
        .path = input.path,
        .code = @tagName(issue.code),
        .message = issue.message,
        .position = null,
        .source = .{ .bytes = input.original orelse input.source, .offset = issue.span.start },
    });
}

const Selection = @import("cli_abi").layouts.@"zig:rx_checking_host".SelectedCall;

pub fn entry(io: std.Io, allocator: std.mem.Allocator, scratch: std.mem.Allocator, path: []const u8, config_path: ?[]const u8, std_bundle_enabled: bool, env: ?*const std.process.Environ.Map, writer: *std.Io.Writer) !bool {
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    return check(io, arena.allocator(), allocator, scratch, path, config_path, std_bundle_enabled, env, writer);
}

pub fn sources(io: std.Io, allocator: std.mem.Allocator, paths: []const []const u8, writer: *std.Io.Writer) !bool {
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const temporary = arena.allocator();
    const loaded = try @import("cli_source").read_rx_check_sources.executeIn(temporary, paths, io);

    if (loaded.diagnostic) |message| {
        try writer.writeAll(message);

        return false;
    }

    const documents = try temporary.alloc(rx.TextSource, loaded.entries.len);

    for (loaded.entries, documents) |entry_source, *document|
        document.* = .{ .path = entry_source.path, .source = entry_source.source };

    return validate(allocator, documents, writer);
}

fn validate(allocator: std.mem.Allocator, documents: []const rx.TextSource, writer: *std.Io.Writer) !bool {
    var result = try rx.parseModules(allocator, documents);

    defer result.deinit();

    if (result.value != .diagnostic) return true;

    const diagnostic = result.value.diagnostic;

    return reportRx(allocator, writer, documents[diagnostic.source_index].path, diagnostic.issue);
}

fn reportRx(allocator: std.mem.Allocator, writer: *std.Io.Writer, path: []const u8, issue: rx.Diagnostic) !bool {
    return writeDiag(allocator, writer, &DiagnosticRequest{
        .path = path,
        .code = @tagName(issue.code),
        .message = issue.message,
        .source = null,
        .position = .{ .line = issue.location.line, .column = issue.location.column },
    });
}

const DiagnosticRequest = zx.facade.DerefOne(@typeInfo(@TypeOf(rx_exports.cli_diagnostic)).@"fn".param_types[1].?);

fn writeDiag(allocator: std.mem.Allocator, writer: *std.Io.Writer, req: anytype) !bool {
    const message = try rx_exports.cli_diagnostic(allocator, req);

    defer allocator.free(message);

    try writer.writeAll(message);

    return false;
}
