const std = @import("std");
const zx = @import("zx");
const ast = zx.ast;

pub const Native = struct {
    const Self = @This();
    pub const Ref = *const ast.Type;

    items: []const ast.Declaration,
    pub fn declarations(self: Self) Sequence(ast.Declaration) {
        return .{ .items = self.items };
    }

    pub fn kind(_: Self, value: Ref) std.meta.Tag(ast.Type) {
        return std.meta.activeTag(value.*);
    }
    pub fn name(_: Self, value: Ref) ast.Name {
        return switch (value.*) {
            .named => |item| item,
            .application => |item| item.name,
            .selection => |item| item.name,
            .intersection => |item| .{ .text = "&", .span = item.span },
            else => unreachable,
        };
    }

    pub fn child(_: Self, value: Ref) Ref {
        return switch (value.*) {
            .optional, .list => |item| item,
            .application => |item| item.argument,
            .selection => |item| item.base,
            .intersection => |item| item.left,
            else => unreachable,
        };
    }

    pub fn right(_: Self, value: Ref) Ref {
        return value.intersection.right;
    }

    pub fn keys(_: Self, value: Ref) Sequence(ast.Name) {
        return .{ .items = value.selection.keys };
    }

    pub fn fields(_: Self, value: Ref) Sequence(ast.TypeField) {
        return .{ .items = value.object };
    }

    pub fn children(_: Self, value: Ref) Sequence(Ref) {
        return .{ .items = value.tuple };
    }

    pub fn members(_: Self, value: Ref) Sequence(ast.Name) {
        return .{ .items = value.enumeration };
    }

    pub fn variants(_: Self, value: Ref) Sequence(ast.EnumVariant) {
        return .{ .items = value.tagged_union };
    }
};

fn Sequence(comptime Item: type) type {
    return struct {
        items: []const Item,
        pub fn count(self: @This()) usize {
            return self.items.len;
        }
        pub fn atPosition(self: @This(), index: usize) Item {
            return self.items[index];
        }

        pub fn positions(self: @This()) Positions {
            return .{ .len = self.items.len };
        }
        const Positions = struct {
            len: usize,
            index: usize = 0,
            pub fn next(self: *@This()) ?usize {
                if (self.index == self.len) return null;

                const index = self.index;

                self.index += 1;

                return index;
            }
        };
        pub fn iterator(self: @This()) Iterator {
            return .{ .items = self.items };
        }
        const Iterator = struct {
            items: []const Item,
            index: usize = 0,
            pub fn next(self: *Iterator) ?Item {
                if (self.index == self.items.len) return null;

                const item = self.items[self.index];

                self.index += 1;

                return item;
            }
        };
    };
}

pub fn Indexed(comptime Storage: type) type {
    return struct {
        const Self = @This();
        const has_declarations = @hasField(if (@typeInfo(Storage) == .pointer) @typeInfo(Storage).pointer.child else Storage, "declarations");
        pub const Ref = union(enum) { node: usize, enumeration: usize };
        const Declaration = struct { name: zx.ast.Name, value: Ref };
        const Field = struct { name: zx.ast.Name, value: Ref };
        source: []const u8,
        storage: Storage,
        pub fn declarations(self: Self) Declarations {
            return .{ .view = self };
        }
        pub fn kind(self: Self, value: Ref) std.meta.Tag(zx.ast.Type) {
            return switch (value) {
                .enumeration => |index| if (has_declarations and @hasField(@TypeOf(self.storage), "member_types")) blk: {
                    const decl = self.storage.declarations[index];

                    for (self.storage.member_types[@intCast(decl.first)..][0..@intCast(decl.count)]) |mt| {
                        if (mt != null) break :blk .tagged_union;
                    }

                    break :blk .enumeration;
                } else .enumeration,
                .node => |index| switch (self.storage.types.nodes[index].kind) {
                    .Named => .named,
                    .Object => .object,
                    .Optional => .optional,
                    .List => .list,
                    .Tuple => .tuple,
                    .Application => .application,
                    .Selection => .selection,
                    .Intersection => .intersection,
                    .Group => unreachable,
                },
            };
        }
        pub fn name(self: Self, value: Ref) zx.ast.Name {
            return self.named(self.storage.types.nodes[value.node].name);
        }
        pub fn child(self: Self, value: Ref) Ref {
            return .{ .node = @intCast(self.storage.types.nodes[value.node].child) };
        }
        pub fn right(self: Self, value: Ref) Ref {
            return .{ .node = @intCast(self.storage.types.nodes[value.node].head) };
        }

        pub fn keys(self: Self, value: Ref) Keys {
            return .{ .edges = self.children(value) };
        }
        const Keys = struct {
            edges: Edges(false),
            pub fn count(self: @This()) usize {
                return self.edges.count();
            }
            pub fn iterator(self: @This()) @This() {
                return self;
            }
            pub fn next(self: *@This()) ?zx.ast.Name {
                const value = self.edges.next() orelse return null;

                return self.edges.view.name(value);
            }
        };
        pub fn fields(self: Self, value: Ref) Edges(true) {
            return .{ .view = self, .head = @intCast(self.storage.type_order[value.node]), .length = @intCast(self.storage.types.nodes[value.node].count) };
        }

        pub fn children(self: Self, value: Ref) Edges(false) {
            return .{ .view = self, .head = @intCast(self.storage.type_order[value.node]), .length = @intCast(self.storage.types.nodes[value.node].count) };
        }

        pub fn members(self: Self, value: Ref) Members {
            if (comptime !has_declarations) return .{ .view = self, .first = 0, .length = 0 };

            const declaration = self.storage.declarations[value.enumeration];

            return .{ .view = self, .first = @intCast(declaration.first), .length = @intCast(declaration.count) };
        }
        pub fn variants(self: Self, value: Ref) Variants {
            if (comptime !has_declarations) return .{ .view = self, .first = 0, .length = 0 };

            const declaration = self.storage.declarations[value.enumeration];

            return .{ .view = self, .first = @intCast(declaration.first), .length = @intCast(declaration.count) };
        }

        const Variants = struct {
            view: Self,
            first: usize,
            length: usize,
            index: usize = 0,
            pub fn count(self: @This()) usize {
                return self.length;
            }
            pub fn iterator(self: @This()) @This() {
                return self;
            }
            pub fn next(self: *@This()) ?struct { name: zx.ast.Name, payload: ?Ref } {
                if (comptime !has_declarations) return null;
                if (self.index == self.length) return null;

                const slot = self.first + self.index;
                self.index += 1;

                const payload: ?Ref = if (@hasField(@TypeOf(self.view.storage), "member_types"))
                    (if (self.view.storage.member_types[slot]) |p| .{ .node = @intCast(p) } else null)

                else
                    null;

                return .{ .name = self.view.named(self.view.storage.members[slot]), .payload = payload };
            }
        };
        fn named(self: Self, position: anytype) zx.ast.Name {
            const span = zx.Span{ .start = @intCast(position.start), .end = @intCast(position.end) };

            return .{ .text = self.source[span.start..span.end], .span = span };
        }
        const Declarations = struct {
            view: Self,
            index: usize = 0,
            pub fn count(self: @This()) usize {
                if (comptime !has_declarations) return 0;

                return self.view.storage.declarations.len;
            }
            pub fn iterator(self: @This()) @This() {
                return self;
            }
            pub fn next(self: *@This()) ?Declaration {
                if (comptime !has_declarations) return null;
                if (self.index == self.count()) return null;

                const index = self.index;
                const declaration = self.view.storage.declarations[index];
                self.index += 1;

                return .{
                    .name = self.view.named(declaration.name),
                    .value = if (declaration.enumeration) .{ .enumeration = index } else .{ .node = @intCast(declaration.value) },
                };
            }
        };

        const Members = struct {
            view: Self,
            first: usize,
            length: usize,
            index: usize = 0,
            pub fn count(self: @This()) usize {
                return self.length;
            }
            pub fn iterator(self: @This()) @This() {
                return self;
            }
            pub fn next(self: *@This()) ?zx.ast.Name {
                if (comptime !has_declarations) return null;
                if (self.index == self.length) return null;

                const position = self.view.storage.members[self.first + self.index];

                self.index += 1;

                return self.view.named(position);
            }
        };

        fn Edges(comptime field: bool) type {
            return struct {
                view: Self,
                head: usize,
                length: usize,
                pub fn count(self: @This()) usize {
                    return self.length;
                }
                pub fn iterator(self: @This()) @This() {
                    return self;
                }
                pub fn positions(self: @This()) Positions {
                    return .{ .view = self };
                }
                const Positions = struct {
                    view: Edges(field),
                    pub fn next(self: *@This()) ?usize {
                        if (self.view.head == 0) return null;

                        const index = self.view.head - 1;
                        self.view.head = self.view.link(index);

                        return index;
                    }
                };
                fn link(self: @This(), index: usize) usize {
                    const storage = self.view.storage;
                    const first = storage.types.nodes.len + if (field) @as(usize, 0) else storage.types.fields.len;

                    return @intCast(storage.type_order[first + index]);
                }
                pub fn atPosition(self: @This(), index: usize) (if (field) Field else Ref) {
                    const edges = if (field) self.view.storage.types.fields else self.view.storage.types.items;
                    const edge = edges[index];
                    const value = Ref{ .node = @intCast(edge.value) };

                    return if (field) .{ .name = self.view.named(edge.name), .value = value } else value;
                }
                pub fn next(self: *@This()) ?(if (field) Field else Ref) {
                    if (self.head == 0) return null;

                    const index = self.head - 1;
                    self.head = self.link(index);

                    return self.atPosition(index);
                }
            };
        }
    };
}
