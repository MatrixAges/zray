const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const Kind = std.meta.Child(@FieldType(ir.ControlTable, "statement_kinds"));
const Error = @import("../../program.zig").Builder.Error;
const Self = @This();

pub const Cursor = struct {
    const constant_lane = 1;
    const statement_lane = 7;
    cells: [statement_lane + 1]u32,
    pub fn statement(self: Cursor) u32 {
        return self.cells[statement_lane];
    }
    pub fn constantCount(self: Cursor) u32 {
        return self.cells[constant_lane];
    }
};

columns: ir.ControlStorage = .{},
pub fn init(allocator: std.mem.Allocator, plan: Plan) std.mem.Allocator.Error!Self {
    var writer: Self = .{};

    errdefer writer.columns.deinit(allocator);

    const capacity = plan.layout.capacity;

    inline for (@typeInfo(@TypeOf(capacity.*)).@"struct".field_names) |name| {
        const column = &@field(writer.columns, name);
        const count = @field(capacity, name);

        if (count != 0) {
            column.items = try allocator.alloc(std.meta.Child(@TypeOf(column.items)), count);
            column.capacity = count;
        }
    }

    try writer.columns.block_first.appendSlice(allocator, plan.layout.block_firsts);
    try writer.columns.block_count.appendSlice(allocator, plan.layout.block_counts);

    return writer;
}

pub fn publishConstants(self: *Self, cursor: *Cursor, constants: anytype, statement: u32, next_constant: u32, bindings: *std.ArrayList(ir.SymbolId)) void {
    inline for (.{ "statement_kinds", "statement_payloads" }) |name| {
        const column = &@field(self.columns, name);

        @memcpy(column.items[cursor.statement()..statement], zx.columns.slice([]const std.meta.Elem(@TypeOf(column.items)), @field(constants, name)));
    }

    inline for (.{ "constant_symbols", "constant_values" }) |name| {
        @memcpy(@field(self.columns, name).items[cursor.constantCount()..next_constant], @field(constants, name));
    }

    bindings.appendSliceAssumeCapacity(@ptrCast(constants.constant_symbols));

    cursor.cells[Cursor.statement_lane] = statement;
    cursor.cells[Cursor.constant_lane] = next_constant;
}

pub fn parallelBranch(self: *Self, position: usize, symbol: ?ir.SymbolId, value: ir.ExprId) void {
    member(position, &self.columns.parallel_symbols.items, &self.columns.parallel_values.items, if (symbol) |id| @backingInt(id) else null, @backingInt(value));
}

fn member(index: usize, optional: *const []?u32, required: *const []u32, optional_id: ?u32, required_id: u32) void {
    optional.*[index] = optional_id;
    required.*[index] = required_id;
}

pub fn commit(self: *Self, cursor: *Cursor, statement: anytype) void {
    const header = statement.header;
    const kind: Kind = @fromBackingInt(@backingInt(header.kind));
    const row = header.row;

    switch (kind) {
        .Evaluate => self.columns.evaluations.items[row] = statement.value.?,
        .Constant => {
            self.columns.constant_values.items[row] = statement.value.?;
            self.columns.constant_symbols.items[row] = statement.symbol.?;
        },
        .Result => self.columns.results.items[row] = statement.value,
        .Parallel => {
            self.columns.parallel_first.items[row] = statement.first.?;
            self.columns.parallel_count.items[row] = statement.count.?;
        },
        .Switch => {
            self.columns.selection_subjects.items[row] = statement.value.?;
            self.columns.selection_first.items[row] = statement.first.?;
            self.columns.selection_count.items[row] = statement.count.?;
            self.columns.selection_exhaustive.items[row] = statement.exhaustive.?;
        },
        else => unreachable,
    }

    self.seedHeader(header.statement, kind, row);

    cursor.cells[Cursor.statement_lane] = header.next_statement;
    cursor.cells[header.lane] = header.next_row;

    if (statement.member_lane) |lane| cursor.cells[lane] = statement.next_member.?;
}

pub fn commitCase(self: *Self, position: u32, block: u32, label: ?u32) void {
    member(position, &self.columns.case_values.items, &self.columns.case_bodies.items, label, block);
}

fn seedHeader(self: *Self, statement: u32, kind: Kind, payload: u32) void {
    self.columns.statement_kinds.items[statement] = kind;
    self.columns.statement_payloads.items[statement] = payload;
}

pub const Plan = struct {
    const Shape = @import("../../program.zig").Flow;
    const rule = zx.facade.Operation(@import("generated_rx_analysis_facade"), "RxControlLayout", "rx_control_layout");
    const row_width = 8;

    layout: rule.Output,
    root: u32,
    pub fn make(allocator: std.mem.Allocator, contract: @import("../../program.zig").Options) Error!Plan {
        const shape = contract.flow;
        const void_output = @backingInt(contract.output_type) == @backingInt(ir.Scalar.void);
        const Input = std.meta.Child(rule.Input);
        const Columns = std.meta.Child(@FieldType(Input, "shape"));
        const Steps = std.meta.Child(@FieldType(Columns, "steps"));

        const input: Input = .{
            .shape = &.{
                .steps = &.{
                    .kinds = zx.columns.slice(@FieldType(Steps, "kinds"), @as([]const Shape.Kind, shape.steps.items(.kind))),
                    .outputs = zx.columns.slice(@FieldType(Steps, "outputs"), @as([]const Shape.Publish, shape.steps.items(.output))),
                    .firsts = shape.steps.items(.first),
                    .counts = shape.steps.items(.count),
                    .exhaustive = shape.steps.items(.exhaustive),
                },
                .units = &.{ .firsts = shape.units.items(.first), .counts = shape.units.items(.count), .blocks = shape.units.items(.block) },
                .cases = shape.cases.items(.body),
                .calls = &.{ .getters = shape.calls.items(.getters), .publishes = shape.calls.items(.publishes) },
            },
            .capture = if (contract.captures) |captures| &.{
                .types = zx.columns.storage.view([]const u32, captures.types),
                .source = captures.names,
                .positions = captures.positions,
                .input_type = @backingInt(contract.input_type),
            } else null,
            .void_output = void_output,
        };

        const planned = rule.executeIn(allocator, &input) catch |err| switch (@as(anyerror, err)) {
            error.IndexOutOfBounds => return error.InvalidModule,
            error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
            else => unreachable,
        };

        switch (planned.status) {
            .Ready => {},
            .Unreachable => return error.UnreachableFlow,
            .Incomplete => return error.IncompleteFlow,
            .Overflow => return error.OutOfMemory,
        }

        return .{ .layout = planned, .root = @intCast(shape.units.len - 1) };
    }
    pub fn block(self: Plan, unit: u32) u32 {
        return self.layout.layout[@as(usize, unit) * row_width + row_width - 1];
    }
    pub fn cursor(self: Plan, unit: u32) Cursor {
        var cells = self.layout.layout[@as(usize, unit) * row_width ..][0..row_width].*;

        cells[Cursor.statement_lane] = self.layout.block_firsts[self.block(unit)];

        return .{ .cells = cells };
    }
};
