const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;

fn viewScalar(allocator: ?std.mem.Allocator, item: anytype, comptime dupe_text: bool) std.mem.Allocator.Error!ir.ConstantValue {
    const kind = item.kind;

    return switch (kind) {
        .Integer => if (item.negative) .{ .negative_integer = item.integer } else .{ .integer = item.integer },
        .Float => .{ .float = item.floating },
        .String => .{ .string = if (dupe_text) try allocator.?.dupe(u8, item.text) else item.text },
        .Boolean => .{ .boolean = item.boolean },
        .EnumValue => .{ .enumeration = item.enumeration },
        else => unreachable,
    };
}

pub fn view(literal: anytype) ir.ConstantValue {
    return viewScalar(null, literal, false) catch unreachable;
}

pub fn viewAlloc(allocator: std.mem.Allocator, literal: anytype, comptime dupe_text: bool) std.mem.Allocator.Error!ir.ConstantValue {
    if (literal.kind != .List) return viewScalar(allocator, literal, dupe_text);
    if (literal.items.len == 0) return .{ .list = &.{} };

    const items = try allocator.alloc(ir.ConstantValue, literal.items.len);
    var initialized: usize = 0;

    errdefer {
        if (dupe_text) for (items[0..initialized]) |item| item.deinit(allocator);

        allocator.free(items);
    }

    for (literal.items, items) |item, *slot| {
        slot.* = try viewScalar(allocator, item, dupe_text);
        initialized += 1;
    }

    return .{ .list = items };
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
    const Tables = @FieldType(Input, "types");
    const View = @FieldType(Input, "exports");

    return struct {
        const Self = @This();

        base: @FieldType(Tables, "base"),
        delta: @FieldType(Tables, "delta"),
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
                .base = self.base,
                .delta = self.delta,
            };

            self.export_rows = Rows.borrow(exports);
            self.import_rows = Rows.borrow(imports);
            self.exports = self.export_rows.view(View);
            self.imports = self.import_rows.view(View);

            self.input = .{
                .types = self.tables,
                .exports = self.exports,
                .imports = self.imports,
            };
        }
    };
}
