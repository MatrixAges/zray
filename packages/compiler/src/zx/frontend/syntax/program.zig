const std = @import("std");
const zx = @import("zx");
const Header = zx.syntax.header;

const Order = struct {
    expressions: []const u64 = &.{},
    blocks: []const u64 = &.{},
    statements: []const u64 = &.{},
    patterns: []const u64 = &.{},
    edges: []const u64 = &.{},
};

pub fn retainOrder(allocator: std.mem.Allocator, storage: anytype) std.mem.Allocator.Error![]const u64 {
    const build = @import("generated_syntax_order_build");
    const Trees = std.meta.Child(build.Input);

    const trees: Trees = .{
        .expressions = zx.columns.pointer(@FieldType(Trees, "expressions"), storage.expressions),
        .blocks = zx.columns.pointer(@FieldType(Trees, "blocks"), storage.blocks),
    };

    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    var scratch: [2048]u8 = undefined;
    var fallback = std.heap.BufferFirstAllocator.init(&scratch, arena.allocator());

    const words = zx.columns.invoke(build.executeValue, fallback.allocator(), &trees) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
        else => unreachable,
    };

    return allocator.dupe(u64, words);
}

pub fn View(comptime Storage: type) type {
    return struct {
        const Self = @This();
        pub const TypeView = @import("type_views").Indexed(Storage);
        pub const Model = @import("program/model.zig").Model(Self);

        source: []const u8,
        storage: Storage,
        order: Order,
        types: TypeView,
        pub fn init(allocator: std.mem.Allocator, source: []const u8, storage: Storage) std.mem.Allocator.Error!Self {
            return fromOrder(source, storage, try retainOrder(allocator, storage));
        }
        pub fn fromOrder(source: []const u8, storage: Storage, words: []const u64) Self {
            return .{
                .source = source,
                .storage = storage,
                .order = borrowOrder(storage, words),
                .types = .{
                    .source = source,
                    .storage = storage,
                },
            };
        }

        pub fn program(self: *const Self) Model.Program {
            return .{
                .body = if (self.storage.body) |index| self.block(index) else null,
                .contracts = .{ .context = self, .first = 0, .len = self.storage.contracts.len },
                .has_store = self.storage.has_store,
                .function_name = (@import("header.zig").View(Storage){ .source = self.source, .storage = self.storage }).functionName(),
            };
        }

        pub fn expression(self: *const Self, index: u64) Model.Expression {
            const id: usize = @intCast(index);

            return .{ .context = self, .index = id, .span = Header.span(self.storage.expressions.nodes[id].span), .condition_list = self.storage.expressions.nodes[id].condition_list, .condition_terms = @intCast(self.storage.expressions.nodes[id].condition_terms) };
        }
        pub fn block(self: *const Self, index: u64) Model.Block {
            const id: usize = @intCast(index);
            const node = self.storage.blocks.blocks[id];

            return .{
                .span = Header.span(node.span),
                .statements = .{ .context = self, .first = if (node.count == 0) 0 else @intCast(self.order.blocks[id]), .len = @intCast(node.count) },
            };
        }
        pub fn typeValue(self: *const Self, index: u64) Model.Type {
            return .{ .view = &self.types, .ref = .{ .node = @intCast(index) } };
        }
        pub fn text(self: *const Self, span: anytype) []const u8 {
            return self.source[@intCast(span.start)..@intCast(span.end)];
        }
        pub fn name(self: *const Self, span: anytype) zx.ast.Name {
            return .{ .text = self.text(span), .span = Header.span(span) };
        }
    };
}

fn borrowOrder(storage: anytype, words: []const u64) Order {
    if (words.len == 0) return .{};

    const blocks = storage.expressions.nodes.len;
    const statements = blocks + storage.blocks.blocks.len;
    const patterns = statements + storage.blocks.statements.len;
    const edges = patterns + storage.blocks.names.len;

    return .{
        .expressions = words[0..blocks],
        .blocks = words[blocks..statements],
        .statements = words[statements..patterns],
        .patterns = words[patterns..edges],
        .edges = words[edges..],
    };
}
