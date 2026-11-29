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
const columns = @import("../history/columns.zig");
const project = @import("frontend").project;
const generated = @import("rx_options").generated_graph;
const Self = @This();
pub const Prefix = if (generated) HistoryReplay.Borrowed else void;

record: ?*history.History,
previous: ?*const history.Retained = null,
derived: history.Frame,
aligned: bool = false,
prefix: if (generated) ?*const Prefix else void = if (generated) null else {},
/// Modules whose rows or link differ from the earlier ones, or that depend on such a module.
redone: []bool = &.{},
digests: history.SourceDigests = .{},
boundaries: []history.Checkpoint = &.{},
pub fn begin(state: *State, cache: *const project.ParseCache, record: ?*history.History, derived: history.Frame, sources: []const project.Source, prefix: *Prefix) std.mem.Allocator.Error!Self {
    const owner = record orelse return .{ .record = null, .derived = derived };

    if (comptime !generated) return .{ .record = owner, .derived = derived };

    const count = state.graph.modules.len;
    const retained = if (owner.bodies_only) &owner.previous.? else null;
    const previous = if (owner.previous) |*value| value else null;

    var self = Self{
        .record = record,
        .previous = previous,
        .derived = derived,
        .redone = try state.allocator.alloc(bool, count),
        .digests = try history.DigestPublication.collect(state.allocator, cache, &state.graph, sources, owner.rx_digests, retained),
        .boundaries = try state.allocator.alloc(history.Checkpoint, state.graph.order.len + 1),
    };

    @memset(self.redone, false);

    self.aligned = try @import("history/record.zig").begin(state, previous, &owner.shape, &self.boundaries[0]);

    if (self.aligned) {
        prefix.init(state, &derived, previous.?, self.digests, self.redone);

        self.prefix = prefix;
    }

    return self;
}

/// Restores the reusable prefix of the current window and returns the next position to analyze.
pub fn reuse(self: *Self, state: *State, first: usize, limit: usize) std.mem.Allocator.Error!usize {
    const previous = self.previous orelse return first;

    if (!self.aligned or first >= limit) return first;

    return self.prefix.?.replay(state, previous, self.boundaries, first, limit, &self.record.?.reused);
}

/// Records the new module and whether its tables still align with the earlier analysis.
pub fn analyzed(self: *Self, state: *State, index: usize, position: usize) std.mem.Allocator.Error!void {
    const owner = self.record orelse return;

    return @import("history/record.zig").analyzed(self, state, owner, index, position);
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
    const rule = @import("generated_rx_mixed_history_replay");
    const Window = std.meta.Child(@FieldType(std.meta.Child(rule.Input), "window"));
    pub const ScanHistory = std.meta.Child(@FieldType(Window, "history"));
    const type_count = @typeInfo(@FieldType(Checkpoint, "types")).array.len;
    const origin_count = @typeInfo(@FieldType(Checkpoint, "origins")).array.len;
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
        transfers: [type_count + origin_count + function_count]Transfer.Column,
        pub fn init(self: *Borrowed, state: *State, current: *const History.Frame, previous: *const History.Retained, digests: History.SourceDigests, redone: []const bool) void {
            const graph = &state.graph;
            const edges = graph.source_dependencies.?;
            const word = @sizeOf(usize);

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
                .checkpoint_words = columns.words(std.mem.sliceAsBytes(previous.boundaries)),
                .boundaries = undefined,
                .previous_sources = .{ .zx_count = previous.derived.dependencies.sources.zx_count, .rx_end = previous.derived.dependencies.sources.rx_end },
                .earlier_view = undefined,
                .current_view = undefined,
                .signatures = undefined,
                .stores = undefined,
                .history = undefined,
                .transfers = undefined,
            };

            self.boundaries = .{
                .words = @ptrCast(&self.checkpoint_words),
                .stride = @sizeOf(Checkpoint) / word,
                .functions_offset = Checkpoint.function_slot,
            };

            columns.bindTransfers(self.transfers[0..type_count], &state.types.items, previous.types);
            columns.bindTransfers(self.transfers[type_count..][0..origin_count], &state.types.origins.items, previous.origins);
            columns.bindTransfers(self.transfers[type_count + origin_count ..], &state.functions, previous.functions);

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
            const order = columns.words(std.mem.sliceAsBytes(graph.order));

            const input: Input = .{
                .window = &.{
                    .order = @ptrCast(&order),
                    .first = first,
                    .end = end,
                    .entry = graph.entry,
                    .sources = &.{ .zx_count = graph.sources.zx_count, .rx_end = graph.sources.rx_end },
                    .history = &prefix.history,
                },
                .column_count = prefix.transfers.len,
                .publication = &.{
                    .rows = @ptrCast(&order),
                    .modules = &.{
                        .surfaces = @sizeOf(std.meta.Elem(@TypeOf(state.finished.surfaces))),
                        .functions = @sizeOf(std.meta.Elem(@TypeOf(state.finished.functions))),
                        .present = @sizeOf(bool),
                        .available = previous.finished.present,
                    },
                    .checkpoints = @sizeOf(History.Checkpoint),
                    .reused_before = reused.*,
                },
            };

            var scratch = std.heap.ArenaAllocator.init(state.scratch.child_allocator);

            defer scratch.deinit();

            const result = rule.executeIn(scratch.allocator(), &input) catch |err| switch (@as(anyerror, err)) {
                error.OutOfMemory, error.Overflow => return error.OutOfMemory,
                else => unreachable,
            };

            if (result.publication) |publication| {
                for (result.ranges) |range| {
                    _ = try prefix.transfers[@intCast(range.column)].reserve(state.allocator, @intCast(range.count));
                }

                for (result.ranges) |range| {
                    prefix.transfers[@intCast(range.column)].appendBorrowed(@intCast(range.first), @intCast(range.count));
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

        @memmove(std.mem.sliceAsBytes(current)[first..end], std.mem.sliceAsBytes(earlier)[first..end]);
    }
};
