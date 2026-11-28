const std = @import("std");
const dsl = @import("dsl");
const schema = @import("schema.zig").builders;
pub const ast = dsl.ast;
pub const parseXml = @import("frontend").parseExpressionXml;
pub const document = @import("frontend").xml_document;
pub const parseIndexedXml = @import("frontend").parseIndexedXml;
pub const parseBorrowedIndexedXml = @import("frontend").parseBorrowedIndexedXml;
pub const XmlResult = dsl.XmlResult;
pub const attributeLocation = @import("attribute_position.zig").locate;
pub const sourceLocation = @import("attribute_position.zig").sourceLocation;
pub const attributeEndLocation = @import("attribute_position.zig").locateEnd;
pub const attributeByteOffset = @import("attribute_position.zig").byteOffset;
pub const rawAttributeLocation = @import("attribute_position.zig").rawLocation;
pub const isTypeAttribute = @import("attribute_kind.zig").typeValue;
pub const TextSource = @import("text.zig").Source;
pub const TextResult = @import("text.zig").Result;
pub const parseModules = @import("text.zig").parseModules;
pub const parseReachableModules = @import("text.zig").parseReachableModules;
pub const module_reference = @import("module_reference.zig");
pub const dependency_reference = @import("dependency_graph/reference.zig");
pub const resolveModulePath = @import("paths.zig").resolve;
pub const validateSourcePath = @import("paths.zig").validateSource;
pub const normalizeModulePath = @import("paths.zig").normalize;
pub const normalizeGatewayPath = @import("paths.zig").normalizeGateway;
pub const normalizeStorePath = @import("paths.zig").normalizeStore;
pub const resolveStorePath = @import("paths.zig").resolveStore;
pub const resolveFunctionPath = @import("paths.zig").resolveFunction;
pub const Diagnostic = dsl.Diagnostic;
pub const flow = @import("flow.zig");
pub const gateway = @import("features/gateway/root.zig");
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
