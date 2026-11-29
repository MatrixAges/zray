const std = @import("std");
const rx = @import("rx");
const compiler = @import("compiler");
const project = @import("../project.zig");
const graph = @import("rx_analysis").project.source_graph;
const zx = @import("zx");
const project_sources = @import("../sources.zig");
const named = @import("rx_analysis").call.named;
const Libraries = @import("../library/inputs.zig");
const collection = @import("collection.zig");
const checking_abi = @import("cli_abi").layouts.@"zig:rx_checking_host";
const checking_native = @import("cli_abi").native.@"zig:rx_checking_host";
const CheckRows = checking_abi.CheckRows;
const SelectedCall = checking_native.SelectedCall;
const rule = @import("cli_source").check_rx_project;
const Input = std.meta.Child(rule.Input);
const SignatureCheck = std.meta.Child(std.meta.Child(@FieldType(Input, "signatures")));
const ModuleCalls = std.meta.Child(std.meta.Child(@FieldType(Input, "calls")));
const call_edge_fields = .{ .kinds = "reference", .named = "named" };

pub const State = struct {
    io: std.Io,
    allocator: std.mem.Allocator,
    result_allocator: std.mem.Allocator,
    scratch: ?std.heap.ArenaAllocator = null,
    backing: std.mem.Allocator,
    entry: []const u8,
    config_path: ?[]const u8,
    writer: *std.Io.Writer,
    project: compiler.project.Options = undefined,
    root: []const u8 = undefined,
    owner: []const u8 = undefined,
    loaded: ?collection.Result = null,
    functions: []const rx.TextSource = &.{},
    rows: CheckRows = undefined,
    sources: []compiler.project.Source = &.{},
    roots: [][]const u8 = &.{},
    graph_result: ?graph.Result = null,
    call_edges: zx.memory.ReadFields(call_edge_fields) = undefined,
    call_sources: []u64 = &.{},
    call_view: std.meta.Child(@FieldType(ModuleCalls, "edges")) = undefined,
    call_references: std.meta.Child(@FieldType(ModuleCalls, "references")) = undefined,
    module_calls: ModuleCalls = undefined,
    function: ?Function = null,
    fn closeGraph(self: *State) void {
        if (self.graph_result) |*result| result.deinit();

        self.graph_result = null;

        self.allocator.free(self.call_sources);
        self.allocator.free(self.sources);

        self.call_sources = &.{};
        self.sources = &.{};
    }
    fn closeFunctions(self: *State) void {
        if (self.function) |*function| function.deinit();
        if (self.scratch) |*scratch| scratch.deinit();

        self.function = null;
        self.scratch = null;
    }

    fn deinit(self: *State) void {
        self.closeFunctions();
        self.closeGraph();
        self.allocator.free(self.roots);
        if (self.loaded) |*loaded| loaded.deinit();
    }
};

pub fn check(io: std.Io, allocator: std.mem.Allocator, result_allocator: std.mem.Allocator, backing: std.mem.Allocator, entry_path: []const u8, config_path: ?[]const u8, writer: *std.Io.Writer) !bool {
    var state: State = .{
        .io = io,
        .allocator = allocator,
        .result_allocator = result_allocator,
        .backing = backing,
        .scratch = std.heap.ArenaAllocator.init(backing),
        .entry = entry_path,
        .config_path = config_path,
        .writer = writer,
    };

    defer state.deinit();

    return execute(&state);
}

fn execute(state: *State) !bool {
    var input: Input = .{
        .phase = .Start,
        .check = null,
        .buckets = &.{},
        .index = 0,
        .calls = null,
        .valid = false,
        .path = null,
        .root = null,
        .has_rx = null,
        .signatures = null,
    };

    while (true) {
        const step = try rule.executeIn(state.allocator, &input);

        input.phase = step.phase;

        if (step.buckets) |buckets| input.buckets = buckets;
        if (step.index) |index| input.index = index;

        input.calls = null;
        input.signatures = null;

        switch (step.phase) {
            .Load => input.valid = try loadCheckProject(state),
            .Documents => input.valid = try collectCheckDocuments(state),
            .Types => input.check = try collectCheckTypes(state),
            .Graph => input.valid = try buildCheckGraph(state, step.entry.?, input.check.?.roots),
            .CallRow => input.calls = try readCheckCallModule(state, input.index),
            .Store => input.valid = try checkStoreTypes(state),
            .PrepareFunction => {
                input.root = null;
                input.path = try prepareCheckFunction(state, input.index, step.selected.?);
            },
            .FunctionProject => input.root = try loadFunctionProject(state),
            .FunctionSources => input.has_rx = try loadFunctionSources(state),
            .FunctionSignatures => input.signatures = try analyzeFunctionSignatures(state),
            .FunctionAnalyze => input.valid = try analyzeCheckedFunction(state),
            .NextFunction => {},
            .Compiled => {
                input.root = null;
                input.path = null;
                input.valid = try checkCompiledModules(state);
            },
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

fn loadCheckProject(self: *State) !bool {
    const allocator = self.allocator;
    const loaded = try project.load(self.io, allocator, self.entry, self.config_path);

    if (loaded.diagnostic) |message| {
        try self.writer.print("{s}\n", .{message});

        return false;
    }

    self.project = loaded.project;
    self.root = try std.fs.path.resolve(allocator, &.{loaded.project.root_dir});
    const cwd = try std.Io.Dir.cwd().realPathFileAlloc(self.io, ".", allocator);
    const absolute = try std.fs.path.resolve(allocator, &.{ cwd, self.entry });

    self.owner = try std.fs.path.relative(allocator, self.root, null, self.root, absolute);

    return true;
}

fn collectCheckDocuments(self: *State) !bool {
    self.loaded = try collection.load(self.allocator, .{
        .io = self.io,
        .root = self.root,
        .entry = self.owner,
        .writer = self.writer,
        .project = self.project,
    });

    return self.loaded != null;
}

fn collectCheckTypes(self: *State) !?*const CheckRows {
    const loaded = &self.loaded.?.data;

    self.functions = (try @import("type_sources.zig").collect(self.allocator, .{
        .io = self.io,
        .project = self.project,
        .modules = loaded.modules,
        .stores = loaded.stores,
        .functions = loaded.functions,
        .writer = self.writer,
    })) orelse return null;

    self.roots = try self.allocator.alloc([]const u8, loaded.modules.len);

    for (loaded.modules, self.roots) |module, *path| path.* = module.path;

    self.rows = .{
        .source_count = self.functions.len,
        .gateway = loaded.gateway != null,
        .owner = self.owner,
        .roots = self.roots,
    };

    return &self.rows;
}

fn buildCheckGraph(self: *State, entry_path: []const u8, roots: []const []const u8) !bool {
    const loaded = &self.loaded.?.data;

    self.sources = try self.allocator.alloc(compiler.project.Source, self.functions.len);

    for (self.functions, self.sources) |function, *source| {
        source.* = .{ .path = function.path, .source = function.source };
    }

    self.graph_result = try graph.build(self.allocator, .{
        .entry = entry_path,
        .additional_roots = roots,
        .sources = self.sources,
        .modules = loaded.modules,
        .stores = loaded.stores,
        .project = self.project,
        .scratch_allocator = self.backing,
    });

    const result = &self.graph_result.?.value;

    if (result.* == .diagnostic) {
        const issue = result.diagnostic;

        try self.writer.print("{s}:{d}:{d}: {s}: {s}\n", .{ issue.path, issue.location.line, issue.location.column, issue.code, issue.message });

        return false;
    }

    return true;
}

fn readCheckCallModule(self: *State, index: u64) !*const ModuleCalls {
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
        .edges = &self.call_view,
        .sources = call_sources,
        .call_kind = @backingInt(@as(graph.Reference, .call)),
        .references = &self.call_references,
    };

    return &self.module_calls;
}

fn checkStoreTypes(self: *State) !bool {
    self.closeGraph();

    return @import("store_types.zig").validate(self.io, self.allocator, self.loaded.?.data, self.functions, self.project, self.writer);
}

fn prepareCheckFunction(self: *State, index: u64, calls: []const SelectedCall) ![]const u8 {
    const scratch = &self.scratch.?;

    if (self.function) |*previous| {
        previous.deinit();

        self.function = null;
        _ = scratch.reset(.retain_capacity);
    }

    const allocator = scratch.allocator();
    const function = self.functions[@intCast(index)];
    const path = try std.fs.path.resolve(allocator, &.{ self.root, function.path });
    const selections = try allocator.alloc(Selection, calls.len);

    for (calls, selections) |call, *selection| selection.* = call.*;

    self.function = Function.init(allocator, path, function.source, selections);

    return path;
}

fn checkCompiledModules(self: *State) !bool {
    self.closeFunctions();

    var libraries = @import("../library/inputs.zig"){ .allocator = self.allocator };

    defer libraries.deinit();

    return @import("type_sources.zig").collectCompiled(self.allocator, .{
        .io = self.io,
        .modules = self.loaded.?.data.modules,
        .project = self.project,
        .libraries = &libraries,
        .inputs = null,
        .writer = self.writer,
    });
}

fn checkModulePaths(self: *State) !bool {
    const modules = self.loaded.?.data.modules;
    var result = try rx.validateModulePaths(self.result_allocator, modules);

    defer result.deinit();

    if (result.value != .diagnostic) return true;

    const diagnostic = result.value.diagnostic;

    return reportRx(self.writer, modules[diagnostic.source_index].path, diagnostic.issue);
}

const Function = struct {
    allocator: std.mem.Allocator,
    path: []const u8,
    source: []const u8,
    calls: []const Selection,
    loaded: project.Loaded = undefined,
    cache: compiler.project.ParseCache,
    libraries: Libraries,
    detected: project_sources.Detected = undefined,
    signed: ?compiler.project.signature_project.Result = null,
    deferred_flags: zx.memory.ReadColumn = undefined,
    deferred_paths: zx.memory.TextColumn = undefined,
    deferred_view: std.meta.Child(std.meta.Child(@FieldType(SignatureCheck, "deferred"))) = undefined,
    signature_check: SignatureCheck = undefined,
    fn closeSignatures(self: *Function) void {
        if (self.signed) |*result| result.deinit();

        self.signed = null;
    }
    fn deinit(self: *Function) void {
        self.closeSignatures();
        self.libraries.deinit();
        self.cache.deinit();
    }
    fn init(allocator: std.mem.Allocator, path: []const u8, source: []const u8, calls: []const Selection) Function {
        return .{
            .allocator = allocator,
            .path = path,
            .source = source,
            .calls = calls,
            .cache = .{ .allocator = allocator },
            .libraries = .{ .allocator = allocator },
        };
    }
};

fn loadFunctionProject(state: *State) !?[]const u8 {
    const self = &state.function.?;

    self.loaded = project.load(state.io, self.allocator, self.path, state.config_path) catch |err| {
        if (err == error.OutOfMemory) return err;

        try state.writer.print("{s}: {s}\n", .{ state.config_path orelse "pkg.yaml", @errorName(err) });

        return null;
    };

    if (self.loaded.diagnostic) |message| {
        try state.writer.print("{s}\n", .{message});

        return null;
    }

    return self.loaded.project.root_dir;
}

fn loadFunctionSources(state: *State) !?bool {
    const self = &state.function.?;

    self.detected = project_sources.readDetectingRx(state.io, self.allocator, self.source, self.loaded.project, &self.cache, null, &self.libraries) catch |err| {
        if (err == error.OutOfMemory) return err;
        try state.writer.print("{s}: source loading: {s}\n", .{ self.path, @errorName(err) });

        return null;
    };

    self.loaded.project.compiled_libraries = self.libraries.libraries.items;

    return self.detected.has_rx;
}

fn analyzeFunctionSignatures(state: *State) !*const SignatureCheck {
    const self = &state.function.?;
    const inputs = self.detected.sources;
    self.signed = try compiler.project.analyzeSignaturesWithCache(self.allocator, inputs, &.{self.path}, self.loaded.project, &self.cache);

    const result = &self.signed.?.value;

    if (result.* == .diagnostic) {
        _ = try report(state.writer, inputs, result.diagnostic);
        self.signature_check = .{ .valid = false, .default_call = false, .deferred = null };

        return &self.signature_check;
    }

    const checked = named.inspect(self.calls, result.data.modules, self.path);

    if (checked.rejected) |index| {
        _ = try rejectNamed(state.writer, self.calls[@intCast(index)]);
        self.signature_check = .{ .valid = false, .default_call = false, .deferred = null };

        return &self.signature_check;
    }

    const modules = result.data.modules;

    self.deferred_flags = zx.memory.borrowNestedColumn(bool, &.{ "signature", "has_deferred_source" }, modules);
    self.deferred_paths = zx.memory.borrowNestedColumn([]const u8, &.{ "signature", "deferred_source" }, modules);

    self.deferred_view = .{
        .flags = zx.columns.pointer(@FieldType(@TypeOf(self.deferred_view), "flags"), @as(*const zx.memory.ReadColumn, &self.deferred_flags)),
        .paths = zx.columns.pointer(@FieldType(@TypeOf(self.deferred_view), "paths"), @as(*const zx.memory.TextColumn, &self.deferred_paths)),
    };

    self.signature_check = .{
        .valid = true,
        .default_call = checked.default_call,
        .deferred = if (checked.default_call) &self.deferred_view else null,
    };

    return &self.signature_check;
}

fn analyzeCheckedFunction(state: *State) !bool {
    const self = &state.function.?;

    self.closeSignatures();

    const inputs = self.detected.sources;
    var analyzed = try compiler.analyzeProjectWithCache(self.allocator, inputs, self.loaded.project, &self.cache);

    defer analyzed.deinit();

    if (analyzed.value == .diagnostic) return report(state.writer, inputs, analyzed.value.diagnostic);

    const checked = named.inspect(self.calls, analyzed.modules, self.path);

    if (checked.rejected) |index| return rejectNamed(state.writer, self.calls[@intCast(index)]);

    if (checked.default_call and analyzed.value.ir.type_only) {
        try state.writer.print("{s}: Call.fn requires an executable ZX module with a default function\n", .{self.path});

        return false;
    }

    return true;
}

fn report(writer: *std.Io.Writer, inputs: []const compiler.project.Source, issue: anytype) !bool {
    const index = issue.source_index orelse 0;
    const location = zx.source.locate(inputs[index].original orelse inputs[index].source, issue.span.start);

    try writer.print("{s}:{d}:{d}: {t}: {s}\n", .{ inputs[index].path, location.line, location.column, issue.code, issue.message });

    return false;
}

const Selection = @import("cli_abi").layouts.@"zig:rx_checking_host".SelectedCall;

fn rejectNamed(writer: *std.Io.Writer, call: Selection) !bool {
    try writer.print("{s}:{d}:{d}: module: ZX source does not export the selected callable function '{s}'\n", .{ call.owner, call.line, call.column, call.member.? });

    return false;
}

pub fn entry(io: std.Io, allocator: std.mem.Allocator, scratch: std.mem.Allocator, path: []const u8, config_path: ?[]const u8, writer: *std.Io.Writer) !bool {
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    return check(io, arena.allocator(), allocator, scratch, path, config_path, writer);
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

    for (loaded.entries, documents) |loaded_source, *document| {
        document.* = .{ .path = loaded_source.path, .source = loaded_source.source };
    }

    return validate(allocator, documents, writer);
}

fn validate(allocator: std.mem.Allocator, documents: []const rx.TextSource, writer: *std.Io.Writer) !bool {
    var result = try rx.parseModules(allocator, documents);

    defer result.deinit();

    if (result.value == .diagnostic) {
        const diagnostic = result.value.diagnostic;

        return reportRx(writer, documents[diagnostic.source_index].path, diagnostic.issue);
    }

    return true;
}

fn reportRx(writer: *std.Io.Writer, path: []const u8, issue: rx.Diagnostic) !bool {
    try writer.print("{s}:{d}:{d}: {t}: {s}\n", .{ path, issue.location.line, issue.location.column, issue.code, issue.message });

    return false;
}
