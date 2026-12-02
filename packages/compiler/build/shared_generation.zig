const std = @import("std");
const compiler = @import("compiler");
const analysis = @import("rx_analysis");
const Entry = @import("entries.zig").Entry;
const Resident = @import("resident/state.zig");
const publication = compiler.input_generation;

pub const Target = struct {
    io: std.Io,
    allocator: std.mem.Allocator,
    resident: *Resident,
    output: ?[]const u8,
    cache_path: []const u8,
    partitions: u32,
};

const Inputs = struct {
    modules: PartitionedModules,
    sources: []const compiler.project.Source,
    interfaces: []const compiler.project.NativeInterface,
    internal_modules: []const compiler.project.NativeInterface,
    packages: []const compiler.project.Package,
    /// Identifies every input besides the ZX sources.
    frame: [32]u8,
    /// The frame without the RX sources' texts, and their digests by path.
    shape: [32]u8,
    rx_digests: []const analysis.project.ModuleDigest,
    fingerprint: [32]u8,
};

const Counts = struct {
    entries: usize,
    analyzed: usize,
    reused: usize,
    bodies_only: bool,
};

const ModuleSource = @import("rx").ModuleSource;

pub const PartitionedModules = struct {
    modules: []const ModuleSource,
    stores: []const ModuleSource,
    pub fn publish(allocator: std.mem.Allocator, all: []const ModuleSource, store_rows: []const u64) !PartitionedModules {
        if (store_rows.len == 0) return .{ .modules = all, .stores = &.{} };
        if (store_rows.len == all.len) return .{ .modules = &.{}, .stores = all };

        const rows = try allocator.alloc(ModuleSource, all.len);
        const modules = rows[0 .. all.len - store_rows.len];
        const stores = rows[modules.len..];
        var first: usize = 0;

        for (store_rows, stores, 0..) |index, *store, seen| {
            const row: usize = @intCast(index);

            @memcpy(modules[first - seen .. row - seen], all[first..row]);

            store.* = all[row];
            first = row + 1;
        }

        @memcpy(modules[first - stores.len ..], all[first..]);

        return .{ .modules = modules, .stores = stores };
    }
};

pub fn partitionSeed(allocator: std.mem.Allocator, all: []const ModuleSource) !PartitionedModules {
    var store_count: usize = 0;

    for (all) |item| {
        if (std.mem.endsWith(u8, item.path, ".store.rx")) store_count += 1;
    }

    if (store_count == 0) return .{ .modules = all, .stores = &.{} };

    const regular = try allocator.alloc(ModuleSource, all.len - store_count);
    const stores = try allocator.alloc(ModuleSource, store_count);
    var regular_index: usize = 0;
    var store_index: usize = 0;

    for (all) |item| {
        if (std.mem.endsWith(u8, item.path, ".store.rx")) {
            stores[store_index] = item;
            store_index += 1;
        } else {
            regular[regular_index] = item;
            regular_index += 1;
        }
    }

    return .{ .modules = regular, .stores = stores };
}

/// Generates the tree for `entries` into `output`, unless it is null, and returns its summary line. Parsed modules,
/// cached sources and the previous analysis come from `resident`, which keeps them for later requests.
pub fn run(target: Target, owned: std.mem.Allocator, entries: []const Entry, inputs: Inputs) ![]const u8 {
    const allocator = target.allocator;
    const resident = target.resident;
    const started = std.Io.Timestamp.now(target.io, .awake);
    const roots = try allocator.alloc([]const u8, entries.len);
    const exports = try allocator.alloc(analysis.project.Export, entries.len);

    publication.entries(allocator, entries, roots, exports);

    const project = compiler.project.Options{
        .entry = "",
        .native_interfaces = inputs.interfaces,
        .internal_modules = inputs.internal_modules,
        .packages = inputs.packages,
    };

    const parse_cache = &resident.parse_cache;
    const partitioned = inputs.modules;
    const history = resident.startAnalysis(inputs.frame, inputs.shape, inputs.rx_digests, inputs.sources);

    // When only function bodies changed, the earlier analysis already found the reachable modules.
    history.bodies_only = try history.bodiesOnly(inputs.sources, parse_cache);

    const selected = if (history.bodies_only) history.previous.?.modules else modules: {
        var reachable: []const ModuleSource = undefined;

        var graph = try analysis.project.source_graph.build(std.heap.page_allocator, .{
            .entry = roots[0],
            .additional_roots = roots[1..],
            .modules = partitioned.modules,
            .stores = partitioned.stores,
            .sources = inputs.sources,
            .project = project,
            .parse_cache = parse_cache,
            .selection = .{ .allocator = owned, .output = &reachable },
        });

        defer graph.deinit();

        if (graph.value == .diagnostic) {
            const issue = graph.value.diagnostic;

            std.debug.print("{s}:{d}:{d}: {s}: {s}\n", .{ issue.path, issue.location.line, issue.location.column, issue.code, issue.message });

            return error.InvalidSourceGraph;
        }

        break :modules reachable;
    };

    // Retired analysis epochs and temporary analysis/graph arenas release pages immediately back to the OS.
    const analysis_allocator = std.heap.page_allocator;

    var analyzed = try analysis.project.infer(analysis_allocator, .{
        .entry = roots[0],
        .exports = exports,
        .modules = selected,
        .stores = partitioned.stores,
        .sources = inputs.sources,
        .project = project,
        .scratch_allocator = std.heap.page_allocator,
        .parse_cache = parse_cache,
        .history = history,
    });

    var kept = false;

    defer if (!kept) analyzed.deinit();

    if (analyzed.value == .diagnostic) {
        const issue = analyzed.value.diagnostic;

        std.debug.print("{s}:{d}:{d}: {s}: {s}\n", .{ issue.path, issue.location.line, issue.location.column, issue.code, issue.message });

        return error.InvalidParserSource;
    }

    const contract = analyzed.value.contract;

    var library = compiler.library.Result{
        .arena = analyzed.arena,
        .program = .{
            .file_name = "bootstrap",
            .types = contract.types,
            .input_type = @fromBackingInt(@intCast(@backingInt(compiler.ir.Scalar.void))),
            .output_type = @fromBackingInt(@intCast(@backingInt(compiler.ir.Scalar.void))),
            .symbols = .{},
            .expressions = .{},
            .body = .{},
            .functions = contract.program.functions,
            .native_modules = contract.native_modules,
            .type_only = true,
        },
        .exports = contract.exports,
        .nominal_types = contract.nominal_types,
        .store_initializers = contract.store_initializers,
    };

    if (comptime compiler.zig.file_ledger.available) try library.publishInitializers(analyzed.arena.allocator(), analysis_allocator, try analysis.store.collectLibraryInitializers(analyzed.arena.allocator(), allocator, &contract));

    library.arena = analyzed.arena;

    if (resident.request == null) {
        resident.parse_cache.releaseSyntax();
        resident.modules.discard();
    }

    const summary = try emit(target, &library, .{
        .entries = entries.len,
        .analyzed = history.analyzed,
        .reused = history.reused,
        .bodies_only = history.bodies_only,
    }, started, if (resident.request == null) &analyzed.arena else null, if (resident.request == null) &kept else null);

    if (resident.request != null) {
        kept = true;

        try resident.keepAnalysis(library, inputs.fingerprint, history.reused + history.analyzed);
    }

    return summary;
}

pub fn restore(target: Target, analysis_snapshot: Resident.Restored, entry_count: usize) ![]const u8 {
    const summary = try emit(target, analysis_snapshot.library, .{
        .entries = entry_count,
        .analyzed = 0,
        .reused = analysis_snapshot.module_count,
        .bodies_only = false,
    }, std.Io.Timestamp.now(target.io, .awake), null, null);

    target.resident.restoreAnalysis(analysis_snapshot.parent_count);

    return summary;
}

fn emit(target: Target, library: *const compiler.library.Result, counts: Counts, started: std.Io.Timestamp, one_shot_analysis: ?*std.heap.ArenaAllocator, released: ?*bool) ![]const u8 {
    const io = target.io;
    const resident = target.resident;
    const inferred = std.Io.Timestamp.now(io, .awake);
    const cache = try resident.generationCache(io, target.cache_path);
    const generated = cache.generated;
    const reused = cache.reused;
    const workspace = cache.allocator;
    const bundle = try compiler.zig.emitLibraryFilesCachedConcurrentWith(workspace, resident.emissionAllocator(), library, cache, .{ .signatures = target.partitions != 0 and !compiler.zig.partition.groups.available });

    if (one_shot_analysis) |analysis_arena| {
        released.?.* = true;

        analysis_arena.deinit();
    }

    defer resident.discard(bundle.arena);

    const emitted = std.Io.Timestamp.now(io, .awake);

    if (target.output) |path| try compiler.zig.file_ledger.tree.write(io, target.allocator, workspace, path, bundle, target.partitions);

    const written = std.Io.Timestamp.now(io, .awake);

    // One-shot requests flush the cache after releasing the emission arena.
    if (resident.request != null) cache.startWriting();

    return publication.report(target.allocator, .{
        .entries = counts.entries,
        .analyzed = counts.analyzed,
        .reused = counts.reused,
        .bodies_only = counts.bodies_only,
        .files = bundle.modules.len,
        .generated = cache.generated - generated,
        .cached = cache.reused - reused,
    }, .{
        .infer = @intCast(started.durationTo(inferred).toMilliseconds()),
        .emit = @intCast(inferred.durationTo(emitted).toMilliseconds()),
        .write = @intCast(emitted.durationTo(written).toMilliseconds()),
    });
}
