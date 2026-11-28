const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const Types = @import("../types.zig");

pub fn create(types: *Types, value: zx.ir.TypeValue) zx.Error!zx.ir.TypeId {
    const generated = @import("generated_type_construction");
    const Input = @typeInfo(generated.Input).pointer.child;
    const Tables = @typeInfo(@FieldType(Input, "tables")).pointer.child;
    const Table = @typeInfo(@FieldType(Tables, "base")).pointer.child;
    const Candidate = @typeInfo(@FieldType(Input, "candidate")).pointer.child;
    const Fields = @typeInfo(@FieldType(Candidate, "fields")).pointer.child;

    const fields: Fields = .{
        .names = if (value == .object) value.object.names else &.{},
        .types = if (value == .object) value.object.types else &.{},
    };

    const base = zx.ir.TypeTable.borrow(Table, types.items.view());
    const empty = zx.ir.TypeTable.borrow(Table, .{});
    const tables: Tables = .{ .base = &base, .delta = &empty };
    const candidate = borrowCandidate(Candidate, value, &fields);
    const input: Input = .{ .tables = &tables, .candidate = &candidate };
    var arena = std.heap.ArenaAllocator.init(types.scratch orelse types.allocator);

    defer arena.deinit();

    const result = zx.columns.invoke(generated.executeValue, arena.allocator(), &input) catch |err| switch (err) {
        error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
        else => unreachable,
    };

    return commit(types, result, .{ .start = 0, .end = 0 }, value == .error_set);
}

pub fn commit(types: *Types, result: anytype, span: zx.Span, owns_names: bool) zx.Error!zx.ir.TypeId {
    if (result.diagnostic.message.len != 0) return report(types, span, result.diagnostic.code, result.diagnostic.message);

    const row = result.row orelse return @fromBackingInt(result.id);

    const delta: zx.ir.TypeTable = .{
        .kinds = &.{row.layout.kind},
        .first = &.{row.layout.first},
        .second = &.{row.layout.second},
        .labels = &.{row.label},
        .children = row.children,
        .field_types = row.fields.types,
        .field_names = row.fields.names,
        .names = row.names,
    };

    try @import("merging/commit.zig").appendConstructed(types.allocator, &types.items, delta, owns_names);

    return @fromBackingInt(result.id);
}

pub fn report(types: *Types, span: zx.Span, code: []const u8, message: []const u8) zx.Error {
    return types.reporter.fail(
        std.meta.stringToEnum(@FieldType(zx.Diagnostic, "code"), code) orelse unreachable,
        span,
        if (types.scratch != null) try types.allocator.dupe(u8, message) else message,
    );
}

fn borrowCandidate(comptime Candidate: type, value: ir.TypeValue, fields: @FieldType(Candidate, "fields")) Candidate {
    return .{
        .kind = switch (value) {
            .scalar => .Scalar,
            .object => .Object,
            .optional => .Optional,
            .list => .List,
            .task => .Task,
            .tuple => .Tuple,
            .error_set => .ErrorSet,
            .enumeration => .Enumeration,
            .native_reference => .NativeReference,
        },
        .first = switch (value) {
            .scalar => |scalar| @intCast(@backingInt(scalar)),
            .optional, .list => |child| @backingInt(child),
            .task => |task| @backingInt(task.result),
            else => 0,
        },
        .second = if (value == .task) @backingInt(value.task.errors) else 0,
        .label = value.nominalName() orelse "",
        .children = if (value == .tuple) @as([*]const u32, @ptrCast(value.tuple.ptr))[0..value.tuple.len] else &.{},
        .fields = fields,
        .names = switch (value) {
            .error_set => |names| names,
            .enumeration => |entry| entry.members,
            else => &.{},
        },
    };
}
