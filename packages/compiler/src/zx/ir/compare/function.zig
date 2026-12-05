const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;

pub fn range(comptime Target: type, earlier: *const ir.FunctionTable, current: *const ir.FunctionStorage, first: usize, end: usize) Target {
    return .{
        .earlier = std.mem.asBytes(earlier),
        .current = std.mem.asBytes(current),
        .first = first,
        .end = end,
        .layout = Projection.layout(std.meta.Child(@FieldType(Target, "layout"))),
    };
}

pub const Projection = struct {
    const Mode = enum { initializer, body, header };

    fn layout(comptime Target: type) *const Target {
        return comptime &Target{
            .headers = describe(@FieldType(Target, "headers"), ir.FunctionTable, .header),
            .bodies = groups(@FieldType(Target, "bodies"), .body),
            .contract = contractLayout(std.meta.Child(@FieldType(Target, "contract"))),
        };
    }

    pub fn groups(comptime Target: type, comptime mode: Mode) Target {
        const Group = std.meta.Child(std.meta.Elem(Target));

        return comptime values: {
            var output: [body_groups.len]std.meta.Elem(Target) = undefined;

            for (body_groups, 0..) |group, index| {
                output[index] = &Group{
                    .earlier = @offsetOf(ir.FunctionTable, group[1]),
                    .current = storageOffset(group[1]),
                    .width = @sizeOf(group[0]),
                    .columns = describe(@FieldType(Group, "columns"), group[0], mode),
                    .mapped_offset = if (mode == .initializer and (group[0] == ir.SymbolTable or group[0] == ir.ExpressionTable))
                        @offsetOf(group[0], "types")
                    else
                        null,
                };
            }

            const groups_view = output;

            break :values &groups_view;
        };
    }

    fn describe(comptime Target: type, comptime Table: type, comptime mode: Mode) Target {
        @setEvalBranchQuota(100_000);

        return comptime values: {
            const fields = @typeInfo(Table).@"struct".field_names;
            var columns: [fields.len]std.meta.Elem(Target) = undefined;
            const Column = std.meta.Child(std.meta.Elem(Target));
            const Storage = @FieldType(Column, "storage");
            var count: usize = 0;

            for (fields) |name| {
                if (!included(mode, Table, name)) continue;

                const Element = std.meta.Elem(@FieldType(Table, name));
                const storage = classify(Storage, Element);

                columns[count] = &Column{
                    .offset = @offsetOf(Table, name),
                    .current = if (mode == .header) storageOffset(name) else 0,
                    .width = @sizeOf(Element),
                    .mask = if (storage == .Tags) tagMask(Element) else 0,
                    .storage = storage,
                };

                count += 1;
            }

            const layout_columns = columns[0..count].*;

            break :values &layout_columns;
        };
    }

    fn storageOffset(comptime name: []const u8) usize {
        const List = @FieldType(ir.FunctionStorage, name);

        comptime std.debug.assert(std.meta.Elem(@FieldType(ir.FunctionTable, name)) == std.meta.Elem(@FieldType(List, "items")));

        return @offsetOf(ir.FunctionStorage, name) + @offsetOf(List, "items");
    }
    fn tagMask(comptime Element: type) u8 {
        return std.math.maxInt(@Int(.unsigned, @bitSizeOf(Element)));
    }

    fn included(comptime mode: Mode, comptime Table: type, comptime name: []const u8) bool {
        if (mode == .header) {
            if (@typeInfo(@FieldType(Table, name)) != .pointer) return false;

            const Element = @typeInfo(std.meta.Elem(@FieldType(Table, name)));

            return Element != .pointer or Element.pointer.size != .one;
        }

        if (Table == ir.ContractTable) return !std.mem.eql(u8, name, "symbols") and !std.mem.eql(u8, name, "expressions");
        if (mode == .initializer and (Table == ir.SymbolTable or Table == ir.ExpressionTable)) return !std.mem.eql(u8, name, "types");

        return true;
    }

    fn classify(comptime Storage: type, comptime Element: type) Storage {
        return switch (Element) {
            u32, u64, f64 => .Bytes,
            ?u32 => .OptionalIds,
            []const u8 => .Texts,
            ?[]const u8 => .OptionalTexts,
            []const []const u8 => .TextLists,
            ?[]const []const u8 => .OptionalTextLists,
            ?[]const ?[]const u8 => if (@sizeOf(Element) == @sizeOf(?[]const u8)) .OptionalInputLists else @compileError("Unsupported optional text list layout"),
            else => switch (@typeInfo(Element)) {
                .bool, .@"enum" => if (@sizeOf(Element) == 1 and @bitSizeOf(Element) <= 8) .Tags else @compileError("Unsupported tag column layout"),
                else => @compileError("Unsupported IR column type " ++ @typeName(Element)),
            },
        };
    }
    pub const body_groups = .{
        .{ ir.StoreTable, "stores" },
        .{ ir.SymbolTable, "symbols" },
        .{ ir.ExpressionTable, "expressions" },
        .{ ir.ControlTable, "control" },
        .{ ir.ContractTable, "contracts" },
    };
    pub fn contractLayout(comptime ContractLayout: type) *const ContractLayout {
        const ColumnLayout = @FieldType(ContractLayout, "symbol_columns");

        return comptime &ContractLayout{
            .symbols = @offsetOf(ir.ContractTable, "symbols"),
            .expressions = @offsetOf(ir.ContractTable, "expressions"),
            .pointer_size = @sizeOf(*const ir.SymbolTable),
            .symbol_size = @sizeOf(ir.SymbolTable),
            .expression_size = @sizeOf(ir.ExpressionTable),
            .symbol_columns = describe(ColumnLayout, ir.SymbolTable, .body),
            .expression_columns = describe(ColumnLayout, ir.ExpressionTable, .body),
        };
    }
};

pub fn LinkedView(comptime Functions: type) type {
    const Part = std.meta.Child(@FieldType(Functions, "prefix"));
    const Headers = std.meta.Child(@FieldType(Part, "headers"));
    const ExternalHeaders = if (@typeInfo(@FieldType(Headers, "external")) == .pointer) std.meta.Child(@FieldType(Headers, "external")) else @FieldType(Headers, "external");

    return struct {
        prefix_headers: Headers,
        prefix_external: ExternalHeaders,
        local_headers: Headers,
        local_external: ExternalHeaders,
        prefix: Part,
        local: Part,
        input: Functions,
        pub fn init(self: *@This(), prefix: *const ir.FunctionTable, local: *const ir.FunctionStorage) void {
            ir.FunctionTable.bind(Headers, &self.prefix_headers, &self.prefix_external, prefix);
            ir.FunctionTable.bind(Headers, &self.local_headers, &self.local_external, local);

            self.prefix = .{ .headers = &self.prefix_headers, .table = std.mem.asBytes(prefix), .stored = false };
            self.local = .{ .headers = &self.local_headers, .table = std.mem.asBytes(local), .stored = true };

            self.input = .{
                .prefix = &self.prefix,
                .local = &self.local,
                .groups = Projection.groups(@FieldType(Functions, "groups"), .body),
                .contract_layout = Projection.contractLayout(std.meta.Child(@FieldType(Functions, "contract_layout"))),
            };
        }
    };
}
