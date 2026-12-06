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

fn ptrOrVal(comptime T: type, value: anytype) T {
    return if (comptime @typeInfo(T) == .pointer and @typeInfo(T).pointer.size == .one) value else value.*;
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

    const index = types.construction_index.view(zx.facade.DerefOne(@typeInfo(@FieldType(Abi.Input, "base_index")).optional.child));
    const base_table = ir.TypeTable.borrow(Abi.Table, types.items.view());
    const resolved_cache = types.resolved.view(Abi.Cache);

    const input: Abi.Input = .{
        .base_index = ptrOrVal(@typeInfo(@FieldType(Abi.Input, "base_index")).optional.child, &index),
        .base = ptrOrVal(@FieldType(Abi.Input, "base"), &base_table),
        .resolved = ptrOrVal(@FieldType(Abi.Input, "resolved"), &resolved_cache),
        .visiting = types.visiting.keys(),
        .native_interface = types.native_interface,
        .indexed = null,
        .native = converted.source,
        .alias_rows = zx.columns.pointer(@FieldType(Abi.Input, "alias_rows"), &aliases),
        .initialize = request.initialize,
        .name = if (name) |*value| ptrOrVal(@typeInfo(@FieldType(Abi.Input, "name")).optional.child, value) else null,
        .reference = ptrOrVal(@FieldType(Abi.Input, "reference"), &converted.reference),
        .origins = ptrOrVal(@FieldType(Abi.Input, "origins"), &origins),
        .origin = if (identity) |*value| ptrOrVal(@typeInfo(@FieldType(Abi.Input, "origin")).optional.child, value) else null,
    };

    const result = generated.executeCanonical(arena.allocator(), input) catch |err| switch (err) {
        error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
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

        try types.resolved.publish(types.allocator, zx.columns.pointer(*const NameCache.Cache, if (comptime @typeInfo(@TypeOf(result.cache)) == .pointer) result.cache else &result.cache));

        pending.publish();
    }

    if (result.diagnostic) |issue| return Diagnostics.report(types.allocator, types.reporter, issue);
    if (result.index_update) |update| try types.construction_index.apply(types.index_allocator orelse types.allocator, update.refreshed, update.rows);

    return @fromBackingInt(result.id);
}

fn indexedSource(comptime Layout: type, source: []const u8, storage: anytype, tree: @FieldType(Layout, "types"), comptime include_members: bool) Layout {
    const Data = if (@typeInfo(@TypeOf(storage)) == .pointer) std.meta.Child(@TypeOf(storage)) else @TypeOf(storage);

    return .{
        .bytes = source,
        .types = tree,
        .declarations = if (@hasField(Data, "declarations")) zx.columns.slice(@FieldType(Layout, "declarations"), storage.declarations) else &.{},
        .members = if (include_members and @hasField(Data, "members")) zx.columns.slice(@FieldType(Layout, "members"), storage.members) else &.{},
        .member_types = if (include_members and @hasField(Data, "member_types")) storage.member_types else &.{},
    };
}

pub const Abi = struct {
    pub const Input = generated.ValueInput;
    pub const Bindings = zx.facade.DerefOne(@FieldType(Input, "origins"));
    pub const Origin = zx.facade.DerefOne(@typeInfo(@FieldType(Input, "origin")).optional.child);
    pub const Table = zx.facade.DerefOne(@FieldType(Input, "base"));
    pub const Cache = zx.facade.DerefOne(@FieldType(Input, "resolved"));
    pub const Indexed = zx.facade.DerefOne(@typeInfo(@FieldType(Input, "indexed")).optional.child);
    pub const Tree = zx.facade.DerefOne(@FieldType(Indexed, "types"));
    pub const Native = zx.facade.DerefOne(@typeInfo(@FieldType(Input, "native")).optional.child);
    pub const Node = zx.facade.DerefOne(std.meta.Elem(@FieldType(Native, "nodes")));
    pub const Field = zx.facade.DerefOne(std.meta.Elem(@FieldType(Node, "fields")));
    pub const Variant = zx.facade.DerefOne(std.meta.Elem(@FieldType(Node, "variants")));
    pub const Entry = zx.facade.DerefOne(std.meta.Elem(@FieldType(Native, "declarations")));
    pub const Name = zx.facade.DerefOne(@typeInfo(@FieldType(Input, "name")).optional.child);
    pub const Reference = zx.facade.DerefOne(@FieldType(Input, "reference"));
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
    by_name: std.StringHashMapUnmanaged(u32) = .empty,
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
        try self.by_name.ensureUnusedCapacity(allocator, @intCast(cache.names.len));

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
    const NativeField = @typeInfo(@FieldType(Abi.Input, "native")).optional.child;
    const EntryElem = std.meta.Elem(@FieldType(Abi.Native, "declarations"));
    const NodeElem = std.meta.Elem(@FieldType(Abi.Native, "nodes"));
    const FieldElem = std.meta.Elem(@FieldType(Abi.Node, "fields"));
    const ItemElem = std.meta.Elem(@FieldType(Abi.Node, "items"));
    const NameElem = std.meta.Elem(@FieldType(Abi.Node, "names"));
    const VariantElem = std.meta.Elem(@FieldType(Abi.Node, "variants"));
    allocator: std.mem.Allocator,
    references: std.AutoArrayHashMapUnmanaged(*const ast.Type, Abi.Reference) = .empty,
    fn prepare(self: *@This(), declarations: []const ast.Declaration, root: ?*const ast.Type) std.mem.Allocator.Error!struct { source: NativeField, reference: Abi.Reference } {
        const entries = try self.allocator.alloc(EntryElem, declarations.len);

        for (declarations, entries) |declaration, *entry| entry.* = try self.keepAs(EntryElem, .{
            .name = try self.keepAs(@FieldType(Abi.Entry, "name"), sourceName(declaration.name)),
            .value = try self.refAs(@FieldType(Abi.Entry, "value"), declaration.value),
        });

        const selected = if (root) |value| try self.reference(value) else Abi.empty_reference;
        var nodes: std.ArrayList(NodeElem) = .empty;

        while (nodes.items.len < self.references.count()) {
            const value = self.references.keys()[nodes.items.len];

            try nodes.append(self.allocator, try self.keepAs(NodeElem, try self.row(value)));
        }

        return .{ .source = try self.keepAs(NativeField, .{ .nodes = nodes.items, .declarations = entries }), .reference = selected };
    }
    fn reference(self: *@This(), value: *const ast.Type) std.mem.Allocator.Error!Abi.Reference {
        const index = self.references.count();
        const found = try self.references.getOrPut(self.allocator, value);

        if (!found.found_existing) found.value_ptr.* = .{ .index = index, .enumeration = value.* == .enumeration or value.* == .tagged_union };

        return found.value_ptr.*;
    }
    fn refAs(self: *@This(), comptime Target: type, value: *const ast.Type) std.mem.Allocator.Error!Target {
        return self.keepAs(Target, try self.reference(value));
    }
    fn row(self: *@This(), source: *const ast.Type) std.mem.Allocator.Error!Abi.Node {
        const NodeName = @typeInfo(@FieldType(Abi.Node, "name")).optional.child;
        const NodeChild = @typeInfo(@FieldType(Abi.Node, "child")).optional.child;
        const NodeRight = @typeInfo(@FieldType(Abi.Node, "right")).optional.child;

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
            .named => |value| result.name = try self.keepAs(NodeName, sourceName(value)),
            .optional, .list => |child| result.child = try self.refAs(NodeChild, child),
            .application => |item| {
                result.name = try self.keepAs(NodeName, sourceName(item.name));
                result.child = try self.refAs(NodeChild, item.argument);
            },
            .selection => |item| {
                result.name = try self.keepAs(NodeName, sourceName(item.name));
                result.child = try self.refAs(NodeChild, item.base);
                result.names = try self.names(item.keys);
            },
            .intersection => |item| {
                result.name = try self.keepAs(NodeName, sourceName(.{ .text = "", .span = item.span }));
                result.child = try self.refAs(NodeChild, item.left);
                result.right = try self.refAs(NodeRight, item.right);
            },
            .object => |fields| {
                const rows = try self.allocator.alloc(FieldElem, fields.len);

                for (fields, rows) |field, *slot| slot.* = try self.keepAs(FieldElem, .{
                    .name = try self.keepAs(@FieldType(Abi.Field, "name"), sourceName(field.name)),
                    .value = try self.refAs(@FieldType(Abi.Field, "value"), field.value),
                });

                result.fields = rows;
            },
            .tuple => |items| {
                const rows = try self.allocator.alloc(ItemElem, items.len);

                for (items, rows) |item, *slot| slot.* = try self.refAs(ItemElem, item);

                result.items = rows;
            },
            .enumeration => |members| result.names = try self.names(members),
            .tagged_union => |variants| {
                const rows = try self.allocator.alloc(VariantElem, variants.len);

                for (variants, rows) |item, *slot| slot.* = try self.keepAs(VariantElem, .{
                    .name = try self.keepAs(@FieldType(Abi.Variant, "name"), sourceName(item.name)),
                    .value = if (item.payload) |payload| try self.refAs(@typeInfo(@FieldType(Abi.Variant, "value")).optional.child, payload) else null,
                });

                result.variants = rows;
            },
        }

        return result;
    }
    fn names(self: *@This(), values: []const ast.Name) std.mem.Allocator.Error![]const NameElem {
        const rows = try self.allocator.alloc(NameElem, values.len);

        for (values, rows) |item, *slot| slot.* = try self.keepAs(NameElem, sourceName(item));

        return rows;
    }
    fn keepAs(self: *@This(), comptime Target: type, value: zx.facade.DerefOne(Target)) std.mem.Allocator.Error!Target {
        if (comptime @typeInfo(Target) == .pointer and @typeInfo(Target).pointer.size == .one) {
            const result = try self.allocator.create(zx.facade.DerefOne(Target));

            result.* = value;

            return result;
        }

        return value;
    }
    fn sourceName(value: ast.Name) Abi.Name {
        return .{ .text = value.text, .start = value.span.start, .end = value.span.end };
    }
};

pub const Batch = struct {
    const rule = zx.facade.Operation(@import("generated_frontend_modules_facade"), "TypeBatchResolution", "type_batch_resolution");
    const Input = rule.ValueInput;
    const Source = zx.facade.DerefOne(@FieldType(Input, "source"));
    const Aliases = zx.facade.DerefOne(@FieldType(Input, "aliases"));
    const Cache = zx.facade.DerefOne(@FieldType(Input, "resolved"));
    const Group = zx.facade.DerefOne(@typeInfo(@FieldType(Input, "grouping")).optional.child);
    const Store = zx.facade.DerefOne(@typeInfo(@FieldType(Input, "store")).optional.child);

    pub const Grouping = struct {
        owners: []const u64,
        imports: *const zx.memory.ReadColumn,
    };
    pub const StoreFields = struct {
        mismatch: ?usize,
        ends: []const u64,
        expressions: []const []const u8,
    };

    pub const Request = struct {
        allocator: std.mem.Allocator,
        target: *ir.TypeStorage,
        ids: []ir.TypeId,
        aliases: []const ir.Export = &.{},
        resolved: ?*const @FieldType(Types, "resolved") = null,
        grouping: ?Grouping = null,
        store: ?StoreFields = null,
    };
    pub fn resolve(arena: *std.heap.ArenaAllocator, request: Request, text: []const u8, parsed: anytype) std.mem.Allocator.Error!?zx.Diagnostic {
        const tree = zx.columns.view(zx.facade.DerefOne(@FieldType(Source, "types")), parsed.types);
        const source = indexedSource(Source, text, parsed, ptrOrVal(@FieldType(Source, "types"), &tree), false);
        const base = ir.TypeTable.borrow(zx.facade.DerefOne(@FieldType(Input, "base")), request.target.view());
        const resolved = if (request.resolved) |names| names.view(Cache) else Cache{ .names = &.{}, .ids = &.{} };
        const rows = ir.Export.borrowNames(request.aliases);
        const aliases = viewAliasRows(Aliases, &rows);

        const grouping: ?Group = if (request.grouping) |group| .{
            .owners = group.owners,
            .rows = zx.columns.pointer(@FieldType(Group, "rows"), group.imports),
            .name_offset = @offsetOf(ir.Export, "name"),
            .id_offset = @offsetOf(ir.Export, "type_id"),
            .stride = @sizeOf(ir.Export),
        } else null;

        const store = if (request.store) |fields| Store{
            .mismatch = if (fields.mismatch) |row| row else null,
            .ends = fields.ends,
            .expressions = fields.expressions,
        } else null;

        const input: Input = .{
            .source = ptrOrVal(@FieldType(Input, "source"), &source),
            .base = ptrOrVal(@FieldType(Input, "base"), &base),
            .resolved = ptrOrVal(@FieldType(Input, "resolved"), &resolved),
            .aliases = ptrOrVal(@FieldType(Input, "aliases"), &aliases),
            .grouping = if (grouping) |*view| ptrOrVal(@typeInfo(@FieldType(Input, "grouping")).optional.child, view) else null,
            .store = if (store) |*rules| ptrOrVal(@typeInfo(@FieldType(Input, "store")).optional.child, rules) else null,
        };

        const result = rule.executeCanonical(arena.allocator(), input) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
            else => unreachable,
        };

        if (result.diagnostic) |issue| return Diagnostics.borrow(issue);

        if (result.publication) |plan| {
            try @import("../semantic/merging/commit.zig").commitPlan(request.allocator, request.target, null, plan);
        }

        for (result.ids, 0..) |id, index| request.ids[index] = @fromBackingInt(id);

        return null;
    }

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
