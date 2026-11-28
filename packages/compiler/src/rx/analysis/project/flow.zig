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

pub const Shorthand = struct {
    const zx = @import("zx");
    const target = @import("../call/target.zig");
    const rule = if (generated) @import("generated_rx_shortcut_lower") else void;
    pub const call_index = 0;

    pub fn call(node: rx.ast.Node) rx.ast.Node {
        const attribute = target.borrowAttribute(node, "fn").?;
        const attributes: *const [1]rx.ast.Attribute = @ptrCast(attribute);

        return .{ .name = "Call", .location = node.location, .attributes = attributes };
    }
    pub fn lower(allocator: std.mem.Allocator, node: rx.ast.Node, invocation_row: usize, input_type: zx.ir.TypeId, output_type: zx.ir.TypeId) std.mem.Allocator.Error!struct { node: rx.ast.Node, input: ?*const rx.ast.Attribute, flow: Plan } {
        const attribute = &node.attributes[0];
        const route = try describe(allocator, node, input_type, output_type);
        var invocation = node;

        if (route.takes_input) {
            const attributes = try allocator.alloc(rx.ast.Attribute, 2);
            attributes[0] = attribute.*;
            attributes[1] = expression(attribute, "in", "$in");
            invocation.attributes = attributes;
        }

        const results: u32 = @intFromBool(route.result != null);

        var flow = try Builder.init(allocator, .{
            .steps = route.steps,
            .calls = 1,
            .results = results,
            .tasks = 0,
            .groups = 0,
            .selections = 0,
        });

        flow.rows.set(0, .{ .kind = .Call, .item = std.math.cast(u32, invocation_row) orelse return error.OutOfMemory });

        if (route.result) |value| {
            flow.rows.set(1, .{ .kind = .Result, .item = 0 });
            flow.results.items[0] = expression(attribute, "value", value);
        }

        return .{
            .node = invocation,
            .input = if (route.takes_input) &invocation.attributes[1] else null,
            .flow = flow.finish(.{ .count = route.steps }),
        };
    }

    const Route = if (generated) @typeInfo(@TypeOf(rule.executeValue(undefined, undefined))).error_union.payload else struct {
        takes_input: bool,
        steps: u32,
        result: ?[]const u8,
    };
    fn describe(allocator: std.mem.Allocator, node: rx.ast.Node, input_type: zx.ir.TypeId, output_type: zx.ir.TypeId) std.mem.Allocator.Error!Route {
        if (comptime generated) {
            return rule.executeValue(allocator, &.{
                .ports = &.{ .input_type = @backingInt(input_type), .output_type = @backingInt(output_type) },
                .function_name = @import("../call.zig").result_name.resolve(node).name,
            }) catch |err| switch (@as(anyerror, err)) {
                error.OutOfMemory, error.Overflow, error.IntegerOverflow => error.OutOfMemory,
                else => unreachable,
            };
        }

        const void_type = @import("frontend").types.scalarId(.void);
        const returns_value = output_type != void_type;
        const value = if (returns_value) try std.fmt.allocPrint(allocator, "$ctx.{s}", .{@import("../call.zig").result_name.resolve(node).name}) else null;

        return .{ .takes_input = input_type != void_type, .steps = if (returns_value) 2 else 1, .result = value };
    }
    fn expression(attribute: *const rx.ast.Attribute, name: []const u8, value: []const u8) rx.ast.Attribute {
        return .{
            .name = name,
            .value = value,
            .kind = .expression,
            .location = attribute.location,
            .value_location = attribute.value_location,
        };
    }
};
