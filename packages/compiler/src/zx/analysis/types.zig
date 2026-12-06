const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const Self = @This();

pub const Fields = struct {
    const FieldSet = @This();
    names: [][]const u8,
    types: []u32,
    pub fn init(allocator: std.mem.Allocator, count: usize) std.mem.Allocator.Error!FieldSet {
        const names = try allocator.alloc([]const u8, count);

        errdefer allocator.free(names);

        return .{ .names = names, .types = try allocator.alloc(u32, count) };
    }
    pub fn set(self: FieldSet, index: usize, name: []const u8, type_id: ir.TypeId) void {
        self.names[index] = name;
        self.types[index] = @backingInt(type_id);
    }
};

const Origins = @import("../modules/nominal_origins.zig");
pub const Shared = struct { origins: *Origins, origin: Origins.Origin };
const NativeView = @import("type_views").Native;
const resolution = @import("types/resolve.zig");
const ConstructionIndex = @import("types/hash_index.zig");

allocator: std.mem.Allocator,
scratch: ?std.mem.Allocator = null,
reporter: *zx.Reporter,
declarations: []const zx.ast.Declaration,
items: ir.TypeStorage = .{},
construction_index: ConstructionIndex = .{},
index_allocator: ?std.mem.Allocator = null,
native_modules: ir.NativeModuleTable = .{},
resolved: @import("types/resolve.zig").NameCache = .{},
visiting: std.StringArrayHashMapUnmanaged(void) = .empty,
aliases: []const ir.Export = &.{},
shared: ?Shared = null,
native_interface: bool = false,
pub fn initialize(self: *Self) zx.Error!void {
    return resolution.initialize(self, NativeView{ .items = self.declarations });
}

pub fn scalarId(scalar: ir.Scalar) ir.TypeId {
    return @fromBackingInt(@intCast(@backingInt(scalar)));
}

pub fn named(self: *Self, name: zx.ast.Name) zx.Error!ir.TypeId {
    return resolution.named(self, NativeView{ .items = self.declarations }, name);
}

pub fn resolve(self: *Self, value: *const zx.ast.Type) zx.Error!ir.TypeId {
    return resolution.node(self, NativeView{ .items = self.declarations }, value);
}

pub fn tuple(self: *Self, children: []const ir.TypeId) zx.Error!ir.TypeId {
    return Construction.create(self, .Tuple, @ptrCast(children), &.{});
}

pub fn errorSet(self: *Self, members: []const []const u8) zx.Error!ir.TypeId {
    return Construction.create(self, .ErrorSet, &.{}, members);
}

pub fn task(self: *Self, result: ir.TypeId, errors: ir.TypeId) zx.Error!ir.TypeId {
    return Construction.create(self, .Task, &.{ @backingInt(result), @backingInt(errors) }, &.{});
}

pub fn get(self: *const Self, id: ir.TypeId) ir.Type {
    return self.items.view().at(@backingInt(id));
}

pub fn object(self: *Self, fields: Fields) zx.Error!ir.TypeId {
    return Construction.create(self, .Object, fields.types, fields.names);
}

pub fn reportConstruction(types: *Self, span: zx.Span, code: []const u8, message: []const u8) zx.Error {
    return types.reporter.fail(
        std.meta.stringToEnum(@FieldType(zx.Diagnostic, "code"), code) orelse unreachable,
        span,
        if (types.scratch != null) try types.allocator.dupe(u8, message) else message,
    );
}

const Construction = struct {
    const rule = zx.facade.Operation(@import("generated_frontend_modules_facade"), "TypeConstruction", "type_construction");
    const Input = rule.ValueInput;
    const Kind = @FieldType(Input, "kind");
    const Table = zx.facade.DerefOne(@FieldType(Input, "base"));
    const Index = zx.facade.DerefOne(@typeInfo(@FieldType(Input, "base_index")).optional.child);

    fn ptrOrVal(comptime T: type, value: anytype) T {
        return if (comptime @typeInfo(T) == .pointer and @typeInfo(T).pointer.size == .one) value else value.*;
    }
    fn create(types: *Self, kind: Kind, ids: []const u32, names: []const []const u8) zx.Error!ir.TypeId {
        const base = types.items.view();
        const table = ir.TypeTable.borrow(Table, base);
        const index = types.construction_index.view(Index);

        const input: Input = .{
            .base = ptrOrVal(@FieldType(Input, "base"), &table),
            .base_index = ptrOrVal(@typeInfo(@FieldType(Input, "base_index")).optional.child, &index),
            .kind = kind,
            .types = ids,
            .names = names,
        };

        var arena = std.heap.ArenaAllocator.init(types.scratch orelse types.allocator);

        defer arena.deinit();

        const result = zx.columns.invoke(rule.executeCanonical, arena.allocator(), &input) catch |err| switch (err) {
            error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
            else => unreachable,
        };

        if (result.diagnostic.message.len != 0) return reportConstruction(types, .{ .start = 0, .end = 0 }, result.diagnostic.code, result.diagnostic.message);
        if (result.publication) |plan| try @import("semantic/merging/commit.zig").commitPlan(types.allocator, &types.items, null, plan);

        const single = if (result.insertion) |row| (&row)[0..1] else &.{};

        if (result.refreshed != null or single.len != 0) try types.construction_index.apply(types.index_allocator orelse types.allocator, result.refreshed, single);

        return @fromBackingInt(result.id);
    }
};
