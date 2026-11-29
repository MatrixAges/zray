const std = @import("std");
const c = @import("yaml");
const abi_columns = @import("zx").columns;
const model = @import("manifest/model.zig");
const rule = @import("cli_source").manifest_decode;
const Nodes = @FieldType(std.meta.Child(rule.Input), "document");
pub const Value = Parsed(model.Manifest);

fn Parsed(comptime Data: type) type {
    return union(enum) { data: Data, diagnostic: model.Diagnostic };
}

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
    return switch (try parseDocument(allocator, source)) {
        .data => |data| .{ .data = try materialize(allocator, data, false) },
        .diagnostic => |issue| .{ .diagnostic = issue },
    };
}

fn parseDocument(allocator: std.mem.Allocator, source: []const u8) !Parsed(*const abi.ManifestData) {
    var parser: c.yaml_parser_t = undefined;

    if (c.yaml_parser_initialize(&parser) == 0) return error.OutOfMemory;

    defer c.yaml_parser_delete(&parser);
    c.yaml_parser_set_input_string(&parser, source.ptr, source.len);

    var document: c.yaml_document_t = undefined;

    if (c.yaml_parser_load(&parser, &document) == 0) return .{ .diagnostic = try failure(allocator, parser) };

    defer c.yaml_document_delete(&document);

    const root = c.yaml_document_get_root_node(&document);

    if (root == null) return .{ .diagnostic = .{ .line = 1, .column = 1, .message = "pkg.yaml must contain one mapping document" } };

    const decoded = decoded: {
        var scratch = std.heap.ArenaAllocator.init(allocator);

        defer scratch.deinit();

        const temporary = scratch.allocator();
        const nodes = try borrowNodes(temporary, &document);

        break :decoded try rule.executeIn(allocator, &.{
            .document = nodes,
            .node = nodes[0],
            .version_limit = std.math.maxInt(usize),
        });
    };

    if (decoded.diagnostic) |issue| return .{ .diagnostic = .{ .line = @intCast(issue.line), .column = @intCast(issue.column), .message = issue.message } };

    var next: c.yaml_document_t = undefined;

    if (c.yaml_parser_load(&parser, &next) == 0) return .{ .diagnostic = try failure(allocator, parser) };

    defer c.yaml_document_delete(&next);

    if (c.yaml_document_get_root_node(&next) != null) {
        return .{ .diagnostic = .{ .line = next.start_mark.line + 1, .column = next.start_mark.column + 1, .message = "pkg.yaml must contain exactly one document" } };
    }

    return .{ .data = try abi_columns.bridge(*const abi.ManifestData, allocator, decoded.data.?) };
}

fn failure(allocator: std.mem.Allocator, parser: c.yaml_parser_t) !model.Diagnostic {
    if (parser.@"error" == c.YAML_MEMORY_ERROR) return error.OutOfMemory;

    const message = try allocator.dupe(u8, if (parser.problem == null) "invalid YAML" else std.mem.span(parser.problem));

    return .{ .line = parser.problem_mark.line + 1, .column = parser.problem_mark.column + 1, .message = message };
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

const Manifest = model.Manifest;
const abi = @import("cli_abi").layouts.@"zig:package_workspace_host";

pub fn parsePackageManifest(allocator: std.mem.Allocator, bytes: []const u8, with_layout: bool) !*const abi.ParsedManifest {
    const value = try parseDocument(allocator, bytes);
    const result = try allocator.create(abi.ParsedManifest);

    result.* = switch (value) {
        .data => |data| decoded: {
            const layout = if (with_layout and std.unicode.utf8ValidateSlice(bytes)) try scanManifestLayout(allocator, bytes) else null;

            break :decoded .{ .data = data, .diagnostic = null, .layout = layout };
        },
        .diagnostic => |issue| .{
            .data = null,
            .diagnostic = try abi_columns.bridge(*const abi.ManifestIssue, allocator, issue),
            .layout = null,
        },
    };

    return result;
}

pub fn materialize(allocator: std.mem.Allocator, source: anytype, copy_text: bool) !Manifest {
    const own = @import("cli_source").manifest_own;
    const data = try abi_columns.bridge(own.Input, allocator, source);
    const retained = if (copy_text) try own.executeIn(allocator, data) else data;
    const External = std.meta.Elem(@FieldType(Manifest, "externals"));
    const externals = try allocator.alloc(External, retained.externals.len);

    for (externals, retained.externals) |*external, row| {
        external.* = .{
            .specifier = row.specifier,
            .export_name = row.export_name,
            .signature = row.signature,
            .implementation = try abi_columns.bridge(@FieldType(External, "implementation"), allocator, row.implementation),
        };
    }

    var result: Manifest = undefined;

    inline for (@typeInfo(Manifest).@"struct".field_names) |name| {
        @field(result, name) = if (comptime std.mem.eql(u8, name, "workspace"))
            if (retained.workspace) |paths| .{ .packages = paths } else null

        else if (comptime std.mem.eql(u8, name, "externals"))
            externals
        else
            try abi_columns.bridge(@FieldType(Manifest, name), allocator, @field(retained, name));
    }

    return result;
}

const LayoutToken = struct {
    kind: i32,
    start: u64,
    end: u64,
    style: i32,
};

fn scanManifestLayout(allocator: std.mem.Allocator, source: []const u8) !*const abi.LayoutColumns {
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
