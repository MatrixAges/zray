const std = @import("std");
const Layouts = @import("../ir.zig").Layouts;
const columns = @import("../columns.zig");
const ir = @import("../ir.zig");
const Self = @This();

files: []const []const u8 = &.{},
input_types: []const u32 = &.{},
output_types: []const u32 = &.{},
ownership: []const ir.SymbolTable.Ownership = &.{},
store_modes: []const ir.StoreMode = &.{},
contracts: []const *const ir.ContractTable = &.{},
symbols: []const *const ir.SymbolTable = &.{},
expressions: []const *const ir.ExpressionTable = &.{},
control: []const *const ir.ControlTable = &.{},
roots: []const ?u32 = &.{},
stores: []const *const ir.StoreTable = &.{},
externals: []const ?u32 = &.{},
external: ir.ExternalTable = .{},

pub const hot_fields = .{
    "files",
    "input_types",
    "output_types",
    "ownership",
    "store_modes",
    "contracts",
    "symbols",
    "expressions",
    "control",
    "roots",
    "stores",
    "externals",
};

comptime {
    if (Layouts != void) @import("../columns.zig").checkLayout(Layouts.Complete, Self, false);
}

pub fn count(self: Self) usize {
    return self.files.len;
}

pub fn readExternal(self: Self, index: usize) ?ir.External {
    const ext = self.externals[index] orelse return null;

    return self.external.at(ext);
}

pub fn at(self: Self, index: usize) ir.Function {
    const signature = ir.SignatureTable.read(&self, index);

    return .{
        .file_name = signature.file_name,
        .input_type = signature.input_type,
        .output_type = signature.output_type,
        .output_ownership = signature.output_ownership,
        .store_mode = self.store_modes[index],
        .contracts = self.contracts[index].*,
        .external = signature.external,
        .symbols = self.symbols[index].*,
        .expressions = self.expressions[index].*,
        .body = self.controlAt(index),
        .stores = self.stores[index].*,
    };
}

pub fn controlAt(self: *const Self, index: usize) ir.ControlBody {
    return .{
        .control = self.control[index],
        .root = if (self.roots[index]) |id| @fromBackingInt(id) else null,
    };
}

pub fn prefix(self: Self, len: usize) Self {
    var result: Self = .{};

    inline for (hot_fields) |name| @field(result, name) = @field(self, name)[0..len];

    result.external = self.external;

    return result;
}

pub fn suffix(self: Self, first: usize) Self {
    var result: Self = .{};

    inline for (hot_fields) |name| @field(result, name) = @field(self, name)[first..];

    result.external = self.external;

    return result;
}

pub fn validStructure(self: Self) bool {
    if (self.count() > std.math.maxInt(u32)) return false;

    inline for (hot_fields) |name| {
        if (@field(self, name).len != self.count()) return false;
    }

    if (!self.external.validStructure()) return false;

    for (self.externals) |slot| {
        if (slot) |index| if (index >= self.external.count()) return false;
    }

    return true;
}

pub fn bind(comptime Target: type, target: *Target, ext_target: *@import("../facade_view.zig").Deref(@FieldType(Target, "external")), source: anytype) void {
    const deref = @import("../facade_view.zig");

    ext_target.* = ir.ExternalTable.borrow(deref.Deref(@FieldType(Target, "external")), &source.external);

    inline for (@typeInfo(Target).@"struct".field_names) |name| {
        if (comptime std.mem.eql(u8, name, "external")) {
            @field(target, name) = if (@typeInfo(@FieldType(Target, "external")) == .pointer) ext_target else ext_target.*;
        } else if (comptime std.mem.eql(u8, name, "zx_origin")) {
            @field(target, name) = null;
        } else {
            const column = @field(source, name);

            const values = if (@typeInfo(@TypeOf(column)) == .pointer)
                column

            else
                @as([]const std.meta.Elem(@TypeOf(column.items)), column.items);

            const Field = @FieldType(Target, name);

            if (comptime needsPointerSliceAlloc(Field, @TypeOf(values))) {
                @compileError("ir.FunctionTable.bind requires bindAlloc for pointer-to-struct table slice field '" ++ name ++ "'");
            }

            @field(target, name) = columns.slice(Field, values);
        }
    }
}

pub fn bindAlloc(comptime Target: type, allocator: std.mem.Allocator, target: *Target, ext_target: *@import("../facade_view.zig").Deref(@FieldType(Target, "external")), source: anytype) std.mem.Allocator.Error!void {
    const deref = @import("../facade_view.zig");

    ext_target.* = ir.ExternalTable.borrow(deref.Deref(@FieldType(Target, "external")), &source.external);

    inline for (@typeInfo(Target).@"struct".field_names) |name| {
        if (comptime std.mem.eql(u8, name, "external")) {
            @field(target, name) = if (@typeInfo(@FieldType(Target, "external")) == .pointer) ext_target else ext_target.*;
        } else if (comptime std.mem.eql(u8, name, "zx_origin")) {
            @field(target, name) = null;
        } else {
            const column = @field(source, name);

            const values = if (@typeInfo(@TypeOf(column)) == .pointer)
                column

            else
                @as([]const std.meta.Elem(@TypeOf(column.items)), column.items);

            const Field = @FieldType(Target, name);

            @field(target, name) = if (comptime needsPointerSliceAlloc(Field, @TypeOf(values)))
                try columns.pointers(Field, allocator, values)
            else
                columns.slice(Field, values);
        }
    }
}

fn needsPointerSliceAlloc(comptime Field: type, comptime Source: type) bool {
    const field_info = @typeInfo(Field);
    const value_info = @typeInfo(Source);

    return field_info == .pointer and field_info.pointer.size == .slice and
        value_info == .pointer and value_info.pointer.size == .slice and

        @typeInfo(field_info.pointer.child) == .@"struct" and
        @typeInfo(value_info.pointer.child) == .pointer;
}

pub fn snapshot(self: Self, allocator: std.mem.Allocator) std.mem.Allocator.Error!Self {
    var result: Self = .{};

    copy: {
        inline for (hot_fields) |name| {
            const source = @field(self, name);

            @field(result, name) = allocator.dupe(std.meta.Elem(@TypeOf(source)), source) catch break :copy;
        }

        result.external = self.external.snapshot(allocator) catch break :copy;

        return result;
    }

    inline for (hot_fields) |name| allocator.free(@field(result, name));

    return error.OutOfMemory;
}

pub fn get(self: Self, id: ir.FunctionId) ir.Function {
    return self.at(@backingInt(id));
}

pub fn fromValues(allocator: std.mem.Allocator, values: []const ir.Function) std.mem.Allocator.Error!Self {
    var storage: @import("storage.zig") = .{};

    errdefer storage.deinit(allocator);

    for (values) |value| try storage.append(allocator, value);

    return storage.finish(allocator);
}

pub const View = struct {
    signature: ir.Signature,
    store_mode: ir.StoreMode,
    body: ir.ControlBody,
    symbols: *const ir.SymbolTable,
    expressions: *const ir.ExpressionTable,
    contracts: *const ir.ContractTable,
    stores: *const ir.StoreTable,
    pub fn at(table: *const ir.FunctionTable, index: usize) View {
        return .{
            .signature = ir.SignatureTable.read(table, index),
            .store_mode = table.store_modes[index],
            .body = table.controlAt(index),
            .symbols = table.symbols[index],
            .expressions = table.expressions[index],
            .contracts = table.contracts[index],
            .stores = table.stores[index],
        };
    }

    pub fn borrow(source: anytype) View {
        return .{
            .signature = .{
                .file_name = source.file_name,
                .input_type = source.input_type,
                .output_type = source.output_type,
                .output_ownership = source.output_ownership,
                .external = if (@hasField(@TypeOf(source.*), "external")) source.external else null,
            },
            .store_mode = source.store_mode,
            .body = source.body,
            .symbols = &source.symbols,
            .expressions = &source.expressions,
            .contracts = &source.contracts,
            .stores = &source.stores,
        };
    }
};
