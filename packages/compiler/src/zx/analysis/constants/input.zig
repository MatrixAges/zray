const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;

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

fn ptrOrVal(comptime T: type, value: anytype) T {
    return if (comptime @typeInfo(T) == .pointer and @typeInfo(T).pointer.size == .one) value else value.*;
}

pub fn Pair(comptime Input: type) type {
    const Tables = zx.facade.DerefOne(@FieldType(Input, "types"));
    const View = zx.facade.DerefOne(@FieldType(Input, "exports"));

    return struct {
        const Self = @This();

        base: zx.facade.DerefOne(@FieldType(Tables, "base")),
        delta: zx.facade.DerefOne(@FieldType(Tables, "delta")),
        tables: Tables,
        export_rows: Rows,
        import_rows: Rows,
        exports: View,
        imports: View,
        input: Input,
        pub fn init(self: *Self, types: ir.TypeTable, exports: []const ir.Constant, imports: []const ir.Constant) void {
            self.base = ir.TypeTable.borrow(@TypeOf(self.base), types);
            self.delta = ir.TypeTable.borrow(@TypeOf(self.delta), .{});

            self.tables = .{
                .base = ptrOrVal(@FieldType(Tables, "base"), &self.base),
                .delta = ptrOrVal(@FieldType(Tables, "delta"), &self.delta),
            };

            self.export_rows = Rows.borrow(exports);
            self.import_rows = Rows.borrow(imports);
            self.exports = self.export_rows.view(View);
            self.imports = self.import_rows.view(View);

            self.input = .{
                .types = ptrOrVal(@FieldType(Input, "types"), &self.tables),
                .exports = ptrOrVal(@FieldType(Input, "exports"), &self.exports),
                .imports = ptrOrVal(@FieldType(Input, "imports"), &self.imports),
            };
        }
    };
}
