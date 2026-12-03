const std = @import("std");
const zx = @import("zx");
const Artifact = @import("../../artifact.zig");
const Entry = @import("../entries.zig").Entry;
const project_api = @import("../../project.zig");
const Project = project_api.Project;
const LoadFrame = project_api.LoadFrame;
const Publication = PublicationView;
const surface_view = @import("../../artifact/surface.zig");
const validation = @import("../../../ir/validate.zig");
const generated = zx.facade.OperationWith(@import("generated_frontend_modules_facade"), "SemanticRestore", "semantic_restore", .{ .wrap_out = true });
const scalar_rows = @import("../../../analysis/semantic/merging/commit.zig").scalar_rows;
const Input = std.meta.Child(generated.Input);
const Cached = std.meta.Child(@FieldType(Input, "cached"));
const RestoreDestination = std.meta.Child(@FieldType(Input, "destination"));
const Target = std.meta.Child(@FieldType(Input, "target"));

pub const Result = struct {
    program: zx.ir.Program,
    recursive: ?zx.ir.FunctionId,
};

const Frame = struct {
    module: *const Artifact.Module,
    project: *Project,
    load: *const LoadFrame,
    workspace: std.mem.Allocator,
    scratch: std.mem.Allocator,
    payload: std.mem.Allocator,
    publication: Publication = undefined,
    pub fn execute(self: *Frame, cached: *const Cached, destination: *const RestoreDestination) std.mem.Allocator.Error!?Result {
        const current = self.project;
        const payloads = current.restored_payloads.?;
        const payload_position = payloads.checkpoint();
        const function_count = current.functions.count();
        var committed = false;

        defer if (!committed) {
            current.functions.retainPrefix(function_count);
            payloads.rewind(payload_position);
        };

        self.publication.bind(self);

        const input: Input = .{
            .cached = cached,
            .destination = destination,
            .target = &.{
                .scalars = &zx.ir.TypeTable.borrow(std.meta.Child(@FieldType(Target, "scalars")), scalar_rows),
                .maximum_count = std.math.maxInt(u32),
                .max_offset = std.math.maxInt(usize),
            },
            .publication = &self.publication.input,
        };

        const published = generated.executeIn(self.payload, &input) catch |err| switch (Artifact.publicationError(err)) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return null,
        };

        const plan = published orelse return null;

        if (plan.function_body) |body| {
            try current.functions.reserve(current.allocator, current.functions.count() + 1);

            current.functions.publishBody(body);
        }

        var types_pending = try self.publication.types.stage(plan.publication);

        defer if (!committed) types_pending.release();

        const declarations = try surface_view.Owned.materialize(self.payload, plan.surface);
        const result = self.publication.result(current, plan, types_pending.types.view(), declarations);
        const checked = try validation.verifyIn(self.scratch, &result.program, current.verified, null) orelse return null;

        types_pending.publish();

        current.verified = checked.verified;
        committed = true;

        return result;
    }
};

pub fn run(entry: *const Entry, project: *Project, load: *const LoadFrame) std.mem.Allocator.Error!?Result {
    const saved_context = entry.result.value.compiled_context_digest;
    const current_context = project.cacheContextDigest(entry.context_digest);

    if (!std.meta.eql(saved_context, current_context)) return null;

    var arena = std.heap.ArenaAllocator.init(project.scratch());

    defer arena.deinit();

    var buffer: [2048]u8 = undefined;
    var temporary = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());
    var workspace = zx.Arena.init(temporary.allocator());
    var scratch = std.heap.ArenaAllocator.init(temporary.allocator());

    defer workspace.deinit();
    defer scratch.deinit();

    var frame: Frame = .{
        .module = &entry.result.value,
        .project = project,
        .load = load,
        .workspace = workspace.allocator(),
        .scratch = scratch.allocator(),
        .payload = project.restored_payloads.?.allocator(),
    };

    const ir = zx.ir;
    const module = frame.module;
    var previous: ModuleView = undefined;
    var current: ModuleView = undefined;

    previous.bind(.{
        .types = module.types,
        .origins = module.nominal_types,
        .natives = module.native_modules,
        .aliases = module.type_imports,
        .constants = module.constant_imports,
        .imports = module.function_imports,
        .members = module.members,
        .dependencies = module.dependencies,
    });

    current.bind(.{
        .types = project.types.view(),
        .origins = project.nominal_origins.items.view(),
        .natives = project.native_modules.view(),
        .aliases = load.aliases.items,
        .constants = load.constant_imports.items,
        .imports = load.imports.items,
        .members = load.export_functions.items,
        .dependencies = load.dependencies.items,
    });

    const Signatures = std.meta.Child(@FieldType(ModuleView.Shape, "signatures"));
    const exported = ModuleView.ConstantRows.borrow(module.constant_exports);

    previous.input.signatures = &ir.SignatureTable.borrow(Signatures, &module.functions);
    current.input.signatures = &ir.SignatureTable.borrow(Signatures, &project.functions);

    return frame.execute(
        &.{ .module = &previous.input, .origin_names = module.nominal_types.names, .exports = &exported.view(ModuleView.Constants), .decoded = entry.decoded },
        &.{ .module = &current.input, .verified_native = project.verified.native },
    );
}

pub const PublicationView = struct {
    const ir = zx.ir;
    const linked = Artifact.LinkedProgram;
    const destination = @import("../../artifact.zig").FunctionPublication.Descriptors;
    const Surface = surface_view.Publication;
    const TypeTail = @import("../../../analysis/semantic/merging/publication/view.zig");
    const PublicationInput = std.meta.Child(@FieldType(Input, "publication"));
    const Body = std.meta.Child(@typeInfo(@FieldType(PublicationInput, "body")).optional.child);
    const Stores = std.meta.Child(@FieldType(PublicationInput, "stores"));
    const Table = std.meta.Child(@typeInfo(@FieldType(PublicationInput, "scalars")).optional.child);
    const Empty = std.meta.Child(@FieldType(PublicationInput, "empty"));
    const Self = @This();
    offsets: TypeTail.Offsets,
    types: TypeTail,
    scalars: Table,
    body: Body,
    stores: Stores,
    surface: Surface(std.meta.Child(@FieldType(PublicationInput, "surface"))),
    empty: Empty,
    input: PublicationInput,
    pub fn bind(self: *Self, frame: *Frame) void {
        const module = frame.module;
        const target = frame.project;
        const source = if (module.function) |*value| value else null;

        self.surface.init(module.exports, module.constant_exports, .{ .mapped = &.{} });

        if (source) |value| {
            self.body = .{
                .input_type = @backingInt(value.input_type),
                .output_type = @backingInt(value.output_type),
                .native_module = if (value.external) |external| @backingInt(external.module) else null,
                .ownership = @fromBackingInt(@intCast(@backingInt(value.output_ownership))),
                .store_mode = @fromBackingInt(@intCast(@backingInt(value.store_mode))),
                .root = if (value.body.root) |id| @backingInt(id) else null,
                .stores = zx.columns.pointer(@FieldType(Body, "stores"), &value.stores),
                .symbols = zx.columns.pointer(@FieldType(Body, "symbols"), &value.symbols),
                .expressions = zx.columns.pointer(@FieldType(Body, "expressions"), &value.expressions),
                .contracts = zx.columns.pointer(@FieldType(Body, "contracts"), &value.contracts),
                .control = zx.columns.pointer(@FieldType(Body, "control"), value.body.control),
            };
        }

        self.offsets = TypeTail.offsets(&target.types);

        self.types.init(.{ .allocator = target.allocator, .payload = frame.payload, .types = &target.types, .origins = &target.nominal_origins.items, .offsets = &self.offsets });

        const empty_types = target.types.count() == 0;

        if (empty_types) self.scalars = ir.TypeTable.borrow(Table, scalar_rows);

        self.stores = zx.columns.columns(Stores, module.stores);
        self.empty = destination.emptyBody(Empty);

        self.input = .{
            .body = if (source != null) &self.body else null,
            .stores = &self.stores,
            .types = zx.columns.pointer(@FieldType(PublicationInput, "types"), @as(*const TypeTail.Target, &self.types.target)),
            .scalars = if (empty_types) &self.scalars else null,
            .reuse_store_types = if (source) |value| sameColumn(module.stores.types, value.stores.types) else false,
            .surface = &self.surface.input,
            .empty = &self.empty,
            .path = target.units[frame.load.index].path,
        };
    }

    pub fn result(self: *const Self, target: *const Project, plan: anytype, types: ir.TypeTable, declarations: surface_view.Owned) Result {
        const tables: linked.Tables = .{
            .types = types,
            .functions = target.functions.view(),
            .native_modules = target.native_modules.view(),
        };

        return .{
            .program = linked.fromPublication(self.input.path, plan, tables, declarations.types, declarations.constants),
            .recursive = if (plan.recursive) |id| @fromBackingInt(id) else null,
        };
    }

    fn sameColumn(left: []const u32, right: []const u32) bool {
        return left.len == right.len and (left.len == 0 or left.ptr == right.ptr);
    }
};

const ModuleView = struct {
    const ir = zx.ir;
    const Origins = @import("../../nominal_origins.zig");
    const FunctionImport = @import("../../function_import.zig");
    const Record = @import("../../module_record.zig");
    const Shape = std.meta.Child(@FieldType(Cached, "module"));
    const ConstantRows = @import("../../../analysis/constants/input.zig").Rows;
    const Constants = std.meta.Child(@FieldType(Shape, "constants"));
    const Aliases = std.meta.Child(@FieldType(Shape, "aliases"));
    const Bindings = std.meta.Child(@FieldType(Shape, "bindings"));

    const Source = struct {
        types: ir.TypeTable,
        origins: Origins.Table,
        natives: ir.NativeModuleTable,
        constants: []const ir.Constant,
        dependencies: []const Record.Import,
        aliases: []const ir.Export,
        imports: []const FunctionImport,
        members: []const FunctionImport,
    };

    dependencies: Record.ArtifactRows(std.meta.Child(@FieldType(Shape, "dependencies"))),
    names: ir.Export.NameRows,
    constants: ConstantRows,
    imports: FunctionImport.Columns,
    members: FunctionImport.Columns,
    aliases: Aliases,
    types: std.meta.Child(@FieldType(Shape, "types")),
    origins: std.meta.Child(@FieldType(Shape, "origins")),
    natives: std.meta.Child(@FieldType(Shape, "modules")),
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
            .types = &self.types,
            .origins = &self.origins,
            .modules = &self.natives,
            .aliases = &self.aliases,
            .constants = &self.constant_values,
            .bindings = &self.import_bindings,
            .members = &self.member_bindings,
            .dependencies = &self.dependencies.input,
            .signatures = undefined,
        };
    }
};
