const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const Origins = @import("../nominal_origins.zig");
const Module = @import("../artifact.zig").Module;
const table = @import("../../analysis/semantic/merging/commit.zig");
const Self = @This();
pub const Error = std.mem.Allocator.Error || error{ InvalidModule, MissingNominalOrigin, ConflictingNominalType };

allocator: std.mem.Allocator,
items: ir.TypeStorage = .{},
origins: Origins,
pub fn init(allocator: std.mem.Allocator) Error!Self {
    var self = Self{ .allocator = allocator, .origins = .{ .allocator = allocator } };

    try table.initializeScalars(allocator, &self.items);

    return self;
}

pub fn append(self: *Self, temporary: std.mem.Allocator, module: Module) Error![]const ir.TypeId {
    return self.appendFrom(temporary, module.types, module.nominal_types, 0);
}

/// Extends a shared table while the caller owns only a temporary type-ID map.
pub fn appendTemporary(self: *Self, mapping_allocator: std.mem.Allocator, temporary: std.mem.Allocator, module: *const Module) Error![]const ir.TypeId {
    return self.appendValues(mapping_allocator, temporary, module.types, module.nominal_types, 0, false);
}

pub fn compact(self: *Self, temporary: std.mem.Allocator, first: usize, origin_count: usize) Error![]const ir.TypeId {
    const source = self.items.view();
    const origins = self.origins.items.view();
    const prefix = source.prefix(first);

    self.items.retainColumns(prefix);
    self.origins.items.retainPrefix(origin_count);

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

    if (comptime !@import("parser_options").generated_parser) {
        if ((first == 0 or checked) and !@import("../../ir/validate.zig").validateTypes(values)) return error.InvalidModule;

        var prepared = try @import("../../analysis/semantic/seed_preflight.zig").prepare(mapping_allocator, temporary, values, nominal_types, self.items.view(), first, !analyzed);

        defer prepared.deinitScratch();
        errdefer mapping_allocator.free(prepared.mapping);

        return @import("seed_types.zig").appendPrepared(self, temporary, values, nominal_types, first, prepared.origins, prepared.mapping);
    }

    return @import("../../analysis/semantic/merging/commit.zig").merge(.{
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
    });
}
