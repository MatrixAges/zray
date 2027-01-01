const std = @import("std");
const zx = @import("zx");
pub const ast = @import("rx_ast");
const rx_schema = @import("schema.zig");
const schema = rx_schema.builders;
pub const parseXml = @import("frontend").parseExpressionXml;
pub const document = @import("frontend").xml_document;
pub const parseIndexedXml = @import("frontend").parseIndexedXml;
pub const parseBorrowedIndexedXml = @import("frontend").parseBorrowedIndexedXml;
pub const parseBorrowedIndexedXmlWithScratch = @import("frontend").parseBorrowedIndexedXmlWithScratch;
pub const XmlResult = ast.XmlResult;
pub const attributeLocation = AttributePosition.locate;
pub const sourceLocation = AttributePosition.locateSource;
pub const attributeEndLocation = AttributePosition.locateEnd;
pub const attributeByteOffset = AttributePosition.byteOffset;
pub const rawAttributeLocation = AttributePosition.rawLocation;
pub const findAttribute = rx_schema.findAttribute;
pub const TextSource = @import("modules.zig").Text.TextSource;
pub const TextResult = @import("modules.zig").Text.TextResult;
pub const parseModules = @import("modules.zig").Text.parseModules;
pub const dependency_reference = @import("modules.zig").References;
pub const validateSourcePath = Paths.validateSource;
pub const normalizeModulePath = Paths.normalize;
pub const normalizeAppStatePath = Paths.normalizeAppState;
pub const Diagnostic = ast.Diagnostic;
pub const flow = execution.flow;
pub const gateway = GatewaySchema;
pub const store = StoreSchema;
pub const execution = @import("steps.zig");
pub const Step = @import("steps.zig").Step;
pub const Module = flow.Module;
pub const Gateway = gateway.Gateway;
pub const Document = schema.choice(.{ .module = Module, .gateway = Gateway });
pub const Result = SchemaResult(File);

pub fn SchemaResult(comptime Schema: type) type {
    return struct {
        arena: std.heap.ArenaAllocator,
        value: union(enum) { data: Schema.Data, diagnostic: Diagnostic },
        pub fn deinit(self: *@This()) void {
            self.arena.deinit();

            self.* = undefined;
        }
    };
}

fn validateSchema(comptime Schema: type, allocator: std.mem.Allocator, node: anytype, context: anytype) HostError!SchemaResult(Schema) {
    var arena = std.heap.ArenaAllocator.init(allocator);

    errdefer arena.deinit();

    var reporter: ast.Reporter = .{};

    const data = Schema.decode(arena.allocator(), node, &reporter, context) catch |err| {
        if (err == error.OutOfMemory or err == error.InternalOverflow) return @errorCast(err);

        return .{ .arena = arena, .value = .{ .diagnostic = reporter.diagnostic.? } };
    };

    return .{ .arena = arena, .value = .{ .data = data } };
}

pub const ModuleResult = @import("modules.zig").Result;
pub const ModuleSource = @import("modules.zig").Source;
pub const IndexedFlow = @import("modules.zig").IndexedFlow;
const modules = @import("modules.zig");
pub const validateModules = modules.validate;
pub const validateModulePaths = modules.validatePaths;
pub const markModuleSchema = modules.markSchema;
pub const IndexedXml = @import("frontend").IndexedXml;
pub const HostError = std.mem.Allocator.Error || error{InternalOverflow};

pub fn validate(allocator: std.mem.Allocator, file_name: []const u8, node: ast.Node) HostError!Result {
    return validateView(allocator, file_name, node);
}

pub fn validateView(allocator: std.mem.Allocator, file_name: []const u8, node: anytype) HostError!Result {
    return validateSchema(File, allocator, node, File.Context{ .path = file_name });
}

pub fn validateSyntaxView(allocator: std.mem.Allocator, file_name: []const u8, node: anytype) HostError!Result {
    return validateSchema(File, allocator, node, File.Context{ .path = file_name, .allow_void_fn = true });
}

pub fn validateSource(allocator: std.mem.Allocator, source: *ModuleSource) HostError!Result {
    const result = try validateSchema(File, allocator, source.node, File.Context{ .path = source.path, .sequence = source.callSequence(), .allow_void_fn = true });

    if (result.value == .data and result.value.data == .module) modules.markIndexedSchema(source);

    return result;
}

pub fn validateGateway(allocator: std.mem.Allocator, node: ast.Node) HostError!SchemaResult(GatewayCheck) {
    return validateSchema(GatewayCheck, allocator, node, {});
}

const GatewayCheck = struct {
    pub const Data = Gateway.Data;

    pub fn decode(allocator: std.mem.Allocator, input: anytype, reporter: *ast.Reporter, context: anytype) ast.Error!Data {
        try rx_schema.validateTree(allocator, allocator, input, reporter, true, false, false);

        return Gateway.decode(allocator, input, reporter, context);
    }
};

const File = struct {
    pub const Data = Document.Data;
    const Context = struct { path: []const u8, sequence: ?@import("frontend").xml_references.Sequence = null, allow_void_fn: bool = false };

    pub fn decode(allocator: std.mem.Allocator, input: anytype, reporter: *ast.Reporter, context: Context) ast.Error!Data {
        const node = ast.view(input);
        const basename = std.fs.path.basename(context.path);
        const admission = fileAdmission(basename, node.name());

        if (admission.message) |message| return reporter.fail(.{
            .code = if (admission.expected == null) .context else .unexpected_element,
            .location = node.location(),
            .element = node.name(),
            .expected = admission.expected,
            .message = message,
        });

        const is_gateway = std.mem.eql(u8, node.name(), "Gateway");
        const check_call = if (context.sequence) |seq| seq.missing != null else true;

        try rx_schema.validateTree(allocator, allocator, input, reporter, is_gateway, check_call, context.allow_void_fn);

        return Document.decode(allocator, input, reporter, context.sequence);
    }
};

const FileAdmission = struct { expected: ?[]const u8 = null, message: ?[]const u8 = null };

fn fileAdmission(basename: []const u8, element: []const u8) FileAdmission {
    const rule = zx.facade.Operation(@import("generated_rx_facade"), "FileKind", "file_kind");
    var buffer: [512]u8 = undefined;
    var scratch = std.heap.FixedBufferAllocator.init(&buffer);
    const result = rule.executeCanonical(scratch.allocator(), .{ .basename = basename, .element = element }) catch unreachable;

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

        const result = zx.facade.Operation(@import("generated_rx_facade"), "RxAttributeOffset", "rx_attribute_offset").executeCanonical(scratch.allocator(), .{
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

        const coords = zx.facade.Operation(@import("generated_rx_facade"), "RxAttributeCoordinates", "rx_attribute_coordinates").executeCanonical(scratch.allocator(), .{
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
    pub const Protocol = enum { http, grpc, websocket, tcp, mqtt, udp, kcp, quic };
    pub const Security = enum { none, pqc_envelope, tls_pqc_hybrid };
    pub const Method = enum(u8) { GET, HEAD, POST, PUT, DELETE, CONNECT, OPTIONS, TRACE, PATCH };

    pub const Route = schema.element("Route", struct {
        path: []const u8,
        service: []const u8,
        method: ?Method = null,
        timeout_ms: ?u32 = null,
    }, schema.empty);

    pub const Group = schema.element("Group", struct { prefix: []const u8 }, schema.list(Entry, .{ .min = 1 }));

    pub const Gateway = schema.element("Gateway", struct {
        name: []const u8,
        protocol: ?Protocol = null,
        security: ?Security = null,
        listen: ?[]const u8 = null,
        max_header_bytes: u32 = 8192,
        max_body_bytes: u32 = 1024 * 1024,
        timeout_ms: u32 = 0,
    }, schema.list(Entry, .{}));

    pub const Entry = struct {
        pub const Data = union(enum) { route: Route.Data, group: Group.Data };

        pub fn decode(allocator: std.mem.Allocator, input: anytype, reporter: *ast.Reporter, context: anytype) ast.Error!Data {
            return if (std.mem.eql(u8, ast.view(input).name(), "Route")) .{ .route = try Route.decode(allocator, input, reporter, context) } else .{ .group = try Group.decode(allocator, input, reporter, context) };
        }
    };
};

pub const StoreSchema = struct {
    pub const StateReference = schema.element("State", struct {
        from: []const u8,
        as: ?[]const u8 = null,
    }, schema.empty);
};

pub const Paths = struct {
    pub const Error = error{ InvalidPath, OutOfMemory, InternalOverflow };
    pub const SourceKind = enum { module, store, app_state };

    pub fn validateSource(_: std.mem.Allocator, path: []const u8, kind: SourceKind) Error!void {
        return switch (kind) {
            .module => validateKind(path, .ModuleFile, ""),
            .store => validateKind(path, .SpecialFile, ".store.rx"),
            .app_state => validateKind(path, .SpecialFile, if (std.mem.endsWith(u8, path, ".listener.zx")) ".listener.zx" else ".state.zx"),
        };
    }
    pub fn normalize(allocator: std.mem.Allocator, path: []const u8) Error![]const u8 {
        return resolvePath(allocator, path, .ModuleFile, "");
    }
    pub fn normalizeAppState(allocator: std.mem.Allocator, path: []const u8) Error![]const u8 {
        return resolvePath(allocator, path, .SpecialFile, if (std.mem.endsWith(u8, path, ".listener.zx")) ".listener.zx" else ".state.zx");
    }

    const path_rule = zx.facade.Operation(@import("generated_rx_facade"), "Paths", "paths");
    const PathRequest = path_rule.ValueInput;
    const Kind = @FieldType(PathRequest, "kind");
    const PathResult = path_rule.ValueOutput;
    fn validateKind(path: []const u8, kind: Kind, suffix: []const u8) Error!void {
        var buffer: [512]u8 = undefined;
        var scratch = std.heap.FixedBufferAllocator.init(&buffer);

        _ = try run(scratch.allocator(), .{ .directory = &.{}, .owner = null, .path = path, .kind = kind, .suffix = suffix, .collect = false, .spelling = null });
    }
    fn resolvePath(allocator: std.mem.Allocator, path: []const u8, kind: Kind, suffix: []const u8) Error![]const u8 {
        var arena = std.heap.ArenaAllocator.init(allocator);

        defer arena.deinit();

        var buffer: [512]u8 = undefined;
        var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());
        const result = try run(scratch.allocator(), .{ .directory = &.{}, .owner = null, .path = path, .kind = kind, .suffix = suffix, .collect = true, .spelling = null });

        return allocator.dupe(u8, result.text);
    }
    fn run(allocator: std.mem.Allocator, input: PathRequest) Error!PathResult {
        const result = path_rule.executeCanonical(allocator, input) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Overflow, error.IntegerOverflow, error.TableFull => return error.InternalOverflow,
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
};
