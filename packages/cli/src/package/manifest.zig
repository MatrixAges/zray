const std = @import("std");
const c = @import("yaml");
const abi = @import("cli_abi").layouts.@"zig:package_workspace_host";
const rules = @import("cli_source");
const rule = rules.manifest_decode;
const Nodes = @FieldType(std.meta.Child(rule.Input), "document");

pub fn parsePackageManifest(allocator: std.mem.Allocator, source: []const u8) !*const abi.ParsedManifest {
    var parser: c.yaml_parser_t = undefined;

    if (c.yaml_parser_initialize(&parser) == 0) return error.OutOfMemory;

    defer c.yaml_parser_delete(&parser);
    c.yaml_parser_set_input_string(&parser, source.ptr, source.len);

    var document: c.yaml_document_t = undefined;

    if (c.yaml_parser_load(&parser, &document) == 0) return parserFailure(allocator, &parser);

    defer c.yaml_document_delete(&document);

    const decoded = decoded: {
        var scratch = std.heap.ArenaAllocator.init(allocator);

        defer scratch.deinit();

        break :decoded try rule.executeIn(allocator, &.{
            .document = try borrowNodes(scratch.allocator(), &document),
            .version_limit = std.math.maxInt(usize),
        });
    };

    if (decoded.diagnostic != null) return decoded;

    var next: c.yaml_document_t = undefined;

    if (c.yaml_parser_load(&parser, &next) == 0) return parserFailure(allocator, &parser);

    defer c.yaml_document_delete(&next);

    if (c.yaml_document_get_root_node(&next) == null) return decoded;

    return rules.manifest_document_issue.executeIn(allocator, &.{
        .line = next.start_mark.line,
        .column = next.start_mark.column,
        .trailing = true,
        .problem = null,
    });
}

fn parserFailure(allocator: std.mem.Allocator, parser: *const c.yaml_parser_t) !*const abi.ParsedManifest {
    if (parser.@"error" == c.YAML_MEMORY_ERROR) return error.OutOfMemory;

    return rules.manifest_document_issue.executeIn(allocator, &.{
        .line = parser.problem_mark.line,
        .column = parser.problem_mark.column,
        .problem = if (parser.problem == null) null else std.mem.span(parser.problem),
        .trailing = false,
    });
}

fn borrowNodes(allocator: std.mem.Allocator, document: *const c.yaml_document_t) std.mem.Allocator.Error!Nodes {
    const Node = std.meta.Child(std.meta.Elem(Nodes));
    const nodes = document.nodes;
    const count = (@intFromPtr(nodes.top) - @intFromPtr(nodes.start)) / @sizeOf(c.yaml_node_t);
    const views = try allocator.alloc(Node, count);
    const references = try allocator.alloc(*const Node, count);

    for (nodes.start[0..count], views, references) |*input, *node_view, *reference| {
        const scalar = input.type == c.YAML_SCALAR_NODE;

        node_view.* = .{
            .pairs = pairs(input),
            .items = items(input),
            .scalar = if (scalar) input.data.scalar.value[0..input.data.scalar.length] else null,
            .tag = std.mem.span(input.tag),
            .plain = scalar and input.data.scalar.style == c.YAML_PLAIN_SCALAR_STYLE,
            .line = input.start_mark.line,
            .column = input.start_mark.column,
        };

        reference.* = node_view;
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

const LayoutToken = struct {
    kind: i32,
    start: u64,
    end: u64,
    style: i32,
};

pub fn scanManifestLayout(allocator: std.mem.Allocator, source: []const u8) !*const abi.LayoutColumns {
    var parser: c.yaml_parser_t = undefined;

    if (c.yaml_parser_initialize(&parser) == 0) return error.OutOfMemory;

    defer c.yaml_parser_delete(&parser);
    c.yaml_parser_set_input_string(&parser, source.ptr, source.len);

    var tokens: std.MultiArrayList(LayoutToken) = .empty;

    errdefer tokens.deinit(allocator);

    while (true) {
        var token: c.yaml_token_t = std.mem.zeroes(c.yaml_token_t);

        defer c.yaml_token_delete(&token);

        if (c.yaml_parser_scan(&parser, &token) == 0) {
            return if (parser.@"error" == c.YAML_MEMORY_ERROR) error.OutOfMemory else error.InvalidYamlLayout;
        }

        if (token.type == c.YAML_STREAM_END_TOKEN) break;

        try tokens.append(allocator, .{
            .kind = @intCast(token.type),
            .start = token.start_mark.index,
            .end = token.end_mark.index,
            .style = if (token.type == c.YAML_SCALAR_TOKEN) @intCast(token.data.scalar.style) else 0,
        });
    }

    const columns = tokens.slice();
    const result = try allocator.create(abi.LayoutColumns);

    result.* = .{
        .kinds = columns.items(.kind),
        .starts = columns.items(.start),
        .ends = columns.items(.end),
        .styles = columns.items(.style),
    };

    return result;
}
