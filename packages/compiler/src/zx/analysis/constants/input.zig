const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;

pub fn marshal(comptime Table: type, allocator: std.mem.Allocator, constants: []const ir.Constant) std.mem.Allocator.Error!?*const Table {
    const rule = zx.facade.OperationWith(@import("generated_frontend_modules_facade"), "ConstantInput", "constant_input", .{ .wrap_out = true });
    const rows = Rows.borrow(constants);
    const input = rows.view(std.meta.Child(rule.Input));

    const table = rule.executeIn(allocator, &input) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
        else => unreachable,
    };

    return if (table) |published| zx.columns.pointer(*const Table, published) else null;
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
