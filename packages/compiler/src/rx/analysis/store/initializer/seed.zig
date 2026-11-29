const std = @import("std");
const zx = @import("zx");
const Declarations = @import("../../project/prepare.zig").Declarations;
const State = @import("../initializer.zig").State;
const Layout = @import("../initializer.zig").Layout;
const ir = zx.ir;
const Value = @import("../initializer.zig").Value;

pub fn run(state: *State) std.mem.Allocator.Error!Value {
    const options = state.options;
    var ranges = Fields.init(&options.layout, options.first);

    try state.prepare(ranges.count, true);

    var cursor: usize = 0;
    var invalid_link = false;

    while (ranges.next()) |range| {
        for (range.first..range.end, cursor..) |row, position| {
            const attributes = Declarations.seedAttributes(options.layout.field(row), .Field);

            try state.openField(row, attributes.first, attributes.second.?);

            defer state.releaseField();

            if (!try state.compileField()) return .{ .diagnostic = state.diagnostic.? };
            try state.recordField(position, true);
            if (!invalid_link) invalid_link = !try state.linkField(position);
        }

        cursor += range.end - range.first;
    }

    publish(state, invalid_link) catch |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;

        return .{ .diagnostic = try state.report() };
    };

    return .{ .program = state.program };
}

fn publish(state: *State, invalid_link: bool) @import("zx").Error!void {
    try state.resolveType();
    if (invalid_link) return state.invalidLink();

    const root = try appendObject(state);

    try state.finishProgram(root);
    try state.analyzeOwnership();
    try state.verifyProgram();
}

const Fields = struct {
    const Self = @This();
    const Range = struct { first: usize, end: usize, next: ?u32 };
    layout: *const Layout,
    count: usize,
    range: Range,
    fn init(layout: *const Layout, first: u32) Self {
        var count: usize = 0;
        var fragment: ?u32 = first;

        while (fragment) |row| : (fragment = layout.next[row]) {
            count += @intCast(layout.offsets[row + 1] - layout.offsets[row]);
        }

        return .{ .layout = layout, .count = count, .range = fieldRun(layout, first) };
    }
    fn next(self: *Self) ?Range {
        while (self.range.first == self.range.end) {
            const fragment = self.range.next orelse return null;

            self.range = fieldRun(self.layout, fragment);
        }

        const range = self.range;

        self.range.first = range.end;

        return range;
    }
    fn fieldRun(layout: *const Layout, row: usize) Range {
        return .{ .first = @intCast(layout.offsets[row]), .end = @intCast(layout.offsets[row + 1]), .next = layout.next[row] };
    }
};

fn appendObject(state: *State) std.mem.Allocator.Error!ir.ExprId {
    const storage = &state.builder.expressions;
    const count = state.evaluation.len;
    const canonical = state.table.?.get(state.output).object.names;

    try storage.reserveObject(state.builder.allocator, count, count);

    const positions = storage.object_field_indices.unusedCapacitySlice()[0..count];
    const payload = ir.ExpressionStorage.aggregate_payload.objectHeader(storage, count, count);

    for (state.names, positions) |name, *position| position.* = @intCast(std.sort.binarySearch([]const u8, canonical, name, compare).?);

    storage.object_field_indices.items.len += count;

    storage.object_field_values.appendSliceAssumeCapacity(state.evaluation);
    storage.object_evaluation_values.appendSliceAssumeCapacity(state.evaluation);

    return @fromBackingInt(storage.appendHeader(.Object, payload, state.output, State.span));
}

fn compare(left: []const u8, right: []const u8) std.math.Order {
    return std.mem.order(u8, left, right);
}

const Store = @import("../../store.zig");
const Initializer = @import("frontend").project.SourceStoreInitializer.Borrowed;
const SelectionError = std.mem.Allocator.Error || error{InvalidAnalysis};

pub fn collectInitializers(allocator: std.mem.Allocator, temp: std.mem.Allocator, definitions: []const Store.Definition, program: *const zx.ir.Program, exported: []const @import("frontend").project.FunctionImport) SelectionError![]const Initializer {
    const members = try temp.alloc(u32, exported.len);
    var length: usize = 0;

    for (exported) |member| {
        if (member.intrinsic != null) continue;

        members[length] = if (member.id) |id| @backingInt(id) else std.math.maxInt(u32);
        length += 1;
    }

    var initializers: std.ArrayList(Initializer) = .empty;

    errdefer initializers.deinit(allocator);

    try selectInitializers(allocator, definitions, program, members[0..length], &initializers);

    return initializers.items;
}

fn selectInitializers(allocator: std.mem.Allocator, definitions: []const Store.Definition, program: *const zx.ir.Program, ids: []const u32, output: *std.ArrayList(Initializer)) SelectionError!void {
    for (definitions) |*definition| for (definition.objects) |*object| {
        if (try initializerNeeded(program, ids, object.identity)) try output.append(allocator, Store.borrowInitializer(definition, object));
    };
}

fn initializerNeeded(program: *const zx.ir.Program, ids: []const u32, identity: []const u8) error{InvalidAnalysis}!bool {
    for (program.stores.paths) |path| if (std.mem.eql(u8, path, identity)) return true;

    for (ids) |id| {
        if (id >= program.functions.count()) return error.InvalidAnalysis;
        for (program.functions.stores[id].paths) |path| if (std.mem.eql(u8, path, identity)) return true;
    }

    return false;
}
