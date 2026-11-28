const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const StatementCounts = Plan.Counts;
const Kind = std.meta.Child(@FieldType(ir.ControlTable, "statement_kinds"));
const Error = @import("../../program.zig").Builder.Error;
const Self = @This();

pub const Cursor = extern struct {
    counts: StatementCounts,
    statement: u32,
    pub fn init(first: StatementCounts) Cursor {
        return .{ .counts = first, .statement = @intCast(first.statements()) };
    }
    pub fn cells(self: *Cursor) []u32 {
        return @as(*[@sizeOf(Cursor) / @sizeOf(u32)]u32, @ptrCast(self));
    }
};

columns: ir.ControlStorage = .{},
pub fn finishBlock(_: *const Self, cursor: *const Cursor, block: u32, end: *const StatementCounts) Error!ir.BlockId {
    if (!std.meta.eql(cursor.counts, end.*) or cursor.statement != end.statements()) {
        return error.InvalidModule;
    }

    return @fromBackingInt(block);
}

pub fn init(allocator: std.mem.Allocator, blocks: u32) std.mem.Allocator.Error!Self {
    var writer: Self = .{};

    errdefer writer.columns.deinit(allocator);

    try writer.allocate(allocator, &.{ "block_first", "block_count" }, blocks);

    return writer;
}

pub fn reserve(self: *Self, allocator: std.mem.Allocator, size: StatementCounts) std.mem.Allocator.Error!void {
    try self.allocate(allocator, &.{ "statement_kinds", "statement_payloads" }, @intCast(size.statements()));
    try self.allocate(allocator, &.{"evaluations"}, size.evaluations);
    try self.allocate(allocator, &.{ "constant_symbols", "constant_values" }, size.constants);
    try self.allocate(allocator, &.{ "parallel_first", "parallel_count" }, size.parallels);
    try self.allocate(allocator, &.{ "parallel_symbols", "parallel_values" }, size.invocations);
    try self.allocate(allocator, &.{ "selection_subjects", "selection_first", "selection_count", "selection_exhaustive" }, size.selections);
    try self.allocate(allocator, &.{ "case_values", "case_bodies" }, size.cases);
    try self.allocate(allocator, &.{"results"}, size.results);
}

pub fn evaluate(self: *Self, cursor: *Cursor, value: ir.ExprId) void {
    self.binding(cursor, .Evaluate, &self.columns.evaluations.items, null, 0, @backingInt(value));
}

pub fn constant(self: *Self, cursor: *Cursor, symbol: ir.SymbolId, value: ir.ExprId) void {
    self.binding(cursor, .Constant, &self.columns.constant_values.items, &self.columns.constant_symbols.items, @backingInt(symbol), @backingInt(value));
}

fn binding(self: *Self, cursor: *Cursor, comptime kind: Kind, values: *const []u32, symbols: ?*const []u32, symbol: u32, value: u32) void {
    const row = if (kind == .Constant) &cursor.counts.constants else &cursor.counts.evaluations;

    values.*[row.*] = value;

    if (symbols) |output| output.*[row.*] = symbol;

    self.seedHeader(cursor.statement, kind, row.*);

    row.* += 1;
    cursor.statement += 1;
}

pub fn result(self: *Self, cursor: *Cursor, value: ?ir.ExprId) void {
    const id = if (value) |item| @backingInt(item) else null;
    const row = cursor.counts.results;

    self.columns.results.items[row] = id;

    self.seedHeader(cursor.statement, .Result, row);

    cursor.counts.results += 1;
    cursor.statement += 1;
}

pub fn parallelBranch(self: *Self, position: usize, symbol: ?ir.SymbolId, value: ir.ExprId) void {
    member(position, &self.columns.parallel_symbols.items, &self.columns.parallel_values.items, if (symbol) |id| @backingInt(id) else null, @backingInt(value));
}

pub fn parallel(self: *Self, cursor: *Cursor, count: usize, bindings: []ir.SymbolId) void {
    const symbols = self.columns.parallel_symbols.items[cursor.counts.invocations..][0..count];
    const row = cursor.counts.parallels;

    self.columns.parallel_first.items[row] = cursor.counts.invocations;
    self.columns.parallel_count.items[row] = @intCast(count);

    self.seedHeader(cursor.statement, .Parallel, row);

    cursor.counts.invocations += @intCast(count);
    cursor.counts.parallels += 1;
    cursor.statement += 1;
    var published: usize = 0;

    for (symbols) |symbol| {
        if (symbol) |id| {
            bindings[published] = @fromBackingInt(id);
            published += 1;
        }
    }
}

pub fn finishCase(self: *Self, cursor: *const Cursor, block: u32, end: *const StatementCounts, position: u32, label: ?ir.ExprId) Error!void {
    const value = if (label) |id| @backingInt(id) else null;
    const body = try self.finishBlock(cursor, block, end);

    self.commitCase(position, @backingInt(body), value);
}

fn member(index: usize, optional: *const []?u32, required: *const []u32, optional_id: ?u32, required_id: u32) void {
    optional.*[index] = optional_id;
    required.*[index] = required_id;
}

pub fn selection(self: *Self, cursor: *Cursor, subject: ir.ExprId, count: usize, exhaustive: bool) void {
    const row = cursor.counts.selections;

    self.columns.selection_subjects.items[row] = @backingInt(subject);
    self.columns.selection_first.items[row] = cursor.counts.cases;
    self.columns.selection_count.items[row] = @intCast(count);
    self.columns.selection_exhaustive.items[row] = exhaustive;

    self.seedHeader(cursor.statement, .Switch, row);

    cursor.counts.cases += @intCast(count);
    cursor.counts.selections += 1;
    cursor.statement += 1;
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

    cursor.statement = header.next_statement;

    cursor.cells()[header.lane] = header.next_row;

    if (statement.member_lane) |lane| cursor.cells()[lane] = statement.next_member.?;
}

pub fn commitCase(self: *Self, position: u32, block: u32, label: ?u32) void {
    member(position, &self.columns.case_values.items, &self.columns.case_bodies.items, label, block);
}

fn seedHeader(self: *Self, statement: u32, kind: Kind, payload: u32) void {
    self.columns.statement_kinds.items[statement] = kind;
    self.columns.statement_payloads.items[statement] = payload;
}

fn allocate(self: *Self, allocator: std.mem.Allocator, comptime names: []const []const u8, count: usize) std.mem.Allocator.Error!void {
    if (count == 0) return;

    inline for (names) |name| {
        const list = &@field(self.columns, name);

        list.items = try allocator.alloc(std.meta.Child(@TypeOf(list.items)), count);
        list.capacity = count;
    }
}

pub const Plan = struct {
    const Shape = @import("../../program.zig").Flow;
    const Layout = @This();
    const enabled = @import("rx_options").generated_graph;

    // The packed planning rows use the lane order in const.zx.
    pub const Counts = extern struct {
        evaluations: u32 = 0,
        constants: u32 = 0,
        parallels: u32 = 0,
        invocations: u32 = 0,
        selections: u32 = 0,
        cases: u32 = 0,
        results: u32 = 0,
        pub fn statements(self: Counts) u64 {
            return @as(u64, self.evaluations) + self.constants + self.parallels + self.selections + self.results;
        }
        pub fn plus(self: Counts, other: Counts) std.mem.Allocator.Error!Counts {
            var sum: Counts = undefined;

            inline for (@typeInfo(Counts).@"struct".field_names) |name| {
                @field(sum, name) = std.math.add(u32, @field(self, name), @field(other, name)) catch return error.OutOfMemory;
            }

            return sum;
        }
    };
    pub const Row = extern struct {
        first: Counts,
        tag: u32,
    };

    pub const Blocks = struct { firsts: []u32, counts: []u32 };
    rows: []const Row,
    blocks: []const bool,
    size: Counts,
    implicit_return: bool,
    pub fn make(allocator: std.mem.Allocator, shape: *const Shape, blocks: Blocks, capture_count: usize, void_output: bool) Error!Layout {
        const rows = try allocator.alloc(Row, shape.units.len);

        if (comptime !enabled) return @import("seed.zig").plan(shape, rows, blocks, capture_count, void_output);

        const rule = @import("generated_rx_control_layout");
        const Parameter = rule.Input;
        const Input = if (comptime @typeInfo(Parameter) == .pointer) std.meta.Child(Parameter) else Parameter;
        const Columns = std.meta.Child(@FieldType(Input, "shape"));
        const Steps = std.meta.Child(@FieldType(Columns, "steps"));
        var arena = std.heap.ArenaAllocator.init(allocator);

        defer arena.deinit();

        var scratch_bytes: [4096]u8 = undefined;
        var fallback = std.heap.BufferFirstAllocator.init(&scratch_bytes, arena.allocator());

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
            .capture_count = capture_count,
            .void_output = void_output,
        };

        const planned = rule.executeValue(fallback.allocator(), if (comptime @typeInfo(Parameter) == .pointer) &input else input) catch |err| switch (@as(anyerror, err)) {
            error.IndexOutOfBounds => return error.InvalidModule,
            error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
            else => unreachable,
        };

        switch (planned.status) {
            .Ready => {},
            .Unreachable => return error.UnreachableFlow,
            .Incomplete => return error.IncompleteFlow,
        }

        var size: Counts = undefined;

        inline for (@typeInfo(Counts).@"struct".field_names) |name| {
            @field(size, name) = std.math.cast(u32, @field(planned, name)) orelse return error.OutOfMemory;
        }

        if (size.statements() > std.math.maxInt(u32)) return error.OutOfMemory;

        for (planned.rows, 0..) |row, index| {
            rows[index] = .{
                .first = .{
                    .evaluations = row.evaluations,
                    .constants = row.constants,
                    .parallels = row.parallels,
                    .invocations = row.invocations,
                    .selections = row.selections,
                    .cases = row.cases,
                    .results = row.results,
                },
                .tag = row.tag,
            };
        }

        @memcpy(blocks.firsts[0..planned.block_firsts.len], planned.block_firsts);
        @memcpy(blocks.counts[0..planned.block_counts.len], planned.block_counts);

        return .{ .rows = rows, .blocks = shape.units.items(.block), .size = size, .implicit_return = planned.implicit_return };
    }
    pub fn root(self: Layout) u32 {
        return @intCast(self.rows.len - 1);
    }
    pub fn end(self: *const Layout, unit: u32) *const Counts {
        const next = @as(usize, unit) + 1;

        if (next == self.rows.len) return &self.size;

        // Placement records the successor on the first row of each run of inline units.
        const successor = if (self.blocks[next]) next else self.rows[next].tag;

        return &self.rows[successor].first;
    }
};
