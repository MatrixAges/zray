const std = @import("std");
const ir = @import("../ir.zig");
const columns = @import("../columns.zig");
const Self = @This();
const column_storage = @import("../columns.zig").storage;

files: []const []const u8 = &.{},
input_types: []const u32 = &.{},
output_types: []const u32 = &.{},
ownership: []const ir.SymbolTable.Ownership = &.{},
native_inputs: []const ?[]const ?[]const u8 = &.{},
native_modules: []const ?u32 = &.{},
native_members: []const []const []const u8 = &.{},
native_exports: []const ?[]const u8 = &.{},
native_allocators: []const bool = &.{},
native_io: []const bool = &.{},
native_process: []const bool = &.{},
native_tuples: []const bool = &.{},
native_fallible: []const bool = &.{},
native_errors: []const ?[]const []const u8 = &.{},
native_concurrent: []const bool = &.{},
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
        .external = readExternal(self, index),
    };
}

pub fn readExternal(self: anytype, index: usize) ?ir.External {
    return if (self.native_modules[index]) |module| .{
        .module = @fromBackingInt(module),
        .input = if (self.native_inputs[index]) |names| .{ .names = names } else null,
        .member = self.native_members[index],
        .export_name = self.native_exports[index],
        .allocator_argument = self.native_allocators[index],
        .io_argument = self.native_io[index],
        .process_argument = self.native_process[index],
        .expand_tuple = self.native_tuples[index],
        .fallible = self.native_fallible[index],
        .errors = self.native_errors[index],
        .concurrent = self.native_concurrent[index],
    } else null;
}

pub fn validStructure(self: Self) bool {
    if (self.count() > std.math.maxInt(u32)) return false;

    inline for (@typeInfo(Self).@"struct".field_names) |name| {
        if (@field(self, name).len != self.count()) return false;
    }

    for (self.native_modules, 0..) |module, index| {
        if (module != null) continue;
        if (self.native_inputs[index] != null or self.native_members[index].len != 0 or self.native_exports[index] != null or self.native_allocators[index] or self.native_io[index] or self.native_process[index] or self.native_tuples[index] or self.native_fallible[index] or self.native_errors[index] != null or self.native_concurrent[index]) return false;
    }

    return true;
}

pub fn fromFunctions(functions: ir.FunctionTable) Self {
    return borrow(Self, &functions);
}

pub fn borrow(comptime Target: type, source: anytype) Target {
    var result: Target = undefined;

    inline for (@typeInfo(Target).@"struct".field_names) |name| {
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
    external: ?ir.External,
};

pub const Storage = struct {
    const Table = Self;

    files: column_storage.List(Table, "files") = .empty,
    input_types: column_storage.List(Table, "input_types") = .empty,
    output_types: column_storage.List(Table, "output_types") = .empty,
    ownership: column_storage.List(Table, "ownership") = .empty,
    native_inputs: column_storage.List(Table, "native_inputs") = .empty,
    native_modules: column_storage.List(Table, "native_modules") = .empty,
    native_members: column_storage.List(Table, "native_members") = .empty,
    native_exports: column_storage.List(Table, "native_exports") = .empty,
    native_allocators: column_storage.List(Table, "native_allocators") = .empty,
    native_io: column_storage.List(Table, "native_io") = .empty,
    native_process: column_storage.List(Table, "native_process") = .empty,
    native_tuples: column_storage.List(Table, "native_tuples") = .empty,
    native_fallible: column_storage.List(Table, "native_fallible") = .empty,
    native_errors: column_storage.List(Table, "native_errors") = .empty,
    native_concurrent: column_storage.List(Table, "native_concurrent") = .empty,
    pub fn count(self: *const Storage) usize {
        return self.files.items.len;
    }
    pub fn append(self: *Storage, allocator: std.mem.Allocator, value: ir.Signature) std.mem.Allocator.Error!void {
        if (self.count() == std.math.maxInt(u32)) return error.OutOfMemory;

        try column_storage.reserve(self, allocator, 1);

        self.files.appendAssumeCapacity(value.file_name);
        self.input_types.appendAssumeCapacity(@backingInt(value.input_type));
        self.output_types.appendAssumeCapacity(@backingInt(value.output_type));

        self.ownership.appendAssumeCapacity(switch (value.output_ownership) {
            .copy => .Copy,
            .borrowed => .Borrowed,
            .owned => .Owned,
        });

        self.native_inputs.appendAssumeCapacity(if (value.external) |external| if (external.input) |input| input.names else null else null);
        self.native_modules.appendAssumeCapacity(if (value.external) |external| @backingInt(external.module) else null);
        self.native_members.appendAssumeCapacity(if (value.external) |external| external.member else &.{});
        self.native_exports.appendAssumeCapacity(if (value.external) |external| external.export_name else null);
        self.native_allocators.appendAssumeCapacity(if (value.external) |external| external.allocator_argument else false);
        self.native_io.appendAssumeCapacity(if (value.external) |external| external.io_argument else false);
        self.native_process.appendAssumeCapacity(if (value.external) |external| external.process_argument else false);
        self.native_tuples.appendAssumeCapacity(if (value.external) |external| external.expand_tuple else false);
        self.native_fallible.appendAssumeCapacity(if (value.external) |external| external.fallible else false);
        self.native_errors.appendAssumeCapacity(if (value.external) |external| external.errors else null);
        self.native_concurrent.appendAssumeCapacity(if (value.external) |external| external.concurrent else false);
    }

    pub fn view(self: *const Storage) Table {
        return column_storage.items(Table, self);
    }
    pub fn deinit(self: *Storage, allocator: std.mem.Allocator) void {
        column_storage.deinit(self, allocator);
    }
};
