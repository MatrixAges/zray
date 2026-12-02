const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const Types = @import("../types.zig");

pub fn initialize(self: *Types, view: anytype) zx.Error!void {
    const first = self.items.view().count();

    if (first == 0) for (std.enums.values(ir.Scalar)) |scalar| try self.items.append(self.allocator, .{ .scalar = scalar });

    const declarations = view.declarations();

    for (self.aliases, 0..) |alias, index| {
        if (builtin(alias.name) != null or std.mem.eql(u8, alias.name, "Array")) return self.reporter.fail(.name, .{ .start = 0, .end = 0 }, "an imported type cannot replace a built-in type");
        for (self.aliases[0..index]) |previous| if (std.mem.eql(u8, alias.name, previous.name)) return self.reporter.fail(.name, .{ .start = 0, .end = 0 }, "duplicate imported type name");

        var declared = declarations.iterator();

        while (declared.next()) |declaration| if (std.mem.eql(u8, alias.name, declaration.name.text)) return self.reporter.fail(.name, declaration.name.span, "a local type cannot replace an imported type");
    }

    var declared = declarations.iterator();
    var index: usize = 0;

    while (declared.next()) |declaration| : (index += 1) {
        if (builtin(declaration.name.text) != null or std.mem.eql(u8, declaration.name.text, "Array")) return self.reporter.fail(.name, declaration.name.span, "a type cannot replace a built-in scalar");

        var previous = declarations.iterator();

        for (0..index) |_| if (std.mem.eql(u8, previous.next().?.name.text, declaration.name.text)) return self.reporter.fail(.name, declaration.name.span, "duplicate type declaration");
    }

    declared = declarations.iterator();

    while (declared.next()) |declaration| _ = try named(self, view, declaration.name);
    if (self.shared) |shared| try @import("shared_seed.zig").resolve(self, first, shared);
}

pub fn named(self: *Types, view: anytype, name: zx.ast.Name) zx.Error!ir.TypeId {
    if (builtin(name.text)) |scalar| return Types.scalarId(scalar);
    if (self.resolved.get(name.text)) |id| return id;
    for (self.aliases) |alias| if (std.mem.eql(u8, alias.name, name.text)) return alias.type_id;
    if (self.visiting.contains(name.text)) return self.reporter.fail(.type_mismatch, name.span, "recursive type aliases are not supported");
    if (self.visiting.count() >= 256) return self.reporter.fail(.unsupported, name.span, "type alias nesting exceeds 256 levels");

    var declarations = view.declarations().iterator();

    while (declarations.next()) |declaration| {
        if (!std.mem.eql(u8, declaration.name.text, name.text)) continue;
        try self.visiting.put(self.allocator, name.text, {});

        defer _ = self.visiting.swapRemove(name.text);
        const kind = view.kind(declaration.value);
        const named_text = if (self.native_interface and kind == .named) view.name(declaration.value).text else "";
        const is_mutable = std.mem.eql(u8, named_text, "mutable_opaque");

        const id = if (is_mutable or std.mem.eql(u8, named_text, "opaque")) blk: {
            const id: ir.TypeId = @fromBackingInt(@intCast(self.items.view().count()));

            try self.items.append(self.allocator, .{ .native_reference = try self.allocator.dupe(u8, declaration.name.text) });

            if (is_mutable) self.items.first.items[@backingInt(id)] = 1;

            break :blk id;
        } else if (kind == .enumeration) try enumValue(self, view, declaration.name, view.members(declaration.value), false) else if (kind == .tagged_union) try enumValue(self, view, declaration.name, view.variants(declaration.value), true) else try node(self, view, declaration.value);

        try self.resolved.put(self.allocator, name.text, id);

        return id;
    }

    const normalized = try @import("name_seed.zig").normalize(self.allocator, name);

    if (!std.mem.eql(u8, normalized.text, name.text)) return named(self, view, normalized);

    return self.reporter.fail(.name, name.span, "unknown or unsupported type");
}

pub fn node(self: *Types, view: anytype, value: @TypeOf(view).Ref) zx.Error!ir.TypeId {
    switch (view.kind(value)) {
        .named => return named(self, view, view.name(value)),
        .optional => return self.wrap(.optional, try node(self, view, view.child(value))),
        .list => return self.wrap(.list, try node(self, view, view.child(value))),
        .tuple => {
            const children = view.children(value);
            const items = try self.allocator.alloc(ir.TypeId, children.count());
            var iterator = children.iterator();

            for (items) |*item| item.* = try node(self, view, iterator.next().?);

            return self.tuple(items);
        },
        .enumeration, .tagged_union => return self.reporter.fail(.type_mismatch, .{ .start = 0, .end = 0 }, "enum types require a named declaration"),
        .application => {
            const name = view.name(value);

            if (std.mem.eql(u8, name.text, "Array")) return self.wrap(.list, try node(self, view, view.child(value)));

            return self.reporter.fail(.unsupported, name.span, "generic and database types are not enabled");
        },
        .selection, .intersection => return @import("object_operations_seed.zig").resolve(self, view, value),
        .object => return self.object(try resolveFields(self, view, view.fields(value), false)),
    }
}

fn resolveFields(self: *Types, view: anytype, entries: anytype, comptime is_union: bool) zx.Error!Types.Fields {
    const resolved_fields = try Types.Fields.init(self.allocator, entries.count());
    var iterator = entries.iterator();

    for (0..entries.count()) |index| {
        const entry = iterator.next().?;

        for (resolved_fields.names[0..index]) |prev| if (std.mem.eql(u8, prev, entry.name.text)) return self.reporter.fail(.name, entry.name.span, if (is_union) "duplicate enum member" else "duplicate object field");

        const ref = if (is_union) entry.payload else @as(?@TypeOf(entry.value), entry.value);
        const type_id = if (ref) |target| try node(self, view, target) else Types.scalarId(.void);

        if (type_id == Types.scalarId(.void) and (!is_union or ref != null)) return self.reporter.fail(.type_mismatch, entry.name.span, if (is_union) "enum variant payloads cannot have type void" else "object fields cannot have type void");
        if (is_union and self.items.view().get(type_id) == .task) return self.reporter.fail(.type_mismatch, entry.name.span, "enum variant payloads cannot be tasks");

        resolved_fields.set(index, try self.allocator.dupe(u8, entry.name.text), type_id);
    }

    return resolved_fields;
}

fn enumValue(self: *Types, view: anytype, name: zx.ast.Name, entries: anytype, comptime is_union: bool) zx.Error!ir.TypeId {
    if (entries.count() == 0) return self.reporter.fail(.type_mismatch, name.span, "an enum must have at least one member");

    const duped_name = try self.allocator.dupe(u8, name.text);
    const id: ir.TypeId = @fromBackingInt(@intCast(self.items.view().count()));

    if (is_union) {
        const fields = try resolveFields(self, view, entries, true);

        try self.items.append(self.allocator, .{ .tagged_union = .{ .name = duped_name, .variants = .{ .names = fields.names, .types = fields.types, .len = entries.count() } } });
    } else {
        const names = try self.allocator.alloc([]const u8, entries.count());
        var iterator = entries.iterator();

        for (names, 0..) |*text, index| {
            const member = iterator.next().?;

            for (names[0..index]) |previous| if (std.mem.eql(u8, previous, member.text)) return self.reporter.fail(.name, member.span, "duplicate enum member");

            text.* = try self.allocator.dupe(u8, member.text);
        }

        try self.items.append(self.allocator, .{ .enumeration = .{ .name = duped_name, .members = names } });
    }

    return id;
}

fn builtin(name: []const u8) ?ir.Scalar {
    if (std.mem.eql(u8, name, "number")) return .f64;
    if (std.mem.eql(u8, name, "boolean")) return .bool;

    return std.meta.stringToEnum(ir.Scalar, name);
}
