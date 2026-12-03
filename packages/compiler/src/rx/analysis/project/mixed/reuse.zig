//! Reuses the modules of an earlier analysis (see `../history.zig`). While every module so far appended the same
//! rows as before, the tables stay aligned with the earlier ones, and a module whose source is unchanged and whose
//! dependencies were all reused copies its earlier rows. Analysis reads callee bodies, not only their signatures, and
//! some facts follow calls through every body reached, so a module depending on one whose rows changed, directly or
//! through its own dependencies, is analyzed again too. A module analyzed again into the very rows and link it had
//! before, whose dependencies changed nothing either, changes nothing its dependents read, so they stay reusable. Once a
//! module appends different types, or a different number of rows, every later module is analyzed.
const std = @import("std");
const zx = @import("zx");
const State = @import("state.zig");
const history = @import("../history.zig");
const Cutoff = @import("cutoff.zig");
const CutoffPair = @import("cutoff_pair.zig");
const Relocate = @import("relocate.zig");
const project = @import("frontend").project;
const Self = @This();
pub const Prefix = HistoryReplay.Borrowed;

record: ?*history.History,
previous: ?*const history.Retained = null,
derived: history.Frame,
aligned: bool = false,
prefix: ?*const Prefix = null,
/// Modules whose rows or link differ from the earlier ones, or that depend on such a module.
redone: []bool = &.{},
digests: history.SourceDigests = .{},
boundaries: []history.Checkpoint = &.{},
cutoff_enabled: bool = false,
interface_digests: [][32]u8 = &.{},
interface_changed: []bool = &.{},
local_to_global_type: []u32 = &.{},
local_to_global_func: []u32 = &.{},
pub fn begin(state: *State, cache: *const project.ParseCache, record: ?*history.History, derived: history.Frame, sources: []const project.Source, prefix: *Prefix) std.mem.Allocator.Error!Self {
    const owner = record orelse return .{ .record = null, .derived = derived };
    const count = state.graph.modules.len;
    const previous = if (owner.previous) |*value| value else null;

    var self = Self{
        .record = record,
        .previous = previous,
        .derived = derived,
        .redone = try state.allocator.alloc(bool, count),
        .digests = try history.DigestPublication.collect(state.allocator, cache, &state.graph, sources, owner.rx_digests, if (owner.bodies_only) previous else null),
        .boundaries = try state.allocator.alloc(history.Checkpoint, state.graph.order.len + 1),
        .interface_digests = try state.allocator.alloc([32]u8, count),
        .interface_changed = try state.allocator.alloc(bool, count),
    };

    @memset(self.redone, false);
    @memset(self.interface_changed, true);

    self.aligned = try self.boundaries[0].start(state, previous, &owner.shape);

    if (self.aligned) {
        prefix.init(state, &derived, previous.?, self.digests, self.redone);

        self.prefix = prefix;

        if (previous.?.interface_digests.len == count) {
            self.cutoff_enabled = true;
            self.local_to_global_type = try state.allocator.alloc(u32, previous.?.types.count());

            @memset(self.local_to_global_type, Relocate.no_map);

            for (0..@min(self.boundaries[0].words[0], self.local_to_global_type.len)) |t| self.local_to_global_type[t] = @intCast(t);

            self.local_to_global_func = try state.allocator.alloc(u32, previous.?.functions.count());

            @memset(self.local_to_global_func, Relocate.no_map);

            for (0..@min(self.boundaries[0].words[history.Checkpoint.function_slot], self.local_to_global_func.len)) |f| self.local_to_global_func[f] = @intCast(f);
        }
    }

    return self;
}

/// Restores the reusable prefix of the current window and returns the next position to analyze.
pub fn reuse(self: *Self, state: *State, first: usize, limit: usize) std.mem.Allocator.Error!usize {
    const previous = self.previous orelse return first;

    if (first >= limit) return first;

    if (self.aligned) {
        const end = try self.prefix.?.replay(state, previous, self.boundaries, first, limit, &self.record.?.reused);

        Cutoff.recordReplay(self, state, previous, first, end);

        return end;
    }

    if (self.cutoff_enabled) return Relocate.run(self, state, first, limit);

    return first;
}

/// Records the new module and whether its tables still align with the earlier analysis.
pub fn analyzed(self: *Self, state: *State, index: usize, position: usize) std.mem.Allocator.Error!void {
    const owner = self.record orelse return;
    const rule = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxMixedHistoryRecord", "rx_mixed_history_record");
    const Input = std.meta.Child(rule.Input);
    const Capture = std.meta.Child(@FieldType(Input, "capture"));
    const Analysis = std.meta.Child(std.meta.Child(@FieldType(Input, "analysis")));
    const Surfaces = std.meta.Child(std.meta.Child(@FieldType(Analysis, "surfaces")));
    const Checkpoint = history.Checkpoint;
    const Columns = Checkpoint.Tables(std.meta.Child(@FieldType(Capture, "tables")));
    const live = Columns.init(state.types.items.view(), state.types.origins.items.view());
    const saved = if (self.aligned) self.previous else null;
    const retained = if (saved) |previous| Columns.init(previous.types, previous.origins) else undefined;
    const capture: Capture = .{ .tables = &live.view(), .extent = &Checkpoint.extent(std.meta.Child(@FieldType(Capture, "extent")), state) };
    const prefix = self.prefix;
    var sides: [2]std.meta.Child(@FieldType(Surfaces, "left")) = undefined;
    const surface = if (saved) |previous| State.historySurfaces(Surfaces, &state.finished, &previous.finished, index, &sides) else null;
    var local = std.heap.ArenaAllocator.init(state.scratch.child_allocator);

    defer local.deinit();

    var buffer: [1024]u8 = undefined;
    var scratch = std.heap.BufferFirstAllocator.init(&buffer, local.allocator());

    const result = rule.executeIn(scratch.allocator(), &.{
        .capture = &capture,
        .target = &.{ .analyzed = owner.analyzed, .aligned = self.aligned },
        .position = position,
        .first = self.boundaries[position].words[Checkpoint.function_slot],
        .analysis = if (saved) |previous| &Analysis{
            .earlier = &.{ .tables = &retained.view(), .words = @ptrCast(&prefix.?.checkpoint_words), .stride = prefix.?.boundaries.stride },
            .dependencies = &.{ .dependencies = prefix.?.dependencies.targets, .redone = self.redone, .first = prefix.?.dependencies.starts[index], .end = prefix.?.dependencies.ends[index] },
            .compiled_dependency = state.graph.modules.items(.compiled_dependency)[index],
            .store = state.graph.sources.at(index) == .store,
            .functions = &@import("frontend").compare_ir.range(std.meta.Child(@FieldType(Analysis, "functions")), &previous.functions, &state.functions, 0, 0),
            .surfaces = if (surface) |*value| value else null,
        } else null,
    }) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.Overflow => return error.OutOfMemory,
        else => unreachable,
    };

    self.boundaries[position + 1].publish(result.checkpoint);

    owner.analyzed = @intCast(result.recorded.analyzed);
    self.redone[index] = result.recorded.redone;
    self.aligned = result.recorded.aligned;

    CutoffPair.onAnalyzed(self, state, index);
}

/// Leaves this analysis for the next one.
pub fn finish(self: *const Self, state: *const State, selected: []const @import("rx").ModuleSource, sources: []const @import("frontend").project.Source) void {
    const owner = self.record orelse return;

    owner.next = .{
        .frame = owner.frame,
        .shape = owner.shape,
        .modules = selected,
        .sources = sources,
        .derived = self.derived,
        .digests = self.digests,
        .boundaries = self.boundaries,
        .finished = state.finished,
        .interface_digests = self.interface_digests,
        .types = state.types.items.view(),
        .origins = state.types.origins.items.view(),
        .functions = state.functions.view(),
    };
}

const HistoryReplay = struct {
    const History = @import("../history.zig");
    const Module = @import("rx").ModuleSource;
    const Transfer = zx.memory.column_transfer;
    const Checkpoint = History.Checkpoint;
    const rule = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxMixedHistoryReplay", "rx_mixed_history_replay");
    const Window = std.meta.Child(@FieldType(std.meta.Child(rule.Input), "window"));
    pub const ScanHistory = std.meta.Child(@FieldType(Window, "history"));
    const function_count = @typeInfo(zx.ir.FunctionStorage).@"struct".field_names.len;

    pub const Borrowed = struct {
        dependencies: std.meta.Child(@FieldType(ScanHistory, "dependencies")),
        earlier: std.meta.Child(@FieldType(ScanHistory, "earlier")),
        current: std.meta.Child(@FieldType(ScanHistory, "current")),
        boundaries: std.meta.Child(@FieldType(ScanHistory, "boundaries")),
        checkpoint_words: zx.memory.ReadColumn,
        previous_sources: std.meta.Child(@FieldType(ScanHistory, "previous_sources")),
        earlier_view: SignatureView,
        current_view: SignatureView,
        signatures: SignaturePair,
        stores: Stores,
        history: ScanHistory,
        pub fn init(self: *Borrowed, state: *State, current: *const History.Frame, previous: *const History.Retained, digests: History.SourceDigests, redone: []const bool) void {
            const graph = &state.graph;
            const edges = graph.source_dependencies.?;

            self.* = .{
                .dependencies = .{
                    .compiled = graph.modules.items(.compiled_dependency),
                    .starts = edges.starts,
                    .ends = edges.ends,
                    .targets = edges.targets,
                    .redone = redone,
                },
                .earlier = .{
                    .data = previous.digests.data,
                    .present = previous.digests.present,
                },
                .current = .{
                    .data = digests.data,
                    .present = digests.present,
                },
                .checkpoint_words = zx.memory.borrowReadColumn(usize, "value", std.mem.bytesAsSlice(History.Word, std.mem.sliceAsBytes(previous.boundaries))),
                .boundaries = undefined,
                .previous_sources = .{ .zx_count = previous.derived.dependencies.sources.zx_count, .rx_end = previous.derived.dependencies.sources.rx_end },
                .earlier_view = undefined,
                .current_view = undefined,
                .signatures = undefined,
                .stores = undefined,
                .history = undefined,
            };

            self.boundaries = .{
                .words = @ptrCast(&self.checkpoint_words),
                .stride = Checkpoint.stride,
                .functions_offset = Checkpoint.function_slot,
            };

            const earlier = &previous.derived;
            const shared = self.previous_sources.zx_count == graph.sources.zx_count and earlier.resolved.inputs.ptr == current.resolved.inputs.ptr and earlier.resolved.inputs.len == current.resolved.inputs.len;

            if (!shared) {
                self.earlier_view = signatureColumns(&earlier.resolved);
                self.current_view = signatureColumns(&current.resolved);
                self.signatures = .{ .earlier = &self.earlier_view, .current = &self.current_view };
            }

            const shared_stores = self.previous_sources.rx_end == graph.sources.rx_end and earlier.stores.ptr == current.stores.ptr and earlier.stores.len == current.stores.len;

            if (!shared_stores) {
                const Layout = std.meta.Child(@FieldType(Stores, "layout"));

                self.stores = .{
                    .earlier = std.mem.sliceAsBytes(earlier.stores),
                    .current = std.mem.sliceAsBytes(current.stores),
                    .width = @sizeOf(Module),
                    .node_offset = @offsetOf(Module, "node"),
                    .layout = &comptime @import("rx").astLayout(Layout),
                };
            }

            self.history = .{
                .previous_sources = &self.previous_sources,
                .signatures = if (shared) null else &self.signatures,
                .stores = if (shared_stores) null else &self.stores,
                .dependencies = &self.dependencies,
                .earlier = &self.earlier,
                .current = &self.current,
                .boundaries = &self.boundaries,
            };
        }
        pub fn replay(prefix: *const Borrowed, state: *State, previous: *const History.Retained, boundaries: []Checkpoint, first: usize, end: usize, reused: *usize) std.mem.Allocator.Error!usize {
            const Input = std.meta.Child(rule.Input);
            const graph = &state.graph;
            const order = zx.memory.borrowReadColumn(usize, "value", std.mem.bytesAsSlice(History.Word, std.mem.sliceAsBytes(graph.order)));

            const input: Input = .{
                .window = &.{
                    .order = @ptrCast(&order),
                    .first = first,
                    .end = end,
                    .entry = graph.entry,
                    .sources = &.{ .zx_count = graph.sources.zx_count, .rx_end = graph.sources.rx_end },
                    .history = &prefix.history,
                },
                .origin_offset = Checkpoint.type_count,
                .function_columns = function_count,
                .publication = &.{
                    .available = previous.finished.present,
                    .reused_before = reused.*,
                },
            };

            var arena = std.heap.ArenaAllocator.init(state.scratch.child_allocator);

            defer arena.deinit();

            var buffer: [2048]u8 = undefined;
            var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());

            const result = rule.executeIn(scratch.allocator(), &input) catch |err| switch (@as(anyerror, err)) {
                error.OutOfMemory, error.Overflow => return error.OutOfMemory,
                else => unreachable,
            };

            if (result.publication) |publication| {
                var transfers: [Checkpoint.function_slot + function_count]Transfer.Column = undefined;
                const selected = transfers[0..result.ranges.len];

                for (result.ranges, selected) |range, *column| {
                    column.* = switch (range.table) {
                        .Types => bindColumn(&state.types.items, previous.types, range.column),
                        .Origins => bindColumn(&state.types.origins.items, previous.origins, range.column),
                        .Functions => bindColumn(&state.functions, previous.functions, range.column),
                    };

                    _ = try column.reserve(state.allocator, @intCast(range.count));
                }

                for (result.ranges, selected) |range, column| {
                    column.appendBorrowed(@intCast(range.first), @intCast(range.count));
                }

                for (publication.modules) |module| {
                    copySpan(state.finished.present, previous.finished.present, module.present);

                    if (module.surfaces) |span| copySpan(state.finished.surfaces, previous.finished.surfaces, span);
                    if (module.functions) |span| copySpan(state.finished.functions, previous.finished.functions, span);
                }

                copySpan(boundaries, previous.boundaries, publication.checkpoints);

                state.verified = @intCast(publication.counters.verified);
                reused.* = @intCast(publication.counters.reused);
            }

            return @intCast(result.position);
        }
    };

    const Stores = optionalField(ScanHistory, "stores");

    fn bindColumn(target: anytype, source: anytype, column: u64) Transfer.Column {
        const names = @typeInfo(std.meta.Child(@TypeOf(target))).@"struct".field_names;

        return switch (column) {
            inline 0...names.len - 1 => |index| Transfer.bind(&@field(target, names[index]), @field(source, names[index]), false, true),
            else => unreachable,
        };
    }

    fn optionalField(comptime Record: type, comptime name: []const u8) type {
        return std.meta.Child(@typeInfo(@FieldType(Record, name)).optional.child);
    }

    const SignaturePair = std.meta.Child(@typeInfo(@FieldType(ScanHistory, "signatures")).optional.child);
    const SignatureView = std.meta.Child(@FieldType(SignaturePair, "earlier"));

    fn signatureColumns(table: *const @import("../signatures.zig").Table) SignatureView {
        return .{
            .inputs = table.inputs,
            .outputs = table.outputs,
            .binding_ends = table.binding_ends,
            .task_ends = table.task_ends,
            .names = table.names,
            .bindings = std.mem.sliceAsBytes(table.binding_types),
            .tasks = std.mem.sliceAsBytes(table.task_types),
        };
    }

    fn copySpan(current: anytype, earlier: anytype, span: anytype) void {
        const first: usize = @intCast(span.first);
        const end: usize = @intCast(span.end);

        @memmove(current[first..end], earlier[first..end]);
    }
};
