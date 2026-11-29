const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const Types = @import("../types.zig");
const seed = @import("resolve_seed.zig");
const generated = @import("generated_type_resolution");
const Origins = @import("../../modules/nominal_origins.zig");
const TypeTail = @import("../semantic/merging/publication/view.zig");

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

    const allocator = arena.allocator();
    var source: SourceInput = .{};

    try source.init(allocator, view, request.node);

    const base = zx.ir.TypeTable.borrow(Abi.Table, types.items.view());
    const Aliases = std.meta.Child(@FieldType(Abi.Context, "aliases"));
    const aliases = zx.ir.Export.borrowNames(types.aliases);
    const alias_view = Batch.viewAliasRows(Aliases, &aliases);
    const resolved = types.resolved.view(Abi.Cache);

    const context: Abi.Context = .{
        .source = &source.value,
        .base = &base,
        .resolved = &resolved,
        .aliases = &alias_view,
        .visiting = types.visiting.keys(),
        .native_interface = types.native_interface,
    };

    const name = if (request.name) |value| NativeInput.sourceName(value) else Abi.empty_name;
    const delta = zx.ir.TypeTable.borrow(Abi.Table, .{});
    const cache: Abi.Cache = .{ .names = &.{}, .ids = &.{} };
    const selected: Abi.Request = .{ .context = &context, .delta = &delta, .cache = &cache, .initialize = request.initialize, .named = request.name != null, .name = &name, .reference = &source.reference };
    const origins = Origins.Table.borrow(Abi.Bindings, if (types.shared) |shared| shared.origins.items.view() else .{});
    const origin: Origins.Origin = if (types.shared) |shared| shared.origin else .{ .source = "" };

    const identity: Abi.Origin = .{
        .kind = switch (origin) {
            .source => 0,
            .native => 1,
            .external => 2,
        },
        .owner = switch (origin) {
            .source, .native => |text| text,
            .external => |entry| entry.module,
        },
        .member = if (origin == .external) origin.external.member else "",
    };

    const input: Abi.Input = .{ .request = &selected, .shared = types.shared != null, .origins = &origins, .origin = &identity };

    const result = generated.execute(&arena, &input) catch |err| switch (err) {
        error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
        else => unreachable,
    };

    if (result.publish) {
        const target = if (types.shared != null and result.origins.ids.len != 0) &types.shared.?.origins.items else null;
        const offsets = TypeTail.offsets(&types.items);

        const options: TypeTail.Options = .{
            .allocator = types.allocator,
            .payload = types.allocator,
            .types = &types.items,
            .origins = target,
            .offsets = &offsets,
            .text_mode = if (target != null) .OwnSharedOrigin else .Own,
        };

        var transaction: TypeTail = undefined;

        transaction.init(options);

        var pending = try transaction.prepare(allocator, zx.columns.view(zx.ir.TypeTable, result.delta), result.origins);

        errdefer pending.release();

        try types.resolved.publish(types.allocator, zx.columns.pointer(*const NameCache.Cache, result.cache));

        pending.publish();
    }

    if (result.diagnostic.message.len != 0) return types.reporter.fail(
        std.meta.stringToEnum(@FieldType(zx.Diagnostic, "code"), result.diagnostic.code) orelse unreachable,
        .{ .start = @intCast(result.diagnostic.start), .end = @intCast(result.diagnostic.end) },
        try types.allocator.dupe(u8, result.diagnostic.message),
    );

    return @fromBackingInt(result.id);
}

const SourceInput = struct {
    const Self = @This();

    tree: Abi.Tree = Abi.empty_tree,
    indexed: Abi.Indexed = Abi.empty_indexed,
    value: Abi.Source = undefined,
    reference: Abi.Reference = Abi.empty_reference,
    fn init(self: *Self, allocator: std.mem.Allocator, view: anytype, root: ?@TypeOf(view).Ref) std.mem.Allocator.Error!void {
        if (comptime @hasField(@TypeOf(view), "storage")) {
            inline for (@typeInfo(Abi.Tree).@"struct".field_names) |name| {
                @field(self.tree, name) = borrowColumn(@FieldType(Abi.Tree, name), @field(view.storage.types, name));
            }

            self.indexed = .{ .bytes = view.source, .types = &self.tree, .order = view.storage.type_order, .declarations = &.{}, .members = &.{} };

            const Storage = @TypeOf(view.storage);
            const Data = if (@typeInfo(Storage) == .pointer) @typeInfo(Storage).pointer.child else Storage;

            if (comptime @hasField(Data, "declarations")) {
                self.indexed.declarations = borrowColumn(@FieldType(Abi.Indexed, "declarations"), view.storage.declarations);
                self.indexed.members = borrowColumn(@FieldType(Abi.Indexed, "members"), view.storage.members);
            }

            self.value = .{ .indexed = &self.indexed, .native = null };

            if (root) |selected| self.reference = switch (selected) {
                .node => |index| .{ .enumeration = false, .index = index },
                .enumeration => |index| .{ .enumeration = true, .index = index },
            };
        } else {
            var native: NativeInput = .{ .allocator = allocator };
            const converted = try native.prepare(view.items, root);

            self.value = .{ .indexed = &self.indexed, .native = converted.source };
            self.reference = converted.reference;
        }
    }
};

fn borrowColumn(comptime T: type, values: anytype) T {
    @setEvalBranchQuota(100_000);
    comptime compatible(T, @TypeOf(values));

    return @ptrCast(values);
}

fn compatible(comptime Target: type, comptime Source: type) void {
    if (Target == Source) return;
    if (@sizeOf(Target) != @sizeOf(Source) or @alignOf(Target) != @alignOf(Source)) @compileError("type source ABI size or alignment differs");

    const target = @typeInfo(Target);
    const source = @typeInfo(Source);

    if (std.meta.activeTag(target) != std.meta.activeTag(source)) @compileError("type source ABI representation differs");

    switch (target) {
        .optional => |optional| compatible(optional.child, source.optional.child),
        .pointer => |pointer| {
            if (pointer.size != source.pointer.size or !std.meta.eql(pointer.attrs, source.pointer.attrs) or pointer.sentinel_ptr != null or source.pointer.sentinel_ptr != null) @compileError("type source ABI pointer shape differs");

            compatible(pointer.child, source.pointer.child);
        },
        .@"struct" => |structure| {
            if (structure.field_names.len != source.@"struct".field_names.len) @compileError("type source ABI field count differs");

            for (structure.field_names) |name| {
                if (!@hasField(Source, name)) @compileError("type source ABI field is missing");
                if (@offsetOf(Target, name) != @offsetOf(Source, name)) @compileError("type source ABI field offset differs");

                compatible(@FieldType(Target, name), @FieldType(Source, name));
            }
        },
        .@"enum" => |enumeration| {
            compatible(enumeration.tag_type, source.@"enum".tag_type);

            if (enumeration.field_names.len != source.@"enum".field_names.len) @compileError("type source ABI enum count differs");

            for (enumeration.field_names) |name| {
                if (!@hasField(Source, name)) @compileError("type source ABI enum member is missing");
                if (@backingInt(@field(Target, name)) != @backingInt(@field(Source, name))) @compileError("type source ABI enum value differs");
            }
        },
        else => @compileError("type source ABI leaf type differs"),
    }
}

pub const Abi = struct {
    pub const Input = child(generated.Input);
    pub const Request = child(@FieldType(Input, "request"));
    pub const Bindings = child(@FieldType(Input, "origins"));
    pub const Origin = child(@FieldType(Input, "origin"));
    pub const Context = child(@FieldType(Request, "context"));
    pub const Table = child(@FieldType(Context, "base"));
    pub const Cache = child(@FieldType(Context, "resolved"));
    pub const Source = child(@FieldType(Context, "source"));
    pub const Indexed = child(@FieldType(Source, "indexed"));
    pub const Tree = child(@FieldType(Indexed, "types"));
    pub const Native = child(@typeInfo(@FieldType(Source, "native")).optional.child);
    pub const Node = child(child(@FieldType(Native, "nodes")));
    pub const Field = child(child(@FieldType(Native, "fields")));
    pub const Item = child(child(@FieldType(Native, "items")));
    pub const Entry = child(child(@FieldType(Native, "declarations")));
    pub const Enumeration = child(child(@FieldType(Native, "enumerations")));
    pub const Name = child(@FieldType(Request, "name"));
    pub const Reference = child(@FieldType(Request, "reference"));
    pub const empty_name: Name = .{ .text = "", .start = 0, .end = 0 };
    pub const empty_reference: Reference = .{ .enumeration = false, .index = 0 };
    pub const empty_tree: Tree = .{ .nodes = &.{}, .fields = &.{}, .items = &.{} };
    pub const empty_indexed: Indexed = .{ .bytes = &.{}, .types = &empty_tree, .order = &.{}, .declarations = &.{}, .members = &.{} };

    fn child(comptime T: type) type {
        return @typeInfo(T).pointer.child;
    }
};

pub const NameCache = struct {
    const memory = zx.memory;
    const publication = @import("generated_type_resolution_publication");
    const lookup = @import("generated_resolved_name_lookup");
    const Input = std.meta.Child(publication.Input);
    pub const Cache = std.meta.Child(@FieldType(Input, "cache"));
    const Self = @This();

    const Columns = struct {
        names: std.ArrayList([]const u8) = .empty,
        ids: std.ArrayList(u32) = .empty,
    };
    columns: Columns = .{},
    buckets: []u32 = &.{},
    pub fn count(self: *const Self) u32 {
        return @intCast(self.columns.names.items.len);
    }
    pub fn view(self: *const Self, comptime Layout: type) Layout {
        return .{ .names = self.columns.names.items, .ids = self.columns.ids.items };
    }
    fn position(self: *const Self, name: []const u8) ?usize {
        const keys = memory.borrowTextSlice(self.columns.names.items);
        const InputView = std.meta.Child(lookup.Input);

        const input: InputView = .{
            .names = self.columns.names.items,
            .keys = @ptrCast(&keys),
            .buckets = self.buckets,
            .name = name,
        };

        var scratch = std.heap.FixedBufferAllocator.init(&.{});
        const row = lookup.executeIn(scratch.allocator(), &input) catch unreachable;

        return @intCast(row orelse return null);
    }
    pub fn get(self: *const Self, name: []const u8) ?zx.ir.TypeId {
        return @fromBackingInt(self.columns.ids.items[self.position(name) orelse return null]);
    }
    pub fn put(self: *Self, allocator: std.mem.Allocator, name: []const u8, id: zx.ir.TypeId) std.mem.Allocator.Error!void {
        if (self.position(name)) |row| {
            self.columns.ids.items[row] = @backingInt(id);

            return;
        }

        try self.publish(allocator, &.{ .names = &.{name}, .ids = &.{@backingInt(id)} });
    }
    pub fn publish(self: *Self, allocator: std.mem.Allocator, cache: *const Cache) std.mem.Allocator.Error!void {
        const first = self.columns.names.items.len;

        if (cache.names.len != 0) {
            const required = std.math.add(usize, first, cache.names.len) catch return error.OutOfMemory;

            if (required > std.math.maxInt(u32)) return error.OutOfMemory;
            try self.columns.names.ensureTotalCapacity(allocator, required);
            try self.columns.ids.ensureTotalCapacity(allocator, required);

            self.columns.names.appendSliceAssumeCapacity(cache.names);
            self.columns.ids.appendSliceAssumeCapacity(cache.ids);
        }

        errdefer if (cache.names.len != 0) {
            self.columns.names.shrinkRetainingCapacity(first);
            self.columns.ids.shrinkRetainingCapacity(first);
        };

        const keys = memory.borrowTextSlice(self.columns.names.items);

        const input: Input = .{
            .cache = cache,
            .keys = @ptrCast(&keys),
            .buckets = self.buckets,
            .first = first,
        };

        var arena = std.heap.ArenaAllocator.init(allocator);

        defer arena.deinit();

        var buffer: [512]u8 = undefined;
        var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());

        const updated = (publication.executeIn(scratch.allocator(), &input) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
            else => unreachable,
        }) orelse return;

        if (updated.rebuilt) |next| {
            const owned = try allocator.dupe(u32, next);

            allocator.free(self.buckets);

            self.buckets = owned;
        }

        if (updated.changes) |changes| {
            for (changes.slots, changes.entries) |slot, entry| {
                self.buckets[@intCast(slot)] = entry;
            }
        }
    }
};

pub const NativeInput = struct {
    const ast = @import("zx").ast;
    const Self = @This();
    const Pending = struct { value: *const ast.Type, node: *Abi.Node };

    allocator: std.mem.Allocator,
    nodes: std.ArrayList(*const Abi.Node) = .empty,
    fields: std.ArrayList(*const Abi.Field) = .empty,
    items: std.ArrayList(*const Abi.Item) = .empty,
    declarations: std.ArrayList(*const Abi.Entry) = .empty,
    enumerations: std.ArrayList(*const Abi.Enumeration) = .empty,
    members: std.ArrayList(*const Abi.Name) = .empty,
    references: std.AutoHashMapUnmanaged(*const ast.Type, *const Abi.Reference) = .empty,
    pending: std.ArrayList(Pending) = .empty,
    pub fn prepare(self: *Self, declarations: []const ast.Declaration, root: ?*const ast.Type) std.mem.Allocator.Error!struct { source: *const Abi.Native, reference: Abi.Reference } {
        for (declarations) |declaration| {
            const name = try self.keep(Abi.Name, sourceName(declaration.name));
            const declared = try self.reference(declaration.value);

            try self.declarations.append(self.allocator, try self.keep(Abi.Entry, .{ .name = name, .value = declared }));
        }

        const root_reference = if (root) |value| (try self.reference(value)).* else Abi.empty_reference;

        while (self.pending.pop()) |pending| try self.fill(pending);

        return .{ .source = try self.keep(Abi.Native, .{
            .nodes = self.nodes.items,
            .fields = self.fields.items,
            .items = self.items.items,
            .declarations = self.declarations.items,
            .enumerations = self.enumerations.items,
            .members = self.members.items,
        }), .reference = root_reference };
    }
    pub fn reference(self: *Self, value: *const ast.Type) std.mem.Allocator.Error!*const Abi.Reference {
        if (self.references.get(value)) |found| return found;

        const enumeration = value.* == .enumeration;
        const result = try self.keep(Abi.Reference, .{ .enumeration = enumeration, .index = if (enumeration) self.enumerations.items.len else self.nodes.items.len });

        try self.references.put(self.allocator, value, result);

        if (enumeration) {
            const first = self.members.items.len;

            for (value.enumeration) |member| try self.members.append(self.allocator, try self.keep(Abi.Name, sourceName(member)));
            try self.enumerations.append(self.allocator, try self.keep(Abi.Enumeration, .{ .first = first, .count = value.enumeration.len }));
        } else {
            const target = try self.allocator.create(Abi.Node);

            try self.nodes.append(self.allocator, target);
            try self.pending.append(self.allocator, .{ .value = value, .node = target });
        }

        return result;
    }
    fn fill(self: *Self, pending: Pending) std.mem.Allocator.Error!void {
        var result: Abi.Node = .{ .kind = .Named, .name = &Abi.empty_name, .child = &Abi.empty_reference, .count = 0, .position = 0 };

        switch (pending.value.*) {
            .named => |name| result.name = try self.keep(Abi.Name, sourceName(name)),
            .optional, .list => |child| {
                result.kind = if (pending.value.* == .optional) .Optional else .List;
                result.child = try self.reference(child);
            },
            .application => |application| {
                result.kind = .Application;
                result.name = try self.keep(Abi.Name, sourceName(application.name));
                result.child = try self.reference(application.argument);
            },
            .selection => |selection| {
                result.kind = .Selection;
                result.name = try self.keep(Abi.Name, sourceName(selection.name));
                result.child = try self.reference(selection.base);
                result.count = selection.keys.len;
                result.position = if (selection.keys.len == 0) 0 else self.items.items.len + 1;

                for (selection.keys, 0..) |key, index| {
                    const key_node = try self.keep(ast.Type, .{ .named = key });
                    const value = try self.reference(key_node);
                    const next = if (index + 1 == selection.keys.len) 0 else self.items.items.len + 2;

                    try self.items.append(self.allocator, try self.keep(Abi.Item, .{ .value = value, .next = next }));
                }
            },
            .intersection => |intersection| {
                result.kind = .Intersection;
                result.name = try self.keep(Abi.Name, sourceName(.{ .text = "&", .span = intersection.span }));
                result.child = try self.reference(intersection.left);
                result.position = (try self.reference(intersection.right)).index;
            },
            .object => |fields| {
                result.kind = .Object;
                result.count = fields.len;
                result.position = if (fields.len == 0) 0 else self.fields.items.len + 1;

                for (fields, 0..) |field, index| {
                    const name = try self.keep(Abi.Name, sourceName(field.name));
                    const child = try self.reference(field.value);
                    const next = if (index + 1 == fields.len) 0 else self.fields.items.len + 2;

                    try self.fields.append(self.allocator, try self.keep(Abi.Field, .{ .name = name, .value = child, .next = next }));
                }
            },
            .tuple => |items| {
                result.kind = .Tuple;
                result.count = items.len;
                result.position = if (items.len == 0) 0 else self.items.items.len + 1;

                for (items, 0..) |item, index| {
                    const child = try self.reference(item);
                    const next = if (index + 1 == items.len) 0 else self.items.items.len + 2;

                    try self.items.append(self.allocator, try self.keep(Abi.Item, .{ .value = child, .next = next }));
                }
            },
            .enumeration => unreachable,
        }

        pending.node.* = result;
    }

    fn keep(self: *Self, comptime T: type, value: T) std.mem.Allocator.Error!*const T {
        const result = try self.allocator.create(T);

        result.* = value;

        return result;
    }
    pub fn sourceName(name: ast.Name) Abi.Name {
        return .{ .text = name.text, .start = name.span.start, .end = name.span.end };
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

        const source: Source = .{
            .bytes = text,
            .types = &tree,
            .order = parsed.type_order,
            .declarations = zx.columns.slice(@FieldType(Source, "declarations"), parsed.declarations),
            .members = &.{},
        };

        const base = ir.TypeTable.borrow(std.meta.Child(@FieldType(Input, "base")), request.target.view());
        const resolved = if (request.resolved) |names| names.view(Cache) else Cache{ .names = &.{}, .ids = &.{} };
        const rows = ir.Export.borrowNames(request.aliases);
        const aliases = viewAliasRows(Aliases, &rows);
        const Names = std.meta.Child(@FieldType(Group, "names"));
        const Ids = std.meta.Child(@FieldType(Group, "ids"));
        const group_names = if (request.grouping) |group| aliasColumn(Names, group.imports, "name") else undefined;
        const group_ids = if (request.grouping) |group| aliasColumn(Ids, group.imports, "type_id") else undefined;

        const grouping: ?Group = if (request.grouping) |group| .{
            .owners = group.owners,
            .names = &group_names,
            .ids = &group_ids,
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

        if (result.diagnostic.message.len != 0) return .{
            .code = std.meta.stringToEnum(@FieldType(zx.Diagnostic, "code"), result.diagnostic.code) orelse unreachable,
            .span = .{ .start = @intCast(result.diagnostic.start), .end = @intCast(result.diagnostic.end) },
            .message = result.diagnostic.message,
        };

        for (result.ids, 0..) |id, index| request.ids[index] = @fromBackingInt(id);

        if (result.delta.kinds.len != 0) {
            try @import("../semantic/merging/commit.zig").appendTypes(request.allocator, request.target, result.delta.*);
        }

        return null;
    }
    fn aliasColumn(comptime Column: type, source: *const zx.memory.ReadColumn, comptime field: []const u8) Column {
        return .{
            .bytes = source.bytes,
            .count = source.count,
            .list_offset = source.offset,
            .list_stride = source.stride,
            .offset = @offsetOf(ir.Export, field),
            .stride = @sizeOf(ir.Export),
        };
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
