const std = @import("std");
const Memo = @import("memo.zig");
const generated = @import("genz_options").generated_analysis;
const Self = @This();
const Seed = @import("replay/seed.zig");
const Control = if (generated) ReplayControl else Seed;
const VisitLog = if (generated) Recording.Log else Seed.Log;
/// The results every body met in one analysis of a program, visit by visit, with the states it met them in. An
/// analysis is deterministic, so a later analysis of the same program shape takes the same path as long as its changed
/// bodies meet the results recorded for them: the unchanged bodies are then handed their recorded results without
/// computing memo keys, and when the changed bodies agree in every recorded state the whole path is known up front.
pub const Digest = [32]u8;
pub const Kind = Memo.Kind;
pub const Selection = struct { following: bool, cursor: ?u32 = null };

arena: std.heap.ArenaAllocator,
/// The program shape and exported functions the analysis ran for.
key: Digest,
identities: []Digest,
callees: if (generated) struct { starts: []const u64, edges: []const u32 } else []const []const u32,
settled: Visits(Memo.Settled),
demanded: Visits(Memo.Demanded),
planned: Visits(Memo.Planned),
pub fn deinit(self: *Self) void {
    self.arena.deinit();

    self.* = undefined;
}

/// Each body's results and the states it met them in, in visit order: those of body `index` are at
/// `starts[index]..starts[index + 1]`.
fn Visits(comptime Result: type) type {
    return struct {
        starts: []u32,
        entries: []VisitLog(Result).Entry,
    };
}

/// One analysis following the trace an earlier one left, and recording its own.
pub const Replay = struct {
    allocator: std.mem.Allocator,
    recording: ?std.heap.ArenaAllocator = null,
    /// No longer followed once a changed body met a different result than recorded.
    trace: ?*const Self = null,
    changed: []const bool = &.{},
    control: Control = undefined,
    settled: VisitLog(Memo.Settled) = .{},
    demanded: VisitLog(Memo.Demanded) = .{},
    planned: VisitLog(Memo.Planned) = .{},
    /// The state of the visit `recall` answered, which `met` records instead of the memo's.
    recalled: ?[]const u8 = null,
    key: Digest = undefined,
    identities: []const Digest = &.{},
    callees: []const []const u32 = &.{},
    /// Follows `previous` when it ran for the same program shape with every body calling the same functions, so the
    /// worklist meets the bodies in the same order as long as their results agree.
    pub fn init(allocator: std.mem.Allocator, backing: std.mem.Allocator, previous: ?*const Self, key: Digest, identities: []const Digest, callees: []const []const u32) std.mem.Allocator.Error!Replay {
        const control = try Control.init(allocator, previous, key, identities, callees);

        return .{ .allocator = allocator, .recording = .init(backing), .trace = if (control.active) previous else null, .changed = control.changes, .control = control, .key = key, .identities = identities, .callees = callees };
    }

    pub fn deinit(self: *Replay) void {
        if (self.recording) |*arena| arena.deinit();
    }
    /// The result body `index` met at this visit last time, while it is unchanged and the trace is followed.
    pub fn recall(self: *Replay, comptime kind: Kind, index: usize) std.mem.Allocator.Error!?Memo.Result(kind) {
        const trace = self.trace orelse return null;
        const visits = @field(trace, @tagName(kind));
        const cursor = (try self.select(kind, index, visits.starts, false)) orelse return null;
        const visit = visits.entries[cursor];
        self.recalled = visit.state;

        return visit.value;
    }
    /// Records the result body `index` met, in the state `recall` or the last lookup in `memo` encoded; a changed
    /// body that met another result than recorded ends the replay.
    pub fn met(self: *Replay, comptime kind: Kind, index: usize, value: Memo.Result(kind), memo: *const Memo) std.mem.Allocator.Error!void {
        const recording = if (self.recording) |*arena| arena.allocator() else return;
        const source = self.recalled orelse memo.lastState();
        const trace = self.trace;
        const history = if (trace) |previous| @field(previous, @tagName(kind)) else null;
        const log = &@field(self, @tagName(kind));

        if (generated) {
            const used = log.used;

            const old = if (history) |visits| &VisitLog(Memo.Result(kind)).History{
                .selection = self.control.visit(Recording.RecordedVisit, kind, index, visits.starts, true),
                .entries = visits.entries,
            } else null;

            defer if (log.used != used) {
                self.recalled = null;
            };

            if (!try log.append(kind, self.allocator, recording, @intCast(index), value, source, old)) self.trace = null;

            return;
        }

        const state = try recording.dupe(u8, source);

        try log.append(self.allocator, @intCast(index), value, state);

        const cursor = if (history) |visits| try self.select(kind, index, visits.starts, true) else null;

        self.recalled = null;

        if (cursor) |position| {
            if (!try agree(kind, self.allocator, history.?.entries[position].value, value)) self.trace = null;
        }
    }
    fn select(self: *Replay, comptime kind: Kind, index: usize, starts: []const u32, verify: bool) std.mem.Allocator.Error!?u32 {
        const selected = try self.control.select(self.allocator, kind, index, starts, verify);

        if (!selected.following) self.trace = null;

        return selected.cursor;
    }
    /// The trace of this analysis, for the next one.
    pub fn finish(self: *Replay) std.mem.Allocator.Error!Self {
        const arena = &self.recording.?;
        const allocator = arena.allocator();
        var result: Self = undefined;

        if (generated) {
            try Publication.capture(allocator, self, &result);
        } else {
            try Seed.capture(allocator, self, &result);
        }

        result.key = self.key;
        result.arena = arena.*;
        self.recording = null;

        return result;
    }
};

/// Whether two results of `kind` have the same effect: growth copies are sets, whatever order they were listed in.
pub fn agree(comptime kind: Kind, allocator: std.mem.Allocator, left: Memo.Result(kind), right: Memo.Result(kind)) std.mem.Allocator.Error!bool {
    if (kind != .demanded) return same(left, right);
    if (left.grew != right.grew or !same(left.marks, right.marks)) return false;

    return try sameSet(Memo.Normalized, "id", allocator, left.normalized, right.normalized) and try sameSet(Memo.Renewed, "key", allocator, left.renewed, right.renewed);
}

fn sameSet(comptime Item: type, comptime key: []const u8, allocator: std.mem.Allocator, left: []const Item, right: []const Item) std.mem.Allocator.Error!bool {
    if (left.len != right.len) return false;
    if (same(left, right)) return true;

    const sorted = [2][]Item{ try allocator.dupe(Item, left), try allocator.dupe(Item, right) };

    defer for (sorted) |items| allocator.free(items);

    for (sorted) |items| std.mem.sortUnstable(Item, items, {}, struct {
        fn less(_: void, a: Item, b: Item) bool {
            return order(@field(a, key)) < order(@field(b, key));
        }

        fn order(value: anytype) u64 {
            return if (@TypeOf(value) == u64) value else @backingInt(value);
        }
    }.less);

    return same(@as([]const Item, sorted[0]), sorted[1]);
}

/// Whether two results hold the same contents; whether a memo record was used is not part of a result.
fn same(left: anytype, right: @TypeOf(left)) bool {
    const T = @TypeOf(left);

    switch (@typeInfo(T)) {
        .@"struct" => |info| {
            if (info.layout == .@"packed") return @as(info.backing_integer.?, @bitCast(left)) == @as(info.backing_integer.?, @bitCast(right));

            inline for (info.field_names) |field| {
                if (comptime std.mem.eql(u8, field, "used")) continue;
                if (!same(@field(left, field), @field(right, field))) return false;
            }

            return true;
        },
        .pointer => {
            if (left.len != right.len) return false;
            for (left, right) |item, other| if (!same(item, other)) return false;

            return true;
        },
        else => return left == right,
    }
}

pub const OrderedRows = struct {
    const memory = @import("zx").memory;
    const Level = @import("summaries.zig").Level;
    const Normalized = @import("row_output.zig").Growth.Normalized;

    pub const Settled = struct {
        callees: memory.ListColumn,
        levels: memory.ListColumn,
        output: memory.ListColumn,
        pub fn init(comptime prefix: []const []const u8, rows: anytype) Settled {
            const passed = prefix ++ [_][]const u8{"passed"};

            return .{
                .callees = memory.borrowListPath(u32, passed, &.{"callee"}, rows),
                .levels = memory.borrowListPath([]const Level, passed, &.{"levels"}, rows),
                .output = memory.borrowSliceColumn(prefix ++ [_][]const u8{"output"}, rows),
            };
        }

        pub fn view(self: *const Settled, comptime View: type) View {
            return .{ .callees = @ptrCast(&self.callees), .levels = @ptrCast(&self.levels), .output = @ptrCast(&self.output) };
        }
    };
    pub const Demanded = struct {
        marks: Marks,
        normalized: Growth,
        renewed: Growth,
        grew: memory.ReadColumn,
        pub fn init(comptime prefix: []const []const u8, rows: anytype) Demanded {
            const marks = prefix ++ [_][]const u8{"marks"};

            return .{
                .marks = .{
                    .output = memory.borrowListPath(bool, marks, &.{"output"}, rows),
                    .functions = memory.borrowListPath(u32, marks, &.{"function"}, rows),
                    .slots = memory.borrowListPath(u32, marks, &.{"slot"}, rows),
                    .wants = memory.borrowListPath(Level, marks, &.{"want"}, rows),
                },
                .normalized = Growth.init(@FieldType(Normalized, "id"), "id", prefix ++ [_][]const u8{"normalized"}, rows),
                .renewed = Growth.init(u64, "key", prefix ++ [_][]const u8{"renewed"}, rows),
                .grew = memory.borrowNestedColumn(bool, prefix ++ [_][]const u8{"grew"}, rows),
            };
        }
        pub fn Binding(comptime View: type) type {
            return struct {
                marks: std.meta.Child(@FieldType(View, "marks")),
                normalized: std.meta.Child(@FieldType(View, "normalized")),
                renewed: std.meta.Child(@FieldType(View, "renewed")),
                pub fn init(self: *@This(), source: *const Demanded) View {
                    self.marks = .{
                        .output = @ptrCast(&source.marks.output),
                        .functions = @ptrCast(&source.marks.functions),
                        .slots = @ptrCast(&source.marks.slots),
                        .wants = @ptrCast(&source.marks.wants),
                    };

                    self.normalized = source.normalized.view(@FieldType(@This(), "normalized"), false);
                    self.renewed = source.renewed.view(@FieldType(@This(), "renewed"), true);

                    return .{
                        .marks = &self.marks,
                        .normalized = &self.normalized,
                        .renewed = &self.renewed,
                        .grew = @ptrCast(&source.grew),
                    };
                }
            };
        }
    };
    pub const Planned = struct {
        flags: memory.ListColumn,
        keys: memory.ReadColumn,
        paths: memory.ReadColumn,
        transfers: memory.ReadColumn,
        slot_first: memory.ReadColumn,
        pub fn init(comptime prefix: []const []const u8, rows: anytype) Planned {
            const renewals = prefix ++ [_][]const u8{"renewals"};

            return .{
                .flags = memory.borrowSliceColumn(prefix ++ [_][]const u8{"flags"}, rows),
                .keys = memory.borrowNestedColumn([]const u64, renewals ++ [_][]const u8{"keys"}, rows),
                .paths = memory.borrowNestedColumn([]const []const u32, renewals ++ [_][]const u8{"paths"}, rows),
                .transfers = memory.borrowNestedColumn([]const u64, prefix ++ [_][]const u8{"transfers"}, rows),
                .slot_first = memory.borrowNestedColumn([]const u32, prefix ++ [_][]const u8{"slot_first"}, rows),
            };
        }

        pub fn view(self: *const Planned, comptime View: type) View {
            return .{
                .flags = @ptrCast(&self.flags),
                .keys = @ptrCast(&self.keys),
                .paths = @ptrCast(&self.paths),
                .transfers = @ptrCast(&self.transfers),
                .slot_first = @ptrCast(&self.slot_first),
            };
        }
    };
    const Marks = struct {
        output: memory.ListColumn,
        functions: memory.ListColumn,
        slots: memory.ListColumn,
        wants: memory.ListColumn,
    };
    const Growth = struct {
        keys: memory.ListColumn,
        wants: memory.ListColumn,
        fn init(comptime Key: type, comptime member: []const u8, comptime path: []const []const u8, rows: anytype) Growth {
            return .{
                .keys = memory.borrowListPath(Key, path, &.{member}, rows),
                .wants = memory.borrowListPath(Level, path, &.{"want"}, rows),
            };
        }
        fn view(self: *const Growth, comptime View: type, wide: bool) View {
            return .{ .keys = @ptrCast(&self.keys), .wants = @ptrCast(&self.wants), .wide = wide };
        }
    };
};

const Publication = struct {
    const zx = @import("zx");
    const build = @import("generated_uniqueness_trace_publication");
    const Input = std.meta.Child(build.Input);
    const Group = std.meta.Child(@FieldType(Input, "settled"));

    pub fn capture(allocator: std.mem.Allocator, replay: *const Self.Replay, trace: *Self) std.mem.Allocator.Error!void {
        const kinds = @typeInfo(Self.Kind).@"enum".field_names;
        const count = kinds.len;
        var groups: [count]Group = undefined;

        inline for (kinds, 0..) |kind, index| {
            groups[index] = .{
                .count = replay.identities.len,
                .owners = @field(replay, kind).ownersSlice(),
            };
        }

        const input: Input = .{
            .identities = &.{
                .source = std.mem.sliceAsBytes(replay.identities),
                .count = replay.identities.len,
                .width = @sizeOf(Self.Digest),
            },
            .graph = &.{ .callees = replay.callees },
            .settled = &groups[0],
            .demanded = &groups[1],
            .planned = &groups[2],
        };

        const built = zx.columns.invoke(build.executeValue, allocator, &input) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
            else => unreachable,
        };

        trace.identities = std.mem.bytesAsSlice(Self.Digest, try allocator.dupe(u8, built.identities));
        trace.callees = .{ .starts = built.graph.starts, .edges = built.graph.edges };

        inline for (kinds) |kind| {
            const log = &@field(replay, kind);
            const Row = @TypeOf(log.*).Entry;
            const src_entries = log.entriesSlice();
            const group = @field(built, kind);
            const entries = try allocator.alloc(Row, group.order.len);

            for (group.order, 0..) |src_idx, dst_idx| entries[dst_idx] = src_entries[src_idx];

            @field(trace, kind) = .{ .starts = try allocator.dupe(u32, group.starts), .entries = entries };
        }
    }
};

const Recording = struct {
    const zx = @import("zx");
    const writing = @import("generated_uniqueness_trace_append");
    const Input = std.meta.Child(writing.Input);
    const target = @import("row_output.zig").Target;
    const views = OrderedRows;
    const Comparison = target(Input, "comparison");
    const RecordedVisit = ReplayControl.Visit;

    pub fn Log(comptime Value: type) type {
        return struct {
            owners: std.ArrayList(u32) = .empty,
            entries: std.ArrayList(Entry) = .empty,
            used: usize = 0,
            pub const Entry = struct { value: Value, state: []const u8 };
            pub const History = struct { selection: RecordedVisit, entries: []const Entry };

            pub fn ownersSlice(self: *const @This()) []const u32 {
                return self.owners.items;
            }
            pub fn entriesSlice(self: *const @This()) []const Entry {
                return self.entries.items;
            }
            pub fn append(self: *@This(), comptime kind: Memo.Kind, allocator: std.mem.Allocator, recording: std.mem.Allocator, owner: u32, value: Value, state: []const u8, history: ?*const History) std.mem.Allocator.Error!bool {
                const active = if (history) |previous| previous.selection.changed else false;
                var comparison: CompareRows(kind) = undefined;
                const before = if (active) &comparison.bind(history.?.entries, &value) else null;
                const Visit = target(Input, "selection");
                const selection = if (history) |previous| previous.selection.input(Visit) else undefined;

                const input: Input = .{
                    .selection = if (history != null) &selection else null,
                    .comparison = &.{
                        .settled = if (kind == .settled) before else null,
                        .demanded = if (kind == .demanded) before else null,
                        .planned = if (kind == .planned) before else null,
                    },
                };

                const result = writing.executeIn(allocator, &input) catch |err| switch (@as(anyerror, err)) {
                    error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
                    else => unreachable,
                };

                try self.owners.ensureUnusedCapacity(allocator, 1);
                try self.entries.ensureUnusedCapacity(allocator, 1);

                const retained = try recording.dupe(u8, state);

                errdefer recording.free(retained);

                if (history) |previous| try previous.selection.advance(allocator, result.next);

                self.owners.appendAssumeCapacity(owner);
                self.entries.appendAssumeCapacity(.{ .value = value, .state = retained });

                self.used = self.entries.items.len;

                return result.following;
            }
        };
    }
    fn CompareRows(comptime kind: Memo.Kind) type {
        const Columns = switch (kind) {
            .settled => views.Settled,
            .demanded => views.Demanded,
            .planned => views.Planned,
        };

        const Pair = target(Comparison, @tagName(kind));
        const View = target(Pair, "left");
        const Binding = if (kind == .demanded) Columns.Binding(View) else void;

        return struct {
            columns: [2]Columns,
            binding: [2]Binding,
            descriptors: [2]View,
            fn bind(self: *@This(), previous: anytype, current: *const Memo.Result(kind)) Pair {
                const singleton: []const Memo.Result(kind) = @as(*const [1]Memo.Result(kind), @ptrCast(current));

                self.columns = .{ Columns.init(&.{"value"}, previous), Columns.init(&.{}, singleton) };

                for (&self.descriptors, &self.binding, &self.columns) |*descriptor, *state, *source| {
                    descriptor.* = if (kind == .demanded) state.init(source) else source.view(View);
                }

                return .{ .left = &self.descriptors[0], .right = &self.descriptors[1] };
            }
        };
    }
};

pub const ReplayControl = struct {
    const creating = @import("generated_uniqueness_replay_create");
    const columns = @import("zx").columns;
    const Creation = std.meta.Child(creating.Input);
    const PreviousParameter = @typeInfo(@FieldType(Creation, "previous")).optional.child;
    const indirect_previous = @typeInfo(PreviousParameter) == .pointer;
    const Previous = if (indirect_previous) std.meta.Child(PreviousParameter) else PreviousParameter;

    active: bool,
    changes: []const bool,
    cursors: [3][]u32 = @splat(&.{}),
    pub fn init(allocator: std.mem.Allocator, previous: anytype, key: [32]u8, identities: []const [32]u8, callees: []const []const u32) std.mem.Allocator.Error!ReplayControl {
        var descriptor: Previous = undefined;
        var calls: std.meta.Child(@FieldType(Previous, "callees")) = undefined;

        if (previous) |value| {
            calls = .{ .starts = value.callees.starts, .edges = value.callees.edges };

            descriptor = .{
                .key = &value.key,
                .identities = std.mem.sliceAsBytes(value.identities),
                .callees = &calls,
            };
        }

        const input: Creation = .{
            .previous = if (previous != null) (if (indirect_previous) &descriptor else descriptor) else null,
            .key = &key,
            .identities = std.mem.sliceAsBytes(identities),
            .callees = callees,
        };

        const state = columns.invoke(creating.executeValue, allocator, &input) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory => return error.OutOfMemory,
            else => unreachable,
        };

        return .{ .active = state.following, .changes = state.changed };
    }
    pub fn visit(self: *ReplayControl, comptime View: type, comptime kind: anytype, index: usize, starts: []const u32, verify: bool) View {
        return .{
            .positions = &self.cursors[@backingInt(kind)],
            .index = index,
            .starts = starts,
            .changed = self.changes[index],
            .verify = verify,
        };
    }
    pub const Visit = struct {
        positions: *[]u32,
        index: usize,
        starts: []const u32,
        changed: bool,
        verify: bool,
        pub fn input(self: Visit, comptime View: type) View {
            return .{
                .positions = self.positions.*,
                .index = self.index,
                .starts = self.starts,
                .changed = self.changed,
                .verify = self.verify,
            };
        }
        pub fn advance(self: Visit, allocator: std.mem.Allocator, next: ?u32) std.mem.Allocator.Error!void {
            const position = next orelse return;

            if (self.positions.*.len == 0) {
                self.positions.* = try allocator.dupe(u32, self.starts[0 .. self.starts.len - 1]);
            }

            self.positions.*[self.index] = position;
        }
    };
};
