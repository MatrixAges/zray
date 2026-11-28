const std = @import("std");
const ast = @import("dsl").ast;
const generated = @import("rx_options").generated_graph;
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

pub const Tree = struct {
    const zx = @import("zx");
    const layout = @import("../root.zig").astLayout;
    const rule = @import("generated_rx_ast_reference_next");
    const select_rule = @import("generated_rx_ast_reference_select");
    const SeekInput = std.meta.Child(rule.Input);

    pub const Cursor = struct {
        root: ?[1][]const u8 = null,
        pending: std.ArrayList([]const u8) = .empty,
        pub fn reset(self: *@This(), root: *const ast.Node) void {
            std.debug.assert(self.pending.items.len == 0);

            self.root = .{std.mem.asBytes(root)};
        }

        pub fn deinit(self: *@This(), allocator: std.mem.Allocator) void {
            self.pending.deinit(allocator);
        }

        pub fn borrow(self: *const @This(), comptime Wire: type, _: *const std.mem.Allocator) Wire {
            const geometry = comptime layout(std.meta.Child(@FieldType(Wire, "layout")));

            return .{
                .pending = if (self.root) |*root| root else self.pending.items,
                .layout = &geometry,
            };
        }
        fn retainPending(self: *@This(), allocator: std.mem.Allocator, pending: []const []const u8) std.mem.Allocator.Error!void {
            if (pending.ptr == self.pending.items.ptr) {
                self.pending.shrinkRetainingCapacity(pending.len);
            } else {
                try self.pending.ensureTotalCapacity(allocator, pending.len);

                self.pending.clearRetainingCapacity();
                self.pending.appendSliceAssumeCapacity(pending);
            }

            self.root = null;
        }
        pub fn seek(self: *@This(), allocator: std.mem.Allocator, graph_only: bool, skip: u64) std.mem.Allocator.Error!?Entry {
            var buffer: [1024]u8 = undefined;
            var first = std.heap.BufferFirstAllocator.init(&buffer, allocator);
            var arena = std.heap.ArenaAllocator.init(first.allocator());

            defer arena.deinit();

            const request: SeekInput = .{
                .cursor = &self.borrow(std.meta.Child(@FieldType(SeekInput, "cursor")), &allocator),
                .graph_only = graph_only,
                .skip = skip,
            };

            const step = zx.columns.invoke(rule.executeValue, arena.allocator(), &request) catch |err| switch (@as(anyerror, err)) {
                error.OutOfMemory, error.Overflow => return error.OutOfMemory,
                else => unreachable,
            };

            try self.retainPending(allocator, step.pending);

            return if (step.reference) |item| fromWire(item) else null;
        }
        pub fn batch(self: *@This(), allocator: std.mem.Allocator, references_arg: [][]const u8, packages_arg: []u8) std.mem.Allocator.Error!?usize {
            var buffer: [4096]u8 = undefined;
            var first = std.heap.BufferFirstAllocator.init(&buffer, allocator);
            var arena = std.heap.ArenaAllocator.init(first.allocator());

            defer arena.deinit();

            const entry = @import("generated_rx_ast_reference_batch");
            const Request = std.meta.Child(entry.Input);

            const result = entry.executeValue(arena.allocator(), &.{
                .cursor = &self.borrow(std.meta.Child(@FieldType(Request, "cursor")), &allocator),
                .capacity = references_arg.len,
            }) catch |err| switch (@as(anyerror, err)) {
                error.OutOfMemory, error.Overflow => return error.OutOfMemory,
                else => unreachable,
            };

            try self.retainPending(allocator, result.pending);
            if (result.references.len == 0) return null;

            @memcpy(references_arg[0..result.references.len], result.references);
            @memcpy(packages_arg[0..result.packages.len], result.packages);

            return result.references.len;
        }
    };
    pub fn select(node: *const ast.Node, graph_only: bool) ?Entry {
        const Request = @typeInfo(@TypeOf(select_rule.executeValue)).@"fn".param_types[1].?;
        const geometry = comptime layout(std.meta.Child(@FieldType(Request, "layout")));
        var empty = std.heap.FixedBufferAllocator.init(&.{});

        const result = select_rule.executeValue(empty.allocator(), .{
            .node = std.mem.asBytes(node),
            .layout = &geometry,
            .graph_only = graph_only,
        }) catch unreachable;

        return if (result) |item| fromWire(item) else null;
    }
    pub fn fromWire(item: anytype) Entry {
        const node: *const ast.Node = @ptrCast(@alignCast(item.node.ptr));
        const raw = item.attribute orelse return .{ .node = node };

        return .{
            .node = node,
            .attribute = @ptrCast(@alignCast(raw.ptr)),
            .target = @fromBackingInt(@intCast(@backingInt(item.target))),
            .role = @fromBackingInt(@intCast(@backingInt(item.role))),
            .package_allowed = item.package_allowed,
            .graph = item.graph,
        };
    }
};
