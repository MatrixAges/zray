const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const Origins = @import("../nominal_origins.zig");
const Module = @import("../artifact.zig").Module;
const table = @import("../../analysis/semantic/merging/commit.zig");
const ConstructionIndex = @import("../../analysis/types/hash_index.zig");
const Self = @This();
pub const Error = zx.HostError || error{ InvalidModule, MissingNominalOrigin, ConflictingNominalType };

allocator: std.mem.Allocator,
index_allocator: ?std.mem.Allocator = null,
items: ir.TypeStorage = .{},
origins: Origins,
base_index: ConstructionIndex = .{},
pub fn init(allocator: std.mem.Allocator) Error!Self {
    var self = Self{ .allocator = allocator, .origins = .{ .allocator = allocator } };

    try table.initializeScalars(allocator, &self.items);

    return self;
}

pub fn append(self: *Self, temporary: std.mem.Allocator, module: Module) Error![]const ir.TypeId {
    return self.appendFrom(temporary, module.types, module.nominal_types, 0);
}

pub fn compact(self: *Self, temporary: std.mem.Allocator, first: usize, origin_count: usize) Error![]const ir.TypeId {
    const source = self.items.view();
    const origins = self.origins.items.view();
    const prefix = source.prefix(first);

    self.items.retainColumns(prefix);
    self.origins.items.retainPrefix(origin_count);

    if (self.base_index.hashes.items.len > first) self.base_index.invalidate();

    errdefer {
        self.items.retainColumns(prefix);
        self.origins.items.retainPrefix(origin_count);
    }

    const mapping = try self.appendAnalyzed(self.allocator, temporary, source, origins, first);

    inline for (@typeInfo(ir.TypeStorage).@"struct".field_names) |name| {
        std.debug.assert(@field(self.items, name).items.ptr == @field(source, name).ptr);
    }

    inline for (@typeInfo(Origins.Storage).@"struct".field_names) |name| {
        std.debug.assert(@field(self.origins.items, name).items.ptr == @field(origins, name).ptr);
    }

    return mapping;
}

pub fn appendFrom(self: *Self, temporary: std.mem.Allocator, values: ir.TypeTable, nominal_types: Origins.Table, first: usize) Error![]const ir.TypeId {
    return self.appendValues(self.allocator, temporary, values, nominal_types, first, false);
}

/// Extends the shared table with a result analyzed against its existing prefix.
pub fn appendAnalyzed(self: *Self, mapping_allocator: std.mem.Allocator, temporary: std.mem.Allocator, values: ir.TypeTable, nominal_types: Origins.Table, first: usize) Error![]const ir.TypeId {
    return self.appendValues(mapping_allocator, temporary, values, nominal_types, first, true);
}

fn appendValues(self: *Self, mapping_allocator: std.mem.Allocator, temporary: std.mem.Allocator, values: ir.TypeTable, nominal_types: Origins.Table, first: usize, comptime analyzed: bool) Error![]const ir.TypeId {
    const checked = !analyzed or @import("../../ir/validate.zig").internal;

    return table.merge(.{
        .allocator = self.allocator,
        .mapping_allocator = mapping_allocator,
        .temporary = temporary,
        .source = values,
        .origins = nominal_types,
        .items = &self.items,
        .nominal = &self.origins.items,
        .first = first,
        .checked = checked,
        .complete = !analyzed,
        .base_index = &self.base_index,
        .index_allocator = self.index_allocator,
    });
}
