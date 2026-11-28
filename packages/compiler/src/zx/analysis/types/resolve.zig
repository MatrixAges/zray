const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const Types = @import("../types.zig");
const seed = @import("resolve_seed.zig");
const generated = @import("generated_type_resolution");
const model = @import("../semantic/resolving/host/model.zig");
const Origins = @import("../../modules/nominal_origins.zig");
const TypeTail = @import("../semantic/merging/publication/view.zig");
const Names = @import("../semantic/resolving/host/names.zig");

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

fn Request(comptime View: type) type {
    return struct {
        initialize: bool = false,
        name: ?zx.ast.Name = null,
        node: ?View.Ref = null,
    };
}

fn execute(types: *Types, view: anytype, request: Request(@TypeOf(view))) zx.Error!zx.ir.TypeId {
    var arena = std.heap.ArenaAllocator.init(types.scratch orelse types.allocator);

    defer arena.deinit();

    const allocator = arena.allocator();
    var source: SourceInput = .{};

    try source.init(allocator, view, request.node);

    const base = zx.ir.TypeTable.borrow(model.Table, types.items.view());
    const Aliases = std.meta.Child(@FieldType(model.Context, "aliases"));
    const aliases = @import("../semantic/resolving/host/aliases.zig").borrow(types.aliases);
    const alias_view = aliases.view(Aliases);
    const resolved = types.resolved.view(model.Cache);

    const context: model.Context = .{
        .source = &source.value,
        .base = &base,
        .resolved = &resolved,
        .aliases = &alias_view,
        .visiting = types.visiting.keys(),
        .native_interface = types.native_interface,
    };

    const name = if (request.name) |value| @import("../semantic/resolving/host/native.zig").named(value) else model.empty_name;
    const delta = zx.ir.TypeTable.borrow(model.Table, .{});
    const cache: model.Cache = .{ .names = &.{}, .ids = &.{} };
    const selected: model.Request = .{ .context = &context, .delta = &delta, .cache = &cache, .initialize = request.initialize, .named = request.name != null, .name = &name, .reference = &source.reference };
    const origins = Origins.Table.borrow(model.Bindings, if (types.shared) |shared| shared.origins.items.view() else .{});
    const origin: Origins.Origin = if (types.shared) |shared| shared.origin else .{ .source = "" };

    const identity: model.Origin = .{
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

    const input: model.Input = .{ .request = &selected, .shared = types.shared != null, .origins = &origins, .origin = &identity };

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

        try types.resolved.publish(types.allocator, zx.columns.pointer(*const Names.Cache, result.cache));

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

    tree: model.Tree = model.empty_tree,
    indexed: model.Indexed = model.empty_indexed,
    value: model.Source = undefined,
    reference: model.Reference = model.empty_reference,
    fn init(self: *Self, allocator: std.mem.Allocator, view: anytype, root: ?@TypeOf(view).Ref) std.mem.Allocator.Error!void {
        if (comptime @hasField(@TypeOf(view), "storage")) {
            inline for (@typeInfo(model.Tree).@"struct".field_names) |name| {
                @field(self.tree, name) = borrowColumn(@FieldType(model.Tree, name), @field(view.storage.types, name));
            }

            self.indexed = .{ .bytes = view.source, .types = &self.tree, .order = view.storage.type_order, .declarations = &.{}, .members = &.{} };

            const Storage = @TypeOf(view.storage);
            const Data = if (@typeInfo(Storage) == .pointer) @typeInfo(Storage).pointer.child else Storage;

            if (comptime @hasField(Data, "declarations")) {
                self.indexed.declarations = borrowColumn(@FieldType(model.Indexed, "declarations"), view.storage.declarations);
                self.indexed.members = borrowColumn(@FieldType(model.Indexed, "members"), view.storage.members);
            }

            self.value = .{ .indexed = &self.indexed, .native = null };

            if (root) |selected| self.reference = switch (selected) {
                .node => |index| .{ .enumeration = false, .index = index },
                .enumeration => |index| .{ .enumeration = true, .index = index },
            };
        } else {
            var native: @import("../semantic/resolving/host/native.zig") = .{ .allocator = allocator };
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
