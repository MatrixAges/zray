const std = @import("std");
const zx = @import("zx");
const Artifact = @import("../../artifact.zig");
const Entry = @import("../entries.zig").Entry;
const project_api = @import("../../project.zig");
const Project = project_api.Project;
const LoadFrame = project_api.LoadFrame;
const surface_view = @import("../../artifact/surface.zig");
const validation = @import("../../../ir/validate.zig");
const generated = zx.facade.OperationWith(@import("generated_frontend_modules_facade"), "SemanticRestore", "semantic_restore", .{ .wrap_out = true });
const scalar_rows = @import("../../../analysis/semantic/merging/commit.zig").scalar_rows;
const Input = generated.ValueInput;
const Cached = @FieldType(Input, "cached");
const Destination = @FieldType(Input, "destination");
const Target = @FieldType(Input, "target");

pub const Result = struct { program: zx.ir.Program, recursive: ?zx.ir.FunctionId };

pub fn run(entry: *const Entry, project: *Project, load: *const LoadFrame) zx.HostError!?Result {
    if (!std.meta.eql(entry.result.value.compiled_context_digest, project.cacheContextDigest(entry.context_digest))) return null;

    var arena = std.heap.ArenaAllocator.init(project.scratch());

    defer arena.deinit();

    var buffer: [2048]u8 = undefined;
    var temporary = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());
    var scratch = std.heap.ArenaAllocator.init(temporary.allocator());

    defer scratch.deinit();

    const module = &entry.result.value;
    var previous: ModuleView = undefined;
    var current: ModuleView = undefined;

    previous.bind(.{ .types = module.types, .origins = module.nominal_types, .natives = module.native_modules, .aliases = module.type_imports, .constants = module.constant_imports, .imports = module.function_imports, .members = module.members, .dependencies = module.dependencies });
    current.bind(.{ .types = project.types.view(), .origins = project.nominal_origins.items.view(), .natives = project.native_modules.view(), .aliases = load.aliases.items, .constants = load.constant_imports.items, .imports = load.imports.items, .members = load.export_functions.items, .dependencies = load.dependencies.items });

    const Signatures = @FieldType(ModuleView.Shape, "signatures");
    const SignaturesExternal = @FieldType(Signatures, "external");
    var prev_signatures: Signatures = undefined;
    var prev_external: SignaturesExternal = undefined;

    zx.ir.SignatureTable.bind(Signatures, &prev_signatures, &prev_external, &module.functions);

    var curr_signatures: Signatures = undefined;
    var curr_external: SignaturesExternal = undefined;

    zx.ir.SignatureTable.bind(Signatures, &curr_signatures, &curr_external, &project.functions);

    const exported = ModuleView.ConstantRows.borrow(module.constant_exports);

    previous.input.signatures = prev_signatures;
    current.input.signatures = curr_signatures;
    const payloads = project.restored_payloads.?;
    const payload = payloads.allocator();
    const payload_position = payloads.checkpoint();
    const function_count = project.functions.count();
    var committed = false;

    defer if (!committed) {
        project.functions.retainPrefix(function_count);
        payloads.rewind(payload_position);
    };

    var publication: PublicationView = undefined;

    publication.bind(module, project, load, payload);

    const exported_view = exported.view(ModuleView.Constants);

    const cached_view: Cached = .{
        .module = previous.input,
        .origin_names = module.nominal_types.names,
        .exports = exported_view,
        .decoded = entry.decoded,
    };

    const dest_view: Destination = .{
        .module = current.input,
        .verified_native = project.verified.native,
    };

    const scalars_view = zx.ir.TypeTable.borrow(@FieldType(Target, "scalars"), scalar_rows);

    const target_view: Target = .{
        .scalars = scalars_view,
        .maximum_count = std.math.maxInt(u32),
        .max_offset = std.math.maxInt(usize),
    };

    const published = generated.executeCanonical(payload, .{
        .cached = cached_view,
        .destination = dest_view,
        .target = target_view,
        .publication = publication.input,
    }) catch |err| return if (Artifact.publicationError(err) == error.OutOfMemory) error.OutOfMemory else null;

    const plan = published orelse return null;

    if (plan.function_body) |body| {
        try project.functions.reserve(project.allocator, project.functions.count() + 1);
        try project.functions.publishBody(payload, body);
    }

    var types_pending = try publication.types.stage(plan.publication);

    defer if (!committed) types_pending.release();

    const declarations = try surface_view.Owned.materialize(payload, plan.surface);

    const result: Result = .{
        .program = try Artifact.LinkedProgram.fromPublication(payload, publication.input.path, plan, .{ .types = types_pending.types.view(), .functions = project.functions.view(), .native_modules = project.native_modules.view() }, declarations.types, declarations.constants),
        .recursive = if (plan.recursive) |id| @fromBackingInt(id) else null,
    };

    const checked = try validation.verifyIn(scratch.allocator(), &result.program, project.verified, null) orelse return null;

    types_pending.publish();

    project.verified = checked.verified;
    committed = true;

    return result;
}

const PublicationView = struct {
    const destination = @import("../../artifact.zig").FunctionPublication.Descriptors;
    const TypeTail = @import("../../../analysis/semantic/merging/publication/view.zig");
    const PublicationInput = @FieldType(Input, "publication");
    const Body = @typeInfo(@FieldType(PublicationInput, "body")).optional.child;
    const Stores = @FieldType(PublicationInput, "stores");
    const Table = @typeInfo(@FieldType(PublicationInput, "scalars")).optional.child;
    const Empty = @FieldType(PublicationInput, "empty");
    offsets: TypeTail.Offsets,
    types: TypeTail,
    scalars: Table,
    body: Body,
    stores: Stores,
    surface: surface_view.Publication(@FieldType(PublicationInput, "surface")),
    empty: Empty,
    input: PublicationInput,
    fn bind(self: *@This(), module: *const Artifact.Module, target: *Project, load: *const LoadFrame, payload: std.mem.Allocator) void {
        const source = if (module.function) |*value| value else null;

        self.surface.init(module.exports, module.constant_exports, .{ .mapped = &.{} });

        if (source) |value| self.body = .{
            .input_type = @backingInt(value.input_type),
            .output_type = @backingInt(value.output_type),
            .native_module = if (value.external) |external| @backingInt(external.module) else null,
            .ownership = @fromBackingInt(@intCast(@backingInt(value.output_ownership))),
            .mut_mask = value.mut_mask,
            .store_mode = @fromBackingInt(@intCast(@backingInt(value.store_mode))),
            .root = if (value.body.root) |id| @backingInt(id) else null,
            .stores = zx.columns.pointer(@FieldType(Body, "stores"), &value.stores),
            .symbols = zx.columns.pointer(@FieldType(Body, "symbols"), &value.symbols),
            .expressions = zx.columns.pointer(@FieldType(Body, "expressions"), &value.expressions),
            .contracts = zx.columns.borrow(@FieldType(Body, "contracts"), &value.contracts),
            .control = zx.columns.pointer(@FieldType(Body, "control"), value.body.control),
        };

        self.offsets = TypeTail.offsets(&target.types);

        self.types.init(.{ .allocator = target.allocator, .payload = payload, .types = &target.types, .origins = &target.nominal_origins.items, .offsets = &self.offsets });

        const empty_types = target.types.count() == 0;

        if (empty_types) self.scalars = zx.ir.TypeTable.borrow(Table, scalar_rows);

        self.stores = zx.columns.columns(Stores, module.stores);
        self.empty = destination.emptyBody(Empty);

        self.input = .{
            .body = if (source != null) self.body else null,
            .stores = self.stores,
            .types = zx.columns.pointer(@FieldType(PublicationInput, "types"), @as(*const TypeTail.Target, &self.types.target)),
            .scalars = if (empty_types) self.scalars else null,
            .reuse_store_types = if (source) |value| module.stores.types.len == value.stores.types.len and (module.stores.types.len == 0 or module.stores.types.ptr == value.stores.types.ptr) else false,
            .surface = self.surface.input,
            .empty = self.empty,
            .path = target.units[load.index].path,
        };
    }
};

const ModuleView = struct {
    const ir = zx.ir;
    const Origins = @import("../../nominal_origins.zig");
    const FunctionImport = @import("../../function_import.zig");
    const Record = @import("../../module_record.zig");
    const Shape = @FieldType(Cached, "module");
    const ConstantRows = @import("../../../analysis/constants/input.zig").Rows;
    const Constants = @FieldType(Shape, "constants");
    const Aliases = @FieldType(Shape, "aliases");
    const Bindings = @FieldType(Shape, "bindings");
    const Source = struct { types: ir.TypeTable, origins: Origins.Table, natives: ir.NativeModuleTable, constants: []const ir.Constant, dependencies: []const Record.Import, aliases: []const ir.Export, imports: []const FunctionImport, members: []const FunctionImport };

    dependencies: Record.ArtifactRows(@FieldType(Shape, "dependencies")),
    names: ir.Export.NameRows,
    constants: ConstantRows,
    imports: FunctionImport.Columns,
    members: FunctionImport.Columns,
    aliases: Aliases,
    types: @FieldType(Shape, "types"),
    origins: @FieldType(Shape, "origins"),
    natives: @FieldType(Shape, "modules"),
    constant_values: Constants,
    import_bindings: Bindings,
    member_bindings: Bindings,
    input: Shape,
    fn bind(self: *ModuleView, rows: Source) void {
        self.dependencies.bind(rows.dependencies);

        self.names = ir.Export.borrowNames(rows.aliases);
        self.constants = ConstantRows.borrow(rows.constants);
        self.imports = FunctionImport.borrowColumns(rows.imports);
        self.members = FunctionImport.borrowColumns(rows.members);
        self.types = ir.TypeTable.borrow(@TypeOf(self.types), rows.types);
        self.origins = Origins.Table.borrow(@TypeOf(self.origins), rows.origins);
        self.natives = zx.columns.columns(@TypeOf(self.natives), rows.natives);
        self.aliases = ir.Export.viewNames(Aliases, &self.names);
        self.constant_values = self.constants.view(Constants);
        self.import_bindings = self.imports.bind(Bindings);
        self.member_bindings = self.members.bind(Bindings);

        self.input = .{
            .types = self.types,
            .origins = self.origins,
            .modules = self.natives,
            .aliases = self.aliases,
            .constants = self.constant_values,
            .bindings = self.import_bindings,
            .members = self.member_bindings,
            .dependencies = self.dependencies.input,
            .signatures = undefined,
        };
    }
};
