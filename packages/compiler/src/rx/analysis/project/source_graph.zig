const std = @import("std");
const zx = @import("zx");
const model = @import("source_graph/model.zig");
pub const Result = model.Result;
pub const Graph = model.Graph;
pub const Reference = model.Reference;
pub const Signatures = @import("signatures.zig").SignatureIndex;
pub const references = @import("source_graph/collect.zig").references;
pub const Options = model.Options;

pub fn build(allocator: std.mem.Allocator, options: Options) std.mem.Allocator.Error!Result {
    return buildWithRoots(allocator, options, options.additional_roots);
}

/// Explicit roots may be path slices or the project's original export records.
pub fn buildWithRoots(allocator: std.mem.Allocator, options: Options, roots: anytype) std.mem.Allocator.Error!Result {
    var arena = std.heap.ArenaAllocator.init(allocator);

    errdefer arena.deinit();

    const value = try Construction.construct(arena.allocator(), options.scratch_allocator orelse allocator, options, roots);

    return .{ .arena = arena, .value = value };
}

pub fn orderedRows(allocator: std.mem.Allocator, graph: *const Graph, kind: enum { zx, rx }) std.mem.Allocator.Error![]const u64 {
    const first = if (kind == .zx) 0 else graph.sources.zx_count;
    const end = if (kind == .zx) graph.sources.zx_count else graph.sources.rx_end;

    if (first >= end or graph.order.len == 0) return &.{};

    if (comptime @import("rx_options").generated_graph and @bitSizeOf(usize) == 64 and @alignOf(usize) >= @alignOf(u64)) {
        const rule = @import("generated_source_graph_ordered_rows");
        var arena = std.heap.ArenaAllocator.init(allocator);

        defer arena.deinit();

        var buffer: [512]u8 = undefined;
        var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());

        const input: std.meta.Child(rule.Input) = .{
            .order = @ptrCast(graph.order),
            .first = first,
            .end = end,
        };

        const rows = zx.columns.invoke(rule.executeValue, scratch.allocator(), &input) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory => return error.OutOfMemory,
            else => unreachable,
        };

        return try allocator.dupe(u64, rows);
    }

    var entries = try allocator.alloc(u64, @min(end - first, graph.order.len));
    var count: usize = 0;

    for (graph.order) |row| {
        if (row < first or row >= end) continue;

        entries[count] = row - first;
        count += 1;
    }

    return allocator.realloc(entries, count);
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

    pub fn construct(allocator: Allocator, backing: Allocator, opts: model.Options, explicit: anytype) Allocator.Error!model.Value {
        std.debug.assert(opts.prefetched == null or opts.parse_cache != null);

        const sources: model.Sources = .{ .zx_count = opts.sources.len, .rx_end = opts.sources.len + opts.modules.len };
        var storage: model.Modules = .empty;

        try storage.setCapacity(allocator, sources.rx_end + opts.stores.len);

        storage.len = sources.rx_end + opts.stores.len;
        const modules = storage.slice();
        var temporary = Index.empty;
        const paths = opts.registered_paths orelse &temporary;

        paths.* = if (comptime @hasDecl(Index, "borrowKeys"))
            try Index.borrowKeys(backing, modules.items(.path))
        else
            try Index.init(backing, modules.len);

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

        if (collector.options.source_index == null) collector.options.source_index = paths;

        var local_cache: project.ParseCache = .{ .allocator = allocator };

        var scanner: Scan = .{
            .collector = &collector,
            .sources = opts.sources,
            .modules = opts.modules,
            .stores = opts.stores,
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

        defer state.deinit();

        const result = if (comptime @import("rx_options").generated_graph)
            state.generate(explicit)

        else
            state.seed(explicit);

        return result catch |err| switch (err) {
            error.InvalidGraph => .{ .diagnostic = state.diagnostic orelse collector.issue.? },
            error.OutOfMemory => error.OutOfMemory,
        };
    }

    const Build = struct {
        allocator: Allocator,
        scratch: Allocator,
        opts: *const model.Options,
        paths: *Index,
        scanner: *Scan,
        modules: model.Modules.Slice,
        sources: model.Sources,
        roots: []u64 = &.{},
        adjacency: model.Adjacency = .{ .starts = &.{}, .ends = &.{} },
        diagnostic: ?@FieldType(model.Value, "diagnostic") = null,
        fn deinit(self: *Build) void {
            if (self.opts.retain_source_dependencies) return;

            const collector = self.scanner.collector;
            const allocator = collector.target_allocator;

            collector.targets.deinit(allocator);
            allocator.free(self.adjacency.ends);
            allocator.free(self.adjacency.starts);
        }
        fn generate(self: *Build, explicit: anytype) Error!model.Value {
            const rule = @import("generated_rx_construct_source_graph");
            const memory = zx.memory;
            const opts = self.opts;
            const Element = std.meta.Elem(@TypeOf(explicit));
            const entries: []const Element = explicit[0..];
            const roots = if (Element == []const u8) memory.borrowTextSlice(entries) else memory.borrowTextColumn("path", entries);
            const zx_paths = memory.borrowTextColumn("path", opts.sources);
            const rx_paths = memory.borrowTextColumn("path", opts.modules);
            const stores = memory.borrowTextColumn("path", opts.stores);

            const records = if (opts.selection != null)
                memory.borrowNestedColumn(rx.ModuleSource, &.{}, opts.modules)
            else
                undefined;

            @memset(self.modules.items(.dependencies), &.{});
            @memset(self.modules.items(.compiled_dependency), false);

            var input: std.meta.Child(rule.Input) = .{
                .root = opts.project.root_dir,
                .capacity = self.paths.buckets.len,
                .paths = &.{ .zx = @ptrCast(&zx_paths), .rx = @ptrCast(&rx_paths), .stores = @ptrCast(&stores) },
                .ranges = &.{
                    .zx_count = self.sources.zx_count,
                    .rx_end = self.sources.rx_end,
                    .end = self.modules.len,
                },
                .explicit = @ptrCast(&roots),
                .explicit_count = entries.len,
                .entry = opts.entry,
                .include_rx = opts.include_rx_modules,
                .setup = null,
                .dependencies = null,
                .selection = if (opts.selection != null) &.{ .records = @ptrCast(&records), .width = @sizeOf(rx.ModuleSource) } else null,
                .retain_parses = opts.prefetched != null,
                .retain_dependencies = opts.retain_source_dependencies,
            };

            const registered = rule.executeIn(self.allocator, &input) catch |err| return ruleError(err);

            if (registered.path_issue) |issue| return self.rejectRegistration(@intCast(issue.row), issue.normalized, issue.message);
            if (registered.root_issue) |issue| return self.reject(issue.path, root_location, issue.message);

            const setup = registered.setup.?;

            try self.scanner.open(setup.keys, setup.buckets);

            const starts = try self.scratch.alloc(u64, self.modules.len + 1);
            const ends = try self.scratch.alloc(u64, self.modules.len);
            const seen = try self.scratch.alloc(bool, self.modules.len);
            const queue = try self.scratch.alloc(u64, self.modules.len);

            @memset(starts, 0);
            @memset(ends, 0);
            @memset(seen, false);

            var end: usize = 0;

            for (setup.roots) |item| {
                const index: usize = @intCast(item);

                if (!seen[index]) {
                    seen[index] = true;
                    queue[end] = item;
                    end += 1;
                }
            }

            var cursor: usize = 0;

            while (cursor < end) : (cursor += 1) {
                const owner: usize = @intCast(queue[cursor]);
                const edge_start = self.scanner.collector.targets.items.len;
                const targets = try self.scanner.collectOwner(owner);

                starts[owner] = edge_start;
                ends[owner] = targets.len;

                for (targets[edge_start..]) |target| {
                    const next: usize = @intCast(target);

                    if (!seen[next]) {
                        seen[next] = true;
                        queue[end] = target;
                        end += 1;
                    }
                }
            }

            input.setup = setup;
            input.dependencies = &.{ .starts = starts, .ends = ends, .targets = self.scanner.collector.targets.items };

            const output = rule.executeIn(self.scratch, &input) catch |err| return ruleError(err);

            if (output.cycle) |cycle| return self.rejectCycle(@intCast(cycle.owner), @intCast(cycle.edge));

            const result = output.graph.?;

            self.scanner.finish(result.retain_parses);
            std.debug.assert(result.count == result.order.len);

            const schedule: model.Schedule = .{
                .order = try self.indices(result.order, true),
                .batch_ends = try self.indices(result.batch_ends, true),
            };

            const additional_roots = try self.indices(result.roots[1..][0..@intCast(result.additional)], true);
            const edge_allocator = self.scanner.collector.target_allocator;

            const dependencies: ?model.SourceDependencies = if (result.dependencies) |value|
                .{
                    .starts = try edge_allocator.dupe(u64, value.starts),
                    .ends = try edge_allocator.dupe(u64, value.ends),
                    .targets = value.targets,
                }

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
        fn indices(self: *Build, values: []const u64, comptime copy: bool) Allocator.Error![]const usize {
            if (native_width) return if (copy) self.allocator.dupe(usize, @ptrCast(values)) else @as([]const usize, @ptrCast(values));

            const result = try self.allocator.alloc(usize, values.len);

            for (result, values) |*row, value| row.* = @intCast(value);

            return result;
        }
        fn finish(self: *Build, entry: usize, additional_roots: []const usize, schedule: model.Schedule, dependencies: ?model.SourceDependencies, retain_parses: bool) Allocator.Error!model.Value {
            if (retain_parses) {
                self.opts.prefetched.?.* = self.scanner.parsed;
                self.scanner.parsed = .{};
            }

            return .{ .graph = .{
                .modules = self.modules,
                .sources = self.sources,
                .order = schedule.order,
                .batch_ends = schedule.batch_ends,
                .entry = entry,
                .additional_roots = additional_roots,
                .source_dependencies = dependencies,
            } };
        }
        fn rxSource(self: *const Build, row: usize) ?rx.ModuleSource {
            return switch (self.sources.at(row)) {
                .zx => null,
                .rx => |index| self.opts.modules[index],
                .store => |index| self.opts.stores[index],
            };
        }
        fn path(self: *const Build, row: usize) []const u8 {
            return if (self.rxSource(row)) |source| source.path else self.opts.sources[row].path;
        }
        fn claim(self: *Build, row: usize, raw: []const u8) Allocator.Error!bool {
            const resolved = try std.fs.path.resolve(self.allocator, &.{ self.opts.project.root_dir, raw });

            self.modules.set(row, .{ .path = resolved });

            return self.paths.claim(row, resolved);
        }
        fn reject(self: *Build, path_name: []const u8, location: rx.ast.Location, message: []const u8) Error {
            self.diagnostic = .{
                .path = try self.allocator.dupe(u8, path_name),
                .location = location,
                .code = "module",
                .message = message,
            };

            return error.InvalidGraph;
        }
        fn rejectRegistration(self: *Build, row: usize, normalized: ?[]const u8, message: []const u8) Error {
            return self.reject(
                normalized orelse self.path(row),
                if (self.rxSource(row)) |source| source.node.location else root_location,
                message,
            );
        }
        fn rejectCycle(self: *Build, row: usize, edge: usize) error{InvalidGraph} {
            const module = self.modules.get(row);
            var source_index: usize = 0;

            for (module.dependencies) |dependency| {
                if (dependency.target != .source) continue;

                if (source_index == edge) {
                    self.diagnostic = model.cycle(module, self.sources.at(row), dependency, self.opts.sources).diagnostic;

                    return error.InvalidGraph;
                }

                source_index += 1;
            }

            unreachable;
        }
        fn resolve(self: *Build, allocator: Allocator, raw: []const u8, message: []const u8) Error!usize {
            const resolved = try std.fs.path.resolve(allocator, &.{ self.opts.project.root_dir, raw });

            defer allocator.free(resolved);

            return self.paths.get(resolved) orelse self.reject(resolved, root_location, message);
        }
        fn seed(self: *Build, explicit: anytype) Error!model.Value {
            for (0..self.modules.len) |row| {
                const source_path = self.path(row);
                const store = self.sources.at(row) == .store;

                if (self.rxSource(row) != null) {
                    rx.validateSourcePath(self.allocator, source_path, if (store) .store else .module) catch |err| {
                        if (err == error.OutOfMemory) return error.OutOfMemory;

                        return self.rejectRegistration(row, null, "RX source registration requires a project relative path of the expected module kind");
                    };
                }

                if (!try self.claim(row, source_path)) {
                    return self.rejectRegistration(row, if (store) null else self.modules.items(.path)[row], if (store)
                        "Store definition path is already registered"
                    else
                        "source paths must be unique after normalization across RX, ZX and Store definitions");
                }
            }

            const entry = try self.resolve(self.scanner.collector.backing, self.opts.entry, "entry module is missing from the registered source set");
            const rx_roots = if (self.opts.include_rx_modules) self.opts.modules.len else 0;
            const additional_count = rx_roots + explicit.len;
            self.roots = try self.allocator.alloc(u64, 1 + additional_count + self.opts.stores.len);
            self.roots[0] = entry;

            for (self.roots[1..][0..rx_roots], self.sources.zx_count..) |*row, index| row.* = index;
            for (self.roots[1 + additional_count ..], self.sources.rx_end..) |*row, index| row.* = index;

            for (explicit, self.roots[1 + rx_roots ..][0..explicit.len]) |item, *root| {
                const source_path = if (@TypeOf(item) == []const u8) item else item.path;

                root.* = try self.resolve(self.scratch, source_path, "source graph root is missing from the registered input set");
            }

            const edge_allocator = self.scanner.collector.target_allocator;
            self.adjacency.starts = try edge_allocator.alloc(u64, self.modules.len + 1);
            self.adjacency.ends = try edge_allocator.alloc(u64, self.modules.len);

            @memset(self.adjacency.starts, 0);
            @memset(self.adjacency.ends, 0);

            try @import("source_graph/seed.zig").scan(self.scanner, &self.adjacency, self.roots, self.opts.prefetched != null);

            const schedule = switch (try @import("source_graph/seed.zig").build(self.allocator, self.scanner.collector.backing, self.modules, self.sources, self.roots, self.opts.sources)) {
                .schedule => |value| value,
                .diagnostic => |value| {
                    self.diagnostic = value;

                    return error.InvalidGraph;
                },
            };

            const dependencies: ?model.SourceDependencies = if (self.opts.retain_source_dependencies) .{
                .starts = self.adjacency.starts,
                .ends = self.adjacency.ends,
                .targets = self.adjacency.targets,
            } else null;

            const finished = try self.finish(entry, try self.indices(self.roots[1..][0..additional_count], false), schedule, dependencies, self.opts.prefetched != null);

            if (self.opts.selection) |selection| {
                const backing = self.scanner.collector.backing;
                const rows = try orderedRows(backing, &finished.graph, .rx);

                defer backing.free(rows);

                const selected = try selection.allocator.alloc(rx.ModuleSource, rows.len);

                for (rows, selected) |row, *slot| slot.* = self.opts.modules[@intCast(row)];

                selection.output.* = selected;
            }

            return finished;
        }
    };

    fn ruleError(err: anyerror) Error {
        return switch (err) {
            error.InvalidGraph => error.InvalidGraph,
            error.OutOfMemory, error.Overflow => error.OutOfMemory,
            else => unreachable,
        };
    }
};
