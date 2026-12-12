const std = @import("std");
const zx = @import("zx");
const Memo = @import("memo.zig");
const Self = @This();
/// The results every body met in one analysis of a program, visit by visit, with the states it met them in. An
/// analysis is deterministic, so a later analysis of the same program shape takes the same path as long as its changed
/// bodies meet the results recorded for them: the unchanged bodies are then handed their recorded results without
/// computing memo keys, and when the changed bodies agree in every recorded state the whole path is known up front.
pub const Digest = [32]u8;
pub const Kind = Memo.Kind;

arena: std.heap.ArenaAllocator,
/// The program shape and exported functions the analysis ran for.
key: Digest,
identities: []Digest,
callees: struct { starts: []const u64, edges: []const u32 },
settled: Visits(Memo.Settled),
demanded: Visits(Memo.Demanded),
planned: Visits(Memo.Planned),
pub fn deinit(self: *Self) void {
    const backing = self.arena.child_allocator;

    inline for (.{ &self.settled.entries, &self.demanded.entries, &self.planned.entries }) |entries| entries.deinit(backing);
    self.arena.deinit();

    self.* = undefined;
}

/// Each body's visits are indexed by `order[starts[index]..starts[index + 1]]`.
fn Visits(comptime Result: type) type {
    return struct {
        starts: []const u32,
        order: []const u32,
        entries: std.ArrayList(Recording.Log(Result).Entry),
    };
}

/// One analysis following the trace an earlier one left, and recording its own.
pub const Replay = struct {
    allocator: std.mem.Allocator,
    recording: ?std.heap.ArenaAllocator = null,
    /// No longer followed once a changed body met a different result than recorded.
    trace: ?*const Self = null,
    changed: []const bool = &.{},
    positions: [3][]u32 = @splat(&.{}),
    settled: Recording.Log(Memo.Settled) = .{},
    demanded: Recording.Log(Memo.Demanded) = .{},
    planned: Recording.Log(Memo.Planned) = .{},
    key: Digest = undefined,
    identities: []const Digest = &.{},
    callees: []const []const u32 = &.{},
    /// Follows `previous` when it ran for the same program shape with every body calling the same functions, so the
    /// worklist meets the bodies in the same order as long as their results agree.
    pub fn init(allocator: std.mem.Allocator, backing: std.mem.Allocator, previous: ?*const Self, key: Digest, identities: []const Digest, callees: []const []const u32) @import("root.zig").Error!Replay {
        const creating = @import("generated_genz_exports").uniqueness_replay_create;
        const CreateInput = zx.facade.DerefOne(@typeInfo(@TypeOf(creating)).@"fn".param_types[1].?);
        const Prev = zx.facade.DerefOptionalField(CreateInput, "previous");
        const PrevCallees = zx.facade.DerefField(Prev, "callees");
        const prev_callees: PrevCallees = if (previous) |trace| .{ .starts = trace.callees.starts, .edges = trace.callees.edges } else undefined;

        const prev_val: Prev = if (previous) |trace| .{
            .key = &trace.key,
            .identities = std.mem.sliceAsBytes(trace.identities),
            .callees = zx.facade.ref(@FieldType(Prev, "callees"), &prev_callees),
        } else undefined;

        const state = zx.columns.invoke(creating, allocator, &CreateInput{
            .previous = if (previous != null) zx.facade.ref(@FieldType(CreateInput, "previous"), &prev_val) else null,
            .key = &key,
            .identities = std.mem.sliceAsBytes(identities),
            .callees = callees,
        }) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory => return error.OutOfMemory,
            error.IntegerOverflow, error.Overflow, error.TableFull => return error.InternalOverflow,
            else => unreachable,
        };

        return .{ .allocator = allocator, .recording = .init(backing), .trace = if (state.following) previous else null, .changed = state.changed, .key = key, .identities = identities, .callees = callees };
    }
    pub fn selection(self: *const Replay, comptime View: type, comptime kind: Kind, body: usize, visits: Visits(Memo.Result(kind)), verify: bool) View {
        return .{
            .positions = self.positions[@backingInt(kind)],
            .index = body,
            .starts = visits.starts,
            .order = visits.order,
            .changed = self.changed[body],
            .verify = verify,
        };
    }
    pub fn advance(self: *Replay, comptime kind: Kind, body: usize, starts: []const u32, next: ?u32) std.mem.Allocator.Error!void {
        const position = next orelse return;
        const cursors = &self.positions[@backingInt(kind)];

        if (cursors.len == 0) cursors.* = try self.allocator.dupe(u32, starts[0 .. starts.len - 1]);

        cursors.*[body] = position;
    }
    pub fn deinit(self: *Replay) void {
        if (self.recording) |*arena| {
            const backing = arena.child_allocator;

            inline for (.{ &self.settled.entries, &self.demanded.entries, &self.planned.entries }) |entries| entries.deinit(backing);
            arena.deinit();
        }
    }
    /// Records the state consumed by this visit, along with its result.
    pub fn met(self: *Replay, comptime kind: Kind, index: usize, value: Memo.Result(kind), state: []const u8) @import("root.zig").Error!void {
        const recording = &self.recording.?;
        const history = if (self.trace) |previous| @field(previous, @tagName(kind)) else null;
        var following = self.trace != null;
        var next: ?u32 = null;

        if (history) |visits| {
            var comparison: Recording.CompareRows(kind) = undefined;
            const has_before = self.changed[index];
            const before_val = if (has_before) comparison.bind(visits.entries.items, &value) else undefined;
            const sel_val = self.selection(Recording.Selection, kind, index, visits, true);

            const comp_val: Recording.Comparison = .{
                .settled = if (kind == .settled and has_before) zx.facade.ref(@FieldType(Recording.Comparison, "settled"), &before_val) else null,
                .demanded = if (kind == .demanded and has_before) zx.facade.ref(@FieldType(Recording.Comparison, "demanded"), &before_val) else null,
                .planned = if (kind == .planned and has_before) zx.facade.ref(@FieldType(Recording.Comparison, "planned"), &before_val) else null,
            };

            const input: Recording.Input = .{
                .selection = zx.facade.ref(@FieldType(Recording.Input, "selection"), &sel_val),
                .comparison = zx.facade.ref(@FieldType(Recording.Input, "comparison"), &comp_val),
            };

            const result = zx.columns.invoke(Recording.writing, self.allocator, &input) catch |err| switch (@as(anyerror, err)) {
                error.OutOfMemory => return error.OutOfMemory,
                error.IntegerOverflow, error.Overflow, error.TableFull => return error.InternalOverflow,
                else => unreachable,
            };

            next = result.next;
            following = result.following;
        }

        const log = &@field(self, @tagName(kind));

        try log.owners.ensureUnusedCapacity(self.allocator, 1);
        try log.entries.ensureUnusedCapacity(recording.child_allocator, 1);

        const owner = recording.allocator();
        const retained = try owner.dupe(u8, state);

        errdefer owner.free(retained);

        if (history) |visits| try self.advance(kind, index, visits.starts, next);

        log.owners.appendAssumeCapacity(@intCast(index));
        log.entries.appendAssumeCapacity(.{ .value = value, .state = retained });

        if (!following) self.trace = null;
    }
    /// The trace of this analysis, for the next one.
    pub fn finish(self: *Replay) @import("root.zig").Error!Self {
        const arena = &self.recording.?;
        const allocator = arena.allocator();
        var result: Self = undefined;

        try Publication.capture(allocator, self, &result);

        result.key = self.key;
        result.arena = arena.*;
        self.recording = null;

        return result;
    }
};

pub const OrderedRows = struct {
    const memory = @import("zx").memory;
    const Table = enum { settled, demanded, planned, flowed };

    pub fn Writer(comptime name: []const u8, comptime Request: type) type {
        const Input = zx.facade.DerefField(Request, name);
        const Values = zx.facade.DerefField(Input, "values");
        const Rows = zx.facade.DerefField(Input, "rows");

        return struct {
            used: memory.ReadColumn,
            rows: Rows,
            values: Values,
            columns: Binding(name),
            pub fn bind(self: *@This(), table: anytype) Input {
                self.used = memory.borrowReadColumn(bool, "used", table.values.items);
                self.rows = .{ .keys = std.mem.sliceAsBytes(table.keys.items), .used = zx.columns.pointer(@FieldType(Rows, "used"), @as(*const memory.ReadColumn, &self.used)) };
                self.values = self.columns.bind(Values, &.{}, table.values.items);

                return .{
                    .rows = zx.facade.ref(@FieldType(Input, "rows"), &self.rows),
                    .values = zx.facade.ref(@FieldType(Input, "values"), &self.values),
                };
            }
        };
    }
    pub fn Binding(comptime name: []const u8) type {
        const kind = @field(Table, name);

        const paths = switch (kind) {
            .settled => .{
                .callees = &[_][]const u8{ "passed", "callees" },
                .levels = &[_][]const u8{ "passed", "guarantees" },
                .output = &[_][]const u8{"output"},
            },
            .demanded => .{
                .output = &[_][]const u8{ "marks", "output" },
                .functions = &[_][]const u8{ "marks", "functions" },
                .slots = &[_][]const u8{ "marks", "slots" },
                .wants = &[_][]const u8{ "marks", "wants" },
                .normalized_keys = &[_][]const u8{ "normalized", "keys" },
                .normalized_wants = &[_][]const u8{ "normalized", "wants" },
                .renewed_keys = &[_][]const u8{ "renewed", "keys" },
                .renewed_wants = &[_][]const u8{ "renewed", "wants" },
                .grew = &[_][]const u8{"grew"},
            },
            .planned => .{
                .flags = &[_][]const u8{"flags"},
                .keys = &[_][]const u8{ "renewals", "keys" },
                .paths = &[_][]const u8{ "renewals", "paths" },
                .transfers = &[_][]const u8{"transfers"},
                .slot_first = &[_][]const u8{"slot_first"},
            },
            .flowed => .{
                .held = &[_][]const u8{"held"},
                .text_held = &[_][]const u8{"text_held"},
                .written = &[_][]const u8{"written"},
                .read = &[_][]const u8{"read"},
                .out_held = &[_][]const u8{"out_held"},
            },
        };

        const fields = @typeInfo(@TypeOf(paths)).@"struct".field_names;

        return struct {
            descriptors: @Struct(.auto, null, fields, &columnTypes(), &@splat(.{})),
            pub fn bind(self: *@This(), comptime View: type, comptime prefix: []const []const u8, rows: anytype) View {
                var view: View = undefined;

                inline for (fields) |field| {
                    const path = comptime prefix ++ @field(paths, field).*;
                    const column = &@field(self.descriptors, field);

                    column.* = if (@TypeOf(column.*) == memory.ListColumn)
                        memory.borrowSliceColumn(path, rows)
                    else
                        memory.borrowNestedColumn(memory.columnFieldLayout(std.meta.Elem(@TypeOf(rows)), path).type, path, rows);

                    @field(view, field) = zx.columns.pointer(@FieldType(View, field), @as(*const @TypeOf(column.*), column));
                }

                return view;
            }

            fn columnTypes() [fields.len]type {
                var columns: [fields.len]type = undefined;

                for (fields, &columns) |field, *column| {
                    const is_read_col = std.mem.eql(u8, field, "grew") or
                        (kind == .planned and !std.mem.eql(u8, field, "flags")) or
                        (kind == .flowed and std.mem.eql(u8, field, "out_held"));

                    column.* = if (is_read_col)
                        memory.ReadColumn
                    else
                        memory.ListColumn;
                }

                return columns;
            }
        };
    }
};

const Publication = struct {
    const build = @import("generated_genz_exports").uniqueness_trace_publication;
    const Input = zx.facade.DerefOne(@typeInfo(@TypeOf(build)).@"fn".param_types[1].?);
    const Identities = zx.facade.DerefField(Input, "identities");
    const Graph = zx.facade.DerefField(Input, "graph");

    pub fn capture(allocator: std.mem.Allocator, replay: *const Self.Replay, trace: *Self) @import("root.zig").Error!void {
        const kinds = @typeInfo(Self.Kind).@"enum".field_names;

        const ids_val: Identities = .{
            .source = std.mem.sliceAsBytes(replay.identities),
            .count = replay.identities.len,
            .width = @sizeOf(Self.Digest),
        };

        const graph_val: Graph = .{ .callees = replay.callees };

        const input: Input = .{
            .identities = zx.facade.ref(@FieldType(Input, "identities"), &ids_val),
            .graph = zx.facade.ref(@FieldType(Input, "graph"), &graph_val),
            .settled = replay.settled.owners.items,
            .demanded = replay.demanded.owners.items,
            .planned = replay.planned.owners.items,
        };

        const built = zx.columns.invoke(build, allocator, &input) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory => return error.OutOfMemory,
            error.IntegerOverflow, error.Overflow, error.TableFull => return error.InternalOverflow,
            else => unreachable,
        };

        trace.identities = std.mem.bytesAsSlice(Self.Digest, @constCast(built.identities));
        trace.callees = .{ .starts = built.graph.starts, .edges = built.graph.edges };

        inline for (kinds) |kind| {
            const log = &@field(replay, kind);
            const group = @field(built, kind);

            @field(trace, kind) = .{ .starts = group.starts, .order = group.order, .entries = log.entries };
        }
    }
};

const Recording = struct {
    const writing = @import("generated_genz_exports").uniqueness_trace_append;
    const Input = zx.facade.DerefOne(@typeInfo(@TypeOf(writing)).@"fn".param_types[1].?);
    const views = OrderedRows;
    const Comparison = zx.facade.DerefField(Input, "comparison");
    const Selection = zx.facade.DerefOptionalField(Input, "selection");

    pub fn Log(comptime Value: type) type {
        return struct {
            owners: std.ArrayList(u32) = .empty,
            entries: std.ArrayList(Entry) = .empty,
            pub const Entry = struct { value: Value, state: []const u8 };
        };
    }

    fn CompareRows(comptime kind: Memo.Kind) type {
        const Pair = zx.facade.DerefOptionalField(Comparison, @tagName(kind));
        const View = zx.facade.DerefField(Pair, "left");

        return struct {
            left: views.Binding(@tagName(kind)),
            right: views.Binding(@tagName(kind)),
            pair: [2]View,
            fn bind(self: *@This(), previous: anytype, current: *const Memo.Result(kind)) Pair {
                const singleton: []const Memo.Result(kind) = @as(*const [1]Memo.Result(kind), @ptrCast(current));
                self.pair = .{ self.left.bind(View, &.{"value"}, previous), self.right.bind(View, &.{}, singleton) };

                return .{
                    .left = zx.facade.ref(@FieldType(Pair, "left"), &self.pair[0]),
                    .right = zx.facade.ref(@FieldType(Pair, "right"), &self.pair[1]),
                };
            }
        };
    }
};
