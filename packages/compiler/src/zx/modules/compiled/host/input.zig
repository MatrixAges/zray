const std = @import("std");
const zx = @import("zx");
const ir = @import("zx").ir;
const memory = @import("zx").memory;
const model = @import("../../compiled.zig");
const load = @import("../../compiled.zig").Loading;
const Origins = @import("../../nominal_origins.zig");
const borrow = @import("zx").columns;
const generated = zx.facade.Operation(@import("generated_frontend_modules_facade"), "CompiledLibrary", "compiled_library");
const Request = generated.ValueInput;
const Input = zx.facade.DerefOne(@FieldType(Request, "plan"));
const Graph = zx.facade.DerefOne(@FieldType(Input, "graph"));
const Destination = zx.facade.DerefOne(@FieldType(Input, "destination"));
const Selection = zx.facade.DerefOne(@typeInfo(@FieldType(Input, "selection")).optional.child);
const selection_fields = .{ .names = "name", .modules = "module" };
const Self = @This();

fn ptrOrVal(comptime T: type, value: anytype) T {
    return if (comptime @typeInfo(T) == .pointer and @typeInfo(T).pointer.size == .one) value else value.*;
}

graph: GraphView.View(Graph),
types: zx.facade.DerefOne(@FieldType(Destination, "types")),
base_origins: zx.facade.DerefOne(@FieldType(Destination, "origins")),
natives: zx.facade.DerefOne(@FieldType(Destination, "natives")),
destination: Destination,
selection: Selection,
selection_rows: memory.ReadFields(selection_fields),
input: Input,
pub fn init(self: *Self, allocator: std.mem.Allocator, graph: anytype, instance: []const u8, artifact: []const u8, destination: load.Destination, seed: bool, selected: ?[]const model.PublicReference, export_buckets: ?[]u64) std.mem.Allocator.Error!void {
    try self.graph.init(allocator, graph);

    const origins = destination.origins.items.view();

    self.types = ir.TypeTable.borrow(@TypeOf(self.types), destination.types.view());
    self.base_origins = Origins.Table.borrow(@TypeOf(self.base_origins), origins);
    self.natives = borrow.columns(@TypeOf(self.natives), destination.native_modules.view());

    self.destination = .{
        .types = ptrOrVal(@FieldType(Destination, "types"), &self.types),
        .origins = ptrOrVal(@FieldType(Destination, "origins"), &self.base_origins),
        .origin_names = origins.names,
        .natives = ptrOrVal(@FieldType(Destination, "natives"), &self.natives),
        .function_count = destination.functions.count(),
    };

    if (selected) |values| {
        self.selection_rows = memory.borrowReadFields(selection_fields, values);
        self.selection = self.selection_rows.bind(Selection);
    }

    self.input = .{
        .graph = ptrOrVal(@FieldType(Input, "graph"), &self.graph.input),
        .index_capacity = if (export_buckets) |buckets| buckets.len else 0,
        .instance = instance,
        .artifact = artifact,
        .seed = seed,
        .destination = ptrOrVal(@FieldType(Input, "destination"), &self.destination),
        .selection = if (selected != null) ptrOrVal(@typeInfo(@FieldType(Input, "selection")).optional.child, &self.selection) else null,
    };
}

pub const GraphView = struct {
    const initializer_fields = .{ .identities = "identity", .versions = "schema_version", .functions = "function" };

    pub fn View(comptime GraphShape: type) type {
        return struct {
            program: @import("../../../ir/canonical/validation/input.zig").Storage(zx.facade.DerefOne(@FieldType(GraphShape, "program"))),
            origins: zx.facade.DerefOne(@FieldType(GraphShape, "origins")),
            exports: ExportView(zx.facade.DerefOne(@FieldType(GraphShape, "exports"))),
            initializer_rows: memory.ReadFields(initializer_fields),
            initializers: zx.facade.DerefOne(@FieldType(GraphShape, "initializers")),
            input: GraphShape,
            pub fn init(self: *@This(), allocator: std.mem.Allocator, graph: anytype) std.mem.Allocator.Error!void {
                try self.program.init(allocator, &graph.program, .{});

                self.origins = Origins.Table.borrow(@TypeOf(self.origins), graph.nominal_types);

                self.exports.init(graph.exports);

                self.initializer_rows = memory.borrowReadFields(initializer_fields, graph.store_initializers);
                self.initializers = self.initializer_rows.bind(@TypeOf(self.initializers));

                self.input = .{
                    .program = ptrOrVal(@FieldType(GraphShape, "program"), &self.program.input),
                    .origins = ptrOrVal(@FieldType(GraphShape, "origins"), &self.origins),
                    .origin_names = graph.nominal_types.names,
                    .exports = ptrOrVal(@FieldType(GraphShape, "exports"), &self.exports.input),
                    .initializers = ptrOrVal(@FieldType(GraphShape, "initializers"), &self.initializers),
                };
            }
        };
    }

    const member_fields = @import("../../function_import.zig").member_fields;
    const header_fields = .{ .names = "name", .paths = "path", .functions = "function" };
    const type_fields = .{ .type_names = "name", .type_ids = "type_id" };
    const constant_fields = .{ .names = "name", .types = "type_id", .values = "value" };

    fn ExportView(comptime Target: type) type {
        const Constants = zx.facade.DerefOne(@FieldType(Target, "constants"));

        return struct {
            header: memory.ReadFields(header_fields),
            types: memory.ListFields(type_fields),
            members: zx.facade.DerefOne(@FieldType(Target, "members")),
            member_lists: memory.ListFields(member_fields),
            constant_lists: memory.ListFields(constant_fields),
            constants: Constants,
            input: Target,
            pub fn init(self: *@This(), exports: []const model.Export) void {
                self.header = memory.borrowReadFields(header_fields, exports);
                self.types = memory.borrowListFields(&.{"types"}, type_fields, exports);
                self.member_lists = memory.borrowListFields(&.{"members"}, member_fields, exports);
                self.members = self.member_lists.bind(@TypeOf(self.members));
                self.constant_lists = memory.borrowListFields(&.{"constants"}, constant_fields, exports);

                self.constants = .{
                    .names = zx.columns.pointer(@FieldType(Constants, "names"), self.constant_lists.column("names")),
                    .types = zx.columns.pointer(@FieldType(Constants, "types"), self.constant_lists.column("types")),
                    .values = zx.columns.pointer(@FieldType(Constants, "values"), self.constant_lists.column("values")),
                };

                self.header.fill(&self.input);
                self.types.fill(&self.input);

                self.input.members = ptrOrVal(@FieldType(Target, "members"), &self.members);
                self.input.constants = ptrOrVal(@FieldType(Target, "constants"), &self.constants);
            }
        };
    }
};

pub const Validation = struct {
    const View = @import("input.zig").GraphView.View;
    pub const Error = std.mem.Allocator.Error || error{InvalidLibrary};
    pub const LinkError = Error || error{ InvalidIr, ConflictingStore };

    pub fn validate(allocator: std.mem.Allocator, library: model.Graph) Error!void {
        return validateIndexed(allocator, library, null);
    }
    pub fn validateIndexed(allocator: std.mem.Allocator, library: model.Graph, names: ?*model.ExportIndex) Error!void {
        var scratch = std.heap.ArenaAllocator.init(allocator);

        defer scratch.deinit();

        const temporary = scratch.allocator();
        const rule = zx.facade.Operation(@import("generated_frontend_modules_facade"), "CompiledValidation", "compiled_validation");
        const ValidationInput = rule.ValueInput;
        var graph: View(zx.facade.DerefOne(@FieldType(ValidationInput, "graph"))) = undefined;

        try graph.init(temporary, &library);

        const buckets: []u64 = if (names) |value| value.storage else &.{};
        const input: ValidationInput = .{ .graph = ptrOrVal(@FieldType(ValidationInput, "graph"), &graph.input), .index_capacity = buckets.len };

        const accepted = rule.executeCanonical(temporary, input) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
            else => return error.InvalidLibrary,
        };

        if (!accepted.valid) return error.InvalidLibrary;
        if (buckets.len != 0) @memcpy(buckets, accepted.export_index);
    }
    pub fn validateLinked(allocator: std.mem.Allocator, library: model.Graph) LinkError!void {
        var scratch = std.heap.ArenaAllocator.init(allocator);

        defer scratch.deinit();

        const temporary = scratch.allocator();
        const rule = zx.facade.Operation(@import("generated_frontend_modules_facade"), "CompiledLinkedValidation", "compiled_linked_validation");
        const ValidationInput = rule.ValueInput;
        var graph: View(zx.facade.DerefOne(@FieldType(ValidationInput, "graph"))) = undefined;

        try graph.init(temporary, &library);

        const status = rule.executeCanonical(temporary, .{ .graph = ptrOrVal(@FieldType(ValidationInput, "graph"), &graph.input), .stage = .Ir }) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
            else => return error.InvalidIr,
        };

        return switch (status) {
            .Valid => {},
            inline else => |failure| @field(LinkError, @tagName(failure)),
        };
    }

    pub fn validateHeader(program: *const ir.Program, public_count: usize) error{InvalidLibrary}!void {
        const rule = zx.facade.Operation(@import("generated_frontend_modules_facade"), "CompiledHeader", "compiled_header");

        const input: rule.ValueInput = .{
            .type_only = program.type_only,
            .export_count = program.exports.len,
            .constant_exports = program.constant_exports.len != 0,
            .store_count = program.stores.count(),
            .public_count = public_count,
        };

        var buffer: [2048]u8 = undefined;
        var scratch = std.heap.FixedBufferAllocator.init(&buffer);

        if (!(rule.executeCanonical(scratch.allocator(), input) catch unreachable)) return error.InvalidLibrary;
    }
};

pub fn digest(allocator: std.mem.Allocator, libraries: []const model.Library) std.mem.Allocator.Error![32]u8 {
    const rule = zx.facade.Operation(@import("generated_frontend_modules_facade"), "SemanticCompiledContext", "semantic_compiled_context");
    const Fingerprint = rule.ValueInput;
    const Rows = @typeInfo(@FieldType(Fingerprint, "libraries")).optional.child;
    const RowElem = std.meta.Elem(Rows);
    const Library = zx.facade.DerefOne(RowElem);
    const GraphStorage = GraphView.View(zx.facade.DerefOne(@FieldType(Library, "graph")));
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const scratch = arena.allocator();
    const graphs = try scratch.alloc(GraphStorage, libraries.len);
    const views = try scratch.alloc(Library, libraries.len);
    const rows = try scratch.alloc(RowElem, libraries.len);

    for (libraries, graphs, views, rows) |*library, *graph, *view, *row| {
        try graph.init(scratch, library);

        view.* = .{ .instance = library.instance, .artifact = library.artifact, .file = library.program.file_name, .stores = zx.columns.pointer(@FieldType(Library, "stores"), &library.program.stores), .graph = ptrOrVal(@FieldType(Library, "graph"), &graph.input) };
        row.* = ptrOrVal(RowElem, view);
    }

    const result = rule.executeCanonical(scratch, .{ .libraries = rows, .base = null, .libraries_digest = null }) catch |err| return if (err == error.OutOfMemory or err == error.Overflow or err == error.IntegerOverflow) error.OutOfMemory else unreachable;

    return result[0..32].*;
}
