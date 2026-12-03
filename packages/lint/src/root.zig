const std = @import("std");
const zx = @import("zx");
const syntax = zx.syntax.borrow;
pub const attribute_required = layout.attributeRequired;

pub const spacing = struct {
    pub const Edit = source.Edit;
    pub const format = source.formatEdits;
};

pub const indentation = layout.indentation;
pub const header = zx.syntax.header;
pub const source = @import("source.zig");
pub const length = configuration.length;

pub const configuration = struct {
    const generated = zx.facade.Operation(@import("lint_facade"), "LintConfig", "lint_config");
    const Input = std.meta.Child(generated.Input);
    const FieldItem = std.meta.Child(std.meta.Child(@FieldType(Input, "fields")));

    pub const length = struct {
        pub const default_maximum: usize = 240;
        pub const Exceeded = struct { lines: usize, maximum: usize };

        pub fn check(text: []const u8, maximum: usize) ?Exceeded {
            const lines = checkLength(text, maximum) orelse return null;

            return .{ .lines = lines, .maximum = maximum };
        }
        pub fn count(text: []const u8) usize {
            return checkLength(text, null).?;
        }
    };
    fn checkLength(text: []const u8, maximum: ?usize) ?usize {
        var storage: [1024]u8 = undefined;
        var fixed = std.heap.FixedBufferAllocator.init(&storage);

        const output = generated.executeValue(fixed.allocator(), .{
            .mode = .Length,
            .source = text,
            .maximum = if (maximum) |limit| @intCast(limit) else null,
            .fields = &.{},
        }) catch unreachable;

        return if (output.lines) |lines| @intCast(lines) else null;
    }
    fn runYaml(allocator: std.mem.Allocator, text: []const u8, fields: anytype, mode: @FieldType(Input, "mode")) std.mem.Allocator.Error!?[]u8 {
        var arena = std.heap.ArenaAllocator.init(allocator);

        defer arena.deinit();

        const temporary = arena.allocator();
        var small: [1]FieldItem = undefined;

        const items = if (fields.len <= small.len)
            small[0..fields.len]
        else
            try temporary.alloc(FieldItem, fields.len);

        for (fields, items) |field, *item| {
            item.* = .{ .start = field.span.start, .end = field.span.end, .preserve_trailing = field.preserve_trailing };
        }

        const output = generated.executeValue(temporary, .{ .mode = mode, .source = text, .maximum = null, .fields = try zx.columns.pointers(@FieldType(Input, "fields"), temporary, @as([]const FieldItem, items)) }) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => unreachable,
        };

        return if (output.formatted) |formatted| try allocator.dupe(u8, formatted) else null;
    }
    pub const json = struct {
        pub fn format(allocator: std.mem.Allocator, text: []const u8) ![]u8 {
            const parsed = try std.json.parseFromSlice(std.json.Value, allocator, text, .{ .allocate = .alloc_always, .parse_numbers = false });

            defer parsed.deinit();

            const formatted = try std.json.Stringify.valueAlloc(allocator, parsed.value, .{ .whitespace = .indent_4 });

            defer allocator.free(formatted);

            return std.fmt.allocPrint(allocator, "{s}\n", .{formatted});
        }
    };
    pub const yaml = struct {
        pub const Field = struct { span: zx.Span, preserve_trailing: bool };

        pub fn format(allocator: std.mem.Allocator, text: []const u8, fields: []const Field) std.mem.Allocator.Error![]u8 {
            return (try runYaml(allocator, text, fields, .Format)).?;
        }
        pub fn formatEdits(allocator: std.mem.Allocator, text: []const u8, fields: []const Field) std.mem.Allocator.Error!?[]u8 {
            return runYaml(allocator, text, fields, .Edits);
        }
    };
};

const naming = zx.facade.OperationWith(@import("lint_facade"), "Naming", "naming", .{ .wrap_out = true });
pub const NameKind = enum { value, callable, type_decl, imported_value };

pub fn checkName(name: []const u8, kind: NameKind) bool {
    return bindingMessage(name, kind) == null;
}

fn bindingMessage(name: []const u8, kind: NameKind) ?[]const u8 {
    var storage: [1024]u8 = undefined;
    var fixed = std.heap.FixedBufferAllocator.init(&storage);

    return naming.executeIn(fixed.allocator(), &.{ .name = name, .kind = switch (kind) {
        .value => .Value,
        .callable => .Callable,
        .type_decl => .TypeDecl,
        .imported_value => .ImportedValue,
    } }) catch unreachable;
}

pub fn checkReadableExpression(text: ?[]const u8, expression: anytype) ?zx.Diagnostic {
    if (comptime @typeInfo(@TypeOf(expression)) == .@"struct") return source.checkIndexedExpression(text.?, expression);

    return checkRxExpression(expression);
}

pub fn checkRxExpression(expression: anytype) ?zx.Diagnostic {
    // The formal RX parser returns native trees only for XML string attributes.
    std.debug.assert(expression.value == .string);

    return null;
}

pub const nested_rx_conditional = "nested conditional values are not allowed in RX; use If or Switch, or move the decision to ZX and use Call.fn";

pub const layout = struct {
    const generated = zx.facade.Operation(@import("lint_facade"), "LintLayout", "lint_layout");
    pub const use_default_width = 0;

    pub fn format(allocator: std.mem.Allocator, text: []const u8, projection: *const Projection, width: usize, level: usize) std.mem.Allocator.Error![]u8 {
        return apply(allocator, text, projection, .{ .width = width, .level = level }, null);
    }
    pub fn formatWithLineEnding(allocator: std.mem.Allocator, text: []const u8, projection: *const Projection, width: usize, level: usize, newline: []const u8) std.mem.Allocator.Error![]u8 {
        return apply(allocator, text, projection, .{ .width = width, .level = level }, newline);
    }
    pub fn indent(allocator: std.mem.Allocator, text: []const u8, projection: *const Projection, level: usize) std.mem.Allocator.Error![]u8 {
        return apply(allocator, text, projection, .{ .level = level, .indent_only = true }, null);
    }
    pub fn formatAttribute(allocator: std.mem.Allocator, text: []const u8, projection: *const Projection, level: usize, prefix: usize, newline: []const u8) std.mem.Allocator.Error![]u8 {
        return apply(allocator, text, projection, .{ .level = level, .prefix = prefix, .suffix = 1 }, newline);
    }
    fn apply(allocator: std.mem.Allocator, text: []const u8, projection: *const Projection, options: Options, newline: ?[]const u8) std.mem.Allocator.Error![]u8 {
        if (projection.failed) return error.OutOfMemory;

        return formatProjected(allocator, text, projection, options, newline);
    }
    pub const Projection = struct {
        allocator: std.mem.Allocator,
        raw_tokens: []const RawSpan,
        raw_comments: []const RawSpan,
        ops: std.ArrayList(Op) = .empty,
        failed: bool = false,
        pub fn init(allocator: std.mem.Allocator, _: []const u8, tokens: anytype, comments: anytype) std.mem.Allocator.Error!Projection {
            const raw_tokens = try allocator.alloc(RawSpan, tokens.len);

            errdefer allocator.free(raw_tokens);

            const raw_comments = try allocator.alloc(RawSpan, comments.len);

            for (0..tokens.len, raw_tokens) |index, *target| {
                const span = zx.syntax.header.span(syntax.item(tokens, index).span);

                target.* = .{ .start = @intCast(span.start), .end = @intCast(span.end) };
            }

            for (0..comments.len, raw_comments) |index, *target| {
                const span = zx.syntax.header.span(syntax.item(comments, index));

                target.* = .{ .start = @intCast(span.start), .end = @intCast(span.end) };
            }

            return .{ .allocator = allocator, .raw_tokens = raw_tokens, .raw_comments = raw_comments };
        }

        pub fn excludeStart(self: *Projection, offset: usize, block: bool) void {
            self.record(.ExcludeStart, offset, 0, 0, block);
        }

        pub fn excludeEnding(self: *Projection, end: usize, block: bool) void {
            self.record(.ExcludeEnding, 0, end, 0, block);
        }

        pub fn multilineEnding(self: *Projection, end: usize) void {
            self.record(.MultilineEnding, 0, end, 0, false);
        }

        pub fn boundary(self: *Projection, offset: usize) void {
            self.record(.Boundary, offset, 0, 0, false);
        }

        pub fn list(self: *Projection, start: usize, count: usize) void {
            if (count >= 2) self.record(.List, start, 0, count, false);
        }
        pub fn condition(self: *Projection, span: zx.Span) void {
            self.record(.Condition, span.start, span.end, 0, false);
        }

        pub fn excludeRange(self: *Projection, span: zx.Span) void {
            self.record(.ExcludeRange, span.start, span.end, 0, false);
        }

        fn record(self: *Projection, kind: @FieldType(Op, "kind"), start: usize, end: usize, count: usize, flag: bool) void {
            if (self.failed) return;

            self.ops.append(self.allocator, .{ .kind = kind, .start = start, .end = end, .count = count, .flag = flag }) catch {
                self.failed = true;
            };
        }
    };
    pub const indentation = struct {
        pub const width = 4;

        pub const zx = struct {
            pub fn format(allocator: std.mem.Allocator, text: []const u8, tokens: anytype, comments: anytype) std.mem.Allocator.Error![]u8 {
                return formatAt(allocator, text, tokens, comments, 0);
            }
            pub fn formatAt(allocator: std.mem.Allocator, text: []const u8, tokens: anytype, comments: anytype, base_level: usize) std.mem.Allocator.Error![]u8 {
                var arena = std.heap.ArenaAllocator.init(allocator);

                defer arena.deinit();

                const projection = try Projection.init(arena.allocator(), text, tokens, comments);

                return indent(allocator, text, &projection, base_level);
            }
        };
    };

    const Input = std.meta.Child(generated.Input);
    const ProjectionInput = std.meta.Child(@FieldType(Input, "projection"));
    const RawSpan = std.meta.Child(std.meta.Child(@FieldType(ProjectionInput, "raw_tokens")));
    const Op = std.meta.Child(std.meta.Child(@FieldType(ProjectionInput, "ops")));

    const Options = struct {
        width: usize = 0,
        level: usize = 0,
        indent_only: bool = false,
        prefix: usize = 0,
        suffix: usize = 0,
    };
    pub fn attributeRequired(text: []const u8, level: usize, prefix: usize) bool {
        var storage: [1024]u8 = undefined;
        var fixed = std.heap.FixedBufferAllocator.init(&storage);

        const output = generated.executeValue(fixed.allocator(), .{
            .source = text,
            .newline = "\n",
            .layout = &.{ .width = 0, .level = level, .indent_only = false, .prefix = prefix, .suffix = 0 },
            .check_attribute = true,
            .projection = &.{ .source_text = "", .raw_tokens = &.{}, .raw_comments = &.{}, .ops = &.{} },
        }) catch unreachable;

        return output.required;
    }
    fn formatProjected(allocator: std.mem.Allocator, text: []const u8, projection: *const Projection, options: Options, newline: ?[]const u8) std.mem.Allocator.Error![]u8 {
        var arena = std.heap.ArenaAllocator.init(allocator);

        defer arena.deinit();

        const temporary = arena.allocator();

        const output = generated.executeValue(temporary, .{
            .projection = &.{
                .source_text = text,
                .raw_tokens = try zx.columns.pointers(@FieldType(ProjectionInput, "raw_tokens"), temporary, projection.raw_tokens),
                .raw_comments = try zx.columns.pointers(@FieldType(ProjectionInput, "raw_comments"), temporary, projection.raw_comments),
                .ops = try zx.columns.pointers(@FieldType(ProjectionInput, "ops"), temporary, projection.ops.items),
            },
            .source = text,
            .newline = newline,
            .layout = &.{ .width = options.width, .level = options.level, .indent_only = options.indent_only, .prefix = options.prefix, .suffix = options.suffix },
            .check_attribute = false,
        }) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => unreachable,
        };

        return allocator.dupe(u8, output.formatted);
    }
};

pub const rx = struct {
    const dsl = @import("dsl");
    const generated = zx.facade.Operation(@import("lint_facade"), "LintRx", "lint_rx");
    const width = layout.use_default_width;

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
