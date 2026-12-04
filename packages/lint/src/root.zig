const std = @import("std");
const zx = @import("zx");
pub const source = @import("source.zig");

pub const configuration = struct {
    pub const json = struct {
        pub fn format(allocator: std.mem.Allocator, text: []const u8) ![]u8 {
            const parsed = try std.json.parseFromSlice(std.json.Value, allocator, text, .{ .allocate = .alloc_always, .parse_numbers = false });

            defer parsed.deinit();

            const formatted = try std.json.Stringify.valueAlloc(allocator, parsed.value, .{ .whitespace = .indent_4 });

            defer allocator.free(formatted);

            return std.fmt.allocPrint(allocator, "{s}\n", .{formatted});
        }
    };
};

pub fn checkReadableExpression(text: ?[]const u8, expression: anytype) ?zx.Diagnostic {
    if (comptime @typeInfo(@TypeOf(expression)) == .@"struct") return source.checkIndexedExpression(text.?, expression);

    std.debug.assert(expression.value == .string);

    return null;
}

pub const nested_rx_conditional = "nested conditional values are not allowed in RX; use If or Switch, or move the decision to ZX and use Call.fn";

pub const rx = struct {
    const dsl = @import("dsl");
    const generated = zx.facade.Operation(@import("lint_facade"), "LintRx", "lint_rx");
    const width = 0;

    pub fn format(allocator: std.mem.Allocator, text: []const u8, node: dsl.ast.Node) std.mem.Allocator.Error![]u8 {
        return formatView(allocator, text, NodeView{ .node = node });
    }
    pub fn formatView(allocator: std.mem.Allocator, text: []const u8, node: anytype) std.mem.Allocator.Error![]u8 {
        return run(allocator, .Structure, text, node);
    }
    pub fn structure(allocator: std.mem.Allocator, text: []const u8, node: dsl.ast.Node) std.mem.Allocator.Error![]u8 {
        return structureView(allocator, text, NodeView{ .node = node });
    }
    pub fn structureView(allocator: std.mem.Allocator, text: []const u8, node: anytype) std.mem.Allocator.Error![]u8 {
        return run(allocator, .Layout, text, node);
    }
    pub const NodeView = struct {
        const ast = dsl.ast;
        const Self = @This();
        node: ast.Node,
        pub const Attribute = struct {
            name: []const u8,
            offset: usize,
            value_offset: usize,
            raw: ?[]const u8,
            expression: bool,
        };
        pub fn name(self: Self) []const u8 {
            return self.node.name;
        }
        pub fn location(self: Self) ast.Location {
            return self.node.location;
        }
        pub fn attributeCount(self: Self) usize {
            return self.node.attributes.len;
        }

        pub fn attribute(self: Self, index: usize) Attribute {
            const item = self.node.attributes[index];

            return .{ .name = item.name, .offset = item.location.offset, .value_offset = item.value_location.offset, .raw = item.raw_value, .expression = item.kind == .expression };
        }
        pub fn childCount(self: Self) usize {
            return self.node.children.len;
        }

        pub fn children(self: Self) Children {
            return .{ .remaining = self.node.children };
        }
        pub fn whitespaceOnly(self: Self) bool {
            return ast.view(self.node).unexpectedText() == null;
        }

        const Children = struct {
            remaining: []const ast.Node,
            pub fn next(self: *Children) ?Self {
                if (self.remaining.len == 0) return null;

                const node = self.remaining[0];

                self.remaining = self.remaining[1..];

                return .{ .node = node };
            }
        };
    };

    const Input = std.meta.Child(generated.Input);
    const Mode = @FieldType(Input, "mode");
    const NodeItem = std.meta.Child(std.meta.Child(@FieldType(Input, "nodes")));
    const AttributeItem = std.meta.Child(std.meta.Child(@FieldType(Input, "attributes")));

    fn run(allocator: std.mem.Allocator, mode: Mode, text: []const u8, node: anytype) std.mem.Allocator.Error![]u8 {
        const Entry = struct { view: @TypeOf(node), slot: *NodeItem };
        var arena = std.heap.ArenaAllocator.init(allocator);

        defer arena.deinit();

        const temporary = arena.allocator();
        var nodes: std.ArrayList(*const NodeItem) = .empty;
        var attributes: std.ArrayList(*const AttributeItem) = .empty;
        var queue: std.ArrayList(Entry) = .empty;
        const root_slot = try temporary.create(NodeItem);

        try nodes.append(temporary, root_slot);
        try queue.append(temporary, .{ .view = node, .slot = root_slot });

        var queue_index: usize = 0;

        while (queue_index < queue.items.len) : (queue_index += 1) {
            const current = queue.items[queue_index];
            const location = current.view.location();
            const attr_start = attributes.items.len;
            const attr_count = current.view.attributeCount();

            for (0..attr_count) |index| {
                const attribute = current.view.attribute(index);
                const slot = try temporary.create(AttributeItem);

                slot.* = .{
                    .name = attribute.name,
                    .offset = attribute.offset,
                    .value_offset = attribute.value_offset,
                    .raw_len = if (attribute.raw) |raw| raw.len else 0,
                };

                try attributes.append(temporary, slot);
            }

            const child_start = nodes.items.len;
            var children = current.view.children();

            while (children.next()) |child| {
                const child_slot = try temporary.create(NodeItem);

                try nodes.append(temporary, child_slot);
                try queue.append(temporary, .{ .view = child, .slot = child_slot });
            }

            current.slot.* = .{
                .name = current.view.name(),
                .offset = location.offset,
                .column = location.column,
                .whitespace_only = current.view.whitespaceOnly(),
                .attr_start = attr_start,
                .attr_count = attr_count,
                .child_start = child_start,
                .child_count = nodes.items.len - child_start,
            };
        }

        const output = generated.executeIn(temporary, &.{
            .mode = mode,
            .source = text,
            .source_text = text,
            .width = width,
            .nodes = nodes.items,
            .attributes = attributes.items,
        }) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => unreachable,
        };

        return allocator.dupe(u8, output);
    }
};
