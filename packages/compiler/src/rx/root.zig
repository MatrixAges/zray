const std = @import("std");
const zx = @import("zx");
const dsl = @import("dsl");
const rx_schema = @import("schema.zig");
const schema = rx_schema.builders;
const label = rx_schema.label;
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
pub const dependency_reference = @import("modules.zig").References;
pub const resolveModulePath = Paths.resolve;
pub const validateSourcePath = Paths.validateSource;
pub const normalizeModulePath = Paths.normalize;
pub const normalizeGatewayPath = Paths.normalizeGateway;
pub const normalizeStorePath = Paths.normalizeStore;
pub const resolveStorePath = Paths.resolveStore;
pub const resolveFunctionPath = Paths.resolveFunction;
pub const Diagnostic = dsl.Diagnostic;
pub const flow = execution.flow;
pub const gateway = GatewaySchema;
pub const store = StoreSchema;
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
    const rule = zx.facade.Operation(@import("generated_rx_facade"), "FileKind", "file_kind");
    var buffer: [512]u8 = undefined;
    var scratch = std.heap.FixedBufferAllocator.init(&buffer);
    const result = rule.executeIn(scratch.allocator(), &.{ .basename = basename, .element = element }) catch unreachable;

    return .{ .expected = result.expected, .message = result.message };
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
    pub fn byteOffset(attribute: ast.Attribute, offset: usize, end_bias: bool) ?usize {
        const location = resolve(attribute, offset, end_bias, false) orelse return null;

        return location.offset;
    }
    pub fn locate(attribute: ast.Attribute, offset: usize) ?ast.Location {
        return resolve(attribute, offset, false, true);
    }
    pub fn locateEnd(attribute: ast.Attribute, offset: usize) ?ast.Location {
        return resolve(attribute, offset, true, true);
    }
    pub fn locateSource(source: []const u8, offset: usize) ast.Location {
        const start: ast.Location = .{ .offset = 0, .line = 1, .column = 1 };

        return locateRaw(source, start, offset, false, true);
    }
    fn resolve(attribute: ast.Attribute, offset: usize, end_bias: bool, locate_position: bool) ?ast.Location {
        const raw = attribute.raw_value orelse return null;
        const start = attribute.value_location;
        var buffer: [512]u8 = undefined;
        var scratch = std.heap.FixedBufferAllocator.init(&buffer);

        const result = zx.facade.Operation(@import("generated_rx_facade"), "RxAttributeOffset", "rx_attribute_offset").executeIn(scratch.allocator(), &.{
            .raw = raw,
            .decoded = attribute.value,
            .offset = offset,
            .end_bias = end_bias,
            .expression = attribute.kind == .expression,
            .start = start.offset,
            .line = start.line,
            .column = start.column,
            .locate = locate_position,
        }) catch unreachable;

        return .{ .offset = @intCast(result.offset orelse return null), .line = @intCast(result.line), .column = @intCast(result.column) };
    }

    pub fn rawLocation(raw: []const u8, start: ast.Location, offset: usize, xml_newlines: bool) ast.Location {
        if (offset == start.offset) return start;

        return locateRaw(raw, start, offset, xml_newlines, false);
    }
    fn locateRaw(raw: []const u8, start: ast.Location, offset: usize, xml_newlines: bool, from_source: bool) ast.Location {
        var buffer: [512]u8 = undefined;
        var scratch = std.heap.FixedBufferAllocator.init(&buffer);

        const coords = zx.facade.Operation(@import("generated_rx_facade"), "RxAttributeCoordinates", "rx_attribute_coordinates").executeIn(scratch.allocator(), &.{
            .raw = raw,
            .start = start.offset,
            .offset = offset,
            .line = start.line,
            .column = start.column,
            .from_source = from_source,
            .xml_newlines = xml_newlines,
        }) catch unreachable;

        return .{ .offset = offset, .line = @intCast(coords.line), .column = @intCast(coords.column) };
    }
};

pub const GatewaySchema = struct {
    pub const Protocol = enum { http, grpc, websocket, tcp, mqtt };
    pub const Method = enum(u8) { GET, HEAD, POST, PUT, DELETE, CONNECT, OPTIONS, TRACE, PATCH };

    pub const Route = label("Route", struct {
        path: []const u8,
        service: []const u8,
        method: ?Method = null,
    }, schema.empty);

    pub const Group = label("Group", struct { prefix: []const u8 }, schema.list(Entry, .{ .min = 1 }));

    pub const Gateway = label("Gateway", struct {
        name: []const u8,
        protocol: ?Protocol = null,
        listen: ?[]const u8 = null,
        max_header_bytes: u32 = 8192,
        max_body_bytes: u32 = 1024 * 1024,
    }, schema.list(Entry, .{}));
    pub const Entry = struct {
        pub const Data = union(enum) { route: Route.Data, group: Group.Data };

        pub fn decode(allocator: std.mem.Allocator, input: anytype, reporter: *dsl.Reporter, context: anytype) dsl.Error!Data {
            const node = dsl.ast.view(input);

            return switch (execution.admitGateway(node.name())) {
                .Route => .{ .route = try Route.decode(allocator, input, reporter, context) },
                .Group => .{ .group = try Group.decode(allocator, input, reporter, context) },
                .Unknown => reporter.fail(.{
                    .code = .unexpected_element,
                    .location = node.location(),
                    .element = node.name(),
                    .message = "Gateway and Group only allow Route or Group",
                }),
            };
        }
    };
};

pub const StoreSchema = struct {
    const tree = @import("schema.zig").Tree;
    const Type = flow.Type;

    pub const StoreReference = label("Store", struct {
        from: []const u8,
        as: ?[]const u8 = null,
    }, schema.empty);

    pub const Field = rx_schema.attributeSchema(schema.element("Field", struct {
        name: []const u8,
        type: []const u8,
        value: []const u8,
    }, schema.empty), true);

    pub const Groups = struct {
        first: usize,
        starts: []const u32,
        next: []const ?u32,
        offsets: ?[]const u64 = null,
        pub fn singleton(first: usize) Groups {
            return .{ .first = first, .starts = &.{0}, .next = &.{null} };
        }
    };

    const StoreBase = schema.element("Store", struct {
        name: []const u8,
        version: u32,
    }, schema.list(schema.choice(.{ .type = Type, .object = Object }), .{ .min = 1 }));

    pub const Store = dsl.refineAlloc(StoreBase, checkStore);

    fn checkStore(allocator: std.mem.Allocator, data: StoreBase.Data, input: anytype, context: anytype, reporter: *dsl.Reporter) dsl.Error!void {
        const node = dsl.ast.view(input);

        try rx_schema.validateAttributes(node, false, reporter);

        const groups = try validateGroups(allocator, data.children, node, reporter);

        if (comptime @TypeOf(context) == *?Groups) context.* = groups;
    }
    fn validateGroups(allocator: std.mem.Allocator, children: anytype, node: anytype, reporter: *dsl.Reporter) dsl.Error!Groups {
        if (children.len == 1 and children[0] == .object) return .singleton(0);
        if (children.len > std.math.maxInt(u32)) return error.OutOfMemory;

        var buffer: [1024]u8 align(@alignOf(u64)) = undefined;
        var scratch = std.heap.BufferFirstAllocator.init(&buffer, allocator);
        var arena = std.heap.ArenaAllocator.init(scratch.allocator());

        defer arena.deinit();

        const temporary = arena.allocator();
        const rule = zx.facade.Operation(@import("generated_rx_facade"), "RxStoreSchema", "rx_store_schema");
        var input: std.meta.Child(rule.Input) = undefined;
        const result = try tree.invoke(rule, temporary, node, &input);

        if (result.diagnostic) |issue| {
            if (issue.where) |cursor| return rx_schema.failAttribute(tree.at(node, cursor), issue.attribute, issue.message, reporter);

            return rx_schema.failAttribute(node, issue.attribute, issue.message, reporter);
        }

        const first: usize = @intCast(result.first);

        if (result.singleton) return .singleton(first);

        return .{
            .first = first,
            .starts = try allocator.dupe(u32, result.starts),
            .next = try allocator.dupe(?u32, result.next),
            .offsets = try allocator.dupe(u64, result.offsets),
        };
    }

    const ObjectBase = schema.element("Object", struct { name: []const u8 }, schema.list(Field, .{ .min = 1 }));
    pub const Object = dsl.refineAlloc(ObjectBase, checkObject);

    fn checkObject(allocator: std.mem.Allocator, _: ObjectBase.Data, node: anytype, _: anytype, reporter: *dsl.Reporter) dsl.Error!void {
        const view = dsl.ast.view(node);

        try rx_schema.validateAttributes(view, false, reporter);

        return uniqueFields(allocator, view, reporter);
    }
    fn uniqueFields(allocator: std.mem.Allocator, node: anytype, reporter: *dsl.Reporter) dsl.Error!void {
        const count = node.childCount();

        if (count < 2) return;
        if (count > std.math.maxInt(u32)) return error.OutOfMemory;

        const found = try tree.run(zx.facade.OperationWith(@import("generated_rx_facade"), "RxStoreUnique", "rx_store_unique", .{ .wrap_out = true }), allocator, node) orelse return;

        return rx_schema.failAttribute(tree.at(node, found), "name", "Duplicate RX declaration", reporter);
    }
};

pub const Paths = struct {
    pub const Error = error{ InvalidPath, OutOfMemory };
    pub const SourceKind = enum { module, store };

    pub fn validateSource(_: std.mem.Allocator, path: []const u8, kind: SourceKind) Error!void {
        return switch (kind) {
            .module => validateKind(path, .ModuleFile, ""),
            .store => validateKind(path, .SpecialFile, ".store.rx"),
        };
    }

    pub fn isModuleFile(path: []const u8) bool {
        return check(path, "", .ModuleFile);
    }

    pub fn isModuleReference(path: []const u8) bool {
        return check(path, "", .ModuleReference);
    }

    pub fn isFunctionReference(path: []const u8) bool {
        return check(path, "", .FunctionReference);
    }
    pub fn normalize(allocator: std.mem.Allocator, path: []const u8) Error![]const u8 {
        return resolvePath(allocator, null, path, .ModuleFile, "");
    }
    pub fn normalizeGateway(allocator: std.mem.Allocator, path: []const u8) Error![]const u8 {
        return resolvePath(allocator, null, path, .SpecialFile, ".gateway.rx");
    }
    pub fn normalizeStore(allocator: std.mem.Allocator, path: []const u8) Error![]const u8 {
        return resolvePath(allocator, null, path, .SpecialFile, ".store.rx");
    }
    pub fn resolve(allocator: std.mem.Allocator, owner: []const u8, reference: []const u8) Error![]const u8 {
        return resolvePath(allocator, owner, reference, .ModuleReference, "");
    }
    pub fn resolveStore(allocator: std.mem.Allocator, owner: []const u8, reference: []const u8) Error![]const u8 {
        return resolvePath(allocator, owner, reference, .StoreReference, "");
    }
    pub fn resolveFunction(allocator: std.mem.Allocator, owner: []const u8, reference: []const u8) Error![]const u8 {
        return resolvePath(allocator, owner, reference, .FunctionReference, "");
    }

    const check_rule = zx.facade.Operation(@import("generated_rx_facade"), "PathKind", "path_kind");
    const path_rule = zx.facade.Operation(@import("generated_rx_facade"), "Paths", "paths");
    const PathRequest = std.meta.Child(path_rule.Input);
    const Kind = @FieldType(PathRequest, "kind");
    const CheckKind = @FieldType(std.meta.Child(check_rule.Input), "kind");
    const PathResult = @typeInfo(@TypeOf(path_rule.executeIn(undefined, undefined))).error_union.payload;

    fn check(path: []const u8, suffix: []const u8, kind: CheckKind) bool {
        var buffer: [512]u8 = undefined;
        var scratch = std.heap.FixedBufferAllocator.init(&buffer);

        return check_rule.executeIn(scratch.allocator(), &.{ .path = path, .suffix = suffix, .kind = kind }) catch unreachable;
    }
    fn validateKind(path: []const u8, kind: Kind, suffix: []const u8) Error!void {
        var buffer: [512]u8 = undefined;
        var scratch = std.heap.FixedBufferAllocator.init(&buffer);

        _ = try run(scratch.allocator(), &.{ .directory = &.{}, .owner = null, .path = path, .kind = kind, .suffix = suffix, .collect = false, .spelling = null });
    }
    fn resolvePath(allocator: std.mem.Allocator, owner: ?[]const u8, path: []const u8, kind: Kind, suffix: []const u8) Error![]const u8 {
        var arena = std.heap.ArenaAllocator.init(allocator);

        defer arena.deinit();

        var buffer: [512]u8 = undefined;
        var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());
        const result = try run(scratch.allocator(), &.{ .directory = &.{}, .owner = owner, .path = path, .kind = kind, .suffix = suffix, .collect = true, .spelling = null });

        return allocator.dupe(u8, result.text);
    }
    fn run(allocator: std.mem.Allocator, input: *const PathRequest) Error!PathResult {
        const result = path_rule.executeIn(allocator, input) catch |err| switch (@as(anyerror, err)) {
            error.Overflow, error.OutOfMemory => return error.OutOfMemory,
            else => unreachable,
        };

        if (!result.valid) return error.InvalidPath;

        return result;
    }
};

pub const module_reference = struct {
    const project = @import("frontend").project;

    pub fn dependencies(options: project.Options, owner: []const u8) []const project.Package {
        return project.ImportScope.init(options.package_scopes, owner).dependencies(options.packages);
    }
    pub fn isPackage(reference: []const u8, packages: []const project.Package) bool {
        return project.matchPackage(packages, reference, false).first != null;
    }
};
