const std = @import("std");
const ir = @import("../ir.zig");
const columns = @import("../columns.zig");
const Self = @This();
const column_storage = @import("../columns.zig").storage;

files: []const []const u8 = &.{},
input_types: []const u32 = &.{},
output_types: []const u32 = &.{},
ownership: []const ir.SymbolTable.Ownership = &.{},
mut_masks: []const u32 = &.{},
externals: []const ?u32 = &.{},
external: ir.ExternalTable = .{},
pub fn count(self: Self) usize {
    return self.files.len;
}

pub fn at(self: Self, index: usize) ir.Signature {
    return read(&self, index);
}

pub fn read(self: anytype, index: usize) ir.Signature {
    return .{
        .file_name = self.files[index],
        .input_type = @fromBackingInt(self.input_types[index]),
        .output_type = @fromBackingInt(self.output_types[index]),
        .output_ownership = switch (self.ownership[index]) {
            .Copy => .copy,
            .Borrowed => .borrowed,
            .Owned => .owned,
        },
        .mut_mask = self.mut_masks[index],
        .external = readExternal(self, index),
    };
}

pub fn readExternal(self: anytype, index: usize) ?ir.External {
    const ext = self.externals[index] orelse return null;

    return self.external.at(ext);
}

pub fn validStructure(self: Self) bool {
    if (self.count() > std.math.maxInt(u32)) return false;

    inline for (.{ "files", "input_types", "output_types", "ownership", "mut_masks", "externals" }) |name| {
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

            @field(target, name) = columns.slice(@FieldType(Target, name), values);
        }
    }
}

pub fn borrow(comptime Target: type, source: anytype) Target {
    var result: Target = undefined;

    inline for (@typeInfo(Target).@"struct".field_names) |name| {
        if (comptime std.mem.eql(u8, name, "external")) {
            if (@typeInfo(@FieldType(Target, "external")) == .pointer) {
                @compileError("Use SignatureTable.bind when Target.external is a pointer");
            }

            @field(result, name) = ir.ExternalTable.borrow(@FieldType(Target, "external"), &source.external);

            continue;
        }

        const column = @field(source, name);

        const values = if (@typeInfo(@TypeOf(column)) == .pointer)
            column
        else
            @as([]const std.meta.Elem(@TypeOf(column.items)), column.items);

        @field(result, name) = columns.slice(@FieldType(Target, name), values);
    }

    return result;
}

pub const Signature = struct {
    file_name: []const u8,
    input_type: ir.TypeId,
    output_type: ir.TypeId,
    output_ownership: ir.Ownership,
    mut_mask: u32 = 0,
    external: ?ir.External,
};

pub const Storage = struct {
    const Table = Self;

    files: column_storage.List(Table, "files") = .empty,
    input_types: column_storage.List(Table, "input_types") = .empty,
    output_types: column_storage.List(Table, "output_types") = .empty,
    ownership: column_storage.List(Table, "ownership") = .empty,
    mut_masks: column_storage.List(Table, "mut_masks") = .empty,
    externals: column_storage.List(Table, "externals") = .empty,
    external: ir.ExternalStorage = .{},
    pub fn count(self: *const Storage) usize {
        return self.files.items.len;
    }
    pub fn append(self: *Storage, allocator: std.mem.Allocator, value: ir.Signature) std.mem.Allocator.Error!void {
        if (self.count() == std.math.maxInt(u32)) return error.OutOfMemory;

        inline for (.{ "files", "input_types", "output_types", "ownership", "mut_masks", "externals" }) |name| {
            try @field(self, name).ensureUnusedCapacity(allocator, 1);
        }

        const ext: ?u32 = if (value.external) |external| try self.external.append(allocator, external) else null;

        self.files.appendAssumeCapacity(value.file_name);
        self.input_types.appendAssumeCapacity(@backingInt(value.input_type));
        self.output_types.appendAssumeCapacity(@backingInt(value.output_type));

        self.ownership.appendAssumeCapacity(switch (value.output_ownership) {
            .copy => .Copy,
            .borrowed => .Borrowed,
            .owned => .Owned,
        });

        self.mut_masks.appendAssumeCapacity(value.mut_mask);
        self.externals.appendAssumeCapacity(ext);
    }

    pub fn view(self: *const Storage) Table {
        return .{
            .files = self.files.items,
            .input_types = self.input_types.items,
            .output_types = self.output_types.items,
            .ownership = self.ownership.items,
            .mut_masks = self.mut_masks.items,
            .externals = self.externals.items,
            .external = self.external.view(),
        };
    }
    pub fn deinit(self: *Storage, allocator: std.mem.Allocator) void {
        inline for (.{ "files", "input_types", "output_types", "ownership", "mut_masks", "externals" }) |name| {
            @field(self, name).deinit(allocator);
        }

        self.external.deinit(allocator);
    }
};
