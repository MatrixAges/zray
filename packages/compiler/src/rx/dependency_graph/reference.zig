const std = @import("std");
const ast = @import("dsl").ast;
const generated = @import("rx_options").generated_graph;
pub const Tree = @import("reference/tree.zig");
const model = @import("frontend").xml_references;
pub const Entry = model.Entry;
const Target = model.Target;
const Role = model.Role;

const Rule = struct {
    primary: []const u8 = "",
    fallback: []const u8 = "",
    target: Target = .Module,
    fallback_target: Target = .Module,
    role: Role = .Dependency,
    required: bool = false,
    package_allowed: bool = false,
    graph: bool = false,
};

const Selection = struct {
    attribute: *const ast.Attribute,
    target: @FieldType(Rule, "target"),
    role: @FieldType(Rule, "role"),
    package_allowed: bool,
    graph: bool,
};

const Result = union(enum) { skip, missing, selected: Selection };

pub const Iterator = struct {
    indexed: ?[]const Entry = null,
    fallback: if (generated) Tree.Cursor else Cursor = .{},
    pub fn reset(self: *Iterator, node: *const ast.Node, indexed: ?*const model.Index) void {
        self.indexed = if (indexed) |index| model.forNode(index, node) else null;

        if (self.indexed == null) self.fallback.reset(node);
    }

    pub fn deinit(self: *Iterator, allocator: std.mem.Allocator) void {
        self.fallback.deinit(allocator);
    }
    pub fn next(self: *Iterator, allocator: std.mem.Allocator, comptime graph_only: bool) std.mem.Allocator.Error!?Entry {
        if (self.indexed) |entries| {
            var end = entries.len;

            while (end != 0) {
                end -= 1;
                const entry = entries[end];

                if (graph_only and !entry.graph) continue;

                self.indexed = entries[0..end];

                return entry;
            }

            self.indexed = &.{};

            return null;
        }

        if (comptime generated) return self.fallback.seek(allocator, graph_only, 0);

        while (try self.fallback.next(allocator)) |node| {
            switch (findSeed(node, graph_only)) {
                .skip => continue,
                .missing => return .{ .node = node },
                .selected => |selection| return .{
                    .node = node,
                    .attribute = selection.attribute,
                    .target = selection.target,
                    .role = selection.role,
                    .package_allowed = selection.package_allowed,
                    .graph = selection.graph,
                },
            }
        }

        return null;
    }
};

pub fn find(node: *const ast.Node, comptime graph_only: bool) Result {
    if (comptime !generated) return findSeed(node, graph_only);

    const entry = Tree.select(node, graph_only) orelse return .skip;
    const selected = entry.attribute orelse return .missing;

    return .{ .selected = .{
        .attribute = selected,
        .target = entry.target,
        .role = entry.role,
        .package_allowed = entry.package_allowed,
        .graph = entry.graph,
    } };
}

fn findSeed(node: *const ast.Node, comptime graph_only: bool) Result {
    if (node.attributes.len == 0 and graph_only) return .skip;

    const rule = select(node.name, graph_only);

    if (rule.primary.len == 0) return .skip;

    if (attribute(node, rule.primary)) |value| return .{ .selected = .{
        .attribute = value,
        .target = rule.target,
        .role = rule.role,
        .package_allowed = rule.package_allowed,
        .graph = rule.graph,
    } };

    if (rule.fallback.len != 0) {
        if (attribute(node, rule.fallback)) |value| return .{ .selected = .{
            .attribute = value,
            .target = rule.fallback_target,
            .role = rule.role,
            .package_allowed = false,
            .graph = false,
        } };
    }

    return if (rule.required) .missing else .skip;
}

fn attribute(node: *const ast.Node, name: []const u8) ?*const ast.Attribute {
    for (node.attributes) |*item| {
        if (std.mem.eql(u8, item.name, name)) return item;
    }

    return null;
}

fn select(tag: []const u8, comptime graph_only: bool) Rule {
    if (std.mem.eql(u8, tag, "Import")) return .{ .primary = "from", .required = true, .graph = true };

    if (std.mem.eql(u8, tag, "Call")) return .{
        .primary = "module",
        .fallback = if (graph_only) "" else "fn",
        .fallback_target = .Function,
        .role = .Call,
        .required = !graph_only,
        .package_allowed = true,
        .graph = true,
    };

    if (graph_only) return .{};
    if (std.mem.eql(u8, tag, "Module")) return .{ .primary = "fn", .target = .Function, .role = .Call };
    if (std.mem.eql(u8, tag, "Type")) return .{ .primary = "from", .target = .Function, .role = .TypeImport, .required = true, .package_allowed = true };
    if (std.mem.eql(u8, tag, "Store")) return .{ .primary = "from", .target = .Store };
    if (std.mem.eql(u8, tag, "Route")) return .{ .primary = "service", .required = true };

    return .{};
}

pub const Cursor = struct {
    const Self = @This();
    const Node = ast.Node;

    pending: []const Node = &.{},
    ancestors: std.ArrayList([]const Node) = .empty,
    pub fn reset(self: *Self, root: *const Node) void {
        std.debug.assert(self.ancestors.items.len == 0);

        self.pending = @as(*const [1]Node, @ptrCast(root));
    }

    pub fn deinit(self: *Self, allocator: std.mem.Allocator) void {
        self.ancestors.deinit(allocator);
    }
    pub fn next(self: *Self, allocator: std.mem.Allocator) std.mem.Allocator.Error!?*const Node {
        if (self.pending.len == 0) self.pending = self.ancestors.pop() orelse return null;

        const node = &self.pending[0];

        self.pending = self.pending[1..];

        if (node.children.len != 0) {
            if (self.pending.len != 0) try self.ancestors.append(allocator, self.pending);

            self.pending = node.children;
        }

        return node;
    }
};
