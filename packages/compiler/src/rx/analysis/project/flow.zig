const std = @import("std");
const rx = @import("rx");
const generated = @import("rx_options").generated_graph;
const traversal = if (generated) @import("generated_rx_traverse_flow") else void;

pub const Kind = if (generated) std.meta.Elem(@FieldType(std.meta.Child(traversal.Input), "kinds")) else enum(u8) {
    Call,
    Result,
    Task,
    Parallel,
    Selection,
    ParallelTask,
};

pub const Unit = rx.IndexedFlow.Unit;

pub const Case = struct {
    pub const Label = struct {
        pub const Kind = enum(u8) { Case, Affirmative, Default };

        kind: @This().Kind,
        source: ?*const rx.ast.Attribute = null,
        pub fn attribute(self: Label) ?rx.ast.Attribute {
            return switch (self.kind) {
                .Case => self.source.?.*,
                .Affirmative => .{
                    .name = "value",
                    .value = "true",
                    .kind = .expression,
                    .location = self.source.?.location,
                    .value_location = self.source.?.value_location,
                },
                .Default => null,
            };
        }
    };
    label: Label,
    body: Unit,
    /// Written by inference before the plan is passed to lowering.
    truth: ?bool = null,
};

pub const Task = struct {
    id: ?u32 = null,
    node: *const rx.ast.Node,
    body: Unit,
    output: ?*const rx.ast.Attribute = null,
};

pub const Selection = struct { subject: *const rx.ast.Attribute, cases: []Case };
const Row = struct { kind: Kind, item: u32 };
const Rows = std.MultiArrayList(Row);

pub const Operation = union(Kind) {
    Call: usize,
    Result: rx.ast.Attribute,
    Task: Task,
    Parallel: Unit,
    Selection: Selection,
    ParallelTask: Task,
};

pub const Plan = struct {
    root: Unit = .{},
    kinds: []const Kind = &.{},
    items: []const u32 = &.{},
    results: []const rx.ast.Attribute = &.{},
    tasks: []const Task = &.{},
    groups: []const Unit = &.{},
    selections: []const Selection = &.{},
};

pub const Builder = struct {
    rows: Rows = .empty,
    results: std.ArrayList(rx.ast.Attribute) = .empty,
    tasks: std.ArrayList(Task) = .empty,
    groups: std.ArrayList(Unit) = .empty,
    selections: std.ArrayList(Selection) = .empty,
    pub fn init(allocator: std.mem.Allocator, capacity: @FieldType(rx.IndexedFlow, "capacity")) std.mem.Allocator.Error!Builder {
        const payloads = .{ "results", "tasks", "groups", "selections" };
        var builder: Builder = .{};

        errdefer {
            builder.rows.deinit(allocator);
            inline for (payloads) |field| @field(builder, field).deinit(allocator);
        }

        try builder.rows.setCapacity(allocator, capacity.steps);

        builder.rows.len = capacity.steps;

        inline for (payloads) |field| {
            const list = &@field(builder, field);
            const count = @field(capacity, field);

            try list.ensureTotalCapacityPrecise(allocator, count);

            list.items.len = count;
        }

        return builder;
    }
    pub fn reserve(self: *Builder, allocator: std.mem.Allocator, capacity: usize) std.mem.Allocator.Error!u32 {
        const first = try index(self.rows.len);
        const count = try index(capacity);
        const end = std.math.add(u32, first, count) catch return error.OutOfMemory;

        try self.rows.resize(allocator, end);

        return first;
    }
    pub fn write(self: *Builder, allocator: std.mem.Allocator, row: u32, operation: Operation) std.mem.Allocator.Error!void {
        const item = switch (operation) {
            .Call => |call| try index(call),
            .Result => |value| try append(allocator, &self.results, value),
            .Task, .ParallelTask => |task| try append(allocator, &self.tasks, task),
            .Parallel => |group| try append(allocator, &self.groups, group),
            .Selection => |selection| try append(allocator, &self.selections, selection),
        };

        self.rows.set(row, .{ .kind = std.meta.activeTag(operation), .item = item });
    }

    pub fn finish(self: *const Builder, root: Unit) Plan {
        const rows = self.rows.slice();

        return .{
            .root = root,
            .kinds = rows.items(.kind),
            .items = rows.items(.item),
            .results = self.results.items,
            .tasks = self.tasks.items,
            .groups = self.groups.items,
            .selections = self.selections.items,
        };
    }
};

fn append(allocator: std.mem.Allocator, list: anytype, value: anytype) std.mem.Allocator.Error!u32 {
    const item = try index(list.items.len);

    try list.append(allocator, value);

    return item;
}

fn index(value: usize) std.mem.Allocator.Error!u32 {
    return std.math.cast(u32, value) orelse error.OutOfMemory;
}

pub const Exits = struct {
    returns: bool = false,
    terminates: bool = false,
    pub const returned: Exits = .{ .returns = true, .terminates = true };

    pub fn advance(self: *Exits, exits: Exits) void {
        self.returns = self.returns or exits.returns;
        self.terminates = exits.terminates;
    }
};

pub const Sequence = struct {
    unit: Unit,
    exits: Exits = .{},
};

pub const BranchExits = struct {
    has_default: bool = false,
    any_return: bool = false,
    all_terminate: bool = true,
    pub fn add(self: *BranchExits, default: bool, exits: Exits) void {
        self.has_default = self.has_default or default;
        self.any_return = self.any_return or exits.returns;
        self.all_terminate = self.all_terminate and exits.terminates;
    }

    pub fn finish(self: BranchExits) Exits {
        return .{ .returns = self.any_return, .terminates = self.has_default and self.all_terminate };
    }
};

const seed = @import("flow/traversal/seed.zig");
const host = @import("flow/traversal/host.zig");
pub const Region = if (generated) @FieldType(host.View, "region") else seed.Region;

pub const Cursor = struct {
    first: usize,
    end: usize,
    pub fn body(unit: Unit) Cursor {
        return .{ .first = unit.first, .end = @as(usize, unit.first) + unit.count };
    }
    pub fn cases(count: usize) Cursor {
        return .{ .first = 0, .end = count };
    }
};

pub fn traverse(state: anytype, plan: *const Plan) @TypeOf(state.closeCase()) {
    if (comptime generated) return host.run(state, plan);

    return seed.run(state, plan);
}

pub const Cursors = [5]u32;

pub fn install(plan: *Builder, cursors: *Cursors, header: anytype, implicit_header: anytype, payload: anytype, allocator: std.mem.Allocator) std.mem.Allocator.Error!void {
    storeHeader(plan, cursors, header);

    if (implicit_header) |row| storeHeader(plan, cursors, row);

    if (payload.result) |row| {
        plan.results.items[row.row] = borrow(rx.ast.Attribute, row.attribute).*;
    }

    if (payload.task) |row| {
        plan.tasks.items[row.row] = .{
            .id = row.id,
            .node = borrow(rx.ast.Node, row.node),
            .output = if (row.output) |attribute| borrow(rx.ast.Attribute, attribute) else null,
            .body = rowUnit(row),
        };
    }

    if (payload.group) |row| plan.groups.items[row.row] = rowUnit(row);

    if (payload.selection) |row| {
        const cases = try allocator.alloc(Case, row.cases.len);

        for (cases, row.cases) |*target, branch| {
            target.* = .{
                .label = .{
                    .kind = @fromBackingInt(branch.kind),
                    .source = if (branch.source) |attribute| borrow(rx.ast.Attribute, attribute) else null,
                },
                .body = rowUnit(branch),
            };
        }

        plan.selections.items[row.row] = .{ .subject = borrow(rx.ast.Attribute, row.subject), .cases = cases };
    }
}

fn storeHeader(plan: *Builder, cursors: *Cursors, row: anytype) void {
    plan.rows.set(row.position, .{ .kind = @fromBackingInt(@intCast(row.code)), .item = row.item });
    cursors[@intCast(row.lane)] = row.next;
}

fn rowUnit(row: anytype) Unit {
    return .{ .first = row.first, .count = row.count };
}

fn borrow(comptime Value: type, bytes: []const u8) *const Value {
    std.debug.assert(bytes.len == @sizeOf(Value));

    return @ptrCast(@alignCast(bytes.ptr));
}
