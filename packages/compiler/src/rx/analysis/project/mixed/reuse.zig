//! Reuses the modules of an earlier analysis (see `../history.zig`). While every module so far appended the same
//! rows as before, the tables stay aligned with the earlier ones, and a module whose source is unchanged and whose
//! dependencies were all reused copies its earlier rows. Analysis reads callee bodies, not only their signatures, and
//! some facts follow calls through every body reached, so a module depending on one whose rows changed, directly or
//! through its own dependencies, is analyzed again too. A module analyzed again into the very rows and link it had
//! before, whose dependencies changed nothing either, changes nothing its dependents read, so they stay reusable. Once a
//! module appends different types, or a different number of rows, every later module is analyzed.
const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const State = @import("state.zig");
const history = @import("../history.zig");
const columns = @import("../history/columns.zig");
const project = @import("frontend").project;
const Graph = @FieldType(State, "graph");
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
    const count = state.graph.modules.len;

    var self = Self{
        .record = record,
        .derived = derived,
        .redone = try state.allocator.alloc(bool, count),
        .digests = try .init(state.allocator, count),
        .boundaries = try state.allocator.alloc(history.Checkpoint, state.graph.order.len + 1),
    };

    @memset(self.redone, false);

    if (comptime !generated) writeSeed(state, &self.boundaries[0]);

    const retained = if (owner.bodies_only) &owner.previous.? else null;
    const paths = state.graph.modules.items(.path);
    const ranges = state.graph.sources;

    // A failed request can replace a parse while the last successful analysis still owns its digest.
    @import("../history.zig").DigestPublication.publishSource(cache, paths[0..ranges.zx_count], sources, retained, self.digests);

    if (comptime generated) {
        @import("../history.zig").DigestPublication.publish(owner.rx_digests, paths[ranges.zx_count..ranges.rx_end], .{
            .words = self.digests.words[ranges.zx_count..ranges.rx_end],
            .present = self.digests.present[ranges.zx_count..ranges.rx_end],
        });
    } else {
        for (paths[ranges.zx_count..ranges.rx_end], ranges.zx_count..) |path, index| {
            const digest = owner.rxDigest(path);

            self.digests.set(index, if (digest != null) &digest.? else null);
        }
    }

    @memset(self.digests.present[ranges.rx_end..], false);

    const previous = if (owner.previous) |*value| value else null;

    self.previous = previous;

    if (comptime generated) {
        self.aligned = try @import("history/record.zig").begin(state, previous, &owner.shape, &self.boundaries[0]);

        if (self.aligned) {
            prefix.init(state, &derived, previous.?, self.digests, self.redone);

            self.prefix = prefix;
        }
    } else if (previous) |retained_history| {
        self.aligned = matchesSeed(state, retained_history, &owner.shape, &self.boundaries[0]);
    }

    return self;
}

/// Restores the reusable prefix of the current window and returns the next position to analyze.
pub fn reuse(self: *Self, state: *State, first: usize, limit: usize) std.mem.Allocator.Error!usize {
    const previous = self.previous orelse return first;

    if (!self.aligned or first >= limit) return first;
    if (comptime generated) return self.prefix.?.replay(state, previous, self.boundaries, first, limit, &self.record.?.reused);

    const order = state.graph.order;
    var position = first;

    while (position < limit and self.reusableSeed(state, order[position], position)) : (position += 1) {}

    if (position == first) return first;

    const start = &previous.boundaries[first];
    const end = &previous.boundaries[position];

    try columns.transplantSeed(state.allocator, .{
        .{ .storage = &state.types.items, .source = previous.types, .start = start.types, .end = end.types },
        .{ .storage = &state.types.origins.items, .source = previous.origins, .start = start.origins, .end = end.origins },
        .{
            .storage = &state.functions,
            .source = previous.functions,
            .start = @as(columns.Lengths(ir.FunctionStorage), @splat(start.functions)),
            .end = @as(columns.Lengths(ir.FunctionStorage), @splat(end.functions)),
        },
    });

    for (order[first..position]) |index| state.finished.retain(previous.finished, index);

    @memcpy(self.boundaries[first + 1 .. position + 1], previous.boundaries[first + 1 .. position + 1]);

    state.verified = end.functions;
    self.record.?.reused += position - first;

    return position;
}

/// Whether `reuse` can copy `index`'s rows while the tables stay aligned until its turn.
pub fn reusableSeed(self: *const Self, state: *const State, index: usize, position: usize) bool {
    const previous = self.previous orelse return false;

    if (!self.aligned or index == state.graph.entry) return false;
    if (!self.unchanged(state, index)) return false;

    const start = &previous.boundaries[position];
    const end = &previous.boundaries[position + 1];

    return start.native_modules == end.native_modules and start.initializers == end.initializers and start.libraries == end.libraries;
}

/// Records that `index` was analyzed, and whether the tables still match the earlier analysis after it.
pub fn analyzed(self: *Self, state: *State, index: usize, position: usize) std.mem.Allocator.Error!void {
    const owner = self.record orelse return;

    if (comptime generated) return @import("history/record.zig").analyzed(self, state, owner, index, position);

    const start = &self.boundaries[position];
    const end = &self.boundaries[position + 1];

    self.redone[index] = true;

    writeSeed(state, end);

    owner.analyzed += 1;

    const previous = self.previous orelse return;

    if (!self.aligned) return;

    const earlier = previous.boundaries[position..][0..2];

    self.aligned = alignmentMatchesSeed(state, previous, start, &earlier[1], end);

    if (!self.aligned or self.reaches(state, index)) return;

    if (state.graph.sources.at(index) == .store or
        (earlier[0].functions == start.functions and repeated(state, previous, index, start.functions, end.functions)))
    {
        self.redone[index] = false;
    }
}

/// Whether a dependency of `index` changed.
fn reaches(self: *const Self, state: *const State, index: usize) bool {
    if (state.graph.modules.items(.compiled_dependency)[index]) return true;

    const dependencies = state.graph.source_dependencies.?.at(index);

    for (dependencies) |dependency| if (self.redone[@intCast(dependency)]) return true;

    return false;
}

/// Whether `index`, analyzed again into tables still aligned, appended the very function rows and produced the very
/// link it had before, down to the bodies they point to.
fn repeated(state: *const State, previous: *const history.Retained, index: usize, start: usize, end: usize) bool {
    const current = state.finished.get(index) orelse return false;
    const earlier = previous.finished.get(index) orelse return false;
    const left = previous.functions;
    const right = state.functions.view();

    if (state.finished.functions[index] != previous.finished.functions[index] or !columns.same(current.*, earlier.*)) return false;

    inline for (@typeInfo(ir.FunctionTable).@"struct".field_names) |name| {
        const Element = std.meta.Elem(@FieldType(ir.FunctionTable, name));
        const shared = comptime @typeInfo(Element) == .pointer and @typeInfo(Element).pointer.size == .one;

        if (shared) {
            for (@field(left, name)[start..end], @field(right, name)[start..end]) |a, b| if (!columns.same(a.*, b.*)) return false;
        } else if (!columns.same(@field(left, name)[start..end], @field(right, name)[start..end])) return false;
    }

    return true;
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

/// A module is unchanged when its source is and so are its dependencies; aligned tables imply an unchanged shape. An RX
/// module's signature is resolved over every RX module at once, so it must also have resolved as before.
fn unchanged(self: *const Self, state: *const State, index: usize) bool {
    const source = state.graph.sources.at(index);
    const previous = self.previous.?;

    if (source == .store) {
        const before = previous.derived.dependencies.sources.at(index);

        return before == .store and columns.same(previous.derived.stores[before.store].node, self.derived.stores[source.store].node) and !self.reaches(state, index);
    }

    const earlier = previous.digests.at(index) orelse return false;
    const current = self.digests.at(index) orelse return false;

    if (!std.mem.eql(u8, earlier, current)) return false;

    if (source == .rx) {
        const before = previous.derived.dependencies.sources.at(index);

        if (before != .rx or !columns.same(previous.derived.resolved.at(before.rx), self.derived.resolved.at(source.rx))) return false;
    }

    return !self.reaches(state, index);
}

/// Whether this analysis starts from the tables the earlier one started from, over the same modules in the same order.
fn matchesSeed(state: *const State, previous: *const history.Retained, shape: *const [32]u8, initial: *const history.Checkpoint) bool {
    const earlier = previous.derived.dependencies;
    const current = state.graph;

    if (!matchesGraph(earlier, current, &previous.shape, shape, &previous.boundaries[0], initial)) return false;
    if (!alignmentMatchesSeed(state, previous, &history.Checkpoint.zero, initial, initial)) return false;

    return signatures(previous.functions, state.functions.view(), initial.functions);
}

fn matchesGraph(earlier: Graph, current: Graph, earlier_shape: *const [32]u8, current_shape: *const [32]u8, earlier_boundary: *const history.Checkpoint, current_boundary: *const history.Checkpoint) bool {
    const earlier_paths = earlier.modules.items(.path);
    const current_paths = current.modules.items(.path);

    if (!history.sameInputsSeed(earlier_shape, current_shape, earlier_paths.len, current_paths.len)) return false;
    if (!earlier_boundary.eql(current_boundary.*)) return false;
    if (!std.mem.eql(usize, earlier.order, current.order)) return false;
    if (earlier_paths.ptr == current_paths.ptr) return true;
    for (earlier_paths, current_paths) |before, after| if (!zx.bytes.equal(before, after)) return false;

    return true;
}

/// Compares the function rows' signature columns; the tables each row points to belong to one analysis.
fn signatures(left: ir.FunctionTable, right: ir.FunctionTable, count: usize) bool {
    inline for (@typeInfo(ir.FunctionTable).@"struct".field_names) |name| {
        const Element = std.meta.Elem(@FieldType(ir.FunctionTable, name));
        const shared = comptime @typeInfo(Element) == .pointer and @typeInfo(Element).pointer.size == .one;

        if (!shared and !columns.same(@field(left, name)[0..count], @field(right, name)[0..count])) return false;
    }

    return true;
}

fn writeSeed(state: *const State, target: *history.Checkpoint) void {
    target.* = .{
        .types = columns.measure(&state.types.items),
        .origins = columns.measure(&state.types.origins.items),
        .functions = state.functions.count(),
        .native_modules = state.native_modules.count(),
        .initializers = state.initializers.items.len,
        .libraries = state.libraries.count(),
    };
}

fn alignmentMatchesSeed(state: *const State, previous: *const history.Retained, start: *const history.Checkpoint, earlier: *const history.Checkpoint, current: *const history.Checkpoint) bool {
    return earlier.functions == current.functions and earlier.native_modules == current.native_modules and
        earlier.initializers == current.initializers and earlier.libraries == current.libraries and

        columns.equal(previous.types, start.types, earlier.types, state.types.items.view(), start.types, current.types) and
        columns.equal(previous.origins, start.origins, earlier.origins, state.types.origins.items.view(), start.origins, current.origins);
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
                    .words = std.mem.bytesAsSlice(u64, std.mem.sliceAsBytes(previous.digests.words)),
                    .present = previous.digests.present,
                },
                .current = .{
                    .words = std.mem.bytesAsSlice(u64, std.mem.sliceAsBytes(digests.words)),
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
