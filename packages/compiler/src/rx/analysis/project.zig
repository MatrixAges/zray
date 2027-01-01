const std = @import("std");
const frontend = @import("frontend");
const rx = @import("rx");
const zx = @import("zx");
const AppState = @import("app_state.zig");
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
    /// Keeps entry call metadata (`Contract.calls`) when callers inspect it.
    retain_entry_calls: bool = true,
    /// Keeps only RX modules reachable from `entry`, `exports`, and `stores`, avoiding a separate pre-pass.
    select_reachable_rx: bool = false,
    /// Optional collector populated with full module-graph reachability and export references before compaction.
    unreferenced_sink: ?*frontend.project.unreferenced.Collector = null,
};

pub const Export = struct { name: []const u8, path: []const u8 };

pub fn infer(allocator: std.mem.Allocator, options: Options) rx.HostError!Module.Result {
    var arena = std.heap.ArenaAllocator.init(allocator);

    errdefer arena.deinit();

    const backing = options.scratch_allocator orelse allocator;
    var local = frontend.project.ParseCache{ .allocator = arena.allocator() };

    defer local.deinit();

    var inputs: Inputs = .{ .arena = .init(backing) };

    defer inputs.arena.deinit();

    var state: InferencePhase.State = .{ .allocator = arena.allocator(), .backing = backing, .options = options, .cache = options.parse_cache orelse &local, .inputs = &inputs };
    const value = try state.run();

    return .{ .arena = arena, .value = value };
}

pub fn report(allocator: std.mem.Allocator, source_map: SourceMap, reporter: zx.Reporter, err: zx.Error) rx.HostError!Module.Value {
    if (err == error.OutOfMemory or err == error.InternalOverflow) return @errorCast(err);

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

const InferencePhase = struct {
    const Frame = @import("project/history.zig").Frame;
    const registry = @import("store/registry.zig");
    const Error = zx.Error || error{InternalOverflow};
    pub const State = struct {
        allocator: std.mem.Allocator,
        backing: std.mem.Allocator,
        options: Options,
        app_states: []const frontend.project.Source = &.{},
        cache: *frontend.project.ParseCache,
        inputs: *Inputs,
        frame: Frame = undefined,
        result: ?Module.Value = null,
        issue: ?target.Diagnostic = null,
        pub fn run(self: *State) rx.HostError!Module.Value {
            var scratch_frame: ?std.heap.ArenaAllocator = if (self.options.history == null) .init(self.backing) else null;

            defer if (scratch_frame) |*arena| arena.deinit();

            self.execute(if (scratch_frame) |*arena| arena.allocator() else null) catch |err| switch (err) {
                error.OutOfMemory, error.InternalOverflow => return @errorCast(err),
                error.InvalidSource => {
                    if (self.result) |result| return result;

                    return remap(self.allocator, self.options, self.issue.?);
                },
            };

            return self.result.?;
        }
        fn execute(self: *State, frame_scratch: ?std.mem.Allocator) Error!void {
            const history = self.options.history;
            const previous = if (history) |record| record.previous != null else false;
            const bodies_only = if (history) |record| record.bodies_only else false;
            const frame_alloc = frame_scratch orelse self.allocator;
            const call_alloc = if (frame_scratch != null and !self.options.retain_entry_calls) frame_alloc else self.allocator;

            try self.normalize();

            const stores = self.options.stores.len + self.app_states.len;

            var derivation: Derivation = .{
                .allocator = self.allocator,
                .frame_allocator = frame_alloc,
                .call_allocator = call_alloc,
                .backing = self.backing,
                .options = &self.options,
                .app_states = self.app_states,
                .cache = self.cache,
                .inputs = self.inputs,
                .frame = &self.frame,
                .issue = &self.issue,
                .project_options = self.options.project,
            };

            derivation.project_options.source_index = null;

            defer derivation.deinit();

            return self.runInference(&derivation, previous, bodies_only, stores);
        }
        fn querySolver(allocator: std.mem.Allocator, comptime field: []const u8, value: zx.facade.DerefOne(@FieldType(@import("project/constraints.zig").Solver.RuleInput, field))) Error!@import("project/constraints.zig").Solver.rule.ValueOutput {
            const Solver = @import("project/constraints.zig").Solver;
            const req = @unionInit(Solver.RuleInput, field, zx.facade.ref(@FieldType(Solver.RuleInput, field), &value));

            return Solver.callBorrowed(allocator, &req);
        }
        fn runInference(self: *State, derivation: *Derivation, previous: bool, bodies_only: bool, stores: usize) Error!void {
            const Solver = @import("project/constraints.zig").Solver;
            const HistoryInput = zx.facade.DerefOne(@FieldType(Solver.RuleInput, "History"));
            const LookupInput = zx.facade.DerefOne(@FieldType(Solver.RuleInput, "Lookup"));
            var arena = std.heap.ArenaAllocator.init(self.backing);

            defer arena.deinit();

            const alloc = arena.allocator();
            const history_val: HistoryInput = .{ .previous = previous, .bodies_only = bodies_only, .stores = stores };

            const reuse = switch (try querySolver(alloc, "History", history_val)) {
                .Reuse => |value| value,
                else => unreachable,
            };

            if (reuse == .Frame) {
                self.frame = self.options.history.?.previous.?.derived;
            } else {
                const retained = reuse == .Signatures;
                const paths = try derivation.modules();

                const is_zx = switch (try querySolver(alloc, "Entry", self.options.entry)) {
                    .ZxEntry => |value| value,
                    else => unreachable,
                };

                try derivation.normalizeEntry(is_zx);

                if (!is_zx) {
                    const lookup_val: LookupInput = .{ .path = derivation.entry, .modules = paths };

                    const lookup = switch (try querySolver(alloc, "Lookup", lookup_val)) {
                        .EntryRow => |value| value,
                        else => unreachable,
                    };

                    derivation.entry_index = if (lookup) |row| @intCast(row) else return derivation.fail(.{ .path = derivation.entry, .location = Derivation.root_location, .code = "module", .message = "RX entry is not registered in the module collection" });
                }

                try derivation.graph();

                zx.profile.mark("03a_graph_done");

                derivation.entries = try source_graph.orderedRows(derivation.backing, &derivation.dependencies.?, .zx);

                try derivation.releaseUnreachableSyntax();
                if (!retained or !derivation.restoreSignatures()) try derivation.analyzeSignatures();

                zx.profile.mark("03b_sigs_done");

                try derivation.index();
                try derivation.stores();
                try derivation.prepare();
                zx.profile.mark("03c_prepare_done");
                {
                    derivation.allocator = derivation.call_allocator;
                    defer derivation.allocator = self.allocator;

                    try Solver.run(derivation, self.backing);
                }

                zx.profile.mark("03d_solver_done");

                const rows = switch (try querySolver(alloc, "Shortcuts", zx.columns.pointer(zx.facade.DerefOne(@FieldType(Solver.RuleInput, "Shortcuts")), @as(*const @TypeOf(derivation.shortcuts), &derivation.shortcuts)))) {
                    .Shortcuts => |value| value,
                    else => unreachable,
                };

                for (rows) |row| try derivation.completeShortcut(@intCast(row));

                const dependencies = &derivation.dependencies.?;
                derivation.frame.stores = derivation.options.stores;
                derivation.frame.modules = derivation.sources;
                derivation.frame.dependencies = dependencies.*;
                derivation.frame.export_roots = if (derivation.options.select_reachable_rx) dependencies.additional_roots else dependencies.additional_roots[derivation.sources.len..];
                derivation.frame.definitions = derivation.registered.?.definitions;
                derivation.frame.loaded = derivation.prepared.?;
                derivation.frame.signatures = derivation.signatures_data.?;
                derivation.frame.signature_indices = derivation.indexed.?.indices;
            }

            try self.compile();

            zx.profile.mark("03e_compile_done");

            const contract = &self.result.?.contract;

            contract.analyzed_rx_modules = self.frame.modules.len;

            if (!self.options.retain_entry_calls) contract.calls = &.{};

            contract.store_definitions = try registry.publish(self.allocator, self.frame.definitions, contract, reuse == .Frame);
        }
        fn collectStandard(allocator: std.mem.Allocator, node: rx.ast.Node, specs: *std.ArrayList([]const u8)) std.mem.Allocator.Error!void {
            for (node.attributes) |attr| {
                if (std.mem.startsWith(u8, attr.value, "std:")) try specs.append(allocator, attr.value);
            }

            for (node.children) |child| try collectStandard(allocator, child, specs);
        }
        fn normalize(self: *State) Error!void {
            var specs: std.ArrayList([]const u8) = .empty;

            defer specs.deinit(self.allocator);

            for (self.options.modules) |mod| try collectStandard(self.allocator, mod.node, &specs);

            const augmented = try frontend.project.standard_sources.augmentWithSpecifiers(self.allocator, self.options.sources, self.options.project, specs.items);

            self.options.sources = augmented.sources;
            self.options.project = augmented.options;

            const prepared = switch (try frontend.project.prepareSources(self.allocator, self.options.sources, self.options.project)) {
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

            const rule = zx.facade.Operation(@import("generated_rx_analysis_facade"), "RxPartitionProjectSources", "rx_partition_project_sources");
            const paths_col = zx.memory.borrowTextColumn("path", prepared);
            var part_arena = std.heap.ArenaAllocator.init(self.backing);

            defer part_arena.deinit();

            const parted = rule.executeCanonical(part_arena.allocator(), .{
                .root_dir = self.options.project.root_dir,
                .paths = zx.columns.pointer(@FieldType(rule.ValueInput, "paths"), &paths_col),
                .count = prepared.len,
            }) catch |err| return frontend.project.executionError(err);

            if (parted.state_indices.len == 0) {
                self.options.sources, self.app_states = .{ prepared, &.{} };

                return;
            }

            const zx_sources = try self.allocator.alloc(frontend.project.Source, parted.zx_indices.len);
            const app_states = try self.allocator.alloc(frontend.project.Source, parted.state_indices.len);

            for (parted.zx_indices, zx_sources) |idx, *dst| dst.* = prepared[@intCast(idx)];

            for (parted.state_indices, parted.state_paths, parted.state_needs_rel, app_states) |idx, path, needs_rel, *dst| {
                dst.* = prepared[@intCast(idx)];

                dst.path = if (!needs_rel) try self.allocator.dupe(u8, path) else blk: {
                    const rel = try std.fs.path.relative(self.allocator, self.options.project.root_dir, null, self.options.project.root_dir, dst.path);

                    if (@import("builtin").os.tag == .windows) std.mem.replaceScalar(u8, rel, '\\', '/');

                    break :blk rel;
                };
            }

            self.options.sources, self.app_states = .{ zx_sources, app_states };
        }
        fn compile(self: *State) Error!void {
            const module_compile = @import("module_compile.zig");
            const previous_retain = module_compile.retain_entry_metadata;
            module_compile.retain_entry_metadata = self.options.retain_entry_calls;
            defer module_compile.retain_entry_metadata = previous_retain;

            const result = try @import("project/mixed.zig").compile(self.allocator, self.backing, self.frame, self.frame.modules, self.options.sources, self.options.exports, self.cache, self.options.history, self.inputs);

            if (result == .diagnostic) {
                self.issue = result.diagnostic;

                return error.InvalidSource;
            }

            self.result = result;
        }
    };
};

pub const Derivation = struct {
    const Error = zx.Error || error{InternalOverflow};
    allocator: std.mem.Allocator,
    frame_allocator: std.mem.Allocator,
    call_allocator: std.mem.Allocator,
    backing: std.mem.Allocator,
    options: *const Options,
    app_states: []const frontend.project.Source = &.{},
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
    shortcuts: zx.memory.ReadColumn = undefined,
    fn deinit(self: *Derivation) void {
        self.prefetched.deinit(self.backing);
        self.paths.deinit(self.backing);

        if (self.entries.len != 0) self.backing.free(self.entries);
    }
    fn modules(self: *Derivation) Error![]const []const u8 {
        const options = self.options;
        const allocator = self.frame_allocator;
        const items = try allocator.dupe(rx.ModuleSource, options.modules);

        if (self.project_options.package_scopes.len == 0) {
            for (items) |*source| {
                source.packages = self.project_options.packages;
                source.package_prefixes = self.project_options.alias_roots;
                source.path_prefixes = self.project_options.path_prefixes;

                const raw_root = self.project_options.aliasRoot(source.path, "");

                source.alias_root = if (raw_root.len == 0) "" else try relativeAliasRoot(allocator, self.project_options.root_dir, raw_root);
            }
        } else {
            var owner_buffer: [512]u8 = undefined;
            var scope_paths = std.heap.BufferFirstAllocator.init(&owner_buffer, self.backing);
            const temporary = scope_paths.allocator();

            for (items) |*source| {
                const owner = try std.fs.path.resolve(temporary, &.{ self.project_options.root_dir, source.path });

                defer temporary.free(owner);

                const import_scope = frontend.project.ImportScope.init(self.project_options.package_scopes, owner);

                source.packages = import_scope.dependencies(self.project_options.packages);
                source.path_prefixes = import_scope.pathPrefixes(self.project_options.path_prefixes);
                const raw_root = self.project_options.aliasRoot(owner, import_scope.root(self.project_options.root_dir));

                source.alias_root = try relativeAliasRoot(allocator, self.project_options.root_dir, raw_root);
            }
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
        const allocator = self.frame_allocator;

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
    fn graph(self: *Derivation) Error!void {
        const options = self.options;

        const result = try source_graph.buildWithRoots(self.allocator, .{
            .entry = if (self.entry_index == null) options.entry else self.entry,
            .include_rx_modules = !options.select_reachable_rx,
            .sources = options.sources,
            .modules = self.sources,
            .stores = options.stores,
            .app_states = self.app_states,
            .project = self.project_options,
            .parse_cache = self.cache,
            .prefetched = &self.prefetched,
            .scratch_allocator = self.backing,
            .registered_paths = &self.paths,
            .retain_source_dependencies = options.history != null,
        }, options.exports);

        if (result.value == .diagnostic) return self.fail(result.value.diagnostic);

        self.dependencies = result.value.graph;

        if (options.unreferenced_sink) |sink| {
            try sink.recordRxGraph(self.dependencies.?, options.sources, self.sources, options.stores, &self.prefetched, options.exports);
        }

        if (options.select_reachable_rx) try self.compactReachableRx();
    }
    fn castSlice(comptime Dst: type, allocator: std.mem.Allocator, src: anytype) ![]Dst {
        const dst = try allocator.alloc(Dst, src.len);

        for (dst, src) |*slot, value| slot.* = @intCast(value);

        return dst;
    }
    fn compactReachableRx(self: *Derivation) rx.HostError!void {
        const rule = zx.facade.Operation(@import("generated_rx_analysis_facade"), "RxCompactProject", "rx_compact_project");
        const graph_model = @import("project/source_graph/model.zig");
        const deps = &self.dependencies.?;
        const zx_count = deps.sources.zx_count;
        const old_rx_end = deps.sources.rx_end;
        var scratch = std.heap.ArenaAllocator.init(self.backing);

        defer scratch.deinit();

        const temp = scratch.allocator();
        const has_deps = deps.source_dependencies != null;

        const out = rule.executeCanonical(temp, .{
            .zx_count = zx_count,
            .old_rx_end = old_rx_end,
            .old_len = deps.modules.len,
            .order = try castSlice(u64, temp, deps.order),
            .entry = deps.entry,
            .additional_roots = try castSlice(u64, temp, deps.additional_roots),
            .has_deps = has_deps,
            .dep_starts = if (deps.source_dependencies) |d| d.starts else &.{},
            .dep_ends = if (deps.source_dependencies) |d| d.ends else &.{},
            .dep_targets = if (deps.source_dependencies) |d| d.targets else &.{},
        }) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory => return error.OutOfMemory,
            else => unreachable,
        };

        if (!out.changed) return;

        const row_map = out.row_map;
        const new_sources = try self.frame_allocator.alloc(rx.ModuleSource, out.source_rows.len);

        for (out.source_rows, new_sources) |src_row, *dst| dst.* = self.sources[@intCast(src_row)];

        var new_modules: graph_model.Modules = .empty;

        try new_modules.setCapacity(self.allocator, out.kept_rows.len);

        new_modules.len = out.kept_rows.len;

        for (out.kept_rows, 0..) |old_row, new_row| {
            var mod = deps.modules.get(@intCast(old_row));

            for (mod.dependencies) |edge| {
                if (edge.target != .source or edge.target.source < zx_count) continue;

                const edges = try self.allocator.dupe(graph_model.Edge, mod.dependencies);

                for (edges) |*e| if (e.target == .source) {
                    e.target = .{ .source = @intCast(row_map[e.target.source]) };
                };

                mod.dependencies = edges;

                break;
            }

            new_modules.set(new_row, mod);
        }

        const new_slice = new_modules.slice();

        deps.order, deps.entry, deps.additional_roots = .{
            try castSlice(usize, self.allocator, out.new_order),
            @intCast(out.new_entry),
            try castSlice(usize, self.allocator, out.new_roots),
        };

        if (has_deps) deps.source_dependencies = .{
            .starts = try self.allocator.dupe(u64, out.new_dep_starts),
            .ends = try self.allocator.dupe(u64, out.new_dep_ends),
            .targets = try self.allocator.dupe(u64, out.new_dep_targets),
        };

        deps.modules, deps.sources.rx_end, self.sources = .{ new_slice, zx_count + out.selected_count, new_sources };

        const new_paths = new_slice.items(.path);

        self.paths.deinit(self.backing);

        self.paths = try frontend.project.source_index.Map.init(self.backing, new_paths.len);

        const paths_col = zx.memory.borrowTextSlice(new_paths);

        std.debug.assert((try self.paths.registerPaths(self.backing, &paths_col)) == null);
        @memcpy(self.paths.keys, new_paths);
    }

    fn restoreSignatures(self: *Derivation) bool {
        const record = self.options.history.?;
        const earlier = record.signatures(self.options.sources, &self.dependencies.?, self.entries) orelse return false;

        record.signatures_reused = true;
        self.signatures_data = earlier;

        return true;
    }
    const AppStateResolver = struct {
        derivation: *Derivation,
        exports: []?[]const zx.ir.Export,
        visiting: zx.simd.DenseBitSet,
        fn failFromDiagnostic(project_state: *frontend.project.Project, diag: anytype) zx.Error {
            const code = std.meta.stringToEnum(@FieldType(zx.Diagnostic, "code"), diag.code) orelse .contract;
            const message = project_state.allocator.dupe(u8, diag.message) catch return error.OutOfMemory;

            return project_state.reporter.fail(code, .{ .start = @intCast(diag.start), .end = @intCast(diag.end) }, message);
        }
        fn resolve(ctx_ptr: *anyopaque, project_state: *frontend.project.Project, path: []const u8) zx.Error!?frontend.project.Imported {
            const resolver: *@This() = @ptrCast(@alignCast(ctx_ptr));
            const self = resolver.derivation;
            const deps = &self.dependencies.?;
            const state_start = deps.sources.rx_end + self.options.stores.len;
            const paths = deps.modules.items(.path);

            const state_idx = for (0..self.app_states.len) |idx| {
                if (std.mem.eql(u8, paths[state_start + idx], path)) break idx;
            } else return null;

            if (resolver.exports[state_idx]) |cached| return .{ .exports = cached };
            if (resolver.visiting.isSet(state_idx)) return project_state.dependencyCycle();

            resolver.visiting.setAssumeCapacity(state_idx);
            defer resolver.visiting.unset(state_idx);

            const saved_source = project_state.current_source;

            defer project_state.current_source = saved_source;

            const doc = self.app_states[state_idx];
            const state_edges = deps.modules.items(.dependencies)[state_start + state_idx];
            var local = std.heap.ArenaAllocator.init(self.backing);

            defer local.deinit();

            const temp = local.allocator();
            const plan_rule = zx.facade.Operation(@import("generated_rx_analysis_facade"), "RxPlanStateImports", "rx_plan_state_imports");
            const edge_offsets = zx.memory.borrowNestedColumn(usize, &.{ "location", "offset" }, state_edges);

            const planned = plan_rule.executeCanonical(temp, .{
                .source = doc.source,
                .edge_offsets = zx.columns.pointer(@FieldType(plan_rule.ValueInput, "edge_offsets"), &edge_offsets),
                .edge_count = state_edges.len,
            }) catch |err| switch (@as(anyerror, err)) {
                error.OutOfMemory => return error.OutOfMemory,
                error.Overflow, error.IntegerOverflow, error.TableFull => return error.InternalOverflow,
                else => unreachable,
            };

            if (planned.diagnostic) |diag| return failFromDiagnostic(project_state, diag);

            var aliases: std.ArrayList(zx.ir.Export) = .empty;

            for (planned.deps) |dep| {
                const edge = state_edges[@intCast(dep.edge_row)];

                const dep_exports: []const zx.ir.Export = switch (edge.target) {
                    .native => |native| (try project_state.resolveNativeExports(path, native, .{ .start = @intCast(dep.span_start), .end = @intCast(dep.span_end) })) orelse continue,
                    .source => |row| blk: {
                        if (row < project_state.units.len) {
                            try project_state.loadSignatureDependency(row);

                            break :blk project_state.units[row].signature.?.exports;
                        }

                        if (row < state_start) continue;

                        break :blk ((try resolve(ctx_ptr, project_state, paths[row])) orelse continue).exports;
                    },
                    .compiled => |compiled_target| (try project_state.loadCompiled(path, compiled_target, .{ .start = @intCast(dep.span_start), .end = @intCast(dep.span_end) })).exports,
                };

                for (0..@intCast(dep.slot_count)) |i| {
                    const slot: usize = @intCast(dep.slot_first + i);

                    for (dep_exports) |exp| if (std.mem.eql(u8, exp.name, planned.src_names[slot])) {
                        try aliases.append(temp, .{ .name = planned.dst_names[slot], .type_id = exp.type_id });

                        break;
                    };
                }
            }

            const prepared = try AppState.prepareSource(temp, path, doc.source, project_state.types.view(), project_state.nominal_origins.items.view(), aliases.items, true);

            if (prepared.diagnostic) |issue| return failFromDiagnostic(project_state, issue);
            if (prepared.publication) |plan| try frontend.type_table.commitPlan(project_state.allocator, &project_state.types, &project_state.nominal_origins.items, plan);

            const exports = try AppState.dupeExports(project_state.allocator, prepared.exports);

            resolver.exports[state_idx] = exports;

            return .{ .exports = exports };
        }
    };
    fn analyzeSignatures(self: *Derivation) Error!void {
        var options = self.project_options;
        options.scratch_allocator = self.backing;

        var resolver = AppStateResolver{
            .derivation = self,
            .exports = &.{},
            .visiting = try zx.simd.DenseBitSet.initZero(self.backing, self.app_states.len),
        };

        defer resolver.visiting.deinit(self.backing);
        defer self.backing.free(resolver.exports);

        var state_native_specs: std.ArrayList([]const u8) = .empty;

        defer state_native_specs.deinit(self.backing);

        var state_compiled_targets: std.ArrayList(frontend.project.compiled.Target) = .empty;

        defer state_compiled_targets.deinit(self.backing);

        if (self.app_states.len != 0) {
            resolver.exports = try self.backing.alloc(?[]const zx.ir.Export, self.app_states.len);

            @memset(resolver.exports, null);

            options.app_state_resolver = AppStateResolver.resolve;
            options.app_state_ctx = &resolver;
            const deps = &self.dependencies.?;
            const state_start = deps.sources.rx_end + self.options.stores.len;

            for (deps.modules.items(.dependencies)[state_start..][0..self.app_states.len]) |state_edges| {
                for (state_edges) |edge| {
                    if (edge.target == .native and !std.mem.eql(u8, edge.target.native, "std:state")) {
                        try state_native_specs.append(self.backing, edge.target.native);
                    } else if (edge.target == .compiled) {
                        try state_compiled_targets.append(self.backing, edge.target.compiled);
                    }
                }
            }

            options.app_state_native_specifiers = state_native_specs.items;
            options.app_state_compiled_targets = state_compiled_targets.items;
        }

        const result = try frontend.project.analyzePrefetchedSignatures(self.allocator, self.prefetched, self.entries, options, &self.paths);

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

    /// Releases retained AST syntax for unreachable `.zx` modules before signature analysis begins.
    fn releaseUnreachableSyntax(self: *Derivation) std.mem.Allocator.Error!void {
        if (self.options.history != null or !self.cache.bulk_syntax) return;

        const zx_count = self.dependencies.?.sources.zx_count;

        if (self.entries.len >= zx_count) return;

        var reachable = try zx.simd.DenseBitSet.initZero(self.backing, zx_count);

        defer reachable.deinit(self.backing);

        for (self.entries) |row| reachable.setAssumeCapacity(@intCast(row));

        const paths = self.dependencies.?.modules.items(.path);

        for (0..zx_count) |row| {
            if (!reachable.isSet(row)) self.cache.releaseEntrySyntax(paths[row]);
        }
    }

    fn index(self: *Derivation) Error!void {
        self.backing.free(self.entries);

        self.entries = &.{};

        self.prefetched.deinit(self.backing);

        if (self.options.history == null and self.cache.bulk_syntax) self.cache.releaseHeaderSyntax();

        const values = &self.signatures_data.?;

        self.project_options.context.types = values.types;
        self.project_options.context.nominal_types = values.nominal_types;
        self.project_options.context.native_modules = values.native_modules;
        self.indexed = try source_graph.Signatures.init(self.frame_allocator, self.dependencies.?, values.modules, &self.paths);

        self.paths.deinit(self.backing);

        self.paths = .empty;
    }

    fn stores(self: *Derivation) Error!void {
        const registry = @import("store/registry.zig");
        const dependencies = &self.dependencies.?;
        const edges = dependencies.modules.items(.dependencies)[dependencies.sources.rx_end..];
        const result = try registry.loadSignaturesWithStates(self.allocator, self.backing, self.options.stores, self.app_states, self.project_options.context, edges, self.indexed.?, self.signatures_data.?.functions, self.project_options, &self.signatures_data.?.libraries);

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
        const result = try @import("project/prepare.zig").loadSignatures(self.call_allocator, self.backing, self.sources, edges, self.project_options, self.registered.?.definitions, self.indexed.?, self.inputs);

        if (result == .diagnostic) {
            self.issue.* = result.diagnostic;

            return error.InvalidSource;
        }

        self.prepared = result.loaded;
        self.shortcuts = zx.memory.borrowReadColumn(bool, "deferred_shortcut", result.loaded.modules);
    }
    fn completeShortcut(self: *Derivation, row: usize) rx.HostError!void {
        const shorthand = @import("project/flow.zig").Shorthand;
        const module = &self.prepared.?.modules[row];
        const signatures = self.frame.resolved;
        const call = shorthand.call_index;
        const plan = try shorthand.lower(self.call_allocator, module.calls.items(.node)[call], @fromBackingInt(signatures.inputs[row]), @fromBackingInt(signatures.outputs[row]));

        module.calls.items(.node)[call] = plan.node;
        module.calls.items(.input)[call] = plan.input;
        module.plan = plan.flow;
    }

    pub fn fail(self: *Derivation, diagnostic: target.Diagnostic) Error {
        const value = try failure(self.allocator, diagnostic);

        self.issue.* = value.diagnostic;

        return error.InvalidSource;
    }
    fn relativeAliasRoot(allocator: std.mem.Allocator, root_dir: []const u8, raw_root: []const u8) std.mem.Allocator.Error![]const u8 {
        const rule = zx.facade.Operation(@import("generated_rx_analysis_facade"), "RxRelativeAliasRoot", "rx_relative_alias_root");

        return rule.executeCanonical(allocator, .{
            .root_dir = root_dir,
            .raw_root = raw_root,
        }) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory => error.OutOfMemory,
            else => unreachable,
        };
    }
};
