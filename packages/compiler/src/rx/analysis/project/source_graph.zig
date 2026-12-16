const std = @import("std");
const zx = @import("zx");
const model = @import("source_graph/model.zig");
pub const Result = model.Result;
pub const Graph = model.Graph;
pub const Reference = model.Reference;
pub const Signatures = @import("signatures.zig").SignatureIndex;
pub const references = @import("source_graph/collect.zig").references;
pub const Options = model.Options;

pub fn build(allocator: std.mem.Allocator, options: Options) @import("rx").HostError!Result {
    return buildWithRoots(allocator, options, options.additional_roots);
}

/// Explicit roots may be path slices or the project's original export records.
pub fn buildWithRoots(allocator: std.mem.Allocator, options: Options, roots: anytype) @import("rx").HostError!Result {
    var arena = std.heap.ArenaAllocator.init(allocator);

    errdefer arena.deinit();

    const value = try Construction.construct(arena.allocator(), options.scratch_allocator orelse allocator, options, roots);

    return .{ .arena = arena, .value = value };
}

pub fn orderedRows(allocator: std.mem.Allocator, graph: *const Graph, kind: enum { zx, rx }) std.mem.Allocator.Error![]const u64 {
    const first = if (kind == .zx) 0 else graph.sources.zx_count;
    const end = if (kind == .zx) graph.sources.zx_count else graph.sources.rx_end;

    if (first >= end or graph.order.len == 0) return &.{};

    const rule = zx.facade.Operation(@import("generated_rx_analysis_facade"), "SourceGraphOrderedRows", "source_graph_ordered_rows");
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    var buffer: [512]u8 = undefined;
    var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());

    const order: []const u64 = if (comptime @bitSizeOf(usize) == 64 and @alignOf(usize) >= @alignOf(u64))
        @ptrCast(graph.order)

    else blk: {
        const tmp = try scratch.allocator().alloc(u64, graph.order.len);

        for (tmp, graph.order) |*dst, value| dst.* = value;

        break :blk tmp;
    };

    const input: rule.ValueInput = .{
        .order = order,
        .first = first,
        .end = end,
    };

    const rows = zx.columns.invoke(rule.executeCanonical, scratch.allocator(), &input) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory => return error.OutOfMemory,
        else => unreachable,
    };

    return try allocator.dupe(u64, rows);
}

const Construction = struct {
    const rx = @import("rx");
    const project = @import("frontend").project;
    const Collector = @import("source_graph/collect.zig");
    const Scan = Collector.Scan;
    const Index = project.source_index.Map;
    const native_width = @bitSizeOf(usize) == 64 and @alignOf(u64) >= @alignOf(usize);
    const Allocator = std.mem.Allocator;
    const Error = Collector.Error;
    const root_location: rx.ast.Location = .{ .offset = 0, .line = 1, .column = 1 };

    pub fn construct(allocator: Allocator, backing: Allocator, opts: model.Options, explicit: anytype) rx.HostError!model.Value {
        std.debug.assert(opts.prefetched == null or opts.parse_cache != null);

        const sources: model.Sources = .{ .zx_count = opts.sources.len, .rx_end = opts.sources.len + opts.modules.len };
        var storage: model.Modules = .empty;

        try storage.setCapacity(allocator, sources.rx_end + opts.stores.len + opts.app_states.len);

        storage.len = sources.rx_end + opts.stores.len + opts.app_states.len;
        const modules = storage.slice();
        var temporary = Index.empty;
        const paths = opts.registered_paths orelse &temporary;

        paths.* = try Index.borrowKeys(backing, modules.items(.path));

        defer temporary.deinit(backing);

        const edge_allocator = if (opts.retain_source_dependencies) allocator else backing;

        var collector: Collector = .{
            .allocator = allocator,
            .backing = backing,
            .target_allocator = edge_allocator,
            .temporary = .init(backing),
            .options = opts.project,
            .modules = modules,
            .sources = sources,
            .paths = paths,
        };

        defer collector.temporary.deinit();
        defer if (!opts.retain_source_dependencies) collector.targets.deinit(edge_allocator);

        if (collector.options.source_index == null) collector.options.source_index = paths;

        var local_cache: project.ParseCache = .{ .allocator = allocator };

        var scanner: Scan = .{
            .collector = &collector,
            .sources = opts.sources,
            .modules = opts.modules,
            .stores = opts.stores,
            .app_states = opts.app_states,
            .cache = opts.parse_cache orelse &local_cache,
            .owns_cache = opts.parse_cache == null,
        };

        defer scanner.deinit();

        var temporary_storage = std.heap.ArenaAllocator.init(backing);

        defer temporary_storage.deinit();

        var state: Build = .{
            .allocator = allocator,
            .scratch = temporary_storage.allocator(),
            .opts = &opts,
            .paths = paths,
            .scanner = &scanner,
            .modules = modules,
            .sources = sources,
        };

        const result = state.generate(explicit);

        return result catch |err| switch (err) {
            error.InvalidGraph => .{ .diagnostic = state.diagnostic orelse collector.issue.? },
            error.OutOfMemory, error.InternalOverflow => @errorCast(err),
        };
    }

    const Build = struct {
        const rule = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxConstructSourceGraph", "rx_construct_source_graph");
        const Request = rule.ValueInput;
        const SetupOptChild = @typeInfo(@FieldType(Request, "setup")).optional.child;
        const Setup = zx.facade.DerefOne(SetupOptChild);
        allocator: Allocator,
        scratch: Allocator,
        opts: *const model.Options,
        paths: *Index,
        scanner: *Scan,
        modules: model.Modules.Slice,
        sources: model.Sources,
        diagnostic: ?@FieldType(model.Value, "diagnostic") = null,
        fn generate(self: *Build, explicit: anytype) Error!model.Value {
            const memory = zx.memory;
            const opts = self.opts;
            const Element = std.meta.Elem(@TypeOf(explicit));
            const entries: []const Element = explicit[0..];
            const roots = if (Element == []const u8) memory.borrowTextSlice(entries) else memory.borrowTextColumn("path", entries);
            const zx_paths = memory.borrowTextColumn("path", opts.sources);
            const rx_paths = memory.borrowTextColumn("path", opts.modules);
            const stores = memory.borrowTextColumn("path", opts.stores);
            const app_state_paths = memory.borrowTextColumn("path", opts.app_states);

            const records = if (opts.selection != null)
                memory.borrowNestedColumn(rx.ModuleSource, &.{}, opts.modules)
            else
                undefined;

            @memset(self.modules.items(.dependencies), &.{});
            @memset(self.modules.items(.compiled_dependency), false);

            const PathsField = @FieldType(Request, "paths");
            const Paths = zx.facade.DerefOne(PathsField);
            const RangesField = @FieldType(Request, "ranges");
            const SelectionOptChild = @typeInfo(@FieldType(Request, "selection")).optional.child;
            const Selection = zx.facade.DerefOne(SelectionOptChild);

            const paths_val: Paths = .{
                .zx = zx.columns.pointer(@FieldType(Paths, "zx"), &zx_paths),
                .rx = zx.columns.pointer(@FieldType(Paths, "rx"), &rx_paths),
                .stores = zx.columns.pointer(@FieldType(Paths, "stores"), &stores),
                .app_states = zx.columns.pointer(@FieldType(Paths, "app_states"), &app_state_paths),
            };

            const ranges_val: zx.facade.DerefOne(RangesField) = .{
                .zx_count = self.sources.zx_count,
                .rx_end = self.sources.rx_end,
                .state_start = self.sources.rx_end + opts.stores.len,
                .end = self.modules.len,
            };

            const selection_val: Selection = if (opts.selection != null) .{ .records = zx.columns.pointer(@FieldType(Selection, "records"), &records), .width = @sizeOf(rx.ModuleSource) } else undefined;

            var input: Request = .{
                .root = opts.project.root_dir,
                .capacity = self.paths.buckets.len,
                .paths = paths_val,
                .ranges = ranges_val,
                .explicit = zx.columns.pointer(@FieldType(Request, "explicit"), &roots),
                .explicit_count = entries.len,
                .entry = opts.entry,
                .include_rx = opts.include_rx_modules,
                .setup = null,
                .dependencies = null,
                .selection = if (opts.selection != null) selection_val else null,
                .retain_parses = opts.prefetched != null,
                .retain_dependencies = opts.retain_source_dependencies,
            };

            const setup = try self.register(&input);

            try self.scanner.initPrefetch();

            const adjacency_allocator = if (opts.retain_source_dependencies) self.allocator else self.scratch;
            const starts = try adjacency_allocator.alloc(u64, self.modules.len + 1);
            const ends = try adjacency_allocator.alloc(u64, self.modules.len);
            const queue = try self.scratch.alloc(u64, self.modules.len);

            @memset(starts, 0);
            @memset(ends, 0);

            var seen = try zx.simd.DenseBitSet.initZero(self.scratch, self.modules.len);

            defer seen.deinit(self.scratch);

            var end: usize = 0;

            for (setup.roots) |item| {
                const index: usize = @intCast(item);

                if (!seen.isSet(index)) {
                    seen.setAssumeCapacity(index);

                    queue[end] = item;
                    end += 1;
                }
            }

            var frontier_zx: std.ArrayList(usize) = .empty;

            defer frontier_zx.deinit(self.scratch);

            var cursor: usize = 0;

            while (cursor < end) {
                const level_end = end;

                frontier_zx.clearRetainingCapacity();

                for (queue[cursor..level_end]) |item| {
                    const owner: usize = @intCast(item);

                    if (owner < self.sources.zx_count and self.scanner.parsed.entries[owner] == null) {
                        try frontier_zx.append(self.scratch, owner);
                    }
                }

                if (frontier_zx.items.len != 0) try self.scanner.prefetchRows(frontier_zx.items);

                while (cursor < level_end) : (cursor += 1) {
                    const owner: usize = @intCast(queue[cursor]);
                    const edge_start = self.scanner.collector.targets.items.len;
                    const targets = try self.scanner.collectOwner(owner);

                    starts[owner] = edge_start;
                    ends[owner] = targets.len;

                    for (targets[edge_start..]) |target| {
                        const next: usize = @intCast(target);

                        if (!seen.isSet(next)) {
                            seen.setAssumeCapacity(next);

                            queue[end] = target;
                            end += 1;
                        }
                    }
                }
            }

            zx.profile.markNote("02a_prefetch_done", if (self.scanner.cache) |c| c.currentCapacity() / (1024 * 1024) else 0);

            const targets = self.scanner.collector.targets.items;
            const DepsOptChild = @typeInfo(@FieldType(Request, "dependencies")).optional.child;
            const deps_val: zx.facade.DerefOne(DepsOptChild) = .{ .starts = starts, .ends = ends, .targets = targets };
            input.setup = setup;
            input.dependencies = deps_val;

            const output = rule.executeCanonical(self.scratch, input) catch |err| return ruleError(err);

            if (output.cycle) |cycle| return self.rejectCycle(@intCast(cycle.owner), @intCast(cycle.edge));

            const result = output.graph.?;

            self.scanner.finish(result.retain_parses);
            std.debug.assert(result.count == result.order.len);

            const schedule: model.Schedule = .{
                .order = try self.indices(result.order),
                .batch_ends = try self.indices(result.batch_ends),
            };

            const additional_roots = try self.indices(result.roots[1..][0..@intCast(result.additional)]);

            const dependencies: ?model.SourceDependencies = if (opts.retain_source_dependencies)
                .{ .starts = starts, .ends = ends, .targets = targets }

            else
                null;

            const finished = try self.finish(@intCast(result.entry), additional_roots, schedule, dependencies, result.retain_parses);

            if (opts.selection) |selection| {
                const records_to_publish = result.selected.?;
                const selected = try selection.allocator.alloc(rx.ModuleSource, records_to_publish.len);

                for (records_to_publish, selected) |record, *slot| @memcpy(std.mem.asBytes(slot), record);

                selection.output.* = selected;
            }

            return finished;
        }
        fn register(self: *Build, input: *const Request) Error!Setup {
            var arena = std.heap.ArenaAllocator.init(self.scanner.collector.backing);

            defer arena.deinit();

            const registered = rule.executeCanonical(arena.allocator(), input.*) catch |err| return ruleError(err);

            if (registered.path_issue) |issue| return self.rejectRegistration(@intCast(issue.row), issue.normalized, issue.message);
            if (registered.root_issue) |issue| return self.reject(issue.path, root_location, issue.message);

            const setup = registered.setup.?;
            const paths = try std.mem.concat(self.allocator, u8, setup.keys);
            var offset: usize = 0;

            for (self.paths.keys, setup.keys) |*key, normalized| {
                key.* = paths[offset..][0..normalized.len];
                offset += normalized.len;
            }

            @memcpy(self.paths.buckets, setup.buckets);

            return .{
                .keys = self.paths.keys,
                .buckets = self.paths.buckets,
                .roots = try self.scratch.dupe(u64, setup.roots),
                .additional = setup.additional,
            };
        }
        fn indices(self: *Build, values: []const u64) Allocator.Error![]const usize {
            if (native_width) return self.allocator.dupe(usize, @ptrCast(values));

            const result = try self.allocator.alloc(usize, values.len);

            for (result, values) |*row, value| row.* = @intCast(value);

            return result;
        }
        fn finish(self: *Build, entry: usize, additional_roots: []const usize, schedule: model.Schedule, dependencies: ?model.SourceDependencies, retain_parses: bool) Allocator.Error!model.Value {
            if (retain_parses) {
                self.opts.prefetched.?.* = self.scanner.parsed;
                self.scanner.parsed = .{};
            }

            return .{ .graph = .{ .modules = self.modules, .sources = self.sources, .order = schedule.order, .batch_ends = schedule.batch_ends, .entry = entry, .additional_roots = additional_roots, .source_dependencies = dependencies } };
        }
        fn rxSource(self: *const Build, row: usize) ?rx.ModuleSource {
            return switch (self.sources.at(row)) {
                .zx => null,
                .rx => |index| self.opts.modules[index],
                .store => |index| if (index < self.opts.stores.len) self.opts.stores[index] else null,
            };
        }
        fn reject(self: *Build, path_name: []const u8, location: rx.ast.Location, message: []const u8) Error {
            self.diagnostic = .{ .path = try self.allocator.dupe(u8, path_name), .location = location, .code = "module", .message = try self.allocator.dupe(u8, message) };

            return error.InvalidGraph;
        }
        fn rejectRegistration(self: *Build, row: usize, normalized: ?[]const u8, message: []const u8) Error {
            const src = self.rxSource(row);

            const fallback = if (src) |s| s.path else switch (self.sources.at(row)) {
                .zx => |index| self.opts.sources[index].path,
                .store => |index| self.opts.app_states[index - self.opts.stores.len].path,
                .rx => unreachable,
            };

            return self.reject(normalized orelse fallback, if (src) |s| s.node.location else root_location, message);
        }
        fn rejectCycle(self: *Build, row: usize, edge: usize) Error {
            const module = self.modules.get(row);
            const flags = try self.scratch.alloc(bool, module.dependencies.len);

            for (module.dependencies, flags) |dependency, *flag| flag.* = dependency.target == .source;

            const cycle_rule = zx.facade.Operation(@import("generated_rx_analysis_facade"), "RxSourceGraphCycleEdge", "rx_source_graph_cycle_edge");
            const index = cycle_rule.executeCanonical(self.scratch, .{ .source_flags = flags, .edge = edge }) catch |err| return ruleError(err);

            self.diagnostic = model.cycle(module, self.sources.at(row), module.dependencies[@intCast(index)], self.opts.sources).diagnostic;

            return error.InvalidGraph;
        }
    };

    fn ruleError(err: anyerror) Error {
        return switch (err) {
            error.InvalidGraph => error.InvalidGraph,
            error.OutOfMemory => error.OutOfMemory,
            error.Overflow => error.InternalOverflow,
            else => unreachable,
        };
    }
};
