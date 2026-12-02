const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const Types = @import("../types.zig");
const seed = @import("resolve_seed.zig");
const generated = @import("generated_type_resolution");
const Origins = @import("../../modules/nominal_origins.zig");
const TypeTail = @import("../semantic/merging/publication/view.zig");
const Diagnostics = @import("../../frontend/parse.zig").Diagnostics;

pub fn initialize(self: *Types, view: anytype) zx.Error!void {
    if (!@import("parser_options").generated_parser) return seed.initialize(self, view);

    _ = try execute(self, view, .{ .initialize = true });
}

pub fn named(self: *Types, view: anytype, name: zx.ast.Name) zx.Error!ir.TypeId {
    if (!@import("parser_options").generated_parser) return seed.named(self, view, name);

    return execute(self, view, .{ .name = name });
}

pub fn node(self: *Types, view: anytype, value: @TypeOf(view).Ref) zx.Error!ir.TypeId {
    if (!@import("parser_options").generated_parser) return seed.node(self, view, value);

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

    const indexed = comptime @hasField(@TypeOf(view), "storage");
    const tree = if (indexed) zx.columns.view(Abi.Tree, view.storage.types) else undefined;
    const parsed: ?Abi.Indexed = if (indexed) indexedSource(Abi.Indexed, view.source, view.storage, &tree, true) else null;
    var native = NativeInput{ .allocator = arena.allocator() };
    const converted = if (indexed) undefined else try native.prepare(view.items, request.node);

    const reference: Abi.Reference = if (indexed) reference: {
        const selected = request.node orelse break :reference Abi.empty_reference;

        break :reference switch (selected) {
            .node => |index| .{ .enumeration = false, .index = index },
            .enumeration => |index| .{ .enumeration = true, .index = index },
        };
    } else converted.reference;

    const aliases = ir.Export.borrowNames(types.aliases);
    const name = if (request.name) |value| NativeInput.sourceName(value) else null;
    const origins = Origins.Table.borrow(Abi.Bindings, if (types.shared) |shared| shared.origins.items.view() else .{});

    const identity: ?Abi.Origin = if (types.shared) |shared| switch (shared.origin) {
        .source => |owner| .{ .kind = 0, .owner = owner, .member = "" },
        .native => |owner| .{ .kind = 1, .owner = owner, .member = "" },
        .external => |entry| .{ .kind = 2, .owner = entry.module, .member = entry.member },
    } else null;

    const input: Abi.Input = .{
        .base = &ir.TypeTable.borrow(Abi.Table, types.items.view()),
        .resolved = &types.resolved.view(Abi.Cache),
        .visiting = types.visiting.keys(),
        .native_interface = types.native_interface,
        .indexed = if (parsed) |*value| value else null,
        .native = if (indexed) null else converted.source,
        .alias_rows = zx.columns.pointer(@FieldType(Abi.Input, "alias_rows"), &aliases),
        .initialize = request.initialize,
        .name = if (name) |*value| value else null,
        .reference = &reference,
        .origins = &origins,
        .origin = if (identity) |*value| value else null,
    };

    const result = generated.execute(&arena, &input) catch |err| switch (err) {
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

        try types.resolved.publish(types.allocator, zx.columns.pointer(*const NameCache.Cache, result.cache));

        pending.publish();
    }

    if (result.diagnostic) |issue| return Diagnostics.report(types.allocator, types.reporter, issue);

    return @fromBackingInt(result.id);
}

fn indexedSource(comptime Layout: type, source: []const u8, storage: anytype, tree: @FieldType(Layout, "types"), comptime include_members: bool) Layout {
    const Data = if (@typeInfo(@TypeOf(storage)) == .pointer) std.meta.Child(@TypeOf(storage)) else @TypeOf(storage);

    return .{
        .bytes = source,
        .types = tree,
        .order = storage.type_order,
        .declarations = if (@hasField(Data, "declarations")) zx.columns.slice(@FieldType(Layout, "declarations"), storage.declarations) else &.{},
        .members = if (include_members and @hasField(Data, "members")) zx.columns.slice(@FieldType(Layout, "members"), storage.members) else &.{},
        .member_types = if (include_members and @hasField(Data, "member_types")) storage.member_types else &.{},
    };
}

pub const Abi = struct {
    pub const Input = child(generated.Input);
    pub const Bindings = child(@FieldType(Input, "origins"));
    pub const Origin = child(@typeInfo(@FieldType(Input, "origin")).optional.child);
    pub const Table = child(@FieldType(Input, "base"));
    pub const Cache = child(@FieldType(Input, "resolved"));
    pub const Indexed = child(@typeInfo(@FieldType(Input, "indexed")).optional.child);
    pub const Tree = child(@FieldType(Indexed, "types"));
    pub const Native = child(@typeInfo(@FieldType(Input, "native")).optional.child);
    pub const Node = child(child(@FieldType(Native, "nodes")));
    pub const Field = child(child(@FieldType(Node, "fields")));
    pub const Variant = child(child(@FieldType(Node, "variants")));
    pub const Entry = child(child(@FieldType(Native, "declarations")));
    pub const Name = child(@typeInfo(@FieldType(Input, "name")).optional.child);
    pub const Reference = child(@FieldType(Input, "reference"));
    pub const empty_reference: Reference = .{ .enumeration = false, .index = 0 };

    fn child(comptime T: type) type {
        return @typeInfo(T).pointer.child;
    }
};

pub const NameCache = struct {
    const lookup = @import("generated_resolved_name_lookup");
    pub const Cache = Abi.Cache;
    const Self = @This();

    const Columns = struct {
        names: std.ArrayList([]const u8) = .empty,
        ids: std.ArrayList(u32) = .empty,
    };
    columns: Columns = .{},
    pub fn count(self: *const Self) u32 {
        return @intCast(self.columns.names.items.len);
    }
    pub fn view(self: *const Self, comptime Layout: type) Layout {
        return .{ .names = self.columns.names.items, .ids = self.columns.ids.items };
    }
    pub fn get(self: *const Self, name: []const u8) ?zx.ir.TypeId {
        var scratch = std.heap.FixedBufferAllocator.init(&.{});
        const cache = self.view(std.meta.Child(@FieldType(std.meta.Child(lookup.Input), "cache")));
        const result = lookup.executeIn(scratch.allocator(), &.{ .cache = &cache, .name = name }) catch unreachable;

        return if (result) |id| @fromBackingInt(id) else null;
    }
    pub fn publish(self: *Self, allocator: std.mem.Allocator, cache: *const Cache) std.mem.Allocator.Error!void {
        if (cache.names.len > std.math.maxInt(u32) - self.count()) return error.OutOfMemory;
        try self.columns.names.ensureUnusedCapacity(allocator, cache.names.len);
        try self.columns.ids.ensureUnusedCapacity(allocator, cache.ids.len);

        self.columns.names.appendSliceAssumeCapacity(cache.names);
        self.columns.ids.appendSliceAssumeCapacity(cache.ids);
    }
};

const NativeInput = struct {
    const ast = zx.ast;
    allocator: std.mem.Allocator,
    references: std.AutoArrayHashMapUnmanaged(*const ast.Type, *const Abi.Reference) = .empty,
    fn prepare(self: *@This(), declarations: []const ast.Declaration, root: ?*const ast.Type) std.mem.Allocator.Error!struct { source: *const Abi.Native, reference: Abi.Reference } {
        const entries = try self.allocator.alloc(*const Abi.Entry, declarations.len);

        for (declarations, entries) |declaration, *entry| entry.* = try self.keep(Abi.Entry, .{
            .name = try self.keep(Abi.Name, sourceName(declaration.name)),
            .value = try self.reference(declaration.value),
        });

        const selected = if (root) |value| (try self.reference(value)).* else Abi.empty_reference;
        var nodes: std.ArrayList(*const Abi.Node) = .empty;

        while (nodes.items.len < self.references.count()) {
            const value = self.references.keys()[nodes.items.len];

            try nodes.append(self.allocator, try self.keep(Abi.Node, try self.row(value)));
        }

        return .{ .source = try self.keep(Abi.Native, .{ .nodes = nodes.items, .declarations = entries }), .reference = selected };
    }
    fn reference(self: *@This(), value: *const ast.Type) std.mem.Allocator.Error!*const Abi.Reference {
        const index = self.references.count();
        const found = try self.references.getOrPut(self.allocator, value);

        if (!found.found_existing) found.value_ptr.* = try self.keep(Abi.Reference, .{ .index = index, .enumeration = value.* == .enumeration or value.* == .tagged_union });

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
            .named => |value| result.name = try self.keep(Abi.Name, sourceName(value)),
            .optional, .list => |child| result.child = try self.reference(child),
            .application => |item| {
                result.name = try self.keep(Abi.Name, sourceName(item.name));
                result.child = try self.reference(item.argument);
            },
            .selection => |item| {
                result.name = try self.keep(Abi.Name, sourceName(item.name));
                result.child = try self.reference(item.base);
                result.names = try self.names(item.keys);
            },
            .intersection => |item| {
                result.name = try self.keep(Abi.Name, sourceName(.{ .text = "", .span = item.span }));
                result.child = try self.reference(item.left);
                result.right = try self.reference(item.right);
            },
            .object => |fields| {
                const rows = try self.allocator.alloc(*const Abi.Field, fields.len);

                for (fields, rows) |field, *slot| slot.* = try self.keep(Abi.Field, .{
                    .name = try self.keep(Abi.Name, sourceName(field.name)),
                    .value = try self.reference(field.value),
                });

                result.fields = rows;
            },
            .tuple => |items| {
                const rows = try self.allocator.alloc(*const Abi.Reference, items.len);

                for (items, rows) |item, *slot| slot.* = try self.reference(item);

                result.items = rows;
            },
            .enumeration => |members| result.names = try self.names(members),
            .tagged_union => |variants| {
                const rows = try self.allocator.alloc(*const Abi.Variant, variants.len);

                for (variants, rows) |item, *slot| slot.* = try self.keep(Abi.Variant, .{
                    .name = try self.keep(Abi.Name, sourceName(item.name)),
                    .value = if (item.payload) |payload| try self.reference(payload) else null,
                });

                result.variants = rows;
            },
        }

        return result;
    }
    fn names(self: *@This(), values: []const ast.Name) std.mem.Allocator.Error![]const *const Abi.Name {
        const rows = try self.allocator.alloc(*const Abi.Name, values.len);

        for (values, rows) |item, *slot| slot.* = try self.keep(Abi.Name, sourceName(item));

        return rows;
    }
    fn keep(self: *@This(), comptime T: type, value: T) std.mem.Allocator.Error!*const T {
        const result = try self.allocator.create(T);

        result.* = value;

        return result;
    }
    fn sourceName(value: ast.Name) Abi.Name {
        return .{ .text = value.text, .start = value.span.start, .end = value.span.end };
    }
};

pub const Batch = struct {
    const rule = @import("generated_type_batch_resolution");
    const Input = std.meta.Child(rule.Input);
    const Source = std.meta.Child(@FieldType(Input, "source"));
    const Aliases = std.meta.Child(@FieldType(Input, "aliases"));
    const Cache = std.meta.Child(@FieldType(Input, "resolved"));
    const Group = std.meta.Child(@typeInfo(@FieldType(Input, "grouping")).optional.child);
    const Store = std.meta.Child(@typeInfo(@FieldType(Input, "store")).optional.child);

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
        const tree = zx.columns.view(std.meta.Child(@FieldType(Source, "types")), parsed.types);
        const source = indexedSource(Source, text, parsed, &tree, false);
        const base = ir.TypeTable.borrow(std.meta.Child(@FieldType(Input, "base")), request.target.view());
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
            .source = &source,
            .base = &base,
            .resolved = &resolved,
            .aliases = &aliases,
            .grouping = if (grouping) |*view| view else null,
            .store = if (store) |*rules| rules else null,
        };

        const result = rule.execute(arena, &input) catch |err| switch (@as(anyerror, err)) {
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
