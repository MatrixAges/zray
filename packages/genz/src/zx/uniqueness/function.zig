const std = @import("std");
const ir = @import("zx").ir;
const Level = @import("summaries.zig").Level;
const Growth = @import("row_output.zig").Growth;
const Order = @import("order/seed.zig");
const Sites = @import("sites/seed.zig");
const Slots = @import("slots.zig");
const Summaries = @import("summaries.zig");
const Self = @This();
const generated_analysis = @import("genz_options").generated_analysis;

pub const Passes = if (generated_analysis) @import("program/bodies.zig").Prepared.Facts else struct {
    order: Order,
    sites: Sites,
    operations: []const ir.ExprId,
    rows: []const ir.ExpressionRow,
};

pub const PassesRef = if (generated_analysis) *const Passes else *Passes;

/// Levels of the list slots of one function body, given what its callers and callees guarantee: loop state reaches its
/// greatest fixpoint, a reference keeps `unique` only while its value is used linearly, and a read inside a task or
/// parallel branch of a value from outside it knows nothing, since another body may extend the same buffer.
pub const Unit = struct {
    symbols: *const ir.SymbolTable,
    expressions: *const ir.ExpressionTable,
    input: []const Level,
    function: ?usize,
    growth: *Growth.Store,
};

pub fn readRows(allocator: std.mem.Allocator, expressions: ir.ExpressionTable) std.mem.Allocator.Error![]const ir.ExpressionRow {
    const result = try allocator.alloc(ir.ExpressionRow, expressions.count());

    for (result, 0..) |*target, index| target.* = expressions.at(index);

    return result;
}

pub fn collectOperations(allocator: std.mem.Allocator, order: *const Order, expressions: ir.ExpressionTable) std.mem.Allocator.Error![]const ir.ExprId {
    var result: std.ArrayList(ir.ExprId) = .empty;

    for (0..expressions.count()) |index| {
        if (order.timeAt(index) == Order.none) continue;

        const id: ir.ExprId = @fromBackingInt(@intCast(index));

        switch (expressions.get(id).value) {
            .call, .list_operation, .list_update => try result.append(allocator, id),
            .transform => |value| if (value.kind == .sort) {
                try result.append(allocator, id);
            },
            else => {},
        }
    }

    return result.items;
}

allocator: std.mem.Allocator,
expressions: *const ir.ExpressionTable,
order: if (generated_analysis) void else *const Order,
sites: if (generated_analysis) void else *Sites,
facts: if (generated_analysis) *const Passes else void,
symbol_count: usize,
slots: Slots,
summaries: *Summaries,
input: []const Level,
function: ?usize,
growth: *Growth.Store,
operations: []const ir.ExprId,
rows: []const ir.ExpressionRow,
carried: std.AutoHashMapUnmanaged(ir.ExprId, []Level) = .empty,
/// The level of each expression slot once computed, indexed through the sites' slot layout.
levels: []Known,
traced: std.AutoHashMapUnmanaged(u64, void) = .empty,
changed: ?*std.ArrayList(u64) = null,
marked: ?*std.ArrayList(Mark) = null,
grew: bool = false,
/// Records contributions and demands without meeting them into the summaries, which other bodies of the same round
/// read; the round applies them once every body ran.
deferred: bool = false,
/// Every summary level the analysis read, when given: an analysis that reads the same levels again reaches the same
/// result, so the list tells whether a result still holds without analyzing the body again.
record_reads: bool,
reads: if (generated_analysis) void else std.ArrayList(Read) = if (generated_analysis) {} else .empty,
/// Set when recording a read ran out of memory. Levels recurse deeply and only that record allocates, so they return
/// plain levels and each public step reports the failure once it returns.
failed: bool = false,
pub fn initialize(allocator: std.mem.Allocator, unit: Unit, passes: PassesRef, slots: Slots, summaries: *Summaries, record_reads: bool) std.mem.Allocator.Error!Self {
    const levels: []Known = if (generated_analysis) &.{} else try allocator.alloc(Known, passes.sites.slot_first[passes.sites.slot_first.len - 1] - passes.sites.slot_first[unit.symbols.count()]);

    return .{ .allocator = allocator, .expressions = unit.expressions, .order = if (generated_analysis) {} else &passes.order, .sites = if (generated_analysis) {} else &passes.sites, .facts = if (generated_analysis) passes else {}, .symbol_count = unit.symbols.count(), .slots = slots, .summaries = summaries, .input = unit.input, .function = unit.function, .growth = unit.growth, .operations = if (generated_analysis) @ptrCast(passes.operations) else passes.operations, .rows = if (generated_analysis) &.{} else passes.rows, .levels = levels, .record_reads = record_reads };
}

fn close(self: *Self) std.mem.Allocator.Error!void {
    for (self.order.repeated.items) |id| {
        const state = self.carriedState(id) orelse continue;
        const values = try self.allocator.alloc(Level, self.slots.count(self.row(id).type_id));

        for (values, 0..) |*value, slot| value.* = .{
            .headered = true,
            .unique = self.sites.linear(Sites.symbolRoot(state.parameter), @intCast(slot)) and (state.condition == null or self.sites.observed(Sites.symbolRoot(state.condition.?), @intCast(slot))),
        };

        try self.carried.put(self.allocator, id, values);
    }

    var changed = true;

    while (changed) {
        changed = false;

        @memset(self.levels, .unknown);

        var entries = self.carried.iterator();

        while (entries.next()) |entry| {
            const state = self.carriedState(entry.key_ptr.*).?;

            for (entry.value_ptr.*, 0..) |*value, slot| {
                const next = value.meet(self.entering(entry.key_ptr.*, state.initial, @intCast(slot))).meet(self.level(state.body, @intCast(slot)));

                if (next == value.*) continue;

                value.* = next;
                changed = true;
            }
        }
    }

    try self.settled();
}

fn settled(self: Self) std.mem.Allocator.Error!void {
    if (self.failed) return error.OutOfMemory;
}

pub const Settlement = struct {
    passed: []const Contribution,
    output: []const Level,
    changed: []const u64,
    reads: []const Read,
};

pub const Demand = struct {
    marks: []const Mark,
    changed: []const u64,
    reads: []const Read,
};

/// Retained results go to owner. Worklist notifications last for this analysis.
pub fn settle(self: *Self, owner: std.mem.Allocator, count: usize) std.mem.Allocator.Error!Settlement {
    var changed: std.ArrayList(u64) = .empty;
    var passed: std.ArrayList(Contribution) = .empty;
    const values = try owner.alloc(Level, count);

    try self.close();
    try self.arguments(&changed, &passed);
    try self.output(values);

    return .{
        .changed = changed.items,
        .passed = try copyContributions(owner, passed.items),
        .output = values,
        .reads = try owner.dupe(Read, self.reads.items),
    };
}

pub fn copyContributions(owner: std.mem.Allocator, passed: []const Contribution) std.mem.Allocator.Error![]const Contribution {
    const values = try owner.alloc(Contribution, passed.len);

    for (passed, values) |item, *target| target.* = .{ .callee = item.callee, .levels = try owner.dupe(Level, item.levels) };

    return values;
}

/// The output slots every return guarantees.
fn output(self: *Self, values: []Level) std.mem.Allocator.Error!void {
    @memset(values, if (self.order.results.items.len == 0) .none else .all);

    for (self.order.results.items) |result| {
        for (values, 0..) |*value, slot| value.* = value.meet(self.level(result, @intCast(slot)));
    }

    return self.settled();
}

/// Meets what each call in this body passes into every callee input summary; lists the callees that weakened.
/// Lists every contribution in `passed`, in the order it was met, so a later analysis of the same state can replay it.
fn arguments(self: *Self, changed: *std.ArrayList(u64), passed: *std.ArrayList(Contribution)) std.mem.Allocator.Error!void {
    for (self.operations) |id| {
        const invocation = switch (self.row(id).value) {
            .call => |invocation| invocation,
            else => continue,
        };

        const callee = @backingInt(invocation.function);
        const levels = try self.allocator.alloc(Level, self.summaries.input[callee].len);

        for (levels, 0..) |*value, slot| {
            value.* = self.level(invocation.argument, @intCast(slot));

            if (!self.deferred) try meet(self.allocator, self.summaries, @intCast(callee), @intCast(slot), value.*, changed);
        }

        try passed.append(self.allocator, .{ .callee = @intCast(callee), .levels = levels });
    }

    return self.settled();
}

/// One summary level an analysis read.
pub const Read = struct { table: Table, function: u32, slot: u32, value: Level };
pub const Table = enum(u8) { input, output, inputs, outputs };

/// Whether every level `reads` lists still holds in `summaries`.
pub fn unchanged(summaries: *const Summaries, reads: []const Read) bool {
    for (reads) |entry| {
        const values = switch (entry.table) {
            .input => summaries.input[entry.function],
            .output => summaries.output[entry.function],
            .inputs => summaries.inputs[entry.function],
            .outputs => summaries.outputs[entry.function],
        };

        if (Level.load(&values[entry.slot]) != entry.value) return false;
    }

    return true;
}

/// Reads one summary level, which a background analysis reads while the worklist may store it.
fn read(self: *Self, table: Table, function: usize, values: []const Level, slot: u32) Level {
    const value = Level.load(&values[slot]);

    if (self.record_reads) self.reads.append(self.allocator, .{ .table = table, .function = @intCast(function), .slot = slot, .value = value }) catch {
        self.failed = true;
    };

    return value;
}

/// What one call passes into each input slot of its callee, met in slot order.
pub const Contribution = struct { callee: u32, levels: []const Level };

pub fn replay(allocator: std.mem.Allocator, summaries: *Summaries, contributions: []const Contribution) std.mem.Allocator.Error![]const u64 {
    if (generated_analysis) return @import("summaries.zig").Updates.contributions(allocator, summaries, contributions);

    var changed: std.ArrayList(u64) = .empty;

    for (contributions) |contribution| {
        for (contribution.levels, 0..) |value, slot| try meet(allocator, summaries, contribution.callee, @intCast(slot), value, &changed);
    }

    return changed.items;
}

fn meet(allocator: std.mem.Allocator, summaries: *Summaries, callee: u32, slot: u32, level_value: Level, changed: *std.ArrayList(u64)) std.mem.Allocator.Error!void {
    const value = &summaries.input[callee][slot];
    const met = value.meet(level_value);

    if (met == value.*) return;

    Level.store(value, met);

    try changed.append(allocator, callee);
}

/// The level a loop slot starts with: its initial value's, or a fresh growth buffer where the loop renews the slot.
fn entering(self: *Self, owner: ir.ExprId, initial: ir.ExprId, slot: u32) Level {
    const result = self.level(initial, slot);
    const want = self.growth.renewed.get(renewal(owner, slot)) orelse return result;

    if (!Level.lacks(result, want)) return result;
    if (want.unique and !want.headered) return .{ .headered = result.headered, .unique = true, .deferred = result.deferred };

    return Level.materialized(result, want, true);
}

fn renewal(owner: ir.ExprId, slot: u32) u64 {
    return (@as(u64, @backingInt(owner)) << 32) | slot;
}

/// Marks a key whose growth copy renews the value of its expression rather than the state a loop enters with.
const value_renewal: u64 = 1 << 63;
/// A list slot of a loop state, or of an expression's own value when `value` is set, that starts from a growth copy.
pub const Renewal = RenewalRows.Record;
pub const Renewals = RenewalRows.Records;

/// The slots that start from a growth copy, by member path from the loop state or the renewed value.
fn renewals(self: *Self, allocator: std.mem.Allocator) std.mem.Allocator.Error![]const Renewal {
    var result: std.ArrayList(Renewal) = .empty;
    var entries = self.growth.renewed.iterator();

    while (entries.next()) |entry| {
        if (!entry.value_ptr.unique) continue;

        const value = entry.key_ptr.* & value_renewal != 0;
        const owner: ir.ExprId = @fromBackingInt(@intCast((entry.key_ptr.* & ~value_renewal) >> 32));
        const slot: u32 = @truncate(entry.key_ptr.*);

        if (self.order.timeAt(@backingInt(owner)) == Order.none) continue;

        const start = if (value) self.raw(owner, slot) else self.level(self.carriedState(owner).?.initial, slot);

        if (!Level.lacks(start, entry.value_ptr.*)) continue;
        try result.append(allocator, .{ .owner = @backingInt(owner), .path = try self.slots.path(allocator, self.row(owner).type_id, slot), .value = value, .writable = !value and !entry.value_ptr.headered });
    }

    std.mem.sort(Renewal, result.items, {}, struct {
        fn less(_: void, left: Renewal, right: Renewal) bool {
            if (left.owner != right.owner) return left.owner < right.owner;
            if (left.value != right.value) return !left.value;

            return std.mem.order(u32, left.path, right.path) == .lt;
        }
    }.less);

    try self.settled();

    return result.items;
}

pub const Flags = packed struct(u8) { frontier: bool = false, retract: bool = false, in_place: bool = false, normalize: bool = false, renew: bool = false, grow: bool = false, lazy: bool = false, buffered: bool = false };

pub const Plan = struct {
    const storage = RenewalRows;
    flags: []const Flags,
    renewals: Renewals = storage.none,
    transfers: []const u64 = &.{},
    slot_first: []const u32 = &.{},
    pub fn get(self: Plan, id: ir.ExprId) Flags {
        const index = @backingInt(id);

        return if (index < self.flags.len) self.flags[index] else .{};
    }
    pub fn renewalCount(self: Plan) usize {
        return storage.count(self.renewals);
    }
    pub fn renewalAt(self: Plan, index: usize) Renewal {
        return storage.at(self.renewals, index);
    }

    pub fn fromColumns(record: anytype) Plan {
        return .{
            .flags = @ptrCast(record.flags),
            .renewals = .{ .keys = record.renewals.keys, .paths = record.renewals.paths },
            .transfers = record.transfers,
            .slot_first = record.slot_first,
        };
    }
    pub fn copy(self: Plan, allocator: std.mem.Allocator) std.mem.Allocator.Error!Plan {
        if (generated_analysis) return @import("row_output.zig").Retain.plan(allocator, &self);

        const owned_flags = try allocator.dupe(Flags, self.flags);

        errdefer allocator.free(owned_flags);

        const transfers = try allocator.dupe(u64, self.transfers);

        errdefer allocator.free(transfers);

        const slot_first = try allocator.dupe(u32, self.slot_first);

        errdefer allocator.free(slot_first);

        return .{ .flags = owned_flags, .renewals = try storage.copySeed(allocator, self.renewals), .transfers = transfers, .slot_first = slot_first };
    }
};

pub fn plan(self: *Self, allocator: std.mem.Allocator) std.mem.Allocator.Error!Plan {
    try self.close();

    const values = try allocator.alloc(Flags, self.expressions.count());

    errdefer allocator.free(values);

    try self.flags(values);

    const renewed = try self.renewals(allocator);

    errdefer {
        for (renewed) |entry| allocator.free(entry.path);

        allocator.free(renewed);
    }

    const transfers = try @import("function/seed_transfer.zig").build(self, allocator, values);

    errdefer allocator.free(transfers);

    return .{ .flags = values, .renewals = renewed, .transfers = transfers, .slot_first = try allocator.dupe(u32, self.sites.slot_first[self.sites.symbols.count()..]) };
}

/// How each list update lowers: appends check the frontier of a headered target, pops of a unique headered target hand
/// the frontier back, element writes of a unique target happen in place and those of a shared headered target copy into
/// a growth buffer, and a demanded plain list gets a growth copy.
fn flags(self: *Self, values: []Flags) std.mem.Allocator.Error!void {
    @memset(values, .{});

    var wanted = self.growth.normalized.iterator();

    while (wanted.next()) |entry| {
        const id = entry.key_ptr.*;
        const want = entry.value_ptr.*;

        if (self.order.timeAt(@backingInt(id)) == Order.none) continue;

        const raw_level = self.raw(id, 0);

        values[@backingInt(id)].normalize = want.unique and Level.lacks(raw_level, want);
    }

    var renewed = self.growth.renewed.iterator();

    while (renewed.next()) |entry| {
        if (entry.key_ptr.* & value_renewal == 0) continue;

        const id: ir.ExprId = @fromBackingInt(@intCast((entry.key_ptr.* & ~value_renewal) >> 32));

        if (self.order.timeAt(@backingInt(id)) == Order.none) continue;
        if (entry.value_ptr.unique and Level.lacks(self.raw(id, @truncate(entry.key_ptr.*)), entry.value_ptr.*)) values[@backingInt(id)].renew = true;
    }

    for (self.operations) |id| {
        const value = &values[@backingInt(id)];

        switch (self.row(id).value) {
            .list_operation => |operation| {
                const target = self.level(operation.target, 0);

                switch (operation.kind) {
                    .push, .concat => {
                        value.frontier = target.headered;
                        value.lazy = !target.headered and target.deferred;
                    },
                    .pop => value.retract = target.headered and target.unique,
                    .sort, .reverse => {
                        value.in_place = target.unique;
                        value.grow = !target.unique and target.headered;
                    },
                    .splice => value.retract = self.prefix(operation) and target.headered and target.unique,
                    .slice => {},
                }
            },
            .transform => |transform| if (transform.kind == .sort) {
                value.in_place = self.level(transform.target, 0).unique;
            },
            .list_update => |update| {
                const target = self.level(update.target, 0);

                value.in_place = target.unique;
                value.grow = !target.unique and target.headered;
            },
            else => {},
        }
    }

    return self.settled();
}

const State = struct { parameter: ir.SymbolId, condition: ?ir.SymbolId, initial: ir.ExprId, body: ir.ExprId };

fn carriedState(self: Self, id: ir.ExprId) ?State {
    return switch (self.row(id).value) {
        .iteration => |iteration| .{ .parameter = iteration.parameter, .condition = iteration.condition_parameter, .initial = iteration.initial, .body = iteration.body },
        .transform => |transform| if (transform.kind == .reduce) .{ .parameter = transform.parameters[0], .condition = null, .initial = transform.initial.?, .body = transform.body } else null,
        else => null,
    };
}

fn row(self: Self, id: ir.ExprId) *const ir.ExpressionRow {
    return &self.rows[@backingInt(id)];
}

const Known = enum(u8) { unknown = 0xff, _ };

fn level(self: *Self, id: ir.ExprId, slot: u32) Level {
    const root = self.sites.nodeRoot(id);
    const base = self.sites.slot_first[self.sites.symbols.count()];
    const index = self.sites.slot_first[root] + slot;

    if (index >= self.sites.slot_first[root + 1]) return self.compute(id, slot);

    const entry = &self.levels[index - base];

    if (entry.* != .unknown) return @bitCast(@as(u3, @intCast(@backingInt(entry.*))));

    const result = self.compute(id, slot);

    entry.* = @fromBackingInt(@intCast(@as(u3, @bitCast(result))));

    return result;
}

fn compute(self: *Self, id: ir.ExprId, slot: u32) Level {
    const result = self.raw(id, slot);
    const want = (if (slot == 0) self.growth.normalized.get(id) else null) orelse self.growth.renewed.get(renewal(id, slot) | value_renewal) orelse return result;

    if (!Level.lacks(result, want)) return result;

    return Level.materialized(result, want, self.copyLinear(id, slot));
}

/// Whether the new copy stays unique at this expression; symbol uses belong to the symbol.
fn copyLinear(self: *Self, id: ir.ExprId, slot: u32) bool {
    return self.row(id).value != .reference and self.sites.linear(self.sites.nodeRoot(id), slot);
}

fn raw(self: *Self, id: ir.ExprId, slot: u32) Level {
    const value = self.row(id);

    switch (value.value) {
        .field, .tuple_field => |projection| {
            const member = self.slots.member(self.row(projection.target).type_id, projection.index);

            return self.level(projection.target, member.offset + slot);
        },
        .optional_value => |child| return self.level(child, slot),
        .reference => |symbol| {
            const index = @backingInt(symbol);

            if (self.order.crossesConcurrent(self.order.loopAt(@backingInt(id)), self.order.defLoopAt(index))) return .none;

            var result = self.definition(symbol, slot);
            result.unique = result.unique and (self.empty(symbol) or self.sites.linear(Sites.symbolRoot(symbol), slot));

            return result;
        },
        else => {
            var result = self.node(id, slot);

            result.unique = result.unique and (self.emptyList(id) or self.sites.linear(self.sites.nodeRoot(id), slot));

            return result;
        },
    }
}

/// Whether a symbol is bound to an empty list literal, whose uses may share it as `emptyList` says.
fn empty(self: Self, symbol: ir.SymbolId) bool {
    return switch (self.order.definition(symbol)) {
        .value => |id| self.emptyList(id),
        else => false,
    };
}

/// Whether an expression is an empty list literal. Its uses may share the buffer: nothing is ever written in place into
/// an empty list, since appends to one allocate and it has no elements to update, pop or splice.
fn emptyList(self: Self, id: ir.ExprId) bool {
    return switch (self.row(id).value) {
        .list => |items| items.len == 0,
        else => false,
    };
}

fn definition(self: *Self, symbol: ir.SymbolId, slot: u32) Level {
    return switch (self.order.definition(symbol)) {
        .input => if (slot < self.input.len) self.read(.input, self.function.?, self.input, slot) else .none,
        .value => |id| self.level(id, slot),
        .part => |part| self.level(part.value, self.slots.member(self.row(part.value).type_id, part.index).offset + slot),
        .carried => |id| self.carried.get(id).?[slot],
        .condition => |id| if (self.row(id).value.iteration.postcondition) self.carried.get(id).?[slot] else self.carried.get(id).?[slot].meet(self.level(self.row(id).value.iteration.initial, slot)),
        .element, .unknown => .none,
    };
}

fn node(self: *Self, id: ir.ExprId, slot: u32) Level {
    const value = self.row(id);

    return switch (value.value) {
        .object => |object| for (0..object.fields.len) |item| {
            const field = object.fields.at(item);
            const member = self.slots.member(value.type_id, field.index);

            if (slot >= member.offset and slot < member.offset + self.slots.count(member.type_id)) break self.level(field.value, slot - member.offset);
        } else .none,
        .tuple => |items| for (items, 0..) |item, position| {
            const member = self.slots.member(value.type_id, @intCast(position));

            if (slot >= member.offset and slot < member.offset + self.slots.count(member.type_id)) break self.level(item, slot - member.offset);
        } else .none,
        .some => |child| self.level(child, slot),
        .list => |items| if (items.len == 0) .all else .none,
        .list_operation => |operation| if (slot != 0) (if (slot == 1 and self.prefix(operation)) self.level(operation.target, 0) else .none) else switch (operation.kind) {
            .push, .concat => blk: {
                const target = self.level(operation.target, 0);

                if (operation.kind == .concat) break :blk .{ .headered = target.headered, .unique = target.unique, .deferred = !target.headered };

                break :blk .{ .headered = true, .unique = (!target.headered and !target.deferred) or target.unique };
            },
            .pop => self.level(operation.target, 0),
            .sort, .reverse => Level.written(self.level(operation.target, 0)),
            .splice, .slice => .fresh,
        },
        .list_update => |update| Level.written(self.level(update.target, 0)),
        .transform => |transform| switch (transform.kind) {
            .map, .filter, .sort => .fresh,
            .reduce => self.carried.get(id).?[slot].meet(self.level(transform.initial.?, slot)),
            .every, .some => .none,
        },
        .scope => |scope| self.level(scope.result, slot),
        .binary => |binary| if (binary.operator == .coalesce) (self.level(binary.left, slot)).meet(self.level(binary.right, slot)) else .none,
        .iteration => |iteration| if (iteration.postcondition) self.carried.get(id).?[slot] else self.carried.get(id).?[slot].meet(self.level(iteration.initial, slot)),
        .conditional => |conditional| (self.level(conditional.yes, slot)).meet(self.level(conditional.no, slot)),
        .match_expr => |selection| blk: {
            var result = self.level(selection.fallback, slot);

            for (0..selection.arms.len) |item| result = result.meet(self.level(selection.arms.at(item).result, slot));

            break :blk result;
        },
        .call => |invocation| blk: {
            if (self.summaries.output.len == 0) break :blk .none;

            const callee = @backingInt(invocation.function);
            const outputs = self.summaries.output[callee];

            break :blk if (slot < outputs.len) self.read(.output, callee, outputs, slot) else .none;
        },
        else => .none,
    };
}

/// Whether a splice starts at the front, so the part it removes is a prefix of the target's own buffer, as a pop's rest
/// is.
fn prefix(self: Self, operation: anytype) bool {
    return @import("basis.zig").prefix(self.expressions.*, operation);
}

/// Demand for growth copies: appends want a header and element writes want a unique buffer. Each demand traces back to
/// where a plain or shared list enters, through inputs to the callers and through outputs to the callees. A loop's
/// initial state, a plain input or an opaque producer then gets one growth copy there, so the updates that follow work
/// in place instead of copying on every step. Lists the functions whose demand grew.
pub fn demand(self: *Self, owner: std.mem.Allocator) std.mem.Allocator.Error!Demand {
    try self.close();

    var changed: std.ArrayList(u64) = .empty;
    var marked: std.ArrayList(Mark) = .empty;
    self.changed = &changed;
    self.marked = &marked;
    defer self.changed = null;
    defer self.marked = null;

    self.traced.clearRetainingCapacity();

    for (self.operations) |id| {
        switch (self.row(id).value) {
            .list_operation => |operation| switch (operation.kind) {
                .push, .concat => try self.trace(.{
                    .id = operation.target,
                    .slot = 0,
                    .outer = null,
                    .repeat = false,
                    .wanted = .{ .headered = true, .unique = false },
                }),
                .sort, .reverse => try self.trace(.{
                    .id = operation.target,
                    .slot = 0,
                    .outer = null,
                    .repeat = false,
                    .wanted = .fresh,
                }),
                .pop, .splice, .slice => {},
            },
            .list_update => |update| try self.trace(.{
                .id = update.target,
                .slot = 0,
                .outer = null,
                .repeat = false,
                .wanted = .fresh,
            }),
            .call => |invocation| {
                if (self.summaries.inputs.len == 0) continue;

                const callee = @backingInt(invocation.function);

                for (0..self.summaries.inputs[callee].len) |slot| {
                    const want = self.read(.inputs, callee, self.summaries.inputs[callee], @intCast(slot));

                    if (want != Level.none) try self.trace(.{
                        .id = invocation.argument,
                        .slot = @intCast(slot),
                        .outer = null,
                        .repeat = true,
                        .wanted = want,
                    });
                }
            },
            else => {},
        }
    }

    if (self.function) |function| for (0..self.summaries.outputs[function].len) |slot| {
        const want = self.read(.outputs, function, self.summaries.outputs[function], @intCast(slot));

        if (want == Level.none) continue;

        for (self.order.results.items) |result| try self.trace(.{
            .id = result,
            .slot = @intCast(slot),
            .outer = null,
            .repeat = true,
            .wanted = want,
        });
    };

    try self.settled();

    return .{
        .marks = try owner.dupe(Mark, marked.items),
        .changed = changed.items,
        .reads = try owner.dupe(Read, self.reads.items),
    };
}

const TraceRequest = struct {
    id: ir.ExprId,
    slot: u32,
    outer: ?ir.ExprId,
    repeat: bool,
    wanted: Level,
};

/// Follows a demand for the `wanted` properties of one list slot back to where a growth copy can provide them; only the
/// properties the value lacks and could keep count, so a unique buffer is never demanded of a value used twice.
/// `repeat` places the copy where the value enters even when no update follows it here: a loop's initial value, or a
/// value a callee or caller wants, since a summary that lacks the property makes every other caller copy on each call.
fn trace(self: *Self, request: TraceRequest) std.mem.Allocator.Error!void {
    const current = self.level(request.id, request.slot);
    var want = request.wanted;
    want.headered = want.headered and !current.headered and !current.deferred;
    want.unique = want.unique and !current.unique and self.linearAt(request.id, request.slot);

    if (want == Level.none) return;

    const key = (@as(u64, @backingInt(request.id)) << 36) | (@as(u64, request.slot) << 4) | (@as(u64, @as(u3, @bitCast(want))) << 1) | @intFromBool(request.repeat);

    if ((try self.traced.getOrPut(self.allocator, key)).found_existing) return;

    const value = self.row(request.id);
    const leaf = if (request.slot == 0 and self.slots.types.get(value.type_id) == .list) request.id else request.outer;

    switch (value.value) {
        .field, .tuple_field => |projection| try self.trace(.{
            .id = projection.target,
            .slot = self.slots.member(self.row(projection.target).type_id, projection.index).offset + request.slot,
            .outer = leaf,
            .repeat = request.repeat,
            .wanted = want,
        }),
        .optional_value => |child| try self.trace(.{
            .id = child,
            .slot = request.slot,
            .outer = leaf,
            .repeat = request.repeat,
            .wanted = want,
        }),
        .reference => |symbol| switch (self.order.definition(symbol)) {
            .input => {
                if (self.function) |function| try self.mark(.{ .output = false, .function = @intCast(function), .slot = request.slot, .want = want });
                try self.normalize(leaf, want);
            },
            .value => |bound| try self.trace(.{
                .id = bound,
                .slot = request.slot,
                .outer = leaf,
                .repeat = request.repeat,
                .wanted = want,
            }),
            .part => |part| try self.trace(.{
                .id = part.value,
                .slot = self.slots.member(self.row(part.value).type_id, part.index).offset + request.slot,
                .outer = leaf,
                .repeat = request.repeat,
                .wanted = want,
            }),
            .carried, .condition => |owner| try self.carry(owner, request.slot, want),
            .element, .unknown => if (request.repeat) try self.provide(request.id, request.slot, leaf, want),
        },
        .object => |object| for (0..object.fields.len) |item| {
            const field = object.fields.at(item);
            const member = self.slots.member(value.type_id, field.index);

            if (request.slot >= member.offset and request.slot < member.offset + self.slots.count(member.type_id)) try self.trace(.{
                .id = field.value,
                .slot = request.slot - member.offset,
                .outer = null,
                .repeat = request.repeat,
                .wanted = want,
            });
        },
        .tuple => |items| for (items, 0..) |item, position| {
            const member = self.slots.member(value.type_id, @intCast(position));

            if (request.slot >= member.offset and request.slot < member.offset + self.slots.count(member.type_id)) try self.trace(.{
                .id = item,
                .slot = request.slot - member.offset,
                .outer = null,
                .repeat = request.repeat,
                .wanted = want,
            });
        },
        .some => |child| try self.trace(.{
            .id = child,
            .slot = request.slot,
            .outer = null,
            .repeat = request.repeat,
            .wanted = want,
        }),
        .scope => |scope| try self.trace(.{
            .id = scope.result,
            .slot = request.slot,
            .outer = leaf,
            .repeat = request.repeat,
            .wanted = want,
        }),
        .conditional => |conditional| {
            try self.trace(.{
                .id = conditional.yes,
                .slot = request.slot,
                .outer = null,
                .repeat = request.repeat,
                .wanted = want,
            });

            try self.trace(.{
                .id = conditional.no,
                .slot = request.slot,
                .outer = null,
                .repeat = request.repeat,
                .wanted = want,
            });
        },
        .match_expr => |selection| {
            for (0..selection.arms.len) |item| try self.trace(.{
                .id = selection.arms.at(item).result,
                .slot = request.slot,
                .outer = null,
                .repeat = request.repeat,
                .wanted = want,
            });

            try self.trace(.{
                .id = selection.fallback,
                .slot = request.slot,
                .outer = null,
                .repeat = request.repeat,
                .wanted = want,
            });
        },
        .binary => |binary| if (binary.operator == .coalesce) {
            try self.trace(.{
                .id = binary.left,
                .slot = request.slot,
                .outer = null,
                .repeat = request.repeat,
                .wanted = want,
            });

            try self.trace(.{
                .id = binary.right,
                .slot = request.slot,
                .outer = null,
                .repeat = request.repeat,
                .wanted = want,
            });
        },
        // The rest of a pop and the prefix a splice removes from the front keep the target's buffer; the popped element
        // is read out of it like any element.
        .list_operation => |operation| if ((operation.kind == .pop and request.slot == 0) or (request.slot == 1 and self.prefix(operation))) try self.trace(.{
            .id = operation.target,
            .slot = 0,
            .outer = leaf,
            .repeat = request.repeat,
            .wanted = want,
        }) else if (request.repeat) try self.provide(request.id, request.slot, leaf, want),
        .iteration => try self.provide(request.id, request.slot, leaf, want),
        .transform => |transform| if (transform.kind == .reduce) try self.provide(request.id, request.slot, leaf, want) else if (request.repeat) try self.normalize(leaf, want),
        .call => |invocation| {
            const callee = @backingInt(invocation.function);

            if (callee < self.summaries.return_allocations.len and self.summaries.return_allocations[callee]) {
                try self.mark(.{ .output = true, .function = @intCast(callee), .slot = request.slot, .want = want });
            }

            try self.normalize(leaf, want);
        },
        else => if (request.repeat) try self.provide(request.id, request.slot, leaf, want),
    }
}

/// A growth copy where a value enters: of the list itself when the demand reached one, or else of the value `id`
/// holding the slot, renewed along the member path to it.
fn provide(self: *Self, id: ir.ExprId, slot: u32, leaf: ?ir.ExprId, wanted: Level) std.mem.Allocator.Error!void {
    if (leaf) |list| return self.normalize(list, wanted);

    var want = wanted;

    if (want.unique) want.unique = self.copyLinear(id, slot);
    if (want == Level.none) return;

    const entry = try self.growth.renewed.getOrPut(renewal(id, slot) | value_renewal);
    const next = if (entry.found_existing) entry.value_ptr.join(want) else want;

    if (entry.found_existing and next == entry.value_ptr.*) return;

    entry.value_ptr.* = next;
    self.grew = true;
}

/// Whether a value used here could stay unique: a projection defers to its target, a reference to its symbol.
fn linearAt(self: *Self, id: ir.ExprId, slot: u32) bool {
    return switch (self.row(id).value) {
        .field, .tuple_field, .optional_value => true,
        .reference => |symbol| self.sites.linear(Sites.symbolRoot(symbol), slot),
        else => self.sites.linear(self.sites.nodeRoot(id), slot),
    };
}

/// A loop slot is prepared when its body first runs; its initial value retains its own properties on the zero-round
/// path. A unique buffer also needs the state used linearly, or no copy could provide it.
fn carry(self: *Self, owner: ir.ExprId, slot: u32, wanted: Level) std.mem.Allocator.Error!void {
    const carried = self.carriedState(owner).?;
    var want = wanted;

    if (want.unique) want.unique = self.sites.linear(Sites.symbolRoot(carried.parameter), slot) and (carried.condition == null or self.sites.observed(Sites.symbolRoot(carried.condition.?), slot));
    if (want == Level.none) return;
    try self.renew(owner, slot, want);

    try self.trace(.{
        .id = carried.body,
        .slot = slot,
        .outer = null,
        .repeat = false,
        .wanted = want,
    });
}

/// A demand for the `want` properties of one input or output slot of a function.
pub const Mark = struct { output: bool, function: u32, slot: u32, want: Level };

fn mark(self: *Self, value: Mark) std.mem.Allocator.Error!void {
    try self.marked.?.append(self.allocator, value);
    if (!self.deferred) try applyMark(self.allocator, self.summaries, value, self.changed.?);
}

pub fn replayMarksSeed(allocator: std.mem.Allocator, summaries: *Summaries, marks: []const Mark) std.mem.Allocator.Error![]const u64 {
    var changed: std.ArrayList(u64) = .empty;

    for (marks) |value| try applyMark(allocator, summaries, value, &changed);

    return changed.items;
}

fn applyMark(allocator: std.mem.Allocator, summaries: *Summaries, value: Mark, changed: *std.ArrayList(u64)) std.mem.Allocator.Error!void {
    const values = if (value.output) summaries.outputs[value.function] else summaries.inputs[value.function];
    const next = values[value.slot].join(value.want);

    if (next == values[value.slot]) return;

    Level.store(&values[value.slot], next);

    try changed.append(allocator, value.function);
}

fn renew(self: *Self, owner: ir.ExprId, slot: u32, want: Level) std.mem.Allocator.Error!void {
    const entry = try self.growth.renewed.getOrPut(renewal(owner, slot));
    const next = if (entry.found_existing) entry.value_ptr.join(want) else want;

    if (entry.found_existing and next == entry.value_ptr.*) return;

    entry.value_ptr.* = next;
    self.grew = true;
}

fn normalize(self: *Self, leaf: ?ir.ExprId, wanted: Level) std.mem.Allocator.Error!void {
    const id = leaf orelse return;
    var want = wanted;

    if (want.unique) want.unique = self.sites.linear(self.sites.nodeRoot(id), 0);
    if (want == Level.none) return;

    const entry = try self.growth.normalized.getOrPut(id);
    const next = if (entry.found_existing) entry.value_ptr.join(want) else want;

    if (entry.found_existing and next == entry.value_ptr.*) return;

    entry.value_ptr.* = next;
    self.grew = true;
}

const RenewalRows = struct {
    const generated = @import("genz_options").generated_analysis;
    pub const Record = struct { owner: u32, path: []const u32, value: bool = false, writable: bool = false };

    pub const Records = if (generated) struct {
        keys: []const u64 = &.{},
        paths: []const []const u32 = &.{},
    } else []const Record;

    pub const none: Records = if (generated) .{} else &.{};

    pub fn count(records: Records) usize {
        return if (generated) records.keys.len else records.len;
    }

    pub fn at(records: Records, index: usize) Record {
        if (!generated) return records[index];

        const slot_bits = @bitSizeOf(u32);
        const group = records.keys[index] >> slot_bits;

        return .{ .owner = @intCast(group >> @bitSizeOf(u1)), .path = records.paths[index], .value = @as(u1, @truncate(group)) != 0, .writable = (records.keys[index] & 1) != 0 };
    }
    pub fn copySeed(allocator: std.mem.Allocator, source: []const Record) std.mem.Allocator.Error![]const Record {
        if (source.len == 0) return &.{};

        const rows = try allocator.alloc(Record, source.len);
        var copied: usize = 0;

        errdefer {
            for (rows[0..copied]) |renewal_row| allocator.free(renewal_row.path);

            allocator.free(rows);
        }

        for (source, rows) |renewal_row, *target| {
            target.* = .{ .owner = renewal_row.owner, .path = try allocator.dupe(u32, renewal_row.path), .value = renewal_row.value, .writable = renewal_row.writable };
            copied += 1;
        }

        return rows;
    }
};
