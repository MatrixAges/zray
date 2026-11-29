const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;

pub fn marshal(comptime Table: type, allocator: std.mem.Allocator, constants: []const ir.Constant) std.mem.Allocator.Error!?*const Table {
    if (constants.len == 0) return null;

    const Literal = std.meta.Child(std.meta.Child(@FieldType(Table, "values")));
    const names = try allocator.alloc([]const u8, constants.len);

    errdefer allocator.free(names);

    const values = try allocator.alloc(*const Literal, constants.len);

    errdefer allocator.free(values);

    const literals = try allocator.alloc(Literal, constants.len);

    errdefer allocator.free(literals);

    for (constants, names, values, literals) |constant, *name, *slot, *literal| {
        name.* = constant.name;
        literal.* = borrow(Literal, constant);
        slot.* = literal;
    }

    const table = try allocator.create(Table);

    table.* = .{ .names = names, .values = values };

    return table;
}

pub const borrow = ir.Constant.borrow;

pub fn nativeValid(types: ir.TypeTable, constants: []const ir.Constant) bool {
    const program = ir.Program{ .file_name = "", .types = types, .symbols = .{}, .expressions = .{}, .input_type = @fromBackingInt(0), .output_type = @fromBackingInt(0), .body = .{} };

    for (constants, 0..) |constant, index| {
        if (constant.name.len == 0) return false;

        for (constants[0..index]) |previous| {
            if (std.mem.eql(u8, constant.name, previous.name)) return false;
        }

        const expression = ir.ExpressionRow{ .type_id = constant.type_id, .span = .{ .start = 0, .end = 0 }, .value = value(@FieldType(ir.ExpressionRow, "value"), constant.value) };

        if (!@import("../../ir/seed_expression_rules.zig").validate(program, expression, 0)) return false;
    }

    return true;
}

pub fn value(comptime T: type, literal: ir.ConstantValue) T {
    return switch (literal) {
        .enumeration => |index| @unionInit(T, "enum_value", index),
        inline else => |payload, tag| @unionInit(T, @tagName(tag), payload),
    };
}

pub fn copy(allocator: std.mem.Allocator, source: ir.Constant) std.mem.Allocator.Error!ir.Constant {
    var result = source;

    result.name = try allocator.dupe(u8, source.name);

    errdefer allocator.free(result.name);

    if (source.value == .string) result.value.string = try allocator.dupe(u8, source.value.string);

    return result;
}

pub fn own(allocator: std.mem.Allocator, literal: anytype) std.mem.Allocator.Error!ir.ConstantValue {
    var result = view(literal);

    if (result == .string) result.string = try allocator.dupe(u8, result.string);

    return result;
}

pub fn view(literal: anytype) ir.ConstantValue {
    return switch (literal.kind) {
        .Integer => if (literal.negative) .{ .negative_integer = literal.integer } else .{ .integer = literal.integer },
        .Float => .{ .float = literal.floating },
        .String => .{ .string = literal.text },
        .Boolean => .{ .boolean = literal.boolean },
        .EnumValue => .{ .enumeration = literal.enumeration },
        else => unreachable,
    };
}

const fields = .{ .names = "name", .types = "type_id", .values = "value" };

pub const Rows = struct {
    columns: zx.memory.ReadFields(fields),
    pub fn borrow(source: []const ir.Constant) Rows {
        return .{ .columns = zx.memory.borrowReadFields(fields, source) };
    }
    pub fn view(self: *const Rows, comptime Target: type) Target {
        return self.columns.bind(Target);
    }
};

pub fn Pair(comptime Input: type) type {
    const Tables = std.meta.Child(@FieldType(Input, "types"));
    const View = std.meta.Child(@FieldType(Input, "exports"));

    return struct {
        const Self = @This();

        base: std.meta.Child(@FieldType(Tables, "base")),
        delta: std.meta.Child(@FieldType(Tables, "delta")),
        tables: Tables,
        export_rows: Rows,
        import_rows: Rows,
        exports: View,
        imports: View,
        input: Input,
        pub fn init(self: *Self, types: ir.TypeTable, exports: []const ir.Constant, imports: []const ir.Constant) void {
            self.base = ir.TypeTable.borrow(@TypeOf(self.base), types);
            self.delta = ir.TypeTable.borrow(@TypeOf(self.delta), .{});
            self.tables = .{ .base = &self.base, .delta = &self.delta };
            self.export_rows = Rows.borrow(exports);
            self.import_rows = Rows.borrow(imports);
            self.exports = self.export_rows.view(View);
            self.imports = self.import_rows.view(View);
            self.input = .{ .types = &self.tables, .exports = &self.exports, .imports = &self.imports };
        }
    };
}
