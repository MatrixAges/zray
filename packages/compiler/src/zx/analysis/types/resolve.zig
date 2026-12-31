const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const Types = @import("../types.zig");
const generated = zx.facade.Operation(@import("generated_frontend_modules_facade"), "TypeResolution", "type_resolution");
const Origins = @import("../../modules/nominal_origins.zig");
const TypeTail = @import("../semantic/merging/publication/view.zig");
const Diagnostics = @import("../../frontend/parse.zig").Diagnostics;

pub fn initialize(self: *Types, view: anytype) zx.Error!void {
    _ = try execute(self, view, .{ .initialize = true });
}

pub fn named(self: *Types, view: anytype, name: zx.ast.Name) zx.Error!ir.TypeId {
    return execute(self, view, .{ .name = name });
}

pub fn node(self: *Types, view: anytype, value: @TypeOf(view).Ref) zx.Error!ir.TypeId {
    return execute(self, view, .{ .node = value });
}

fn ResolveRequest(comptime View: type) type {
    return struct {
        initialize: bool = false,
        name: ?zx.ast.Name = null,
        node: ?View.Ref = null,
    };
}

fn execute(types: *Types, view: anytype, request: ResolveRequest(@TypeOf(view))) zx.Error!zx.ir.TypeId {
    var arena = std.heap.ArenaAllocator.init(types.scratch orelse types.allocator);

    defer arena.deinit();

    var native = NativeInput{ .allocator = arena.allocator() };
    const converted = try native.prepare(view.items, request.node);
    const aliases = ir.Export.borrowNames(types.aliases);
    const name = if (request.name) |value| NativeInput.sourceName(value) else null;
    const origins = Origins.Table.borrow(Abi.Bindings, if (types.shared) |shared| shared.origins.items.view() else .{});

    const identity: ?Abi.Origin = if (types.shared) |shared| switch (shared.origin) {
        .source => |owner| .{ .kind = 0, .owner = owner, .member = "" },
        .native => |owner| .{ .kind = 1, .owner = owner, .member = "" },
        .external => |entry| .{ .kind = 2, .owner = entry.module, .member = entry.member },
    } else null;

    const index = types.construction_index.view(@typeInfo(@FieldType(Abi.Input, "base_index")).optional.child);
    const base_table = ir.TypeTable.borrow(Abi.Table, types.items.view());
    const resolved_cache = types.resolved.view(Abi.Cache);

    const input: Abi.Input = .{
        .base_index = index,
        .base = base_table,
        .resolved = resolved_cache,
        .visiting = types.visiting.keys(),
        .type_params = &.{},
        .native_interface = types.native_interface,
        .indexed = null,
        .native = converted.source,
        .alias_rows = zx.columns.pointer(@FieldType(Abi.Input, "alias_rows"), &aliases),
        .initialize = request.initialize,
        .name = name,
        .reference = converted.reference,
        .origins = origins,
        .origin = identity,
    };

    const result = generated.executeCanonical(arena.allocator(), input) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory => return error.OutOfMemory,
        error.IntegerOverflow, error.Overflow, error.TableFull => return error.InternalOverflow,
        else => unreachable,
    };

    if (result.publication) |plan| {
        var transaction: TypeTail = undefined;

        transaction.init(.{
            .allocator = types.allocator,
            .payload = types.allocator,
            .types = &types.items,
            .origins = if (result.publish_origins == true) &types.shared.?.origins.items else null,
        });

        var pending = try transaction.stage(plan);

        errdefer pending.release();

        try types.resolved.publish(types.allocator, zx.columns.pointer(*const NameCache.Cache, &result.cache));

        pending.publish();
    }

    if (result.diagnostic) |issue| return Diagnostics.report(types.allocator, types.reporter, issue);
    if (result.index_update) |update| try types.construction_index.apply(types.index_allocator orelse types.allocator, update.refreshed, update.rows);

    return @fromBackingInt(result.id);
}

pub const Abi = struct {
    pub const Input = generated.ValueInput;
    pub const Bindings = @FieldType(Input, "origins");
    pub const Origin = @typeInfo(@FieldType(Input, "origin")).optional.child;
    pub const Table = @FieldType(Input, "base");
    pub const Cache = @FieldType(Input, "resolved");
    pub const Native = @typeInfo(@FieldType(Input, "native")).optional.child;
    pub const Node = std.meta.Elem(@FieldType(Native, "nodes"));
    pub const Field = std.meta.Elem(@FieldType(Node, "fields"));
    pub const Variant = std.meta.Elem(@FieldType(Node, "variants"));
    pub const Entry = std.meta.Elem(@FieldType(Native, "declarations"));
    pub const Name = @typeInfo(@FieldType(Input, "name")).optional.child;
    pub const Reference = @FieldType(Input, "reference");
    pub const empty_reference: Reference = .{ .enumeration = false, .index = 0 };
};

pub const NameCache = struct {
    pub const Cache = Abi.Cache;
    const Self = @This();

    const Columns = struct {
        names: std.ArrayList([]const u8) = .empty,
        ids: std.ArrayList(u32) = .empty,
    };
    columns: Columns = .{},
    by_name: zx.simd.SimdMap([]const u8, u32, zx.bytes.Context) = .empty,
    pub fn count(self: *const Self) u32 {
        return @intCast(self.columns.names.items.len);
    }
    pub fn view(self: *const Self, comptime Layout: type) Layout {
        return .{ .names = self.columns.names.items, .ids = self.columns.ids.items };
    }
    pub fn get(self: *const Self, name: []const u8) ?zx.ir.TypeId {
        return if (self.by_name.get(name)) |id| @fromBackingInt(id) else null;
    }
    pub fn publish(self: *Self, allocator: std.mem.Allocator, cache: *const Cache) std.mem.Allocator.Error!void {
        if (cache.names.len > std.math.maxInt(u32) - self.count()) return error.OutOfMemory;
        try self.columns.names.ensureUnusedCapacity(allocator, cache.names.len);
        try self.columns.ids.ensureUnusedCapacity(allocator, cache.ids.len);
        try self.by_name.ensureUnusedCapacity(allocator, cache.names.len);

        self.columns.names.appendSliceAssumeCapacity(cache.names);
        self.columns.ids.appendSliceAssumeCapacity(cache.ids);

        for (cache.names, cache.ids) |name, id| {
            const entry = self.by_name.getOrPutAssumeCapacity(name);

            if (!entry.found_existing) entry.value_ptr.* = id;
        }
    }
};

const NativeInput = struct {
    const ast = zx.ast;
    allocator: std.mem.Allocator,
    references: std.AutoArrayHashMapUnmanaged(*const ast.Type, Abi.Reference) = .empty,
    fn prepare(self: *@This(), declarations: []const ast.Declaration, root: ?*const ast.Type) std.mem.Allocator.Error!struct { source: Abi.Native, reference: Abi.Reference } {
        const entries = try self.allocator.alloc(Abi.Entry, declarations.len);

        for (declarations, entries) |declaration, *entry| entry.* = .{
            .name = sourceName(declaration.name),
            .value = try self.reference(declaration.value),
            .c_extern = if (@hasField(ast.Declaration, "c_extern")) declaration.c_extern else false,
            .hook = if (@hasField(ast.Declaration, "hook")) declaration.hook else false,
            .type_params = &.{},
        };

        const selected = if (root) |value| try self.reference(value) else Abi.empty_reference;
        var nodes: std.ArrayList(Abi.Node) = .empty;

        while (nodes.items.len < self.references.count()) {
            const value = self.references.keys()[nodes.items.len];

            try nodes.append(self.allocator, try self.row(value));
        }

        return .{ .source = .{ .nodes = nodes.items, .declarations = entries }, .reference = selected };
    }
    fn reference(self: *@This(), value: *const ast.Type) std.mem.Allocator.Error!Abi.Reference {
        const index = self.references.count();
        const found = try self.references.getOrPut(self.allocator, value);

        if (!found.found_existing) found.value_ptr.* = .{ .index = index, .enumeration = value.* == .enumeration or value.* == .tagged_union or value.* == .capability };

        return found.value_ptr.*;
    }
    fn row(self: *@This(), source: *const ast.Type) std.mem.Allocator.Error!Abi.Node {
        var result: Abi.Node = .{
            .kind = @fromBackingInt(@backingInt(std.meta.activeTag(source.*))),
            .name = null,
            .child = null,
            .right = null,
            .fields = &.{},
            .items = &.{},
            .names = &.{},
            .variants = &.{},
        };

        switch (source.*) {
            .named => |value| result.name = sourceName(value),
            .optional, .list => |child| result.child = try self.reference(child),
            .application => |item| {
                result.name = sourceName(item.name);
                result.child = try self.reference(item.argument);

                if (item.arguments.len > 1) {
                    const rows = try self.allocator.alloc(Abi.Reference, item.arguments.len);

                    for (item.arguments, rows) |arg, *slot| slot.* = try self.reference(arg);

                    result.items = rows;
                }
            },
            .selection => |item| {
                result.name = sourceName(item.name);
                result.child = try self.reference(item.base);
                result.names = try self.names(item.keys);
            },
            .intersection => |item| {
                result.name = sourceName(.{ .text = "", .span = item.span });
                result.child = try self.reference(item.left);
                result.right = try self.reference(item.right);
            },
            .object => |fields| {
                const rows = try self.allocator.alloc(Abi.Field, fields.len);

                for (fields, rows) |field, *slot| slot.* = .{
                    .name = sourceName(field.name),
                    .value = try self.reference(field.value),
                    .align_keyword = null,
                    .align_value = null,
                    .alignment = field.alignment,
                };

                result.fields = rows;
            },
            .tuple => |items| {
                const rows = try self.allocator.alloc(Abi.Reference, items.len);

                for (items, rows) |item, *slot| slot.* = try self.reference(item);

                result.items = rows;
            },
            .enumeration => |members| result.names = try self.names(members),
            .tagged_union => |variants| {
                const rows = try self.allocator.alloc(Abi.Variant, variants.len);

                for (variants, rows) |item, *slot| slot.* = .{
                    .name = sourceName(item.name),
                    .value = if (item.payload) |payload| try self.reference(payload) else null,
                };

                result.variants = rows;
            },
            .capability => {},
        }

        return result;
    }
    fn names(self: *@This(), values: []const ast.Name) std.mem.Allocator.Error![]const Abi.Name {
        const rows = try self.allocator.alloc(Abi.Name, values.len);

        for (values, rows) |item, *slot| slot.* = sourceName(item);

        return rows;
    }
    fn sourceName(value: ast.Name) Abi.Name {
        return .{ .text = value.text, .start = value.span.start, .end = value.span.end };
    }
};

pub const Batch = struct {
    pub fn viewAliasRows(comptime View: type, rows: *const ir.Export.NameRows) View {
        return .{
            .group = null,
            .rows = if (rows.count == 0) null else zx.columns.pointer(@typeInfo(@FieldType(View, "rows")).optional.child, rows),
            .row_count = rows.count,
            .names = &.{},
            .ids = &.{},
        };
    }
};
