const std = @import("std");
const zx = @import("zx");
const lint = @import("lint");
const default_backing = if (@import("builtin").single_threaded) std.heap.page_allocator else std.heap.smp_allocator;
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

pub const FrontendArenas = struct {
    inputs: *std.heap.ArenaAllocator,
};

const Inputs = struct {
    modules: PartitionedModules,
    sources: []const compiler.project.Source,
    interfaces: []const compiler.project.NativeInterface,
    internal_modules: []const compiler.project.NativeInterface,
    packages: []const compiler.project.Package,
    alias_roots: []const []const u8 = &.{},
    /// Identifies every input besides the ZX sources.
    frame: [32]u8,
    /// The frame without the RX sources' texts, and their digests by path.
    shape: [32]u8,
    rx_digests: []const analysis.project.ModuleDigest,
    fingerprint: [32]u8,
    frontend_arenas: ?FrontendArenas = null,
};

const Counts = struct {
    entries: usize,
    analyzed: usize,
    reused: usize,
    bodies_only: bool,
};

const ModuleSource = @import("rx").ModuleSource;
pub const PartitionedModules = @import("resident/modules.zig").Partitioned;

fn auditOwnership(io: std.Io, program: zx.ir.Program, exports: anytype) !void {
    const raw = if (std.c.getenv("ZXC_CHECK_OWNERSHIP")) |val| std.mem.span(val) else "";

    if (std.mem.eql(u8, raw, "0")) return;

    const print_summary = std.mem.eql(u8, raw, "1") or std.mem.eql(u8, raw, "audit");
    var audit_arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);

    defer audit_arena.deinit();

    const alloc = audit_arena.allocator();
    var exported: std.ArrayList(zx.ir.FunctionId) = .empty;

    for (exports) |item| {
        if (item.function) |id| try exported.append(alloc, id);
        for (item.members) |member| if (member.id) |id| try exported.append(alloc, id);
    }

    const conflicts = try compiler.loop_copy.analyzeOwnershipConflictsConcurrent(alloc, std.heap.page_allocator, program, exported.items);

    defer compiler.loop_copy.deinitWarnings(alloc, conflicts);

    if (conflicts.len == 0 and !print_summary) return;

    var counts: [5]usize = .{ 0, 0, 0, 0, 0 };
    var buf: std.Io.Writer.Allocating = .init(alloc);

    for (conflicts) |c| {
        counts[@intFromEnum(c.reason)] += 1;

        const path = if (c.function_index) |i| if (i < program.functions.files.len) program.functions.files[i] else "<entry>" else "<entry>";
        const text = if (path.len != 0 and path[0] != '<') std.Io.Dir.cwd().readFileAlloc(io, path, alloc, .limited(8 * 1024 * 1024)) catch "" else "";

        try compiler.loop_copy.formatConflict(&buf.writer, path, text, c);
    }

    std.debug.print("{s}[ownership-audit] total={d} subsequent_ref={d} alias_binding={d} loop_capture={d} borrowed_input={d} shared_storage={d}\n", .{ buf.written(), conflicts.len, counts[0], counts[1], counts[2], counts[3], counts[4] });

    if (conflicts.len > 0) return error.OwnershipConflict;
}

const CensusKind = enum { widen, shortcuts, pipeline, generators };

fn reportLintCensus(io: std.Io, sources: []const compiler.project.Source, fns: zx.ir.FunctionTable, native_modules: zx.ir.NativeModuleTable, types: zx.ir.TypeTable, out_path: []const u8, kind: CensusKind) !void {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);

    defer arena.deinit();

    const alloc = arena.allocator();
    var src_map: std.StringHashMapUnmanaged([]const u8) = .empty;

    for (sources) |src| try src_map.put(alloc, src.path, src.original orelse src.source);

    const Row = struct { path: []const u8, start: usize, end: usize, message: []const u8 };
    var rows: std.ArrayList(Row) = .empty;

    for (fns.expressions, 0..) |exprs, idx| {
        const raw = if (idx < fns.files.len) fns.files[idx] else "";
        const path = if (std.mem.indexOfScalar(u8, raw, '#')) |h| raw[0..h] else raw;

        if (!std.mem.endsWith(u8, path, ".zx") or std.mem.endsWith(u8, path, ".d.zx")) continue;

        const text = src_map.get(path) orelse continue;

        const items = switch (kind) {
            .widen => try lint.source.collectRedundantWidens(alloc, text, exprs, fns.control[idx], fns.symbols[idx], fns, native_modules),
            .shortcuts => try lint.source.collectSemanticShortcuts(alloc, text, exprs, fns.control[idx], fns, native_modules, types),
            .pipeline => try lint.source.collectPipelineHints(alloc, text, exprs, fns.control[idx], fns.symbols[idx], fns, native_modules),
            .generators => try lint.source.collectGeneratorCandidates(alloc, text, exprs, fns.control[idx], fns.symbols[idx], types, fns.input_types[idx], fns.output_types[idx]),
        };

        for (items) |w| try rows.append(alloc, .{ .path = path, .start = w.span.start, .end = w.span.end, .message = w.message });
    }

    const data = try std.json.Stringify.valueAlloc(alloc, rows.items, .{});

    if (std.fs.path.dirname(out_path)) |dir| if (dir.len != 0) try std.Io.Dir.cwd().createDirPath(io, dir);
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = out_path, .data = data });
}

/// Generates the tree for `entries` into `output`, unless it is null, and returns its summary line. Parsed modules,
/// cached sources and the previous analysis come from `resident`, which keeps them for later requests.
pub fn run(target: Target, owned: std.mem.Allocator, entries: []const Entry, inputs: Inputs) ![]const u8 {
    _ = owned;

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
        .alias_roots = inputs.alias_roots,
    };

    const parse_cache = &resident.parse_cache;

    if (resident.request == null) parse_cache.bulk_syntax = true;

    const partitioned = inputs.modules;
    const history = if (resident.request != null) resident.startAnalysis(inputs.frame, inputs.shape, inputs.rx_digests, inputs.sources) else null;

    // When only function bodies changed, the earlier analysis already found the reachable modules.
    if (history) |record| record.bodies_only = try record.bodiesOnly(inputs.sources, parse_cache);

    const body_reused = history != null and history.?.bodies_only;
    const selected = if (body_reused) history.?.previous.?.modules else partitioned.modules;
    // Retired analysis epochs and temporary analysis/graph arenas release pages immediately back to the OS.
    const analysis_allocator = if (resident.request == null) std.heap.page_allocator else default_backing;
    const report_path = if (std.c.getenv("ZXC_REPORT_UNREFERENCED")) |val| std.mem.span(val) else "";
    var unref_collector: ?compiler.unreferenced.Collector = if (report_path.len != 0) compiler.unreferenced.Collector.init(std.heap.page_allocator) else null;

    defer if (unref_collector) |*u| u.deinit();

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
        .retain_entry_calls = false,
        .select_reachable_rx = !body_reused,
        .unreferenced_sink = if (unref_collector) |*u| u else null,
    });

    var kept = false;

    defer if (!kept) analyzed.deinit();
    compiler.profile.markNote("03_infer_done", analyzed.arena.queryCapacity() / (1024 * 1024));

    if (analyzed.value == .diagnostic) {
        const issue = analyzed.value.diagnostic;

        std.debug.print("{s}:{d}:{d}: {s}: {s}\n", .{ issue.path, issue.location.line, issue.location.column, issue.code, issue.message });

        return error.InvalidParserSource;
    }

    if (unref_collector) |*u| {
        try u.writeJson(target.io, report_path);
    }

    const widen_path = if (std.c.getenv("ZXC_REPORT_REDUNDANT_WIDEN")) |val| std.mem.span(val) else "";
    const contract = analyzed.value.contract;

    if (widen_path.len != 0) try reportLintCensus(target.io, inputs.sources, contract.program.functions, contract.native_modules, contract.types, widen_path, .widen);

    const shortcut_path = if (std.c.getenv("ZXC_REPORT_SEMANTIC_SHORTCUTS")) |val| std.mem.span(val) else "";

    if (shortcut_path.len != 0) try reportLintCensus(target.io, inputs.sources, contract.program.functions, contract.native_modules, contract.types, shortcut_path, .shortcuts);

    const pipeline_path = if (std.c.getenv("ZXC_REPORT_PIPELINE_HINTS")) |val| std.mem.span(val) else "";

    if (pipeline_path.len != 0) try reportLintCensus(target.io, inputs.sources, contract.program.functions, contract.native_modules, contract.types, pipeline_path, .pipeline);

    const generator_path = if (std.c.getenv("ZXC_REPORT_GENERATOR_CANDIDATES")) |val| std.mem.span(val) else "";

    if (generator_path.len != 0) try reportLintCensus(target.io, inputs.sources, contract.program.functions, contract.native_modules, contract.types, generator_path, .generators);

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

    try library.publishInitializersWith(analyzed.arena.allocator(), analysis_allocator, try analysis.store.collectLibraryInitializers(analyzed.arena.allocator(), allocator, &contract), false);

    library.arena = analyzed.arena;

    if (resident.request == null) {
        resident.parse_cache.releaseSyntax();
        resident.modules.discard();
    }

    const analyzed_count = if (history) |record| record.analyzed else contract.analyzed_rx_modules + inputs.sources.len + partitioned.stores.len;
    const reused_count = if (history) |record| record.reused else 0;
    const bodies_only = if (history) |record| record.bodies_only else false;
    var library_arena: ?std.heap.ArenaAllocator = if (resident.request == null) .init(std.heap.page_allocator) else null;

    defer if (library_arena) |*compact_arena| compact_arena.deinit();

    if (library_arena) |*compact_arena| {
        try library.compact(compact_arena.allocator(), analysis_allocator, false);

        kept = true;

        analyzed.deinit();

        library.arena = compact_arena.*;

        resident.releaseOneShotFrontend();

        if (inputs.frontend_arenas) |arenas| {
            arenas.inputs.deinit();

            arenas.inputs.* = .init(std.heap.page_allocator);
        }

        compiler.profile.markNote("03f_compact_done", compact_arena.queryCapacity() / (1024 * 1024));
    }

    try auditOwnership(target.io, library.program, library.exports);

    const summary = try emit(target, &library, .{
        .entries = entries.len,
        .analyzed = analyzed_count,
        .reused = reused_count,
        .bodies_only = bodies_only,
    }, started, if (library_arena != null) &library_arena.? else null);

    if (resident.request != null) {
        kept = true;

        try resident.keepAnalysis(library, inputs.fingerprint, history.?.reused + history.?.analyzed);
    }

    return summary;
}

pub fn restore(target: Target, analysis_snapshot: Resident.Restored, entry_count: usize) ![]const u8 {
    const summary = try emit(target, analysis_snapshot.library, .{
        .entries = entry_count,
        .analyzed = 0,
        .reused = analysis_snapshot.module_count,
        .bodies_only = false,
    }, std.Io.Timestamp.now(target.io, .awake), null);

    target.resident.restoreAnalysis(analysis_snapshot.parent_count);

    return summary;
}

fn emit(target: Target, library: *const compiler.library.Result, counts: Counts, started: std.Io.Timestamp, library_arena: ?*std.heap.ArenaAllocator) ![]const u8 {
    const io = target.io;
    const resident = target.resident;
    const inferred = std.Io.Timestamp.now(io, .awake);
    const cache = try resident.generationCache(io, target.cache_path);
    const generated = cache.generated;
    const reused = cache.reused;
    const workspace = if (resident.request == null) std.heap.page_allocator else cache.allocator;
    const bundle = try compiler.zig.emitLibraryFilesCachedConcurrentWith(workspace, resident.emissionAllocator(), library, cache, .{ .signatures = target.partitions != 0, .type_names = false });

    defer resident.discard(bundle.arena);

    if (library_arena) |compact_arena| {
        compact_arena.deinit();

        compact_arena.* = .init(std.heap.page_allocator);
    }

    const emitted = std.Io.Timestamp.now(io, .awake);

    // One-shot builds flush `cache` right after `emit`, so overlap cache disk writes with `tree.write`.
    if (resident.request == null) cache.startWriting();
    if (target.output) |path| try compiler.zig.file_ledger.tree.write(io, target.allocator, path, bundle, target.partitions);

    compiler.profile.mark("07_write_done");

    const written = std.Io.Timestamp.now(io, .awake);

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
