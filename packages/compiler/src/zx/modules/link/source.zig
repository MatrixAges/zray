const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const program_link = @import("program.zig");
const Origins = @import("../nominal_origins.zig");
const Nodes = @import("../artifact/nodes.zig");
const Initializer = @import("../compiled.zig").StoreInitializer;
const function_body = @import("../function_body.zig");
const generated = @import("parser_options").generated_parser;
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

    try finish(body, &nodes, &tail, extension.types, values);
}

fn finish(body: *const Body, nodes: *Nodes, tail: *const ir.FunctionTable, type_prefix: usize, values: []const Initializer) program_link.Error!void {
    const input = body.input;
    const output = body.output;
    const program = &input.program;
    const functions = body.destination.functions;

    if (comptime generated) {
        try publishSurface(body, nodes, tail, type_prefix, values);
    } else {
        if (values.len != 0) return error.InvalidModule;

        const own = function_body.ownTail(program.*, tail.*, body.prefix);
        const entry = try publishSeedEntry(program, functions, nodes, own);
        const result = output.surface;

        result.exports, result.constant_exports = try publishSeedDeclarations(nodes, program);
        result.store_initializers = &.{};
        const surface = try SeedMembers.link(nodes, input.members, entry);
        result.members = surface.members;
        output.function.* = if (surface.entry) |id| @backingInt(id) else null;

        if (surface.entry) |id| {
            const row = @backingInt(id);

            result.input_type = @fromBackingInt(functions.input_types.items[row]);
            result.output_type = @fromBackingInt(functions.output_types.items[row]);
        } else {
            result.input_type = try nodes.types.include(program.input_type);
            result.output_type = try nodes.types.include(program.output_type);
        }
    }
}

fn publishSurface(body: *const Body, nodes: *Nodes, tail: *const ir.FunctionTable, type_prefix: usize, values: []const Initializer) program_link.Error!void {
    const rule = @import("generated_source_surface");
    const InputShape = std.meta.Child(rule.Input);
    const Declarations = std.meta.Child(@FieldType(InputShape, "declarations"));
    const InitializerInput = std.meta.Child(@FieldType(InputShape, "initializers"));
    const program = &body.input.program;
    const storage = body.destination.functions;
    const allocator = nodes.allocator;
    const Surfaces = @import("../artifact/surface.zig");
    const MemberSource = std.meta.Child(@FieldType(std.meta.Child(@FieldType(InputShape, "members")), "source"));
    var surface: Surfaces.Publication(std.meta.Child(@FieldType(Declarations, "rows"))) = undefined;
    var entry_view: Surfaces.RetainedEntry(std.meta.Child(@FieldType(InputShape, "entry"))) = undefined;
    const Registry = @import("../compiled.zig").InitializerRegistry;
    const incoming_initializers = Registry.readRows(values);
    const existing_initializers = Registry.readRows(body.shared_initializers);
    const declarations = surface.declarations(Declarations, program.exports, program.constant_exports, nodes.types, if (body.input.owned_declarations) type_prefix else 0);
    const functions = Nodes.idMapping(std.meta.Child(@FieldType(InitializerInput, "functions")), nodes.functions);
    const entry = entry_view.bind(program, tail, body.prefix, storage.count(), &functions);
    const range_prefix = if (nodes.functions == .range) nodes.functions.range.prefix else null;
    const Columns = std.meta.Child(@FieldType(InitializerInput, "source"));

    const initializers_input: InitializerInput = .{
        .source = &incoming_initializers.bind(Columns),
        .previous = &existing_initializers.bind(Columns),
        .functions = &functions,
        .end = values.len,
        .retained = body.shared_initializers.len,
        .same_storage = values.ptr == body.shared_initializers.ptr,
        .function_prefix = range_prefix,
    };

    const bindings = zx.memory.borrowReadFields(.{ .names = "name", .intrinsics = "intrinsic", .ids = "id", .inputs = "input_type", .outputs = "output_type" }, body.input.members);

    const input: InputShape = .{
        .entry = &entry,
        .declarations = &declarations,
        .initializers = &initializers_input,
        .members = &.{ .anonymous = .Entry, .selection = null, .source = &bindings.bind(MemberSource), .type_ids = if (body.input.members.len != 0) @ptrCast(nodes.types.mapped) else &.{}, .functions = &functions },
        .ports = &.{ .declared = &.{ .input_type = @backingInt(program.input_type), .output_type = @backingInt(program.output_type) }, .inputs = storage.input_types.items, .outputs = storage.output_types.items, .types = &surface.mapping },
    };

    const published = (rule.executeIn(allocator, &input) catch |err| return @import("../artifact.zig").publicationError(err)) orelse return error.InvalidModule;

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

fn publishSeedEntry(program: *const ir.Program, storage: *ir.FunctionStorage, nodes: *Nodes, own: ?ir.FunctionId) program_link.Error!?ir.FunctionId {
    if (own) |id| return try nodes.functionId(id);
    if (program.type_only) return null;

    const id: ir.FunctionId = @fromBackingInt(@intCast(storage.count()));

    try storage.append(nodes.allocator, try nodes.function(function_body.value(program.*)));

    return id;
}

fn publishSeedDeclarations(nodes: *Nodes, program: *const ir.Program) program_link.Error!struct { []const ir.Export, []const ir.Constant } {
    const allocator = nodes.allocator;
    const aliases = try allocator.alloc(ir.Export, program.exports.len);

    for (program.exports, aliases) |source, *exported| {
        exported.* = .{ .name = try allocator.dupe(u8, source.name), .type_id = try nodes.types.include(source.type_id) };
    }

    return .{ aliases, try nodes.constants(program.constant_exports) };
}

const SeedMembers = struct {
    const Binding = @import("../function_import.zig");
    const Error = @import("program.zig").Error;
    const Result = struct { members: []const Binding, entry: ?ir.FunctionId };
    const Member = struct { binding: Binding, entry: bool };

    pub fn link(nodes: *Nodes, source: []const Binding, entry: ?ir.FunctionId) Error!Result {
        if (source.len == 0) return .{ .members = &.{}, .entry = entry };

        var members: std.ArrayList(Binding) = .empty;
        var function = entry;

        for (source) |item| {
            const member = try seed(nodes, item);

            if (member.entry) {
                if (function != null) return error.InvalidModule;

                function = member.binding.id;
            } else try members.append(nodes.allocator, member.binding);
        }

        return .{ .members = members.items, .entry = function };
    }
    fn seed(nodes: *Nodes, item: Binding) Error!Member {
        var member = item;

        member.id = if (item.id) |id| try nodes.functionId(id) else null;
        member.input_type = if (item.input_type) |id| try nodes.types.include(id) else null;
        member.output_type = if (item.output_type) |id| try nodes.types.include(id) else null;
        member.name = try nodes.allocator.dupe(u8, item.name);
        member.namespace = null;

        return .{ .binding = member, .entry = member.name.len == 0 and member.intrinsic == null };
    }
};

pub const Initializers = struct {
    const Types = @import("types.zig");
    const Registry = @import("../compiled.zig").InitializerRegistry;
    const SourceInitializer = @import("../project.zig").SourceStoreInitializer;
    const publication = @import("source/workflow/host.zig");
    const projection = @import("../../ir/compare/function.zig").Projection;
    const merge = @import("../../analysis/semantic/merging/commit.zig");
    const plan = @import("generated_source_initializer_prepare");
    const Comparison = std.meta.Child(@FieldType(std.meta.Child(plan.Input), "comparison"));
    const Request = std.meta.Child(plan.Input);
    const Program = std.meta.Child(@FieldType(Request, "program"));
    const Validation = @import("../../ir/canonical/validation/input.zig").Storage(Program);
    const TypeRegistration = std.meta.Child(@FieldType(Request, "types"));
    const Lookup = std.meta.Child(@FieldType(Request, "registry"));
    const Error = Types.Error || @import("../artifact.zig").Error || error{ InvalidInitializer, ConflictingInitializer };

    const Progress = struct {
        validated: bool = false,
        pub fn commit(self: *Progress, pending: plan.zx_pending) error{}!void {
            if (pending.store_0) |state| self.validated = state.validated;
        }
    };
    pub fn publish(types: *Types, scratch: std.mem.Allocator, functions: *ir.FunctionStorage, registry: *Registry, initial: SourceInitializer.Borrowed, origins: Origins.Table) Error!void {
        var arena = std.heap.ArenaAllocator.init(scratch);

        defer arena.deinit();

        const temporary = arena.allocator();
        var view: merge.Registration = undefined;
        const program = initial.program;
        var validation: Validation = undefined;

        validation.init(program, .{});

        const request: merge.Request = .{
            .allocator = types.allocator,
            .mapping_allocator = temporary,
            .temporary = temporary,
            .source = program.types,
            .origins = origins,
            .items = &types.items,
            .nominal = &types.origins.items,
            .first = 0,
            .checked = true,
            .complete = true,
        };

        view.init(&request);

        const rows = Registry.readRows(registry.rows.items);
        const keys = rows.bind(std.meta.Child(@FieldType(Lookup, "source")));
        const linked = functions.view();
        const headers = zx.columns.borrow(std.meta.Child(@FieldType(Comparison, "headers")), &linked);
        const fields = std.meta.Child(@FieldType(Comparison, "body"));
        const empty_control: ir.ControlTable = .{};
        var progress: Progress = .{};

        const input: Request = .{
            .eligibility = &.{
                .type_only = program.type_only,
                .function_count = program.functions.count(),
                .native_count = program.native_modules.count(),
                .forbid_native = true,
                .store_count = program.stores.count(),
                .contract_count = program.contracts.count(),
            },
            .comparison = &.{
                .headers = &headers,
                .identity = initial.identity,
                .row = 0,
                .ownership = @fromBackingInt(@backingInt(program.output_ownership)),
                .input_type = @backingInt(program.input_type),
                .output_type = @backingInt(program.output_type),
                .root = if (program.body.root) |root| @backingInt(root) else null,
                .body = &.{
                    .groups = projection.groups(@FieldType(fields, "groups"), .initializer),
                    .table = std.mem.asBytes(&linked),
                    .mapping = &.{},
                    .pointer_size = @sizeOf(*const ir.SymbolTable),
                    .right = &.{ std.mem.asBytes(&ir.FunctionStorage.empty_stores), std.mem.asBytes(&program.symbols), std.mem.asBytes(&program.expressions), std.mem.asBytes(if (program.body.root == null) &empty_control else program.body.control), std.mem.asBytes(&ir.FunctionStorage.empty_contracts) },
                },
            },
            .program = &validation.input,
            .types = &view.bind(TypeRegistration),
            .registry = &.{
                .source = &keys,
                .buckets = registry.buckets,
                .identity = initial.identity,
                .version = initial.schema_version,
                .functions = functions.count(),
            },
        };

        const result = plan.executeIn(temporary, &input, &progress) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Overflow, error.IntegerOverflow => return if (!progress.validated) error.OutOfMemory else error.InvalidModule,
            else => return if (!progress.validated) error.InvalidInitializer else error.InvalidModule,
        };

        switch (result.status) {
            .Append, .Compare => {},
            .Conflict => return error.ConflictingInitializer,
            .InvalidInitializer => return error.InvalidInitializer,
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
