const std = @import("std");
const c = @import("yaml");
const Decoder = @import("manifest/decode.zig");
pub const Value = Decoder.Result;

pub const Result = struct {
    arena: std.heap.ArenaAllocator,
    value: Value,
    pub fn deinit(self: *Result) void {
        self.arena.deinit();

        self.* = undefined;
    }
};

pub fn parse(allocator: std.mem.Allocator, source: []const u8) !Result {
    var arena = std.heap.ArenaAllocator.init(allocator);

    errdefer arena.deinit();

    const value = try parseInto(arena.allocator(), source);

    return .{ .arena = arena, .value = value };
}

pub fn parseInto(allocator: std.mem.Allocator, source: []const u8) !Value {
    var parser: c.yaml_parser_t = undefined;

    if (c.yaml_parser_initialize(&parser) == 0) return error.OutOfMemory;

    defer c.yaml_parser_delete(&parser);
    c.yaml_parser_set_input_string(&parser, source.ptr, source.len);

    var document: c.yaml_document_t = undefined;

    if (c.yaml_parser_load(&parser, &document) == 0) return failure(allocator, parser);

    defer c.yaml_document_delete(&document);

    const root = c.yaml_document_get_root_node(&document);

    if (root == null) return .{ .diagnostic = .{ .line = 1, .column = 1, .message = "pkg.yaml must contain one mapping document" } };

    const decoded = decoded: {
        var scratch = std.heap.ArenaAllocator.init(allocator);

        defer scratch.deinit();

        const temporary = scratch.allocator();
        const nodes = try borrowNodes(temporary, &document);

        break :decoded try Decoder.read(allocator, temporary, nodes);
    };

    if (decoded == .diagnostic) return decoded;

    var next: c.yaml_document_t = undefined;

    if (c.yaml_parser_load(&parser, &next) == 0) return failure(allocator, parser);

    defer c.yaml_document_delete(&next);

    if (c.yaml_document_get_root_node(&next) != null) {
        return .{ .diagnostic = .{ .line = next.start_mark.line + 1, .column = next.start_mark.column + 1, .message = "pkg.yaml must contain exactly one document" } };
    }

    return decoded;
}

fn failure(allocator: std.mem.Allocator, parser: c.yaml_parser_t) !Value {
    if (parser.@"error" == c.YAML_MEMORY_ERROR) return error.OutOfMemory;

    const message = try allocator.dupe(u8, if (parser.problem == null) "invalid YAML" else std.mem.span(parser.problem));

    return .{ .diagnostic = .{ .line = parser.problem_mark.line + 1, .column = parser.problem_mark.column + 1, .message = message } };
}

fn borrowNodes(allocator: std.mem.Allocator, document: *const c.yaml_document_t) std.mem.Allocator.Error!Decoder.Nodes {
    const Node = std.meta.Child(std.meta.Elem(Decoder.Nodes));
    const nodes = document.nodes;
    const count = (@intFromPtr(nodes.top) - @intFromPtr(nodes.start)) / @sizeOf(c.yaml_node_t);
    const views = try allocator.alloc(Node, count);
    const references = try allocator.alloc(*const Node, count);

    for (nodes.start[0..count], views, references) |*input, *view, *reference| {
        const scalar = input.type == c.YAML_SCALAR_NODE;

        view.* = .{
            .pairs = pairs(input),
            .items = items(input),
            .scalar = if (scalar) input.data.scalar.value[0..input.data.scalar.length] else null,
            .tag = std.mem.span(input.tag),
            .plain = scalar and input.data.scalar.style == c.YAML_PLAIN_SCALAR_STYLE,
            .line = input.start_mark.line,
            .column = input.start_mark.column,
        };

        reference.* = view;
    }

    return references;
}

fn pairs(input: *const c.yaml_node_t) ?[]const u32 {
    if (input.type != c.YAML_MAPPING_NODE) return null;

    const range = input.data.mapping.pairs;
    const length = (@intFromPtr(range.top) - @intFromPtr(range.start)) / @sizeOf(c.yaml_node_pair_t);

    if (length == 0) return &.{};

    comptime std.debug.assert(@sizeOf(c.yaml_node_pair_t) == 2 * @sizeOf(u32) and
        @offsetOf(c.yaml_node_pair_t, "key") == 0 and @offsetOf(c.yaml_node_pair_t, "value") == @sizeOf(u32));

    return @as([*]const u32, @ptrCast(range.start))[0 .. length * 2];
}

fn items(input: *const c.yaml_node_t) ?[]const u32 {
    if (input.type != c.YAML_SEQUENCE_NODE) return null;

    const range = input.data.sequence.items;
    const length = (@intFromPtr(range.top) - @intFromPtr(range.start)) / @sizeOf(c.yaml_node_item_t);

    return if (length == 0) &.{} else @as([*]const u32, @ptrCast(range.start))[0..length];
}
