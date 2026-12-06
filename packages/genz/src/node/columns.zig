const std = @import("std");
const zx = @import("zx");
const view = @import("view.zig");

pub fn Columns(comptime Value: type, comptime Layout: type, comptime path: []const u8) type {
    if (@typeInfo(Value) != .@"struct") {
        const Element = if (Value == void) void else Schema.element(Layout, path);

        return Scalar(Value, Element);
    }

    const names = @typeInfo(Value).@"struct".field_names;

    const Fields = blk: {
        var types: [names.len]type = undefined;

        for (names, &types) |name, *target| {
            const field = if (path.len == 0) name else path ++ "_" ++ name;

            target.* = Columns(@FieldType(Value, name), Layout, field);
        }

        break :blk @Struct(.auto, null, names, &types, &@splat(.{}));
    };

    return struct {
        const Self = @This();
        fields: Fields,
        pub fn init() Self {
            var result: Self = undefined;

            inline for (names) |name| @field(result.fields, name) = .init();

            return result;
        }
        pub fn reserve(self: *Self, allocator: std.mem.Allocator, additional: usize) std.mem.Allocator.Error!void {
            inline for (names) |name| try @field(self.fields, name).reserve(allocator, additional);
        }

        pub fn append(self: *Self, value: Value) void {
            inline for (names) |name| @field(self.fields, name).append(@field(value, name));
        }
        pub fn get(self: *const Self, index: usize) Value {
            var result: Value = undefined;

            inline for (names) |name| @field(result, name) = @field(self.fields, name).get(index);

            return result;
        }
        pub fn count(self: *const Self) usize {
            return @field(self.fields, names[0]).count();
        }
    };
}

fn Scalar(comptime Value: type, comptime Element: type) type {
    comptime view.compatible(Value, Element);

    return struct {
        const Self = @This();

        values: std.ArrayList(Element) = .empty,
        pub fn init() Self {
            return .{};
        }
        pub fn reserve(self: *Self, allocator: std.mem.Allocator, additional: usize) std.mem.Allocator.Error!void {
            try self.values.ensureUnusedCapacity(allocator, additional);
        }

        pub fn append(self: *Self, value: Value) void {
            self.values.appendAssumeCapacity(if (Value == Element) value else @as(*const Element, @ptrCast(&value)).*);
        }

        pub fn get(self: *const Self, index: usize) Value {
            const item = &self.values.items[index];

            return if (Value == Element) item.* else @as(*const Value, @ptrCast(item)).*;
        }
        pub fn count(self: *const Self) usize {
            return self.values.items.len;
        }
    };
}

pub const Schema = struct {
    const printer = zx.facade.OperationWith(@import("generated_host_facade"), "PrinterSelection", "printer_selection", .{ .wrap_out = true });
    pub const Ast = zx.facade.DerefOne(std.meta.Elem(@FieldType(zx.facade.DerefOne(printer.Input), "ast")));
    pub const Expressions = table("expressions");
    pub const Statements = table("statements");
    pub const Declarations = table("declarations");
    pub const Fields = table("fields");
    pub const Arms = table("arms");

    fn table(comptime name: []const u8) type {
        return zx.facade.DerefField(Ast, name);
    }
    pub fn element(comptime Layout: type, comptime name: []const u8) type {
        return std.meta.Elem(@FieldType(Layout, name));
    }
    /// Dense payload groups follow the numeric tags of the Source layout.
    pub fn payloadNames(comptime NativeTag: type, comptime Tag: type) [@typeInfo(Tag).@"enum".field_names.len][:0]const u8 {
        @setEvalBranchQuota(100_000);

        const native = @typeInfo(NativeTag).@"enum".field_names;
        const canonical = @typeInfo(Tag).@"enum".field_names;

        if (native.len != canonical.len) @compileError("AST payloads do not match the Source tags");

        var names: [canonical.len][:0]const u8 = undefined;

        for (canonical, &names, 0..) |name, *result, index| {
            if (@backingInt(@field(Tag, name)) != index) @compileError("AST payload tags must be dense");

            result.* = for (native) |field| {
                if (std.mem.eql(u8, view.pascal(field), name)) break field;
            } else @compileError("Source AST tag has no native constructor: " ++ name);
        }

        return names;
    }
};

pub fn Rows(comptime Row: type, comptime Layout: type) type {
    return struct {
        const Self = @This();
        const NativeTag = std.meta.Tag(Row);
        const Tag = Schema.element(Layout, "tags");
        const names = &Schema.payloadNames(NativeTag, Tag);

        const Payloads = blk: {
            var types: [names.len]type = undefined;

            for (names, &types) |name, *target| target.* = Columns(@FieldType(Row, name), Layout, name);

            break :blk @Struct(.auto, null, names, &types, &@splat(.{}));
        };
        tags: std.ArrayList(Tag) = .empty,
        offsets: std.ArrayList(u32) = .empty,
        payloads: Payloads,
        pub fn init() Self {
            var result: Self = .{ .payloads = undefined };

            inline for (names) |name| @field(result.payloads, name) = .init();

            return result;
        }
        pub fn append(self: *Self, allocator: std.mem.Allocator, value: Row) std.mem.Allocator.Error!u32 {
            const id: u32 = @intCast(self.tags.items.len);

            try self.reserveHeaders(allocator, 1);
            try self.appendAssumeHeaderCapacity(allocator, value);

            return id;
        }
        pub fn reserveHeaders(self: *Self, allocator: std.mem.Allocator, additional: usize) std.mem.Allocator.Error!void {
            if (additional > std.math.maxInt(u32) - self.tags.items.len) return error.OutOfMemory;
            try self.tags.ensureUnusedCapacity(allocator, additional);
            try self.offsets.ensureUnusedCapacity(allocator, additional);
        }
        pub fn appendAssumeHeaderCapacity(self: *Self, allocator: std.mem.Allocator, value: Row) std.mem.Allocator.Error!void {
            switch (value) {
                inline else => |payload, selected| {
                    const name = @tagName(selected);
                    const tag = @field(Tag, view.pascal(name));
                    const items = &@field(self.payloads, name);
                    const index: u32 = @intCast(items.count());

                    try items.reserve(allocator, 1);

                    items.append(payload);
                    self.tags.appendAssumeCapacity(tag);
                    self.offsets.appendAssumeCapacity(index);
                },
            }
        }

        pub fn get(self: *const Self, id: u32) Row {
            const offset = self.offsets.items[id];

            return switch (self.tags.items[id]) {
                inline else => |tag| row: {
                    const name = names[@backingInt(tag)];

                    break :row @unionInit(Row, name, @field(self.payloads, name).get(offset));
                },
            };
        }
    };
}
