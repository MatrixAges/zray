//! What one mixed analysis leaves for the next. Modules are linked in dependency order into append-only shared tables,
//! so a later analysis that reaches a module with the tables exactly as the earlier one had them, and whose source and
//! dependencies are unchanged, appends the same rows: it copies them instead of analyzing the module again. The rows
//! keep pointing into the earlier analysis, so its memory, its inputs and every parse result it used must outlive the
//! later one.
//!
//! When every changed ZX source differs only inside its function body, the source graph, signatures and RX
//! constraints cannot differ either, so the later analysis also takes the `Frame` the earlier one derived.
const std = @import("std");
const rx = @import("rx");
const zx = @import("zx");
const ir = zx.ir;
const frontend = @import("frontend");
const Graph = @import("source_graph/model.zig").Graph;
const Types = frontend.project.artifact.type_link.Table;

pub const OriginStorage = @FieldType(@FieldType(Types, "origins"), "items");
pub const OriginTable = @typeInfo(@TypeOf(OriginStorage.view)).@"fn".return_type.?;
pub const Word = extern struct { value: usize };
const source_fields = .{ .paths = "path", .texts = "source" };

/// What an analysis derives from everything but the ZX function bodies.
pub const Frame = struct {
    stores: []const @import("rx").ModuleSource = &.{},
    modules: []const @import("rx").ModuleSource,
    dependencies: Graph,
    export_roots: []const usize,
    definitions: []@import("../store.zig").Definition,
    loaded: @import("prepare.zig").Loaded,
    signatures: frontend.project.signature_project.Data,
    signature_indices: []const i64,
    resolved: @import("signatures.zig").Table,
    types: ir.TypeTable,
};

/// The shared tables' extent at one point of an analysis.
pub const Checkpoint = extern struct {
    pub const type_count = @typeInfo(ir.TypeStorage).@"struct".field_names.len;
    pub const origin_count = @typeInfo(OriginStorage).@"struct".field_names.len;
    pub const function_slot = type_count + origin_count;
    pub const stride = function_slot + 4;
    words: [stride]usize,
    pub fn Tables(comptime ABI: type) type {
        return struct {
            const TypeField = @FieldType(ABI, "types");
            const OriginField = @FieldType(ABI, "origins");
            const TypeColumns = zx.facade.DerefOne(TypeField);
            const OriginColumns = zx.facade.DerefOne(OriginField);
            types: TypeColumns,
            origins: OriginColumns,
            pub fn init(types: ir.TypeTable, origins: OriginTable) @This() {
                return .{
                    .types = borrowColumns(TypeColumns, types),
                    .origins = borrowColumns(OriginColumns, origins),
                };
            }
            pub fn view(self: *const @This()) ABI {
                return .{ .types = rx.ptrOrVal(TypeField, &self.types), .origins = rx.ptrOrVal(OriginField, &self.origins) };
            }
        };
    }
    fn borrowColumns(comptime ABI: type, table: anytype) ABI {
        var result: ABI = undefined;

        inline for (@typeInfo(ABI).@"struct".field_names) |name| {
            const column = @field(table, name);

            @field(result, name) = if (comptime std.meta.Elem(@TypeOf(column)) == u32) std.mem.sliceAsBytes(column) else column;
        }

        return result;
    }
    pub fn start(target: *Checkpoint, state: *const @import("mixed/state.zig"), previous: ?*const Retained, shape: *const [32]u8) std.mem.Allocator.Error!bool {
        const rule = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxMixedHistoryStart", "rx_mixed_history_start");
        const Input = rule.ValueInput;
        const CaptureField = @FieldType(Input, "capture");
        const Capture = zx.facade.DerefOne(CaptureField);
        const EarlierOptChild = @typeInfo(@FieldType(Input, "earlier")).optional.child;
        const Earlier = zx.facade.DerefOne(EarlierOptChild);
        const CaptureTablesField = @FieldType(Capture, "tables");
        const CaptureExtentField = @FieldType(Capture, "extent");
        const Columns = Tables(zx.facade.DerefOne(CaptureTablesField));
        const live = Columns.init(state.types.items.view(), state.types.origins.items.view());
        const live_view = live.view();
        const extent_val = extent(zx.facade.DerefOne(CaptureExtentField), state);
        const retained = if (previous) |saved| Columns.init(saved.types, saved.origins) else undefined;
        const retained_view = if (previous != null) retained.view() else undefined;
        const capture: Capture = .{ .tables = rx.ptrOrVal(CaptureTablesField, &live_view), .extent = rx.ptrOrVal(CaptureExtentField, &extent_val) };
        const graph = &state.graph;
        const earlier = if (previous) |saved| &saved.derived.dependencies else null;
        const words = if (previous) |saved| zx.memory.borrowReadColumn(usize, "value", std.mem.bytesAsSlice(Word, std.mem.sliceAsBytes(saved.boundaries))) else undefined;
        const before = if (earlier) |value| value.modules.items(.path) else &.{};
        const after = graph.modules.items(.path);
        var arena = std.heap.ArenaAllocator.init(state.scratch.child_allocator);

        defer arena.deinit();

        var buffer: [1024]u8 = undefined;
        var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());
        const InputsField = @FieldType(Earlier, "inputs");
        const CheckpointsField = @FieldType(Earlier, "checkpoints");
        const CheckpointsPayload = zx.facade.DerefOne(CheckpointsField);
        const GraphField = @FieldType(Earlier, "graph");
        const FunctionsField = @FieldType(Earlier, "functions");
        const earlier_inputs: zx.facade.DerefOne(InputsField) = if (previous) |saved| .{ .earlier = &saved.shape, .current = shape, .earlier_count = before.len, .current_count = after.len } else undefined;
        const earlier_checkpoints: CheckpointsPayload = if (previous != null) .{ .tables = rx.ptrOrVal(@FieldType(CheckpointsPayload, "tables"), &retained_view), .words = zx.columns.pointer(@FieldType(CheckpointsPayload, "words"), &words), .stride = stride } else undefined;
        const earlier_graph: zx.facade.DerefOne(GraphField) = if (previous != null) .{ .earlier_order = std.mem.sliceAsBytes(earlier.?.order), .current_order = std.mem.sliceAsBytes(graph.order), .earlier_paths = before, .current_paths = after, .shared_paths = before.ptr == after.ptr } else undefined;
        const earlier_functions = if (previous) |saved| frontend.compare_ir.range(zx.facade.DerefOne(FunctionsField), &saved.functions, &state.functions, 0, 0) else undefined;

        const earlier_val: Earlier = if (previous != null) .{
            .inputs = rx.ptrOrVal(InputsField, &earlier_inputs),
            .checkpoints = rx.ptrOrVal(CheckpointsField, &earlier_checkpoints),
            .graph = rx.ptrOrVal(GraphField, &earlier_graph),
            .functions = rx.ptrOrVal(FunctionsField, &earlier_functions),
        } else undefined;

        const result = rule.executeCanonical(scratch.allocator(), .{
            .capture = rx.ptrOrVal(CaptureField, &capture),
            .earlier = if (previous != null) rx.ptrOrVal(EarlierOptChild, &earlier_val) else null,
        }) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.Overflow => return error.OutOfMemory,
            else => unreachable,
        };

        target.publish(result.checkpoint);

        return result.aligned;
    }

    pub fn extent(comptime ABI: type, state: *const @import("mixed/state.zig")) ABI {
        return .{ .functions = state.functions.count(), .native_modules = state.native_modules.count(), .initializers = state.initializers.items.len, .libraries = state.libraries.count() };
    }
    pub fn publish(target: *Checkpoint, words: []const u64) void {
        for (&target.words, words) |*slot, value| slot.* = @intCast(value);
    }

    fn checkColumnOrder(comptime Storage: type, comptime expected: []const []const u8) void {
        const names = @typeInfo(Storage).@"struct".field_names;

        for (names, expected) |name, column| {
            if (!std.mem.eql(u8, name, column)) @compileError("mixed history columns must follow the checkpoint word order");
        }
    }

    comptime {
        // Checkpoint words and replay transfers use the order declared in snapshot.zx.
        checkColumnOrder(ir.TypeStorage, &.{ "kinds", "first", "second", "labels", "children", "field_types", "field_names", "names" });
        checkColumnOrder(OriginStorage, &.{ "ids", "kinds", "owners", "members", "names" });
    }
};

/// Owned SHA-256 data, indexed by source graph row.
pub const SourceDigests = struct {
    data: []const u8 = &.{},
    present: []const bool = &.{},
};

/// One finished analysis: its tables and, for each source graph module, where its rows start and end.
pub const Retained = struct {
    frame: [32]u8,
    shape: [32]u8,
    /// The inputs the analysis read: the selected RX modules and every source.
    modules: []const @import("rx").ModuleSource,
    sources: []const frontend.project.Source,
    derived: Frame,
    /// Each module's source digest.
    digests: SourceDigests,
    /// The initial extent, followed by each scheduled module's ending extent in dependency order.
    boundaries: []const Checkpoint,
    finished: @import("mixed/state.zig").Finished,
    interface_digests: [][32]u8 = &.{},
    types: ir.TypeTable,
    origins: OriginTable,
    functions: ir.FunctionTable,
};

/// An RX module's source digest, listed by path.
pub const Digest = struct { path: []const u8, digest: [32]u8 };

/// Carries one analysis to the next.
pub const History = struct {
    /// Everything the analysis reads besides ZX sources: RX sources, entries, packages and interfaces.
    frame: [32]u8,
    /// The frame without the RX sources' texts: an analysis with the same shape reuses each RX module whose own text,
    /// dependencies and resolved signature are unchanged.
    shape: [32]u8 = @splat(0),
    /// The digests of the RX sources, ordered by path.
    rx_digests: []const Digest = &.{},
    previous: ?Retained = null,
    /// Set by an analysis that succeeds, for the caller to pass on as `previous`.
    next: ?Retained = null,
    reused: usize = 0,
    analyzed: usize = 0,
    /// Set by the caller when `bodiesOnly` holds, so the analysis takes the earlier `Frame`.
    bodies_only: bool = false,
    /// Set when the analysis takes the earlier signatures, which then outlive it.
    signatures_reused: bool = false,
    pub fn exceedsBudget(capacities: []const u64) bool {
        var buffer: [2048]u8 = undefined;
        var scratch = std.heap.FixedBufferAllocator.init(&buffer);

        return zx.facade.Operation(@import("generated_rx_analysis_facade"), "RxHistoryBudget", "rx_history_budget").executeCanonical(scratch.allocator(), capacities) catch unreachable;
    }
    pub fn borrowsPrevious(self: *const History) bool {
        var buffer: [2048]u8 = undefined;
        var scratch = std.heap.FixedBufferAllocator.init(&buffer);

        return zx.facade.Operation(@import("generated_rx_analysis_facade"), "RxHistoryBorrows", "rx_history_borrows").executeCanonical(scratch.allocator(), .{
            .modules = self.reused,
            .frame = self.bodies_only,
            .signatures = self.signatures_reused,
        }) catch unreachable;
    }

    /// Whether `sources` differ from the earlier analysis's only inside ZX function bodies: the same files, and each
    /// changed one identical up to and including its body's opening brace. Nothing may follow a body, so the rest of
    /// such a file is that body.
    pub fn bodiesOnly(self: *const History, sources: []const frontend.project.Source, cache: *frontend.project.ParseCache) std.mem.Allocator.Error!bool {
        const earlier = if (self.previous) |*value| value else return false;

        return checkBodyEdits(self, earlier, sources, cache);
    }

    /// The earlier analysis's signatures when they hold again: the same shape, the same ZX sources, and `entries`, the
    /// modules signed, in the same order. An edit to RX sources alone keeps them.
    pub fn signatures(self: *const History, sources: []const frontend.project.Source, graph: *const Graph, entries: []const u64) ?frontend.project.signature_project.Data {
        const earlier = if (self.previous) |*value| value else return null;

        return if (sameSignatures(self, earlier, sources, graph, entries)) earlier.derived.signatures else null;
    }
};

fn checkBodyEdits(history: *const History, earlier: *const Retained, current: []const frontend.project.Source, cache: *frontend.project.ParseCache) std.mem.Allocator.Error!bool {
    const rule = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxHistoryBodyEdits", "rx_history_body_edits");
    const Input = rule.ValueInput;
    const IdentityField = @FieldType(Input, "identity");
    const SourcesField = @FieldType(Input, "sources");
    const Pair = zx.facade.DerefOne(SourcesField);
    const EarlierViewField = @FieldType(Pair, "earlier");
    const CurrentViewField = @FieldType(Pair, "current");
    const View = zx.facade.DerefOne(EarlierViewField);
    const before = zx.memory.borrowReadFields(source_fields, earlier.sources);
    const after = zx.memory.borrowReadFields(source_fields, current);
    const before_view = before.bind(View);
    const after_view = after.bind(View);
    const identity_val: zx.facade.DerefOne(IdentityField) = .{ .earlier = &earlier.frame, .current = &history.frame };
    const sources_val: Pair = .{ .earlier = rx.ptrOrVal(EarlierViewField, &before_view), .current = rx.ptrOrVal(CurrentViewField, &after_view) };
    const paths = earlier.derived.dependencies.modules.items(.path)[0..earlier.sources.len];
    var arena = std.heap.ArenaAllocator.init(cache.allocator);

    defer arena.deinit();

    var buffer: [512]u8 = undefined;
    var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());
    var row: u64 = 0;
    var opening: ?u64 = null;

    while (true) {
        const input: Input = .{
            .identity = rx.ptrOrVal(IdentityField, &identity_val),
            .sources = rx.ptrOrVal(SourcesField, &sources_val),
            .row = row,
            .opening = opening,
        };

        const outcome = rule.executeCanonical(scratch.allocator(), input) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
            else => unreachable,
        };

        const next_row = outcome.next_row orelse return outcome.admitted;
        const index: usize = @intCast(next_row);
        const parsed = try cache.getModule(current[index].source, paths[index]);

        row = next_row;
        opening = parsed.bodyStart();
    }
}

fn sameSignatures(history: *const History, earlier: *const Retained, sources: []const frontend.project.Source, after: *const Graph, rows: []const u64) bool {
    const before = &earlier.derived.dependencies;
    const earlier_paths = before.modules.items(.path)[0..before.sources.zx_count];
    const current_paths = after.modules.items(.path)[0..after.sources.zx_count];
    const rule = zx.facade.Operation(@import("generated_rx_analysis_facade"), "RxHistorySignatures", "rx_history_signatures");
    const Input = rule.ValueInput;
    const InputsField = @FieldType(Input, "inputs");
    const EntriesField = @FieldType(Input, "entries");
    const SourcesField = @FieldType(Input, "sources");
    const Pair = zx.facade.DerefOne(SourcesField);
    const EarlierViewField = @FieldType(Pair, "earlier");
    const CurrentViewField = @FieldType(Pair, "current");
    const View = zx.facade.DerefOne(EarlierViewField);
    const order = zx.memory.borrowReadColumn(usize, "value", std.mem.bytesAsSlice(Word, std.mem.sliceAsBytes(before.order)));
    const old_sources = zx.memory.borrowReadFields(source_fields, earlier.sources);
    const new_sources = zx.memory.borrowReadFields(source_fields, sources);
    const old_view = old_sources.bind(View);
    const new_view = new_sources.bind(View);
    const inputs_val: zx.facade.DerefOne(InputsField) = .{ .earlier = &earlier.shape, .current = &history.shape };
    const Entries = zx.facade.DerefOne(EntriesField);

    const entries_val: Entries = .{
        .earlier_order = zx.columns.pointer(@FieldType(Entries, "earlier_order"), &order),
        .earlier_paths = earlier_paths,
        .current_paths = current_paths,
        .current_rows = rows,
    };

    const sources_val: Pair = .{
        .earlier = rx.ptrOrVal(EarlierViewField, &old_view),
        .current = rx.ptrOrVal(CurrentViewField, &new_view),
    };

    var buffer: [2048]u8 = undefined;
    var scratch = std.heap.FixedBufferAllocator.init(&buffer);

    return rule.executeCanonical(scratch.allocator(), .{
        .inputs = rx.ptrOrVal(InputsField, &inputs_val),
        .entries = rx.ptrOrVal(EntriesField, &entries_val),
        .sources = rx.ptrOrVal(SourcesField, &sources_val),
    }) catch unreachable;
}

pub const DigestPublication = struct {
    const memory = @import("zx").memory;
    const project = @import("frontend").project;

    pub fn collect(allocator: std.mem.Allocator, cache: *const project.ParseCache, graph: *const Graph, sources: []const project.Source, rx_digests: []const Digest, retained: ?*const Retained) std.mem.Allocator.Error!SourceDigests {
        const rule = zx.facade.Operation(@import("generated_rx_analysis_facade"), "RxHistoryDigestSource", "rx_history_digest_source");
        const Input = rule.ValueInput;
        const CacheField = @FieldType(Input, "cache");
        const RxDigestsField = @FieldType(Input, "rx_digests");
        const RetainedOptChild = @typeInfo(@FieldType(Input, "retained")).optional.child;
        const Borrowed = zx.facade.DerefOne(RetainedOptChild);
        const entries = &cache.entries;
        const digests = memory.borrowReferenceColumn("digest", entries.values.items);
        const names = memory.borrowTextColumn("path", rx_digests);
        const current = memory.borrowTextColumn("source", sources);
        const earlier = if (retained) |previous| memory.borrowTextColumn("source", previous.sources) else undefined;

        const borrowed: Borrowed = if (retained) |previous| .{
            .earlier = zx.columns.pointer(@FieldType(Borrowed, "earlier"), &earlier),
            .current = zx.columns.pointer(@FieldType(Borrowed, "current"), &current),
            .data = previous.digests.data,
            .present = previous.digests.present,
        } else undefined;

        const Cache = zx.facade.DerefOne(CacheField);
        const BucketsField = @FieldType(Cache, "buckets");
        const buckets_val: zx.facade.DerefOne(BucketsField) = .{ .values = entries.buckets };

        const cache_val: Cache = .{
            .keys = entries.keys.items,
            .buckets = rx.ptrOrVal(BucketsField, &buckets_val),
            .capacity = entries.buckets.len,
            .digests = zx.columns.pointer(@FieldType(Cache, "digests"), &digests),
        };

        const RxDigests = zx.facade.DerefOne(RxDigestsField);

        const rx_digests_val: RxDigests = .{
            .paths = zx.columns.pointer(@FieldType(RxDigests, "paths"), &names),
            .count = rx_digests.len,
            .bytes = std.mem.sliceAsBytes(rx_digests),
            .first = @offsetOf(Digest, "digest"),
            .stride = @sizeOf(Digest),
        };

        const input: Input = .{
            .cache = rx.ptrOrVal(CacheField, &cache_val),
            .paths = graph.modules.items(.path),
            .zx_count = graph.sources.zx_count,
            .rx_end = graph.sources.rx_end,
            .rx_digests = rx.ptrOrVal(RxDigestsField, &rx_digests_val),
            .retained = if (retained != null) rx.ptrOrVal(RetainedOptChild, &borrowed) else null,
        };

        const result = rule.executeCanonical(allocator, input) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
            else => unreachable,
        };

        return .{ .data = result.data, .present = result.present };
    }
};

pub const Resident = struct {
    const memory = zx.memory;
    const Source = frontend.project.Source;
    const Error = std.mem.Allocator.Error;
    const rule = zx.facade.Operation(@import("generated_rx_analysis_facade"), "RxHistoryParent", "rx_history_parent");
    const Input = rule.ValueInput;
    pub const Selection = struct { parent_count: usize = 0, rx_only: bool = false, same_input: bool = false };

    pub const Publication = struct {
        restore: bool,
        parent_count: usize,
        release_history: bool,
        slots: usize,
        edits: ?[]const u64,
    };
    pub fn select(epochs: anytype, frame: *const [32]u8, shape: *const [32]u8, digests: []const Digest, sources: []const Source) Selection {
        if (epochs.len == 0) return .{};

        const SelectOptChild = @typeInfo(@FieldType(Input, "select")).optional.child;
        const Request = zx.facade.DerefOne(SelectOptChild);
        const ShapeField = @FieldType(Request, "shape");
        const PathsField = @FieldType(Request, "paths");
        const SourcesField = @FieldType(Request, "sources");
        const Pair = zx.facade.DerefOne(SourcesField);
        const EarlierViewField = @FieldType(Pair, "earlier");
        const CurrentViewField = @FieldType(Pair, "current");
        const View = zx.facade.DerefOne(EarlierViewField);
        const EpochsField = @FieldType(Request, "epochs");
        const DigestsField = @FieldType(Request, "digests");
        const latest = &epochs[epochs.len - 1];
        const earlier = latest.snapshot.sources;
        const before = memory.borrowReadFields(source_fields, earlier);
        const after = memory.borrowReadFields(source_fields, sources);
        const before_view = before.bind(View);
        const after_view = after.bind(View);
        const old_rx_paths = memory.borrowTextColumn("path", latest.rx_digests);
        const new_rx_paths = memory.borrowTextColumn("path", digests);
        const earlier_digests = memory.borrowReadColumn(@FieldType(Digest, "digest"), "digest", latest.rx_digests);
        const current_digests = memory.borrowReadColumn(@FieldType(Digest, "digest"), "digest", digests);
        const frames = memory.borrowNestedColumn([32]u8, &.{ "snapshot", "frame" }, epochs);
        const edits = memory.borrowOptionalListColumn("edited_rx", null, epochs);
        const shape_val: zx.facade.DerefOne(ShapeField) = .{ .earlier = &latest.snapshot.shape, .current = shape };
        const Paths = zx.facade.DerefOne(PathsField);
        const Epochs = zx.facade.DerefOne(EpochsField);
        const Digests = zx.facade.DerefOne(DigestsField);
        const paths_val: Paths = .{ .earlier = zx.columns.pointer(@FieldType(Paths, "earlier"), &old_rx_paths), .current = zx.columns.pointer(@FieldType(Paths, "current"), &new_rx_paths) };
        const sources_val: Pair = .{ .earlier = rx.ptrOrVal(EarlierViewField, &before_view), .current = rx.ptrOrVal(CurrentViewField, &after_view) };
        const epochs_val: Epochs = .{ .frames = zx.columns.pointer(@FieldType(Epochs, "frames"), &frames), .edits = zx.columns.pointer(@FieldType(Epochs, "edits"), &edits), .count = epochs.len };
        const digests_val: Digests = .{ .earlier = zx.columns.pointer(@FieldType(Digests, "earlier"), &earlier_digests), .current = zx.columns.pointer(@FieldType(Digests, "current"), &current_digests), .width = @sizeOf(@FieldType(Digest, "digest")) };

        const input: Request = .{
            .shape = rx.ptrOrVal(ShapeField, &shape_val),
            .paths = rx.ptrOrVal(PathsField, &paths_val),
            .sources = rx.ptrOrVal(SourcesField, &sources_val),
            .epochs = rx.ptrOrVal(EpochsField, &epochs_val),
            .digests = rx.ptrOrVal(DigestsField, &digests_val),
            .frame = frame,
        };

        var buffer: [2048]u8 = undefined;
        var scratch = std.heap.FixedBufferAllocator.init(&buffer);

        const result = rule.executeCanonical(scratch.allocator(), .{
            .select = rx.ptrOrVal(SelectOptChild, &input),
            .fingerprints = null,
            .commit = null,
            .capacity = null,
        }) catch unreachable;

        const found = result.selection.?;

        return .{ .parent_count = @intCast(found.parent_count), .rx_only = found.rx_only, .same_input = found.same_input };
    }
    pub fn publication(allocator: std.mem.Allocator, selected: Selection, borrowed: bool, previous: []const Digest, current: []const Digest) Error!Publication {
        const CommitOptChild = @typeInfo(@FieldType(Input, "commit")).optional.child;
        const CommitRequest = zx.facade.DerefOne(CommitOptChild);
        const SelectionField = @FieldType(CommitRequest, "selection");
        const DigestsField = @FieldType(CommitRequest, "digests");
        const earlier = memory.borrowReadColumn(@FieldType(Digest, "digest"), "digest", previous);
        const after = memory.borrowReadColumn(@FieldType(Digest, "digest"), "digest", current);
        const selection_val: zx.facade.DerefOne(SelectionField) = .{ .parent_count = selected.parent_count, .rx_only = selected.rx_only, .same_input = selected.same_input, .borrows_previous = borrowed };
        const Digests = zx.facade.DerefOne(DigestsField);
        const digests_val: Digests = .{ .earlier = zx.columns.pointer(@FieldType(Digests, "earlier"), &earlier), .current = zx.columns.pointer(@FieldType(Digests, "current"), &after), .width = @sizeOf(@FieldType(Digest, "digest")) };

        const request: CommitRequest = .{
            .selection = rx.ptrOrVal(SelectionField, &selection_val),
            .digests = rx.ptrOrVal(DigestsField, &digests_val),
        };

        const result = rule.executeCanonical(allocator, .{
            .commit = rx.ptrOrVal(CommitOptChild, &request),
            .select = null,
            .fingerprints = null,
            .capacity = null,
        }) catch |err| return switch (@as(anyerror, err)) {
            error.OutOfMemory => error.OutOfMemory,
            else => unreachable,
        };

        const plan = result.publication.?;

        return .{
            .restore = plan.action.restore,
            .parent_count = @intCast(plan.action.parent_count),
            .release_history = plan.action.release_history,
            .slots = @intCast(plan.action.slots),
            .edits = plan.edits,
        };
    }
    pub fn capacity(parent: u64, analysis: usize, inputs: usize) u64 {
        const CapacityOptChild = @typeInfo(@FieldType(Input, "capacity")).optional.child;
        const cap_val: zx.facade.DerefOne(CapacityOptChild) = .{ .parent = parent, .analysis = analysis, .inputs = inputs };
        var scratch: [512]u8 = undefined;
        var local = std.heap.FixedBufferAllocator.init(&scratch);

        const result = rule.executeCanonical(local.allocator(), .{
            .capacity = rx.ptrOrVal(CapacityOptChild, &cap_val),
            .select = null,
            .fingerprints = null,
            .commit = null,
        }) catch unreachable;

        return result.capacity.?;
    }
};
