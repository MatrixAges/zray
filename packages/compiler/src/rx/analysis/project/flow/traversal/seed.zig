const std = @import("std");
const zx = @import("zx");
const Value = @FieldType(zx.ir.ExpressionRow, "value");
const Flow = @import("../../flow.zig");
pub const Region = enum { Root, Task, ParallelTask, Parallel, Selection, Case };

const Event = struct {
    action: enum { Done, Return, OpenTask, OpenParallelTask, OpenParallel, OpenSelection, OpenCase, CloseTask, CloseParallelTask, CloseParallel, CloseSelection, CloseCase },
    next: usize,
    position: usize,
    item: u32 = 0,
    pop: bool = false,
};

pub fn run(state: anytype, plan: *const Flow.Plan) @TypeOf(state.closeCase()) {
    while (true) {
        const current = state.frame();
        const first = current.cursor.first;
        const batch = advance(plan, std.meta.activeTag(current.payload), first, current.cursor.end);

        current.cursor.first = batch.next;

        if (first < batch.position) try state.calls(current, first, plan.items[first..batch.position]);

        switch (batch.action) {
            .Done => return,
            .Return => try state.result(current, batch.position, batch.item),
            .OpenTask, .OpenParallelTask => try state.task(current, batch.position, batch.item, batch.action == .OpenParallelTask),
            .OpenParallel => try state.parallel(current, batch.position, batch.item),
            .OpenSelection => try state.selection(current, batch.position, batch.item),
            .OpenCase => try state.openCase(current, batch.position),
            .CloseTask, .CloseParallelTask => try state.closeTask(batch.action == .CloseParallelTask),
            .CloseParallel => try state.closeParallel(),
            .CloseSelection => try state.closeSelection(),
            .CloseCase => try state.closeCase(),
        }

        if (batch.pop) state.pop();
    }
}

fn advance(plan: *const Flow.Plan, region: Region, first: usize, end: usize) Event {
    var row = first;

    if (region != .Selection) {
        while (row < end and plan.kinds[row] == .Call) row += 1;
    }

    if (row == end) return .{
        .action = switch (region) {
            .Root => .Done,
            .Task => .CloseTask,
            .ParallelTask => .CloseParallelTask,
            .Parallel => .CloseParallel,
            .Selection => .CloseSelection,
            .Case => .CloseCase,
        },
        .position = row,
        .next = row,
        .pop = region != .Root,
    };

    if (region == .Selection) return .{ .action = .OpenCase, .position = row, .next = row + 1 };

    return .{
        .action = switch (plan.kinds[row]) {
            .Call => unreachable,
            .Result => .Return,
            .Task => .OpenTask,
            .ParallelTask => .OpenParallelTask,
            .Parallel => .OpenParallel,
            .Selection => .OpenSelection,
        },
        .position = row,
        .next = row + 1,
        .item = plan.items[row],
    };
}

pub fn checkSelection(host: *@import("../../../flow_compile/traversal.zig").Host) error{InvalidFlow}!bool {
    const input = host.selectionData();
    const type_id = @backingInt(input.type_id);
    const integer = type_id >= @backingInt(zx.ir.Scalar.u8) and type_id <= @backingInt(zx.ir.Scalar.i64);
    const boolean = type_id == @backingInt(zx.ir.Scalar.bool);
    const string = type_id == @backingInt(zx.ir.Scalar.string);

    if (input.enum_members == null and !integer and !boolean and !string) {
        return host.rejectSelection(null, false, "Switch.on requires an enum, integer, bool or string");
    }

    var has_default = false;

    for (input.labels, 0..) |entry, index| {
        const program = entry orelse {
            has_default = true;

            continue;
        };

        const value = label(program.*);

        switch (value) {
            .integer, .negative_integer, .string, .boolean, .enum_value => {},
            else => return host.rejectSelection(index, false, "Case.value must be a literal or enum member"),
        }

        for (input.labels[0..index]) |previous| {
            if (previous) |other| {
                if (same(value, label(other.*))) return host.rejectSelection(index, true, "duplicate Switch case value");
            }
        }
    }

    return has_default or input.enum_members == input.labels.len or (boolean and input.labels.len == 2);
}

fn label(program: zx.ir.Program) Value {
    const block = program.body.block();

    return program.expression(block.at(block.len - 1).result.?).value;
}

fn same(left: Value, right: Value) bool {
    if (std.meta.activeTag(left) != std.meta.activeTag(right)) {
        return (left == .integer and left.integer == 0 and right == .negative_integer and right.negative_integer == 0) or (right == .integer and right.integer == 0 and left == .negative_integer and left.negative_integer == 0);
    }

    return switch (left) {
        .integer => |value| value == right.integer,
        .negative_integer => |value| value == right.negative_integer,
        .string => |value| std.mem.eql(u8, value, right.string),
        .boolean => |value| value == right.boolean,
        .enum_value => |value| value == right.enum_value,
        else => false,
    };
}
