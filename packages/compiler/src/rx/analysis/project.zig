const std = @import("std");
const frontend = @import("frontend");
const rx = @import("rx");
const zx = @import("zx");
const Module = @import("module.zig");
const SourceMap = @import("module.zig").SourceMap;
const Inputs = @import("project/prepare.zig").CallInputs;
const target = @import("call/target.zig");
pub const source_graph = @import("project/source_graph.zig");
pub const History = @import("project/history.zig").History;
pub const ModuleDigest = @import("project/history.zig").Digest;
pub const resident = @import("project/history.zig").Resident;

pub const Options = struct {
    entry: []const u8,
    exports: []const Export = &.{},
    modules: []const rx.ModuleSource,
    stores: []const rx.ModuleSource = &.{},
    sources: []const frontend.project.Source,
    project: frontend.project.Options = .{ .entry = "" },
    /// Backing for temporary analysis arenas when `allocator` itself retains freed allocations.
    scratch_allocator: ?std.mem.Allocator = null,
    /// Shared with earlier source graph passes so each module is parsed once; it must outlive the result.
    parse_cache: ?*frontend.project.ParseCache = null,
    /// Reuses modules of the analysis it names; the parse cache must then keep the results that analysis used.
    history: ?*History = null,
};

pub const Export = struct { name: []const u8, path: []const u8 };

pub fn infer(allocator: std.mem.Allocator, options: Options) std.mem.Allocator.Error!Module.Result {
    var arena = std.heap.ArenaAllocator.init(allocator);

    errdefer arena.deinit();

    const value = try inferIn(arena.allocator(), options.scratch_allocator orelse allocator, options);

    return .{ .arena = arena, .value = value };
}

fn inferIn(allocator: std.mem.Allocator, backing: std.mem.Allocator, options: Options) std.mem.Allocator.Error!Module.Value {
    var local = frontend.project.ParseCache{ .allocator = allocator };

    defer local.deinit();

    var inputs: Inputs = .{ .arena = .init(backing) };

    defer inputs.arena.deinit();

    var state: InferencePhase.State = .{
        .allocator = allocator,
        .backing = backing,
        .options = options,
        .cache = options.parse_cache orelse &local,
        .inputs = &inputs,
    };

    return state.run();
}

pub fn report(allocator: std.mem.Allocator, source_map: SourceMap, reporter: zx.Reporter, err: zx.Error) std.mem.Allocator.Error!Module.Value {
    if (err == error.OutOfMemory) return error.OutOfMemory;

    const issue = reporter.diagnostic.?;
    const origin = source_map.find(issue.span.start).?;

    return failure(allocator, .{ .path = origin.path, .location = origin.location, .code = @tagName(issue.code), .message = issue.message });
}

pub fn failure(allocator: std.mem.Allocator, issue: target.Diagnostic) std.mem.Allocator.Error!Module.Value {
    const value = try target.failure(allocator, issue);

    return .{ .diagnostic = value.diagnostic };
}

pub fn remap(allocator: std.mem.Allocator, options: Options, issue: target.Diagnostic) std.mem.Allocator.Error!Module.Value {
    for (options.sources) |source| {
        if (source.template_origins.len == 0) continue;

        const path = try std.fs.path.resolve(allocator, &.{ options.project.root_dir, source.path });

        if (!std.mem.eql(u8, path, issue.path)) continue;

        const origin = frontend.project.resources.locate(source, issue.location.offset);
        const position = zx.source.locate(origin.source, origin.offset);

        return failure(allocator, .{ .path = origin.path, .location = .{ .offset = origin.offset, .line = position.line, .column = position.column }, .code = issue.code, .message = issue.message });
    }

    return failure(allocator, issue);
}

pub const execution = struct {
    pub fn snapshot(comptime Object: type, values: anytype) Object {
        var object: Object = undefined;

        inline for (@typeInfo(Object).@"struct".field_names) |name| {
            @field(object, name) = if (comptime @hasField(@TypeOf(values), name)) @field(values, name) else null;
        }

        return object;
    }
    pub fn run(comptime entry: type, backing: std.mem.Allocator, input: entry.Input, host: anytype) zx.Error!void {
        var arena = std.heap.ArenaAllocator.init(backing);

        defer arena.deinit();

        var buffer: [512]u8 = undefined;
        var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());

        return entry.executeIn(scratch.allocator(), input, host) catch |err| switch (@as(anyerror, err)) {
            error.Overflow, error.IntegerOverflow => error.OutOfMemory,
            else => @import("frontend").project.executionError(err),
        };
    }
};

const InferencePhase = struct {
    const Frame = @import("project/history.zig").Frame;
    const registry = @import("store/registry.zig");
    const Error = zx.Error;
    const generated = @import("rx_options").generated_graph;

    pub const State = struct {
        allocator: std.mem.Allocator,
        backing: std.mem.Allocator,
        options: Options,
        cache: *frontend.project.ParseCache,
        inputs: *Inputs,
        frame: Frame = undefined,
        result: ?Module.Value = null,
        issue: ?target.Diagnostic = null,
        pub fn run(self: *State) std.mem.Allocator.Error!Module.Value {
            self.execute() catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                error.InvalidSource => {
                    if (self.result) |result| return result;

                    return remap(self.allocator, self.options, self.issue.?);
                },
            };

            return self.result.?;
        }
        fn execute(self: *State) Error!void {
            const history = self.options.history;
            const previous = if (history) |record| record.previous != null else false;
            const bodies_only = if (history) |record| record.bodies_only else false;
            const stores = self.options.stores.len;

            var derivation: Derivation = .{
                .allocator = self.allocator,
                .backing = self.backing,
                .options = &self.options,
                .cache = self.cache,
                .inputs = self.inputs,
                .frame = &self.frame,
                .issue = &self.issue,
                .project_options = self.options.project,
            };

            derivation.project_options.source_index = null;

            defer derivation.deinit();

            if (comptime generated) {
                return self.runInference(&derivation, previous, bodies_only, stores);
            }

            const retained = previous and bodies_only;

            try self.normalize();
            if (retained) self.restore() else try derivation.runSeed(previous and stores == 0);
            try self.compile();
            try self.publishStores(retained);
        }
        fn runInference(self: *State, derivation: *Derivation, previous: bool, bodies_only: bool, stores: usize) Error!void {
            const Solver = @import("project/constraints.zig").Solver;
            const entry = Solver.rule;
            const phase = comptime Solver.slot("retained");
            const derive = comptime Solver.slot("zx_entry");
            const Phase = Solver.Store(phase);
            const Derived = Solver.Store(derive);
            var arena = std.heap.ArenaAllocator.init(self.backing);

            defer arena.deinit();

            var stages: Solver.Stages = undefined;
            var solve: Solver.State = .{ .derivation = derivation, .workspace = .init(self.backing), .pending = .init(self.backing) };
            const constraints = Solver.prepare(&solve, &stages, arena.allocator());

            defer stages.deinit();
            defer solve.workspace.deinit();
            defer solve.pending.deinit();
            defer solve.close();

            const Native = struct {
                state: *State,
                derivation: *Derivation,
                solver: *Solver.State,
                solver_replies: *Solver.Replies,
                reply: *std.meta.Child(Derived),
                store_0: *Solver.Store("store_0") = undefined,
                store_1: *Solver.Store("store_1") = undefined,
                store_2: *Solver.Store("store_2") = undefined,
                store_3: *Solver.Store("store_3") = undefined,
                store_4: *Solver.Store("store_4") = undefined,
                store_5: *Solver.Store("store_5") = undefined,
                store_6: *Solver.Store("store_6") = undefined,
                store_7: *Solver.Store("store_7") = undefined,
                pub fn commit(native: *@This(), pending: entry.zx_pending) Error!void {
                    const state = native.state;

                    if (@field(pending, phase)) |effect| switch (effect.step) {
                        .Normalize => try state.normalize(),
                        .Restore => state.restore(),
                        .Compile => try state.compile(),
                        .Publish => try state.publishStores(effect.retained),
                    };

                    if (@field(pending, derive)) |effect| {
                        switch (effect.step) {
                            .OpenConstraints => try native.solver.open(),
                            .CloseConstraints => native.solver.close(),
                            else => try native.derivation.commit(effect, native.reply),
                        }
                    }

                    try native.solver.commit(pending, native.solver_replies);
                }
            };

            const first: std.meta.Child(Phase) = .{ .step = .Normalize, .retained = false };

            var reply: std.meta.Child(Derived) = .{
                .step = .Modules,
                .row = null,
                .zx_entry = null,
                .restored = false,
                .entry = "",
                .module_paths = &.{},
            };

            var solver_replies: Solver.Replies = .{};
            var phase_store: Phase = &first;
            var derive_store: Derived = &reply;
            var host: Native = .{ .state = self, .derivation = derivation, .solver = &solve, .solver_replies = &solver_replies, .reply = &reply };
            var slots: Solver.StorePointers = undefined;

            @field(host, phase) = &phase_store;
            @field(host, derive) = &derive_store;
            solver_replies.bind(&host, &slots);

            return entry.executeIn(stages.scope.allocator(), &.{
                .history = &.{ .previous = previous, .bodies_only = bodies_only, .stores = stores },
                .entry = self.options.entry,
                .shortcuts = @ptrCast(&derivation.shortcuts),
                .constraints = &constraints,
            }, &host) catch |err| {
                const issue: Error = switch (@as(anyerror, err)) {
                    error.Overflow, error.IntegerOverflow => error.OutOfMemory,
                    else => frontend.project.executionError(err),
                };

                if (solve.started) return solve.report(issue);

                return issue;
            };
        }
        fn restore(self: *State) void {
            self.frame = self.options.history.?.previous.?.derived;
        }
        fn publishStores(self: *State, retained: bool) Error!void {
            const contract = &self.result.?.contract;

            contract.store_definitions = try registry.publish(self.allocator, self.frame.definitions, contract, retained);
        }

        fn normalize(self: *State) Error!void {
            self.options.sources = switch (try frontend.project.prepareSources(self.allocator, self.options.sources, self.options.project)) {
                .sources => |items| items,
                .diagnostic => |issue| {
                    const source = self.options.sources[issue.source_index.?];
                    const location = zx.source.locate(source.source, issue.span.start);

                    self.result = try failure(self.allocator, .{
                        .path = source.path,
                        .location = .{ .offset = issue.span.start, .line = location.line, .column = location.column },
                        .code = @tagName(issue.code),
                        .message = issue.message,
                    });

                    return error.InvalidSource;
                },
            };
        }
        fn compile(self: *State) Error!void {
            const result = try @import("project/mixed.zig").compile(self.allocator, self.backing, self.frame, self.options.modules, self.options.sources, self.options.exports, self.cache, self.options.history, self.inputs);

            if (result == .diagnostic) {
                self.issue = result.diagnostic;

                return error.InvalidSource;
            }

            self.result = result;
        }
    };
};

pub const Derivation = struct {
    const Error = zx.Error;
    const generated = @import("rx_options").generated_graph;

    allocator: std.mem.Allocator,
    backing: std.mem.Allocator,
    options: *const Options,
    cache: *frontend.project.ParseCache,
    inputs: *Inputs,
    frame: *@import("project/history.zig").Frame,
    issue: *?target.Diagnostic,
    project_options: frontend.project.Options,
    paths: frontend.project.source_index.Map = .empty,
    prefetched: frontend.project.ParseCache.Prefetched = .{},
    sources: []const rx.ModuleSource = &.{},
    entry: []const u8 = "",
    entry_index: ?usize = null,
    dependencies: ?source_graph.Graph = null,
    entries: []const u64 = &.{},
    signatures_data: ?frontend.project.signature_project.Data = null,
    indexed: ?source_graph.Signatures = null,
    registered: ?@import("store/registry.zig").Data = null,
    prepared: ?@import("project/prepare.zig").Loaded = null,
    shortcuts: if (generated) zx.memory.ReadColumn else void = undefined,
    fn deinit(self: *Derivation) void {
        self.prefetched.deinit(self.backing);
        self.paths.deinit(self.backing);

        if (self.entries.len != 0) self.backing.free(self.entries);
    }
    fn runSeed(self: *Derivation, check_signatures: bool) zx.Error!void {
        const paths = try self.modules();
        const is_zx = std.mem.endsWith(u8, self.options.entry, ".zx");

        try self.normalizeEntry(is_zx);

        if (!is_zx) {
            const selected = for (paths, 0..) |path, row| {
                if (std.mem.eql(u8, path, self.entry)) break @as(?usize, row);
            } else null;

            try self.recordEntry(selected);
        }

        try self.graph();
        try self.orderSignatures();
        if (!check_signatures or !self.restoreSignatures()) try self.analyzeSignatures();
        try self.index();
        try self.stores();
        try self.prepare();
        try @import("project/constraints.zig").Solver.runSeed(self);

        for (self.prepared.?.modules, 0..) |*module, row| {
            if (module.deferred_shortcut) try self.completeShortcut(row);
        }

        self.publish();
    }

    fn commit(self: *Derivation, effect: anytype, reply: anytype) zx.Error!void {
        switch (effect.step) {
            .Modules => reply.module_paths = try self.modules(),
            .NormalizeEntry => {
                try self.normalizeEntry(effect.zx_entry.?);

                reply.entry = self.entry;
            },
            .RecordEntry => try self.recordEntry(if (effect.row) |row| @intCast(row) else null),
            .Graph => try self.graph(),
            .OrderSignatures => try self.orderSignatures(),
            .RestoreSignatures => reply.restored = self.restoreSignatures(),
            .AnalyzeSignatures => try self.analyzeSignatures(),
            .IndexSignatures => try self.index(),
            .LoadStores => try self.stores(),
            .PrepareFlow => try self.prepare(),
            .OpenConstraints, .CloseConstraints => unreachable,
            .CompleteShortcut => try self.completeShortcut(@intCast(effect.row.?)),
            .Publish => self.publish(),
        }
    }

    fn modules(self: *Derivation) Error![]const []const u8 {
        const options = self.options;
        const allocator = self.allocator;
        const items = try allocator.dupe(rx.ModuleSource, options.modules);
        var owner_buffer: [512]u8 = undefined;
        var scope_paths = std.heap.BufferFirstAllocator.init(&owner_buffer, self.backing);
        const temporary = scope_paths.allocator();

        for (items) |*source| {
            const owner = try std.fs.path.resolve(temporary, &.{ self.project_options.root_dir, source.path });

            defer temporary.free(owner);

            source.packages = rx.module_reference.dependencies(self.project_options, owner);
        }

        const checked = try rx.validateModulePaths(allocator, items);

        if (checked.value == .diagnostic) {
            const issue = checked.value.diagnostic;

            return self.fail(.{ .path = options.modules[issue.source_index].path, .location = issue.issue.location, .code = @tagName(issue.issue.code), .message = issue.issue.message });
        }

        for (items, checked.value.data) |*item, path| item.path = path;

        self.sources = items;

        return checked.value.data;
    }

    const root_location: rx.ast.Location = .{ .offset = 0, .line = 1, .column = 1 };

    fn normalizeEntry(self: *Derivation, is_zx: bool) Error!void {
        const path = self.options.entry;
        const allocator = self.allocator;

        self.entry = if (is_zx)
            try std.fs.path.resolve(allocator, &.{ self.project_options.root_dir, path })

        else
            rx.normalizeModulePath(allocator, path) catch |err| {
                if (err == error.OutOfMemory) return error.OutOfMemory;

                return self.fail(.{
                    .path = path,
                    .location = root_location,
                    .code = "module",
                    .message = "entry must name a registered source module inside the project root",
                });
            };
    }
    fn recordEntry(self: *Derivation, selected: ?usize) Error!void {
        self.entry_index = selected orelse return self.fail(.{
            .path = self.entry,
            .location = root_location,
            .code = "module",
            .message = "RX entry is not registered in the module collection",
        });
    }
    fn graph(self: *Derivation) Error!void {
        const options = self.options;

        const result = try source_graph.buildWithRoots(self.allocator, .{
            .entry = if (self.entry_index == null) options.entry else self.entry,
            .include_rx_modules = true,
            .sources = options.sources,
            .modules = self.sources,
            .stores = options.stores,
            .project = self.project_options,
            .parse_cache = self.cache,
            .prefetched = &self.prefetched,
            .scratch_allocator = self.backing,
            .registered_paths = &self.paths,
            .retain_source_dependencies = options.history != null,
        }, options.exports);

        if (result.value == .diagnostic) return self.fail(result.value.diagnostic);

        self.dependencies = result.value.graph;
    }

    fn restoreSignatures(self: *Derivation) bool {
        const record = self.options.history.?;
        const earlier = record.signatures(self.options.sources, &self.dependencies.?, self.entries) orelse return false;

        record.signatures_reused = true;
        self.signatures_data = earlier;

        return true;
    }
    fn analyzeSignatures(self: *Derivation) Error!void {
        const result = try frontend.project.analyzePrefetchedSignatures(self.allocator, self.prefetched, self.entries, self.project_options, &self.paths);

        if (result.value == .diagnostic) {
            const issue = result.value.diagnostic;
            const source = if (issue.source_index) |row| self.options.sources[row] else null;
            const location: zx.source.Location = if (source) |value| zx.source.locate(value.source, issue.span.start) else .{ .line = 1, .column = 1 };

            return self.fail(.{
                .path = if (source) |value| value.path else self.entry,
                .location = .{ .offset = issue.span.start, .line = location.line, .column = location.column },
                .code = @tagName(issue.code),
                .message = issue.message,
            });
        }

        self.signatures_data = result.value.data;
    }

    fn orderSignatures(self: *Derivation) std.mem.Allocator.Error!void {
        self.entries = try source_graph.orderedRows(self.backing, &self.dependencies.?, .zx);
    }

    fn index(self: *Derivation) Error!void {
        self.backing.free(self.entries);

        self.entries = &.{};

        self.prefetched.deinit(self.backing);

        const values = &self.signatures_data.?;

        self.project_options.context.types = values.types;
        self.project_options.context.nominal_types = values.nominal_types;
        self.project_options.context.native_modules = values.native_modules;
        self.indexed = try source_graph.Signatures.init(self.allocator, self.dependencies.?, values.modules, &self.paths);

        self.paths.deinit(self.backing);

        self.paths = .empty;
    }

    fn stores(self: *Derivation) Error!void {
        const registry = @import("store/registry.zig");
        const dependencies = &self.dependencies.?;
        const edges = dependencies.modules.items(.dependencies)[dependencies.sources.rx_end..];
        const result = try registry.loadSignaturesIn(self.allocator, self.backing, self.options.stores, self.project_options.context, edges, self.indexed.?);

        if (result == .diagnostic) {
            self.issue.* = result.diagnostic;

            return error.InvalidSource;
        }

        self.registered = result.data;
        self.project_options.context = result.data.context;
    }

    fn prepare(self: *Derivation) Error!void {
        const dependencies = &self.dependencies.?;
        const edges = dependencies.modules.items(.dependencies)[dependencies.sources.zx_count..dependencies.sources.rx_end];
        const result = try @import("project/prepare.zig").loadSignatures(self.allocator, self.backing, self.sources, edges, self.project_options, self.registered.?.definitions, self.indexed.?, self.inputs);

        if (result == .diagnostic) {
            self.issue.* = result.diagnostic;

            return error.InvalidSource;
        }

        self.prepared = result.loaded;

        if (comptime generated) self.shortcuts = zx.memory.borrowReadColumn(bool, "deferred_shortcut", result.loaded.modules);
    }
    fn completeShortcut(self: *Derivation, row: usize) std.mem.Allocator.Error!void {
        const shorthand = @import("project/flow.zig").Shorthand;
        const module = &self.prepared.?.modules[row];
        const signatures = self.frame.resolved;
        const call = shorthand.call_index;
        const plan = try shorthand.lower(self.allocator, module.calls.items(.node)[call], call, @fromBackingInt(signatures.inputs[row]), @fromBackingInt(signatures.outputs[row]));

        module.calls.items(.node)[call] = plan.node;
        module.calls.items(.input)[call] = plan.input;
        module.plan = plan.flow;
    }

    fn publish(self: *Derivation) void {
        const dependencies = &self.dependencies.?;
        self.frame.stores = self.options.stores;
        self.frame.modules = self.sources;
        self.frame.dependencies = dependencies.*;
        self.frame.export_roots = dependencies.additional_roots[self.sources.len..];
        self.frame.definitions = self.registered.?.definitions;
        self.frame.loaded = self.prepared.?;
        self.frame.signatures = self.signatures_data.?;
        self.frame.signature_indices = self.indexed.?.indices;
    }

    pub fn fail(self: *Derivation, diagnostic: target.Diagnostic) Error {
        const value = try failure(self.allocator, diagnostic);

        self.issue.* = value.diagnostic;

        return error.InvalidSource;
    }
};
