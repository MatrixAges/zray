const std = @import("std");
const zx = @import("zx");
const History = @import("../../history.zig");
const State = @import("../state.zig");

pub fn Live(comptime Input: type) type {
    const Layout = std.meta.Child(@FieldType(Input, "layout"));

    return struct {
        types: zx.ir.TypeTable,
        origins: History.OriginTable,
        tables: std.meta.Child(@FieldType(Input, "tables")) = undefined,
        extent: std.meta.Child(@FieldType(Input, "extent")) = undefined,
        pub fn view(self: *@This(), state: *const State) Input {
            self.tables = .{ .types = std.mem.asBytes(&self.types), .origins = std.mem.asBytes(&self.origins) };
            self.extent = .{ .functions = state.functions.count(), .native_modules = state.native_modules.count(), .initializers = state.initializers.items.len, .libraries = state.libraries.count() };

            return .{
                .tables = &self.tables,
                .layout = &comptime Layout{
                    .types = columns(@FieldType(Layout, "types"), zx.ir.TypeStorage, zx.ir.TypeTable),
                    .origins = columns(@FieldType(Layout, "origins"), History.OriginStorage, History.OriginTable),
                },
                .extent = &self.extent,
            };
        }
    };
}

fn columns(comptime Target: type, comptime Storage: type, comptime Table: type) Target {
    return comptime view: {
        const fields = @typeInfo(Storage).@"struct".field_names;
        var result: [fields.len]std.meta.Elem(Target) = undefined;
        const Column = std.meta.Child(std.meta.Elem(Target));

        for (fields, &result) |name, *column| {
            const Item = std.meta.Elem(@FieldType(Table, name));

            if (Item != u8 and Item != u32 and Item != []const u8) @compileError("unsupported history column type");

            column.* = &Column{ .offset = @offsetOf(Table, name), .width = @sizeOf(Item), .text = Item == []const u8 };
        }

        const layout = result;

        break :view &layout;
    };
}
