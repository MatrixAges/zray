const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const Self = @This();

is_internal: bool = false,
namespace: ?[]const u8 = null,
name: []const u8,
id: ?ir.FunctionId = null,
input_type: ?ir.TypeId = null,
output_type: ?ir.TypeId = null,
mut_mask: u32 = 0,
intrinsic: ?Intrinsic.Operation = null,
pub const visibility_error = "privileged internal binding is restricted to system modules";

pub fn internalUse(self: Self, expressions: ir.ExpressionTable) ?zx.Span {
    const function = self.id.?;

    for (0..expressions.kinds.len) |index| {
        if (expressions.callee(index) == function) return expressions.at(index).span;
    }

    return null;
}

pub fn borrow(self: *const @This(), comptime Row: type) Row {
    var row: Row = undefined;

    row.id = if (self.id) |id| @backingInt(id) else null;
    row.input_type = if (self.input_type) |id| @backingInt(id) else null;
    row.output_type = if (self.output_type) |id| @backingInt(id) else null;
    row.intrinsic = if (self.intrinsic) |operation| @backingInt(operation) else null;

    if (@hasField(Row, "mut_mask")) row.mut_mask = self.mut_mask;
    if (@hasField(Row, "namespace")) row.namespace = self.namespace;
    if (@hasField(Row, "name")) row.name = self.name;

    return row;
}

pub fn takePublished(allocator: std.mem.Allocator, rows: anytype) std.mem.Allocator.Error![]const Self {
    const Row = std.meta.Elem(@TypeOf(rows));
    const result = try allocator.alloc(Self, rows.len);

    for (rows, result) |row, *slot| {
        slot.* = .{
            .name = row.name,
            .namespace = if (@hasField(Row, "namespace")) row.namespace else null,
            .id = publishedId(ir.FunctionId, row.id),
            .input_type = publishedId(ir.TypeId, row.input_type),
            .output_type = publishedId(ir.TypeId, row.output_type),
            .mut_mask = if (@hasField(Row, "mut_mask")) (if (@typeInfo(@FieldType(Row, "mut_mask")) == .optional) row.mut_mask orelse 0 else row.mut_mask) else 0,
            .intrinsic = if (@hasField(Row, "intrinsic")) publishedId(Intrinsic.Operation, row.intrinsic) else null,
        };
    }

    return result;
}

fn publishedId(comptime Id: type, value: anytype) ?Id {
    const raw = if (comptime @typeInfo(@TypeOf(value)) == .optional) value orelse return null else value;

    return @fromBackingInt(raw);
}

pub const Readable = struct {
    id: zx.memory.ReadColumn,
    input_type: zx.memory.ReadColumn,
    output_type: zx.memory.ReadColumn,
    mut_mask: zx.memory.ReadColumn,
    intrinsic: zx.memory.ReadColumn,
    pub fn borrowRows(rows: []const Self) Readable {
        const memory = zx.memory;

        return .{
            .id = memory.borrowOptionalU32Column("id", rows),
            .input_type = memory.borrowOptionalU32Column("input_type", rows),
            .output_type = memory.borrowOptionalU32Column("output_type", rows),
            .mut_mask = memory.borrowReadColumn(u32, "mut_mask", rows),
            .intrinsic = memory.borrowOptionalU8Column("intrinsic", rows),
        };
    }
    pub fn view(self: *const Readable, comptime Target: type) Target {
        var result: Target = undefined;

        inline for (@typeInfo(Target).@"struct".field_names) |name| {
            if (comptime std.mem.eql(u8, name, "count")) {
                @field(result, name) = self.id.count;
            } else if (comptime std.mem.eql(u8, name, "zx_origin")) {
                @field(result, name) = null;
            } else {
                @field(result, name) = zx.columns.pointer(@FieldType(Target, name), &@field(self, name));
            }
        }

        return result;
    }
};

const fields = .{ .name = "name", .namespace = "namespace", .id = "id", .input_type = "input_type", .output_type = "output_type", .mut_mask = "mut_mask", .intrinsic = "intrinsic" };

pub const Columns = zx.memory.ReadFields(fields);

pub fn borrowColumns(rows: []const Self) Columns {
    return zx.memory.borrowReadFields(fields, rows);
}

pub const member_fields = .{
    .names = "name",
    .namespaces = "namespace",
    .ids = "id",
    .inputs = "input_type",
    .outputs = "output_type",
    .mut_masks = "mut_mask",
    .intrinsics = "intrinsic",
};

pub fn appendJsonMembers(allocator: std.mem.Allocator, existing: []const Self) std.mem.Allocator.Error![]const Self {
    var list: std.ArrayList(Self) = .empty;

    try list.appendSlice(allocator, existing);

    for (Intrinsic.json_entries) |json_entry| {
        const present = for (list.items) |m| {
            if (std.mem.eql(u8, m.name, json_entry.name)) break true;
        } else false;

        if (!present) {
            try list.append(allocator, .{
                .name = try allocator.dupe(u8, json_entry.name),
                .id = null,
                .input_type = null,
                .output_type = null,
                .mut_mask = 0,
                .intrinsic = json_entry.op,
            });
        }
    }

    return list.items;
}

pub const Intrinsic = struct {
    pub const specifier = "std:utils";
    pub const utility_count: usize = 16;

    pub const Operation = enum(u8) {
        pick,
        omit,
        identity,
        isNil,
        isNotNil,
        head,
        last,
        take,
        takeRight,
        drop,
        dropRight,
        sum,
        min,
        max,
        clamp,
        inRange,
        createState,
        createSelector,
        createAction,
        createAdapter,
        createListener,
        createRef,
        createContext,
        configureState,
        useState,
        useReducer,
        useSelector,
        useDispatch,
        useMemo,
        useRef,
        useEffect,
        useContext,
        useEmit,
        capabilityHook,
        jsonDecode,
        jsonTryDecode,
        jsonEncode,
        jsonEncodePretty,
    };

    pub const JsonEntry = struct { name: []const u8, op: Operation };

    pub const json_entries = [_]JsonEntry{
        .{ .name = "decode", .op = .jsonDecode },
        .{ .name = "tryDecode", .op = .jsonTryDecode },
        .{ .name = "encode", .op = .jsonEncode },
        .{ .name = "encodePretty", .op = .jsonEncodePretty },
    };

    pub const exports: [utility_count]Self = blk: {
        var result: [utility_count]Self = undefined;

        for (std.enums.values(Operation)[0..utility_count], 0..) |field, index| {
            result[index] = .{ .name = @tagName(field), .intrinsic = field };
        }

        break :blk result;
    };
};
