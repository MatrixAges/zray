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
const seed = @import("types/construct_seed.zig");

allocator: std.mem.Allocator,
scratch: ?std.mem.Allocator = null,
reporter: *zx.Reporter,
declarations: []const zx.ast.Declaration,
items: ir.TypeStorage = .{},
native_modules: ir.NativeModuleTable = .{},
resolved: if (@import("parser_options").generated_parser) @import("types/resolve.zig").NameCache else std.StringArrayHashMapUnmanaged(ir.TypeId) = .{},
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
    if (!@import("parser_options").generated_parser) return seed.wrap(self, kind, child);

    var candidate = Construction.candidate(if (kind == .optional) .Optional else .List);

    candidate.first = @backingInt(child);

    return Construction.create(self, &candidate);
}

pub fn tuple(self: *Self, children: []const ir.TypeId) zx.Error!ir.TypeId {
    if (!@import("parser_options").generated_parser) return seed.tuple(self, children);

    var candidate = Construction.candidate(.Tuple);

    candidate.children = @ptrCast(children);

    return Construction.create(self, &candidate);
}

pub fn errorSet(self: *Self, members: []const []const u8) zx.Error!ir.TypeId {
    if (!@import("parser_options").generated_parser) return seed.errorSet(self, members);

    var candidate = Construction.candidate(.ErrorSet);

    candidate.names = members;

    return Construction.create(self, &candidate);
}

pub fn task(self: *Self, result: ir.TypeId, errors: ir.TypeId) zx.Error!ir.TypeId {
    if (!@import("parser_options").generated_parser) return seed.task(self, result, errors);

    var candidate = Construction.candidate(.Task);

    candidate.first = @backingInt(result);
    candidate.second = @backingInt(errors);

    return Construction.create(self, &candidate);
}

pub fn get(self: *const Self, id: ir.TypeId) ir.Type {
    return self.items.view().at(@backingInt(id));
}

pub fn object(self: *Self, fields: Fields) zx.Error!ir.TypeId {
    if (!@import("parser_options").generated_parser) return seed.object(self, fields);

    return Construction.object(self, fields.names, fields.types);
}

pub fn objectWithNames(self: *Self, names: []const []const u8, type_ids: []u32) zx.Error!ir.TypeId {
    if (@import("parser_options").generated_parser) return Construction.object(self, names, type_ids);

    const copy = try self.allocator.dupe([]const u8, names);

    defer self.allocator.free(copy);

    return seed.object(self, .{ .names = copy, .types = type_ids });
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

pub fn reportConstruction(types: *Self, span: zx.Span, code: []const u8, message: []const u8) zx.Error {
    return types.reporter.fail(
        std.meta.stringToEnum(@FieldType(zx.Diagnostic, "code"), code) orelse unreachable,
        span,
        if (types.scratch != null) try types.allocator.dupe(u8, message) else message,
    );
}

const Construction = struct {
    const rule = @import("generated_type_construction");
    const Input = std.meta.Child(rule.Input);
    const Tables = std.meta.Child(@FieldType(Input, "tables"));
    const Table = std.meta.Child(@FieldType(Tables, "base"));
    const Candidate = std.meta.Child(@FieldType(Input, "candidate"));
    const FieldView = std.meta.Child(@FieldType(Candidate, "fields"));
    const empty_fields: FieldView = .{ .names = &.{}, .types = &.{} };

    fn candidate(kind: @FieldType(Candidate, "kind")) Candidate {
        return .{
            .kind = kind,
            .first = 0,
            .second = 0,
            .label = "",
            .children = &.{},
            .fields = &empty_fields,
            .names = &.{},
        };
    }
    fn object(types: *Self, names: []const []const u8, type_ids: []const u32) zx.Error!ir.TypeId {
        var request = candidate(.Object);
        const fields: FieldView = .{ .names = names, .types = type_ids };

        request.fields = &fields;

        return create(types, &request);
    }
    fn create(types: *Self, request: *const Candidate) zx.Error!ir.TypeId {
        const base = ir.TypeTable.borrow(Table, types.items.view());
        const empty = ir.TypeTable.borrow(Table, .{});
        const tables: Tables = .{ .base = &base, .delta = &empty };
        const input: Input = .{ .tables = &tables, .candidate = request };
        var arena = std.heap.ArenaAllocator.init(types.scratch orelse types.allocator);

        defer arena.deinit();

        const result = zx.columns.invoke(rule.executeValue, arena.allocator(), &input) catch |err| switch (err) {
            error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
            else => unreachable,
        };

        if (result.diagnostic.message.len != 0) return reportConstruction(types, .{ .start = 0, .end = 0 }, result.diagnostic.code, result.diagnostic.message);

        if (result.row) |row| {
            const table: ir.TypeTable = .{
                .kinds = &.{row.layout.kind},
                .first = &.{row.layout.first},
                .second = &.{row.layout.second},
                .labels = &.{row.label},
                .children = row.children,
                .field_types = row.fields.types,
                .field_names = row.fields.names,
                .names = row.names,
            };

            try @import("semantic/merging/commit.zig").appendConstructed(types.allocator, &types.items, table, row.own_names);
        }

        return @fromBackingInt(result.id);
    }
};
