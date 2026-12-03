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

    pub fn prefix(self: FieldSet, count: usize) FieldSet {
        return .{ .names = self.names[0..count], .types = self.types[0..count] };
    }

    pub fn view(self: FieldSet) ir.TypeFields {
        return .{ .names = self.names, .types = self.types, .len = self.names.len };
    }

    pub fn sort(self: FieldSet) std.mem.Allocator.Error!void {
        sortColumns(self.names, self.types);
    }

    pub fn sortNames(names: [][]const u8) void {
        sortColumns(names, null);
    }

    fn sortColumns(names: [][]const u8, types: ?[]u32) void {
        if (types) |items| std.debug.assert(items.len == names.len);

        std.sort.pdqContext(0, names.len, Ordering{ .names = names, .types = types });
    }

    const Ordering = struct {
        names: [][]const u8,
        types: ?[]u32,
        pub fn lessThan(self: Ordering, left: usize, right: usize) bool {
            return std.mem.lessThan(u8, self.names[left], self.names[right]);
        }
        pub fn swap(self: Ordering, left: usize, right: usize) void {
            std.mem.swap([]const u8, &self.names[left], &self.names[right]);

            if (self.types) |types| std.mem.swap(u32, &types[left], &types[right]);
        }
    };
};

const Origins = @import("../modules/nominal_origins.zig");
pub const Shared = struct { origins: *Origins, origin: Origins.Origin };
const NativeView = @import("type_views").Native;
const resolution = @import("types/resolve.zig");
const ConstructionIndex = @import("types/hash_index.zig");
const index_refresh = @import("types/index_refresh.zig");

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

pub fn resolveView(self: *Self, view: anytype, value: @TypeOf(view).Ref) zx.Error!ir.TypeId {
    return resolution.node(self, view, value);
}

pub fn wrap(self: *Self, kind: enum { optional, list }, child: ir.TypeId) zx.Error!ir.TypeId {
    return Construction.create(self, if (kind == .optional) .Optional else .List, &.{@backingInt(child)}, &.{});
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

pub fn objectWithNames(self: *Self, names: []const []const u8, type_ids: []u32) zx.Error!ir.TypeId {
    return Construction.create(self, .Object, type_ids, names);
}

pub fn isFloat(id: ir.TypeId) bool {
    return id == scalarId(.f32) or id == scalarId(.f64);
}

pub fn isInteger(id: ir.TypeId) bool {
    return @backingInt(id) >= @backingInt(scalarId(.u8)) and @backingInt(id) <= @backingInt(scalarId(.i64));
}

pub fn isSigned(id: ir.TypeId) bool {
    return id == scalarId(.i32) or id == scalarId(.i64);
}

pub fn refreshIndex(self: *Self) std.mem.Allocator.Error!?index_refresh.Layout {
    return index_refresh.refresh(&self.construction_index, self.index_allocator orelse self.allocator, self.scratch orelse self.allocator, self.items.view());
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
    const Input = std.meta.Child(rule.Input);
    const Kind = @FieldType(Input, "kind");
    const Table = std.meta.Child(@FieldType(Input, "base"));
    const Index = std.meta.Child(@typeInfo(@FieldType(Input, "base_index")).optional.child);

    fn create(types: *Self, kind: Kind, ids: []const u32, names: []const []const u8) zx.Error!ir.TypeId {
        const base = types.items.view();
        const index = types.construction_index.view(Index);

        const input: Input = .{
            .base = &ir.TypeTable.borrow(Table, base),
            .base_index = &index,
            .kind = kind,
            .types = ids,
            .names = names,
        };

        var arena = std.heap.ArenaAllocator.init(types.scratch orelse types.allocator);

        defer arena.deinit();

        const result = zx.columns.invoke(rule.executeIn, arena.allocator(), &input) catch |err| switch (err) {
            error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
            else => unreachable,
        };

        if (result.diagnostic.message.len != 0) return reportConstruction(types, .{ .start = 0, .end = 0 }, result.diagnostic.code, result.diagnostic.message);

        const index_allocator = types.index_allocator orelse types.allocator;
        var refreshed: ConstructionIndex = .{};

        errdefer refreshed.deinit(index_allocator);

        const index_target = if (result.refreshed == null) &types.construction_index else &refreshed;

        try index_target.reserve(index_allocator, result.refreshed, @intFromBool(result.insertion != null));
        if (result.publication) |plan| try @import("semantic/merging/commit.zig").commitPlan(types.allocator, &types.items, null, plan);

        index_target.publish(result.refreshed);

        if (result.insertion) |row| index_target.append(row.hash, @intCast(row.slot));

        if (result.refreshed != null) {
            types.construction_index.deinit(index_allocator);

            types.construction_index = refreshed;
        }

        return @fromBackingInt(result.id);
    }
};
