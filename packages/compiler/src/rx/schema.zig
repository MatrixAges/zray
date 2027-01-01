const std = @import("std");
const zx = @import("zx");
const ast = @import("rx_ast");

pub fn validateTree(scratch_allocator: std.mem.Allocator, diag_allocator: std.mem.Allocator, input: anytype, reporter: *ast.Reporter, is_gateway: bool, check_call_input: bool, allow_void_fn: bool) ast.Error!void {
    _ = diag_allocator;

    const node = ast.view(input);
    const Rule = zx.facade.OperationWith(@import("generated_rx_facade"), "RxValidateTree", "rx_validate_tree", .{ .wrap_out = true });
    var buffer: [1024]u8 align(@alignOf(u64)) = undefined;
    var first = std.heap.BufferFirstAllocator.init(&buffer, scratch_allocator);
    var arena = std.heap.ArenaAllocator.init(first.allocator());

    defer arena.deinit();

    var rule_input: Rule.ValueInput = undefined;
    rule_input.gateway = is_gateway;
    rule_input.check_call_input = check_call_input;
    rule_input.allow_void_fn = allow_void_fn;

    const finding = (try Tree.invokeRoot(Rule, arena.allocator(), node, &rule_input)) orelse return;
    const target = Tree.at(node, finding);
    var attr_name: ?[]const u8 = finding.attribute;

    const loc = if (finding.index) |idx| blk: {
        const attr = target.schemaAttribute(@intCast(idx));

        attr_name = attr.name;

        break :blk if (finding.value_location) attr.value_location else attr.location;
    } else if (finding.text_row) |row|
        target.schemaTextLocation(@intCast(row))

    else if (attr_name) |key|
        if (findAttributeIndex(target, key)) |idx| target.schemaAttribute(@intCast(idx)).value_location else target.location()
    else
        target.location();

    return reporter.fail(.{
        .code = @fromBackingInt(@intCast(@backingInt(finding.code))),
        .location = loc,
        .element = target.name(),
        .attribute = attr_name,
        .expected = finding.expected,
        .child_count = if (finding.child_min) |min| .{
            .min = std.math.cast(usize, min) orelse std.math.maxInt(usize),
            .max = std.math.cast(usize, finding.child_max.?) orelse std.math.maxInt(usize),
            .actual = @intCast(finding.child_actual.?),
        } else null,
        .message = finding.message,
    });
}

pub const builders = struct {
    pub const empty = struct {
        pub const Data = @Tuple(&.{});

        pub fn decode(_: std.mem.Allocator, _: anytype, _: *ast.Reporter, _: anytype) ast.Error!Data {
            return .{};
        }
    };
    pub fn element(comptime name: []const u8, comptime Attributes: type, comptime Children: type) type {
        return struct {
            pub const tag_name = name;
            pub const Data = struct { attributes: Attributes, children: Children.Data };

            pub fn decode(allocator: std.mem.Allocator, input: anytype, reporter: *ast.Reporter, context: anytype) ast.Error!Data {
                return .{
                    .attributes = try decodeAttributes(allocator, name, Attributes, ast.view(input)),
                    .children = try Children.decode(allocator, input, reporter, context),
                };
            }
        };
    }

    pub fn list(comptime Child: type, comptime _: anytype) type {
        return struct {
            pub const Data = []const Child.Data;

            pub fn decode(allocator: std.mem.Allocator, input: anytype, reporter: *ast.Reporter, context: anytype) ast.Error!Data {
                const node = ast.view(input);
                const values = try allocator.alloc(Child.Data, node.childCount());
                var iter = node.children();

                for (values) |*value| value.* = try Child.decode(allocator, iter.next().?, reporter, context);

                return values;
            }
        };
    }

    pub fn sequence(comptime schemas: anytype) type {
        return struct {
            pub const Data = struct { schemas[0].Data };

            pub fn decode(allocator: std.mem.Allocator, input: anytype, reporter: *ast.Reporter, context: anytype) ast.Error!Data {
                var iter = ast.view(input).children();

                return .{try schemas[0].decode(allocator, iter.next().?, reporter, context)};
            }
        };
    }

    pub fn choice(comptime schemas: anytype) type {
        const fields = @typeInfo(@TypeOf(schemas)).@"struct".field_names;

        const DataType = blk: {
            var types: [fields.len]type = undefined;

            for (fields, 0..) |field, i| types[i] = @field(schemas, field).Data;

            break :blk @Union(.auto, std.meta.FieldEnum(@TypeOf(schemas)), fields, &types, &@splat(.{}));
        };

        return struct {
            pub const Data = DataType;

            pub fn decode(allocator: std.mem.Allocator, input: anytype, reporter: *ast.Reporter, context: anytype) ast.Error!Data {
                const name = ast.view(input).name();

                inline for (fields) |field| {
                    const S = @field(schemas, field);

                    if (std.mem.eql(u8, name, S.tag_name)) return @unionInit(Data, field, try S.decode(allocator, input, reporter, context));
                }

                unreachable;
            }
        };
    }
};

fn decodeAttributes(allocator: std.mem.Allocator, comptime name: []const u8, comptime T: type, node: anytype) ast.Error!T {
    const info = @typeInfo(T).@"struct";

    if (info.field_names.len == 0) return .{};

    var slots: [info.field_names.len]u64 = @splat(0);
    var values: [info.field_names.len]u64 = @splat(0);
    const is_gateway = comptime (std.mem.eql(u8, name, "Gateway") or std.mem.eql(u8, name, "Route"));

    try Structure.bind(allocator, if (is_gateway) name else null, node, info.field_names, &slots, &values);

    var result: T = undefined;

    inline for (info.field_names, info.field_types, info.field_attrs, slots, values) |field_name, field_type, field_attrs, slot, val| {
        if (slot != 0) {
            if (field_type == []const u8 or field_type == ?[]const u8) {
                @field(result, field_name) = node.schemaAttribute(@intCast(slot - 1)).value;
            } else {
                const Inner = if (@typeInfo(field_type) == .optional) @typeInfo(field_type).optional.child else field_type;

                @field(result, field_name) = if (@typeInfo(Inner) == .@"enum") @fromBackingInt(@intCast(val)) else @intCast(val);
            }
        } else if (field_attrs.defaultValue(field_type)) |value| {
            @field(result, field_name) = value;
        } else if (@typeInfo(field_type) == .optional) {
            @field(result, field_name) = null;
        } else unreachable;
    }

    return result;
}

fn findAttributeIndex(node: anytype, key: []const u8) ?u64 {
    const rule = zx.facade.OperationWith(@import("generated_rx_facade"), "RxFindAttribute", "rx_find_attribute", .{ .wrap_out = true });
    const borrowed = AttributeRows.bind(node);
    const rows = borrowed.wire(zx.facade.DerefOne(@FieldType(rule.ValueInput, "rows")), node);
    var bytes: [512]u8 = undefined;
    var scratch = std.heap.FixedBufferAllocator.init(&bytes);

    return rule.executeCanonical(scratch.allocator(), .{ .rows = rows, .key = key }) catch unreachable;
}

pub fn findAttribute(node: ast.Node, key: []const u8) ?*const ast.Attribute {
    const index = findAttributeIndex(ast.view(node), key) orelse return null;

    return &node.attributes[@intCast(index)];
}

const memory = zx.memory;

pub const AttributeRows = struct {
    const Self = @This();
    const Kind = @FieldType(ast.Attribute, "kind");

    names: memory.TextColumn,
    values: memory.TextColumn,
    kinds: memory.ReadColumn,
    comptime {
        std.debug.assert(@sizeOf(Kind) == @sizeOf(bool));
        std.debug.assert(@backingInt(Kind.string) == 0 and @backingInt(Kind.expression) == 1);
    }

    pub inline fn bind(node: anytype) Self {
        if (comptime @TypeOf(node) != ast.View) return undefined;

        const attributes = node.node.attributes;

        return .{
            .names = memory.borrowTextColumn("name", attributes),
            .values = memory.borrowTextColumn("value", attributes),
            .kinds = memory.borrowReadColumn(Kind, "kind", attributes),
        };
    }

    pub inline fn wire(self: *const Self, comptime Rows: type, node: anytype) Rows {
        if (comptime @TypeOf(node) == ast.View) return .{
            .names = zx.columns.pointer(@typeInfo(@FieldType(Rows, "names")).optional.child, &self.names),
            .values = zx.columns.pointer(@typeInfo(@FieldType(Rows, "values")).optional.child, &self.values),
            .kinds = zx.columns.pointer(@typeInfo(@FieldType(Rows, "kinds")).optional.child, &self.kinds),
            .source = "",
            .decoded = "",
            .indexed = &.{},
            .count = node.node.attributes.len,
        };

        const indexed = node.schemaRows();

        return .{
            .names = null,
            .values = null,
            .kinds = null,
            .source = indexed.source,
            .decoded = indexed.decoded,
            .indexed = zx.columns.slice(@FieldType(Rows, "indexed"), indexed.rows),
            .count = indexed.rows.len,
        };
    }
};

const Structure = struct {
    const binding = zx.facade.Operation(@import("generated_rx_facade"), "RxBindAttributes", "rx_bind_attributes");

    pub fn bind(allocator: std.mem.Allocator, element_name: ?[]const u8, node: anytype, fields: []const []const u8, slots_arg: []u64, values_arg: []u64) ast.Error!void {
        if (node.attributeCount() == 0) return;

        const Input = binding.ValueInput;
        const borrowed = AttributeRows.bind(node);
        const view = borrowed.wire(zx.facade.DerefOne(@FieldType(Input, "rows")), node);
        var arena = std.heap.ArenaAllocator.init(allocator);

        defer arena.deinit();

        var buffer: [512]u8 = undefined;
        var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());

        const finding = binding.executeCanonical(scratch.allocator(), .{ .element = element_name, .rows = view, .fields = fields, .required = &.{} }) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Overflow, error.IntegerOverflow, error.TableFull => return error.InternalOverflow,
            else => unreachable,
        };

        std.debug.assert(finding.issue == .None);
        @memcpy(slots_arg, finding.slots);

        if (finding.values.len == values_arg.len) @memcpy(values_arg, finding.values) else @memset(values_arg, 0);
    }
};

pub const Tree = struct {
    const layout = @import("root.zig").astLayout;

    pub fn invokeRoot(comptime Rule: type, allocator: std.mem.Allocator, node: anytype, input: *Rule.ValueInput) (std.mem.Allocator.Error || error{InternalOverflow})!Rule.ValueOutput {
        const Input = Rule.ValueInput;
        const TreeInput = zx.facade.DerefOne(@FieldType(Input, "tree"));
        const raw = @TypeOf(node) == ast.View;
        const view = if (comptime raw) {} else node.schemaChildren();

        input.tree = if (comptime raw) .{
            .layout = comptime layout(zx.facade.DerefOne(@typeInfo(@FieldType(TreeInput, "layout")).optional.child)),
            .source = "",
            .decoded = "",
            .nodes = &.{},
            .attributes = &.{},
            .first = &.{},
            .next = &.{},
        } else .{
            .layout = null,
            .source = view.source,
            .decoded = view.decoded,
            .nodes = zx.columns.slice(@FieldType(TreeInput, "nodes"), view.nodes),
            .attributes = zx.columns.slice(@FieldType(TreeInput, "attributes"), view.attributes),
            .first = view.first,
            .next = view.next,
        };

        input.text = if (comptime raw) &.{} else zx.columns.slice(@FieldType(Input, "text"), view.text);
        input.first = .{ .rows = if (comptime raw) std.mem.asBytes(&node.node) else &.{}, .head = if (comptime raw) 0 else node.index + 1 };
        input.count = node.childCount();

        const request: *const Input = input;

        return zx.columns.invoke(Rule.executeCanonical, allocator, request) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Overflow, error.IntegerOverflow, error.TableFull => return error.InternalOverflow,
            else => unreachable,
        };
    }

    pub fn at(node: anytype, found: anytype) @TypeOf(node) {
        if (comptime @TypeOf(node) == ast.View) return ast.view(@as(*const ast.Node, @ptrCast(@alignCast(found.rows.ptr))).*);

        return node.schemaNode(@intCast(found.head - 1));
    }
};
