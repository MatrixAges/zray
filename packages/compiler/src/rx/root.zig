const std = @import("std");
const dsl = @import("dsl");
const schema = @import("schema.zig").builders;
pub const ast = dsl.ast;
pub const parseXml = @import("frontend").parseExpressionXml;
pub const document = @import("frontend").xml_document;
pub const parseIndexedXml = @import("frontend").parseIndexedXml;
pub const parseBorrowedIndexedXml = @import("frontend").parseBorrowedIndexedXml;
pub const XmlResult = dsl.XmlResult;
pub const attributeLocation = AttributePosition.locate;
pub const sourceLocation = AttributePosition.locateSource;
pub const attributeEndLocation = AttributePosition.locateEnd;
pub const attributeByteOffset = AttributePosition.byteOffset;
pub const rawAttributeLocation = AttributePosition.rawLocation;
pub const isTypeAttribute = @import("schema.zig").attribute_roles.typeValue;
pub const TextSource = @import("modules.zig").Text.TextSource;
pub const TextResult = @import("modules.zig").Text.TextResult;
pub const parseModules = @import("modules.zig").Text.parseModules;
pub const parseReachableModules = @import("modules.zig").Text.parseReachableModules;
pub const module_reference = @import("paths.zig").module_reference;
pub const dependency_reference = @import("dependency_graph/reference.zig");
pub const resolveModulePath = @import("paths.zig").resolve;
pub const validateSourcePath = @import("paths.zig").validateSource;
pub const normalizeModulePath = @import("paths.zig").normalize;
pub const normalizeGatewayPath = @import("paths.zig").normalizeGateway;
pub const normalizeStorePath = @import("paths.zig").normalizeStore;
pub const resolveStorePath = @import("paths.zig").resolveStore;
pub const resolveFunctionPath = @import("paths.zig").resolveFunction;
pub const Diagnostic = dsl.Diagnostic;
pub const flow = execution.flow;
pub const gateway = GatewaySchema;
pub const store = @import("features/store/root.zig");
pub const execution = @import("steps.zig");
pub const Step = @import("steps.zig").Step;
pub const Module = flow.Module;
pub const Gateway = gateway.Gateway;
pub const Store = store.Store;
pub const Document = schema.choice(.{ .module = Module, .gateway = Gateway, .store = Store });
pub const Result = dsl.Result(File);
pub const ModuleResult = @import("modules.zig").Result;
pub const ModuleSource = @import("modules.zig").Source;
pub const IndexedFlow = @import("modules.zig").IndexedFlow;
const modules = @import("modules.zig");
pub const validateModules = modules.validate;
pub const validateModulePaths = modules.validatePaths;
pub const markModuleSchema = modules.markSchema;
pub const IndexedXml = @import("frontend").IndexedXml;

pub fn validate(allocator: std.mem.Allocator, file_name: []const u8, node: ast.Node) std.mem.Allocator.Error!Result {
    return validateView(allocator, file_name, node);
}

pub fn validateView(allocator: std.mem.Allocator, file_name: []const u8, node: anytype) std.mem.Allocator.Error!Result {
    return dsl.validateView(File, allocator, node, File.Context{ .path = file_name });
}

pub fn validateSource(allocator: std.mem.Allocator, source: *ModuleSource) std.mem.Allocator.Error!Result {
    const result = try dsl.validate(File, allocator, source.node, File.Context{ .path = source.path, .sequence = source.callSequence() });

    if (result.value == .data and result.value.data == .module) modules.markIndexedSchema(source);

    return result;
}

const File = struct {
    pub const Data = Document.Data;
    const Context = struct { path: []const u8, sequence: ?@import("frontend").xml_references.Sequence = null };

    pub fn decode(allocator: std.mem.Allocator, input: anytype, reporter: *dsl.Reporter, context: Context) dsl.Error!Data {
        const node = dsl.ast.view(input);
        const basename = std.fs.path.basename(context.path);
        const admission = fileAdmission(basename, node.name());

        if (admission.message) |message| return reporter.fail(.{
            .code = if (admission.expected == null) .context else .unexpected_element,
            .location = node.location(),
            .element = node.name(),
            .expected = admission.expected,
            .message = message,
        });

        return Document.decode(allocator, input, reporter, context.sequence);
    }
};

const FileAdmission = struct { expected: ?[]const u8 = null, message: ?[]const u8 = null };

fn fileAdmission(basename: []const u8, element: []const u8) FileAdmission {
    if (comptime @import("rx_options").generated_rules) {
        const rule = @import("generated_file_kind");
        var empty = std.heap.FixedBufferAllocator.init(&.{});
        const result = rule.executeValue(empty.allocator(), &.{ .basename = basename, .element = element }) catch unreachable;

        return .{ .expected = result.expected, .message = result.message };
    }

    if (std.mem.eql(u8, basename, "app.rx")) return .{ .message = "app.rx schema has not been defined" };

    const expected: []const u8 = if (std.mem.endsWith(u8, basename, ".gateway.rx"))
        "Gateway"

    else if (std.mem.endsWith(u8, basename, ".store.rx"))
        "Store"
    else if (std.mem.endsWith(u8, basename, ".rx"))
        "Module"
    else
        return .{ .message = "RX source file must have the .rx extension" };

    if (std.mem.eql(u8, element, expected)) return .{};

    return .{ .expected = expected, .message = "Root element does not match the RX file kind" };
}

pub fn astLayout(comptime Layout: type) Layout {
    const Kind = @FieldType(ast.Attribute, "kind");
    const words = @typeInfo(ast.Location).@"struct".field_types;

    comptime {
        std.debug.assert(@sizeOf(Kind) == 1);
        std.debug.assert(@backingInt(Kind.string) == 0 and @backingInt(Kind.expression) == 1);

        for (words) |Word| std.debug.assert(Word == usize);

        std.debug.assert(@sizeOf(ast.Location) == words.len * @sizeOf(usize));
    }

    return .{
        .node_width = @sizeOf(ast.Node),
        .node_name = @offsetOf(ast.Node, "name"),
        .node_location = @offsetOf(ast.Node, "location"),
        .node_children = @offsetOf(ast.Node, "children"),
        .node_attributes = @offsetOf(ast.Node, "attributes"),
        .node_text = @offsetOf(ast.Node, "text"),
        .attribute_width = @sizeOf(ast.Attribute),
        .attribute_name = @offsetOf(ast.Attribute, "name"),
        .attribute_value = @offsetOf(ast.Attribute, "value"),
        .attribute_kind = @offsetOf(ast.Attribute, "kind"),
        .attribute_location = @offsetOf(ast.Attribute, "location"),
        .attribute_value_location = @offsetOf(ast.Attribute, "value_location"),
        .attribute_raw_value = @offsetOf(ast.Attribute, "raw_value"),
        .text_width = @sizeOf(ast.Text),
        .text_value = @offsetOf(ast.Text, "value"),
        .text_location = @offsetOf(ast.Text, "location"),
        .location_width = @sizeOf(ast.Location),
    };
}

const AttributePosition = struct {
    const generated = @import("rx_options").generated_graph;

    pub fn byteOffset(attribute: ast.Attribute, offset: usize, end_bias: bool) ?usize {
        if (!generated) return dsl.attributeByteOffset(attribute, offset, end_bias);

        const source = attribute.raw_value orelse return null;
        const relative = relativeOffset(attribute, source, offset, end_bias) orelse return null;

        return attribute.value_location.offset + relative;
    }
    pub fn locate(attribute: ast.Attribute, offset: usize) ?ast.Location {
        if (!generated) return dsl.attributeLocation(attribute, offset);

        return locateWithBias(attribute, offset, false);
    }
    pub fn locateEnd(attribute: ast.Attribute, offset: usize) ?ast.Location {
        if (!generated) return dsl.attributeEndLocation(attribute, offset);

        return locateWithBias(attribute, offset, true);
    }
    pub fn locateSource(source: []const u8, offset: usize) ast.Location {
        var result = rawLocation(source, .{ .offset = 0, .line = 1, .column = 1 }, @min(offset, source.len), false);
        result.offset = offset;

        return result;
    }
    fn locateWithBias(attribute: ast.Attribute, offset: usize, end_bias: bool) ?ast.Location {
        const source = attribute.raw_value orelse return null;
        const relative = relativeOffset(attribute, source, offset, end_bias) orelse return null;
        const start = attribute.value_location;

        return rawLocation(source, start, start.offset + relative, true);
    }
    fn relativeOffset(attribute: ast.Attribute, raw: []const u8, offset: usize, end_bias: bool) ?usize {
        if (offset > attribute.value.len) return null;
        if (offset == 0 or attribute.kind == .expression) return offset;

        var empty = std.heap.FixedBufferAllocator.init(&.{});

        const result = @import("generated_rx_attribute_offset").executeValue(empty.allocator(), &.{
            .raw = raw,
            .decoded = attribute.value,
            .offset = offset,
            .end_bias = end_bias,
        }) catch unreachable;

        return if (result) |relative| @intCast(relative) else null;
    }
    pub fn rawLocation(raw: []const u8, start: ast.Location, offset: usize, xml_newlines: bool) ast.Location {
        if (offset == start.offset) return start;
        if (!generated) return rawSeed(raw, start, offset, xml_newlines);

        var empty = std.heap.FixedBufferAllocator.init(&.{});

        const coords = @import("generated_rx_attribute_coordinates").executeValue(empty.allocator(), &.{
            .raw = raw,
            .count = offset - start.offset,
            .line = start.line,
            .column = start.column,
            .xml_newlines = xml_newlines,
        }) catch unreachable;

        return .{ .offset = offset, .line = @intCast(coords.line), .column = @intCast(coords.column) };
    }
    fn rawSeed(raw: []const u8, start: ast.Location, offset: usize, xml_newlines: bool) ast.Location {
        var location = start;
        var previous_cr = false;

        for (raw[0 .. offset - start.offset]) |byte| {
            const cr = xml_newlines and byte == '\r';

            if (cr or (byte == '\n' and !previous_cr)) {
                location.line += 1;
                location.column = 1;
            } else if (byte != '\n') location.column += 1;

            previous_cr = cr;
        }

        location.offset = offset;

        return location;
    }
};

pub const GatewaySchema = struct {
    pub const Gateway = @import("features/gateway/labels/Gateway.zig").Gateway;
    pub const Group = @import("features/gateway/labels/Group.zig").Group;
    pub const Route = @import("features/gateway/labels/Route.zig").Route;
    pub const Protocol = @import("features/gateway/labels/Gateway.zig").Protocol;
    pub const Method = @import("features/gateway/labels/Route.zig").Method;
    pub const Entry = @import("features/gateway/entries.zig").Entry;
};
