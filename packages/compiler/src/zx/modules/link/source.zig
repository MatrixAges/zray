const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const program_link = @import("program.zig");
const Origins = @import("../nominal_origins.zig");
const Nodes = @import("../artifact/nodes.zig");
const Initializer = @import("../compiled.zig").StoreInitializer;
const table = @import("function_table.zig");
const checks = @import("../../ir/validate.zig");

pub const Input = struct {
    program: ir.Program,
    /// Newly analyzed functions with absolute IDs following the borrowed base.
    function_suffix: ?ir.FunctionTable = null,
    nominal_types: Origins.Table,
    store_initializers: []const Initializer = &.{},
    members: []const @import("../function_import.zig") = &.{},
    /// The declaration rows and their text already live in the result or retained signature arena.
    owned_declarations: bool = false,
    type_suffix: ?ir.TypeTable = null,
};

pub const Surface = struct {
    input_type: ir.TypeId,
    output_type: ir.TypeId,
    exports: []const ir.Export,
    constant_exports: []const ir.Constant = &.{},
    store_initializers: []const Initializer,
    members: []const @import("../function_import.zig") = &.{},
};

pub const Output = struct {
    surface: *Surface,
    function: *?u32,
};

pub const Loaded = struct {
    surface: Surface,
    function: ?u32,
    pub fn destination(self: *Loaded) Output {
        return .{ .surface = &self.surface, .function = &self.function };
    }
};

pub const Body = struct {
    input: *const Input,
    destination: program_link.Destination,
    output: Output,
    prefix: usize,
    verified: usize,
    shared_initializers: []const Initializer,
    pub fn link(self: *const Body, replace_prefix: bool, type_prefix: ?usize, values: []const Initializer) std.mem.Allocator.Error!?usize {
        appendBody(self, replace_prefix, type_prefix, values) catch |err| {
            if (err == error.OutOfMemory) return error.OutOfMemory;

            return null;
        };

        return self.destination.functions.count();
    }
};

fn appendBody(body: *const Body, replace_prefix: bool, type_prefix: ?usize, values: []const Initializer) program_link.Error!void {
    const input = body.input;
    const destination = body.destination;
    const program = &input.program;
    const shared = destination.functions.view();
    const base = shared.prefix(body.prefix);
    const functions = if (replace_prefix) base else program.functions;
    var scratch = std.heap.ArenaAllocator.init(destination.temporary);

    defer scratch.deinit();

    const extension = try table.extend(scratch.allocator(), functions, base, if (input.function_suffix) |*suffix| suffix else null, .{
        .functions = destination.functions,
        .natives = destination.native_modules,
        .source_natives = program.native_modules,
        .type_count = destination.types.items.count(),
        .base_types = type_prefix,
    });

    const tail = extension.tail;
    const temporary = scratch.allocator();

    if (comptime checks.internal) {
        var checked = program.*;

        checked.functions = if (input.function_suffix != null) try table.join(temporary, base, tail) else functions;

        if (try checks.validateExtending(temporary, checked, shared.prefix(body.verified)) != null) return error.InvalidIr;
    }

    var workspace = destination;

    workspace.temporary = temporary;

    var nodes = try program_link.appendAnalyzed(program, input.nominal_types, &workspace, &.{
        .types = extension.types,
        .base = base.count(),
        .total = @intCast(extension.total),
        .tail = &tail,
        .type_suffix = input.type_suffix,
    });

    try publishSurface(body, &nodes, &tail, extension.types, values);
}

fn ptrOrVal(comptime T: type, value: anytype) T {
    return if (comptime @typeInfo(T) == .pointer and @typeInfo(T).pointer.size == .one) value else value.*;
}

fn publishSurface(body: *const Body, nodes: *Nodes, tail: *const ir.FunctionTable, type_prefix: usize, values: []const Initializer) program_link.Error!void {
    const rule = zx.facade.OperationWith(@import("generated_execution_frontend_facade"), "SourceSurface", "source_surface", .{ .wrap_out = true });
    const InputShape = rule.ValueInput;
    const Declarations = zx.facade.DerefOne(@FieldType(InputShape, "declarations"));
    const InitializerInput = zx.facade.DerefOne(@FieldType(InputShape, "initializers"));
    const Entry = zx.facade.DerefOne(@FieldType(InputShape, "entry"));
    const Members = zx.facade.DerefOne(@FieldType(InputShape, "members"));
    const Ports = zx.facade.DerefOne(@FieldType(InputShape, "ports"));
    const Declared = zx.facade.DerefOne(@FieldType(Ports, "declared"));
    const program = &body.input.program;
    const storage = body.destination.functions;
    const allocator = nodes.allocator;
    const Surfaces = @import("../artifact/surface.zig");
    const MemberSource = zx.facade.DerefOne(@FieldType(Members, "source"));
    var surface: Surfaces.Publication(zx.facade.DerefOne(@FieldType(Declarations, "rows"))) = undefined;
    var entry_view: Surfaces.RetainedEntry(Entry) = undefined;
    const Registry = @import("../compiled.zig").InitializerRegistry;
    const incoming_initializers = Registry.readRows(values);
    const existing_initializers = Registry.readRows(body.shared_initializers);
    const declarations = surface.declarations(Declarations, program.exports, program.constant_exports, nodes.types, if (body.input.owned_declarations) type_prefix else 0);
    const functions = Nodes.idMapping(zx.facade.DerefOne(@FieldType(InitializerInput, "functions")), nodes.functions);
    const entry = entry_view.bind(program, tail, body.prefix, storage.count(), ptrOrVal(@FieldType(Entry, "functions"), &functions));
    const range_prefix = if (nodes.functions == .range) nodes.functions.range.prefix else null;
    const Columns = zx.facade.DerefOne(@FieldType(InitializerInput, "source"));
    const incoming_view = incoming_initializers.bind(Columns);
    const existing_view = existing_initializers.bind(Columns);

    const initializers_input: InitializerInput = .{
        .source = ptrOrVal(@FieldType(InitializerInput, "source"), &incoming_view),
        .previous = ptrOrVal(@FieldType(InitializerInput, "previous"), &existing_view),
        .functions = ptrOrVal(@FieldType(InitializerInput, "functions"), &functions),
        .end = values.len,
        .retained = body.shared_initializers.len,
        .same_storage = values.ptr == body.shared_initializers.ptr,
        .function_prefix = range_prefix,
    };

    const bindings = zx.memory.borrowReadFields(.{ .names = "name", .intrinsics = "intrinsic", .ids = "id", .inputs = "input_type", .outputs = "output_type" }, body.input.members);
    const member_source = bindings.bind(MemberSource);

    const members_view: Members = .{
        .anonymous = .Entry,
        .selection = null,
        .source = ptrOrVal(@FieldType(Members, "source"), &member_source),
        .type_ids = if (body.input.members.len != 0) @ptrCast(nodes.types.mapped) else &.{},
        .functions = ptrOrVal(@FieldType(Members, "functions"), &functions),
    };

    const declared_ports: Declared = .{ .input_type = @backingInt(program.input_type), .output_type = @backingInt(program.output_type) };

    const ports_view: Ports = .{
        .declared = ptrOrVal(@FieldType(Ports, "declared"), &declared_ports),
        .inputs = storage.input_types.items,
        .outputs = storage.output_types.items,
        .types = ptrOrVal(@FieldType(Ports, "types"), &surface.mapping),
    };

    const input: InputShape = .{
        .entry = ptrOrVal(@FieldType(InputShape, "entry"), &entry),
        .declarations = ptrOrVal(@FieldType(InputShape, "declarations"), &declarations),
        .initializers = ptrOrVal(@FieldType(InputShape, "initializers"), &initializers_input),
        .members = ptrOrVal(@FieldType(InputShape, "members"), &members_view),
        .ports = ptrOrVal(@FieldType(InputShape, "ports"), &ports_view),
    };

    const published = (rule.executeCanonical(allocator, input) catch |err| return @import("../artifact.zig").publicationError(err)) orelse return error.InvalidModule;

    if (published.append) try nodes.appendProgram(storage, program, body.destination.temporary);

    const exported = try @import("../function_import.zig").takePublished(allocator, published.rows);

    errdefer allocator.free(exported);

    body.output.surface.* = .{
        .exports = if (published.declarations.types) |rows| try Surfaces.Owned.takeTypes(allocator, rows) else program.exports,
        .constant_exports = if (published.declarations.constants) |rows| try Surfaces.Owned.takeConstants(allocator, rows) else program.constant_exports,
        .input_type = @fromBackingInt(published.input_type),
        .output_type = @fromBackingInt(published.output_type),
        .store_initializers = try acceptInitializers(allocator, body.shared_initializers, published.initializers),
        .members = exported,
    };

    body.output.function.* = published.entry;
}

fn acceptInitializers(allocator: std.mem.Allocator, shared: []const Initializer, publication: anytype) std.mem.Allocator.Error![]const Initializer {
    const prefix = shared[0..@intCast(publication.prefix)];

    if (publication.rows.len == 0) return prefix;

    const result = try allocator.alloc(Initializer, prefix.len + publication.rows.len);

    @memcpy(result[0..prefix.len], prefix);

    for (result[prefix.len..], publication.rows) |*slot, row| slot.* = .{ .identity = row.identity, .schema_version = row.schema_version, .function = @fromBackingInt(row.function) };

    return result;
}

pub const Initializers = struct {
    const Types = @import("types.zig");
    const Registry = @import("../compiled.zig").InitializerRegistry;
    const SourceInitializer = @import("../project.zig").SourceStoreInitializer;
    const publication = @import("source/workflow/host.zig");
    const projection = @import("../../ir/compare/function.zig").Projection;
    const merge = @import("../../analysis/semantic/merging/commit.zig");
    const plan = zx.facade.Operation(@import("generated_frontend_modules_facade"), "SourceInitializerPrepare", "source_initializer_prepare");
    const Request = plan.ValueInput;
    const Comparison = zx.facade.DerefOne(@FieldType(Request, "comparison"));
    const Program = zx.facade.DerefOne(@FieldType(Request, "program"));
    const Validation = @import("../../ir/canonical/validation/input.zig").Storage(Program);
    const TypeRegistration = zx.facade.DerefOne(@FieldType(Request, "types"));
    const Lookup = zx.facade.DerefOne(@FieldType(Request, "registry"));
    const Error = Types.Error || @import("../artifact.zig").Error || error{ InvalidInitializer, ConflictingInitializer };

    pub fn publish(types: *Types, scratch: std.mem.Allocator, functions: *ir.FunctionStorage, registry: *Registry, initial: SourceInitializer.Borrowed, origins: Origins.Table) Error!void {
        var arena = std.heap.ArenaAllocator.init(scratch);

        defer arena.deinit();

        const temporary = arena.allocator();
        var view: merge.Registration = undefined;
        const program = initial.program;
        var validation: Validation = undefined;

        try validation.init(temporary, program, .{});

        const request: merge.Request = .{
            .allocator = types.allocator,
            .mapping_allocator = temporary,
            .temporary = temporary,
            .source = program.types,
            .origins = origins,
            .items = &types.items,
            .base_index = &types.base_index,
            .nominal = &types.origins.items,
            .first = 0,
            .checked = true,
            .complete = true,
        };

        try view.init(&request);

        const rows = Registry.readRows(registry.rows.items);
        const keys = rows.bind(zx.facade.DerefOne(@FieldType(Lookup, "source")));
        const Headers = zx.facade.DerefOne(@FieldType(Comparison, "headers"));
        const ExternalHeaders = zx.facade.DerefOne(@FieldType(Headers, "external"));
        const linked = functions.view();
        var headers: Headers = undefined;
        var external: ExternalHeaders = undefined;

        ir.FunctionTable.bind(Headers, &headers, &external, &linked);

        const BodyFields = zx.facade.DerefOne(@FieldType(Comparison, "body"));
        const empty_control: ir.ControlTable = .{};

        const body_view: BodyFields = .{
            .groups = projection.groups(@FieldType(BodyFields, "groups"), .initializer),
            .table = std.mem.asBytes(&linked),
            .mapping = &.{},
            .pointer_size = @sizeOf(*const ir.SymbolTable),
            .right = &.{ std.mem.asBytes(&ir.FunctionStorage.empty_stores), std.mem.asBytes(&program.symbols), std.mem.asBytes(&program.expressions), std.mem.asBytes(if (program.body.root == null) &empty_control else program.body.control), std.mem.asBytes(&ir.FunctionStorage.empty_contracts) },
        };

        const comp_view: Comparison = .{
            .headers = ptrOrVal(@FieldType(Comparison, "headers"), &headers),
            .identity = initial.identity,
            .row = 0,
            .ownership = @fromBackingInt(@backingInt(program.output_ownership)),
            .input_type = @backingInt(program.input_type),
            .output_type = @backingInt(program.output_type),
            .root = if (program.body.root) |root| @backingInt(root) else null,
            .body = ptrOrVal(@FieldType(Comparison, "body"), &body_view),
        };

        const types_view = view.bind(TypeRegistration);

        const reg_view: Lookup = .{
            .source = ptrOrVal(@FieldType(Lookup, "source"), &keys),
            .buckets = registry.buckets,
            .identity = initial.identity,
            .version = initial.schema_version,
            .functions = functions.count(),
        };

        const input: Request = .{
            .comparison = ptrOrVal(@FieldType(Request, "comparison"), &comp_view),
            .program = ptrOrVal(@FieldType(Request, "program"), &validation.input),
            .types = ptrOrVal(@FieldType(Request, "types"), &types_view),
            .registry = ptrOrVal(@FieldType(Request, "registry"), &reg_view),
        };

        const result = plan.executeCanonical(temporary, input) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
            else => return error.InvalidModule,
        };

        switch (result.status) {
            .Append, .Compare => {},
            .Conflict => return error.ConflictingInitializer,
            .Validated, .InvalidInitializer => return error.InvalidInitializer,
            .MissingOrigin => return error.MissingNominalOrigin,
            .ConflictingType => return error.ConflictingNominalType,
            .Exhausted => return error.OutOfMemory,
            .Invalid => return error.InvalidModule,
        }

        var pending = try view.output.stage(result.publication.?);

        errdefer pending.release();

        if (result.status == .Append) {
            const nodes: Nodes = .{ .allocator = types.allocator, .types = .{ .mapped = @ptrCast(result.mapping.?) }, .functions = .{ .indexed = &.{} }, .native_modules = .{ .indexed = &.{} } };

            try publication.append(&nodes, functions, program, &.{ .identity = initial.identity, .version = initial.schema_version, .function = result.function }, registry);
        }

        pending.publish();
    }
};
