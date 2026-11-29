const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const Builder = @import("../../build.zig");
const memory = zx.memory;
const native = @import("../../../native.zig").Publication;
const function_destination = @import("../../../artifact.zig").FunctionPublication.Descriptors;
const function_rows = @import("../../../artifact.zig").FunctionPublication;
const Body = std.meta.Child(@FieldType(Binding, "body"));
const Control = std.meta.Child(@typeInfo(@FieldType(Body, "control")).optional.child);
const Header = std.meta.Child(@typeInfo(@FieldType(Body, "body")).optional.child);
const Input = std.meta.Child(@typeInfo(@FieldType(Binding, "signatures")).optional.child);
const Providers = std.meta.Child(@FieldType(Input, "providers"));
const Modules = std.meta.Child(@FieldType(Input, "modules"));
const Linked = std.meta.Child(@FieldType(Input, "linked"));
const Destination = std.meta.Child(@typeInfo(@FieldType(Body, "destination")).optional.child);
const Request = std.meta.Child(@typeInfo(@FieldType(Binding, "source")).optional.child);
const Source = std.meta.Child(@FieldType(Request, "source"));
const Attributes = std.meta.Child(@FieldType(Source, "attributes"));
const binding_entry = @import("generated_artifact_binding");
const publication_entry = @import("generated_artifact_body_publish");
pub const Binding = std.meta.Child(binding_entry.Input);
pub const PublishInput = std.meta.Child(publication_entry.Input);
pub const PublishOutput = std.meta.Child(@typeInfo(publication_entry.Output).optional.child);
pub const Retained = @typeInfo(@FieldType(PublishOutput, "entry")).optional.child;
const NativeBinding = std.meta.Child(@typeInfo(@FieldType(Binding, "native")).optional.child);
const NativePlan = std.meta.Child(@FieldType(NativeBinding, "plan"));
const NativePublication = std.meta.Child(@FieldType(NativeBinding, "publication"));
const NativeSource = std.meta.Child(@FieldType(NativePlan, "source"));
const NativeBase = std.meta.Child(@FieldType(NativePlan, "base"));
const Empty = std.meta.Child(@FieldType(PublishInput, "empty"));
const empty = function_destination.emptyBody(Empty);

pub const Window = struct {
    providers: DependencyTables,
    target: Destination,
    scratch: *std.heap.ArenaAllocator,
    owned: *std.heap.ArenaAllocator,
    view: View,
    entry: ?Retained,
    pub fn init(self: *Window, builder: *Builder, scratch: *std.heap.ArenaAllocator, owned: *std.heap.ArenaAllocator) void {
        self.providers.init(builder);

        self.scratch = scratch;
        self.owned = owned;
        self.entry = null;
    }

    pub fn bind(self: *Window, builder: *Builder, index: u64) Builder.Error!void {
        self.target = .{ .current = builder.functions.count() };

        self.view.borrow(builder, @intCast(index), &self.providers, &self.target);

        var host: Host = .{ .view = &self.view, .builder = builder };

        const bound = binding_entry.executeIn(self.scratch.allocator(), &self.view.input, &host) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
            else => return error.InvalidModule,
        };

        switch (bound.status) {
            .Ready => {},
            .Invalid => return error.InvalidModule,
            .Conflict => return error.ConflictingInterface,
            .Full => return error.OutOfMemory,
        }

        if (bound.body) |body| {
            const publish_input: PublishInput = .{
                .request = try zx.columns.bridge(@FieldType(PublishInput, "request"), self.scratch.allocator(), body),
                .empty = &empty,
            };

            const published = publication_entry.executeIn(self.owned.allocator(), &publish_input, &host) catch |err| switch (@as(anyerror, err)) {
                error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
                else => return error.InvalidModule,
            };

            const outcome = published orelse return error.InvalidModule;

            if (outcome.entry) |retained| self.entry = retained;
            if (outcome.linked) |id| builder.module_functions[index] = @fromBackingInt(id);
        }

        if (!self.view.body.entry) {
            if (!self.scratch.reset(.retain_capacity)) return error.OutOfMemory;
        }
    }
};

const Natives = std.meta.Child(@FieldType(Layout, "native_modules"));
const Signatures = std.meta.Child(@FieldType(Layout, "signatures"));
const TypeRows = std.meta.Child(@FieldType(Surface, "exports"));
const Names = @TypeOf(Export.borrowNames(@as([]const ir.Export, &.{})));
const Module = @import("../../../artifact.zig").Module;
const Export = ir.Export;
const AdmissionInput = std.meta.Child(@FieldType(Binding, "admission"));
const Layout = std.meta.Child(@FieldType(AdmissionInput, "layout"));
const Surface = std.meta.Child(@FieldType(AdmissionInput, "surface"));
const Constants = std.meta.Child(@FieldType(AdmissionInput, "constants"));

const Admission = struct {
    input: AdmissionInput,
    natives: Natives,
    signatures: Signatures,
    layout: Layout,
    surface: Surface,
    export_rows: Names,
    import_rows: Names,
    exports: TypeRows,
    imports: TypeRows,
    constants: @import("../../../../analysis/constants/input.zig").Pair(Constants),
    pub fn init(self: *Admission, module: *const Module, type_count: usize) void {
        self.natives = zx.columns.columns(Natives, module.native_modules);
        self.signatures = zx.columns.columns(Signatures, module.functions);
        self.layout = .{ .native_modules = &self.natives, .signatures = &self.signatures };
        self.export_rows = Export.borrowNames(module.exports);
        self.import_rows = Export.borrowNames(module.type_imports);
        self.exports = Export.viewNames(TypeRows, &self.export_rows);
        self.imports = Export.viewNames(TypeRows, &self.import_rows);
        self.surface = .{ .exports = &self.exports, .imports = &self.imports, .type_count = type_count };

        self.constants.init(module.types, module.constant_exports, module.constant_imports);

        self.input = .{
            .layout = &self.layout,
            .surface = &self.surface,
            .constants = &self.constants.input,
        };
    }
};

const View = struct {
    input: Binding,
    admission_view: Admission,
    native_source: NativeSource,
    native_base: NativeBase,
    native_plan: NativePlan,
    native_publication: NativePublication,
    native_binding: NativeBinding,
    dependency_view: DependencyView,
    signatures: SignatureView,
    header: Header,
    control: Control,
    body: Body,
    request: Request,
    source: Source,
    attributes: Attributes,
    fn borrow(self: *View, builder: *Builder, index: usize, providers: *const DependencyTables, target: *const Destination) void {
        const module = &builder.modules[index];
        const types: []const u32 = @ptrCast(builder.type_mappings[index]);
        const entry = index == builder.plan.entry;

        self.admission_view.init(module, types.len);

        const has_natives = module.native_modules.count() != 0;

        if (has_natives) {
            self.native_source = zx.columns.columns(NativeSource, module.native_modules);
            self.native_base = zx.columns.columns(NativeBase, builder.native_modules.view());
            self.native_plan = .{ .source = &self.native_source, .base = &self.native_base, .types = types };

            self.native_publication = .{
                .source = zx.columns.pointer(@FieldType(NativePublication, "source"), &self.native_source),
                .mapping = types,
                .rows = null,
            };

            self.native_binding = .{ .plan = &self.native_plan, .publication = &self.native_publication };
        }

        const linked = module.function != null or module.functions.count() != 0;

        if (module.function) |*value| {
            self.header = .{ .path = module.path, .file_name = value.file_name, .external = value.external != null };

            self.control = .{
                .control = zx.columns.pointer(@FieldType(Control, "control"), value.body.control),
                .root = if (value.body.root) |id| @backingInt(id) else null,
            };

            self.attributes = .{
                .ownership = @fromBackingInt(@intCast(@backingInt(value.output_ownership))),
                .store_mode = @fromBackingInt(@intCast(@backingInt(value.store_mode))),
                .root = self.control.root,
                .allocator_argument = false,
                .io_argument = false,
                .process_argument = false,
                .expand_tuple = false,
                .fallible = false,
                .concurrent = false,
            };

            self.source = .{
                .file = value.file_name,
                .input_type = @backingInt(value.input_type),
                .output_type = @backingInt(value.output_type),
                .attributes = &self.attributes,
                .stores = zx.columns.pointer(@FieldType(Source, "stores"), &value.stores),
                .symbols = zx.columns.pointer(@FieldType(Source, "symbols"), &value.symbols),
                .expressions = zx.columns.pointer(@FieldType(Source, "expressions"), &value.expressions),
                .contracts = zx.columns.pointer(@FieldType(Source, "contracts"), &value.contracts),
                .control = zx.columns.pointer(@FieldType(Source, "control"), value.body.control),
            };

            self.request = .{
                .source = &self.source,
                .types = types,
                .max_offset = std.math.maxInt(usize),
            };
        }

        self.body = .{
            .body = if (module.function != null) &self.header else null,
            .entry = entry,
            .stores = module.stores.count(),
            .destination = if (linked) target else null,
            .control = if (module.function != null) &self.control else null,
        };

        if (module.functions.count() != 0) self.signatures.init(builder, index, self, providers);

        self.dependency_view.init(builder, index, providers);

        self.input = .{
            .admission = &self.admission_view.input,
            .native = if (has_natives) &self.native_binding else null,
            .body = &self.body,
            .signatures = if (module.functions.count() != 0) &self.signatures.input else null,
            .dependencies = &self.dependency_view.input,
            .source = if (module.function != null) &self.request else null,
        };
    }
};

const SignatureView = struct {
    input: Input,
    edge_columns: Edges,
    edges: std.meta.Child(@FieldType(Input, "edges")),
    providers: Providers,
    modules: Modules,
    linked: Linked,
    registry: std.meta.Child(@FieldType(Input, "registry")),
    fn init(self: *SignatureView, builder: *Builder, index: usize, view: *View, providers: *const DependencyTables) void {
        const module = &builder.modules[index];

        self.edge_columns = Edges.borrow(module.dependencies, builder.plan.sources(index));
        self.edges = self.edge_columns.view(@FieldType(SignatureView, "edges"));
        self.providers = providers.signature(builder.plan.paths);

        self.refreshModules(&builder.native_modules);
        self.refreshLinked(&builder.functions);

        self.registry = .{ .keys = builder.plan.paths, .buckets = builder.plan.buckets, .values = &.{} };

        self.input = .{
            .signatures = view.admission_view.layout.signatures,
            .registry = &self.registry,
            .modules = &self.modules,
            .linked = &self.linked,
            .types = @ptrCast(builder.type_mappings[index]),
            .edges = &self.edges,
            .providers = &self.providers,
            .functions = @ptrCast(builder.module_functions),
        };
    }
    fn refreshModules(self: *SignatureView, modules: *const ir.NativeModuleStorage) void {
        self.modules = zx.columns.columns(Modules, modules.view());
    }
    fn refreshLinked(self: *SignatureView, functions: *const ir.FunctionStorage) void {
        self.linked = zx.columns.view(Linked, functions.view());
    }
};

const Host = struct {
    view: *View,
    builder: *Builder,
    pub fn commit(self: *Host, pending: anytype) Builder.Error!void {
        inline for (@typeInfo(@TypeOf(pending)).@"struct".field_names) |name| {
            if (@field(pending, name)) |publication| {
                if (comptime function_rows.pendingType(@TypeOf(publication))) {
                    try function_rows.commit(&self.builder.functions, self.builder.allocator, publication);
                } else if (comptime @hasField(std.meta.Child(@TypeOf(publication)), "row")) {
                    try publishSignature(self.builder, publication.row.?);

                    self.view.signatures.refreshLinked(&self.builder.functions);
                    self.view.dependency_view.refreshLinked(&self.builder.functions);
                } else {
                    try native.publish(self.builder.allocator, &self.builder.native_modules, publication);

                    self.view.signatures.refreshModules(&self.builder.native_modules);
                }
            }
        }
    }
};

fn publishSignature(builder: *Builder, row: anytype) Builder.Error!void {
    const allocator = builder.allocator;
    const signature = row.function;
    const flags = row.flags;
    const portable = signature.external.?;
    const module: ir.NativeModuleId = @fromBackingInt(signature.ports.native_module.?);

    const external: ir.External = .{
        .input = if (portable.parameters) |names| .{ .names = names } else null,
        .module = module,
        .member = portable.members,
        .export_name = portable.export_name,
        .allocator_argument = flags.allocator_argument,
        .io_argument = flags.io_argument,
        .process_argument = flags.process_argument,
        .expand_tuple = flags.expand_tuple,
        .fallible = flags.fallible,
        .errors = portable.errors,
        .concurrent = flags.concurrent,
    };

    try builder.functions.reserve(allocator, 1);

    const file = try allocator.dupe(u8, signature.file);

    errdefer allocator.free(file);

    const owned = try @import("../../../artifact.zig").FunctionPublication.Descriptors.ownExternal(allocator, external, module);

    builder.functions.appendSignatureAssumeCapacity(.{
        .file_name = file,
        .input_type = @fromBackingInt(signature.ports.input),
        .output_type = @fromBackingInt(signature.ports.output),
        .output_ownership = @fromBackingInt(@intCast(@backingInt(flags.ownership))),
        .external = owned,
    });
}

const ConstantRows = @import("../../../../analysis/constants/input.zig").Rows;
const member_fields = @import("../../../function_import.zig").member_fields;
const BindingColumns = memory.ReadFields(member_fields);
const DependencyInput = std.meta.Child(@FieldType(Binding, "dependencies"));
const Walk = std.meta.Child(@FieldType(DependencyInput, "walk"));
const Checks = std.meta.Child(@FieldType(Walk, "checks"));
const Imports = std.meta.Child(@FieldType(Walk, "imports"));
const Tables = std.meta.Child(@FieldType(Walk, "providers"));
const Bindings = std.meta.Child(@FieldType(Checks, "imports"));
const Aliases = std.meta.Child(@FieldType(Walk, "aliases"));
const ConstantView = std.meta.Child(@FieldType(Walk, "constants"));
const DependencySignatures = std.meta.Child(@FieldType(Checks, "linked"));
const Ownership = ir.SymbolTable.Ownership;
const alias_fields = .{ .names = "name", .ids = "type_id" };
const import_fields = .{ .specifiers = "specifier", .names = "names", .source_names = "source_names", .exported = "exported", .wildcard = "wildcard" };
const constant_fields = .{ .names = "name", .types = "type_id", .values = "value" };

const DependencyView = struct {
    input: DependencyInput,
    checks: Checks,
    walk: Walk,
    imports: Imports,
    import_columns: BindingColumns,
    member_columns: BindingColumns,
    imported: Bindings,
    members: Bindings,
    constant_columns: ConstantRows,
    constants: ConstantView,
    alias_columns: memory.ReadFields(alias_fields),
    aliases: Aliases,
    linked: DependencySignatures,
    edge_columns: Edges,
    edges: std.meta.Child(@FieldType(Imports, "edges")),
    dependency_columns: memory.ReadFields(import_fields),
    pub fn init(self: *DependencyView, builder: *Builder, index: usize, sources: *const DependencyTables) void {
        comptime std.debug.assert(@sizeOf(Ownership) == @sizeOf(u8));

        const module = &builder.modules[index];
        const targets = builder.plan.sources(index);
        const dependencies = module.dependencies;

        self.import_columns = memory.borrowReadFields(member_fields, module.function_imports);
        self.member_columns = memory.borrowReadFields(member_fields, module.members);
        self.imported = self.import_columns.bind(Bindings);
        self.members = self.member_columns.bind(Bindings);
        self.constant_columns = ConstantRows.borrow(module.constant_imports);
        self.constants = self.constant_columns.view(ConstantView);
        self.alias_columns = memory.borrowReadFields(alias_fields, module.type_imports);
        self.aliases = self.alias_columns.bind(Aliases);

        self.refreshLinked(&builder.functions);

        self.edge_columns = Edges.borrow(dependencies, targets);
        self.edges = self.edge_columns.view(@FieldType(DependencyView, "edges"));
        self.dependency_columns = memory.borrowReadFields(import_fields, dependencies);

        self.dependency_columns.fill(&self.imports);

        self.imports.edges = &self.edges;

        self.checks = .{
            .count = module.functions.count(),
            .imports = &self.imported,
            .members = &self.members,
            .types = @ptrCast(builder.type_mappings[index]),
            .linked = &self.linked,
            .functions = &.{},
        };

        self.walk = .{
            .checks = &self.checks,
            .aliases = &self.aliases,
            .constants = &self.constants,
            .imports = &self.imports,
            .providers = &sources.tables,
            .native_specifiers = module.native_modules.specifiers,
        };

        self.input = .{ .walk = &self.walk };
    }
    pub fn refreshLinked(self: *DependencyView, functions: *const ir.FunctionStorage) void {
        const source = functions.view();

        self.linked = .{
            .files = source.files,
            .input_types = source.input_types,
            .output_types = source.output_types,
            .ownership = std.mem.sliceAsBytes(source.ownership),
        };
    }
};

const DependencyTables = struct {
    member_columns: memory.ListFields(member_fields),
    alias_columns: memory.ListFields(alias_fields),
    constant_columns: memory.ListFields(constant_fields),
    signature_files: memory.ReadColumn,
    files: memory.ListColumn,
    inputs: memory.ListColumn,
    outputs: memory.ListColumn,
    ownership: memory.ListColumn,
    kinds: memory.ListColumn,
    tables: Tables,
    members: std.meta.Child(@FieldType(Tables, "members")),
    signatures: std.meta.Child(@FieldType(Tables, "signatures")),
    aliases: std.meta.Child(@FieldType(Tables, "aliases")),
    constants: std.meta.Child(@FieldType(Tables, "constants")),
    fn signature(self: *const DependencyTables, paths: []const []const u8) Providers {
        return .{
            .paths = paths,
            .files = @ptrCast(&self.signature_files),
            .ids = @ptrCast(self.member_columns.column("ids")),
            .inputs = @ptrCast(self.member_columns.column("inputs")),
            .outputs = @ptrCast(self.member_columns.column("outputs")),
            .intrinsics = @ptrCast(self.member_columns.column("intrinsics")),
        };
    }

    fn init(self: *DependencyTables, builder: *const Builder) void {
        const modules = builder.modules;

        self.signature_files = memory.borrowNestedColumn([]const []const u8, &.{ "functions", "files" }, modules);
        self.member_columns = memory.borrowListFields(&.{"members"}, member_fields, modules);
        self.alias_columns = memory.borrowListFields(&.{"exports"}, alias_fields, modules);
        self.constant_columns = memory.borrowListFields(&.{"constant_exports"}, constant_fields, modules);
        self.files = memory.borrowSliceColumn(&.{ "functions", "files" }, modules);
        self.inputs = memory.borrowSliceColumn(&.{ "functions", "input_types" }, modules);
        self.outputs = memory.borrowSliceColumn(&.{ "functions", "output_types" }, modules);
        self.ownership = memory.borrowSliceColumn(&.{ "functions", "ownership" }, modules);
        self.kinds = memory.borrowSliceColumn(&.{ "types", "kinds" }, modules);

        self.signatures = .{
            .files = @ptrCast(&self.files),
            .input_types = @ptrCast(&self.inputs),
            .output_types = @ptrCast(&self.outputs),
            .ownership = @ptrCast(&self.ownership),
        };

        self.members = self.member_columns.bind(@TypeOf(self.members));
        self.aliases = self.alias_columns.bind(@TypeOf(self.aliases));
        self.constants = self.constant_columns.bind(@TypeOf(self.constants));

        self.tables = .{
            .members = &self.members,
            .signatures = &self.signatures,
            .aliases = &self.aliases,
            .constants = &self.constants,
            .kinds = @ptrCast(&self.kinds),
            .types = @ptrCast(builder.type_mappings),
            .functions = @ptrCast(builder.module_functions),
        };
    }
};

const Record = @import("../../../module_record.zig");
const Target = Record.Target.Kind;
const Import = @FieldType(Record.Import, "kind");

const Edges = struct {
    targets: []const u64,
    target_kinds: memory.ReadColumn,
    kinds: memory.ReadColumn,
    fn borrow(source: []const Record.Import, targets: []const u64) Edges {
        return .{
            .targets = targets,
            .target_kinds = memory.borrowNestedColumn(Target, &.{ "target", "kind" }, source),
            .kinds = memory.borrowReadColumn(Import, "kind", source),
        };
    }
    fn view(self: *const Edges, comptime Shape: type) Shape {
        return .{
            .targets = self.targets,
            .target_kinds = @ptrCast(&self.target_kinds),
            .kinds = @ptrCast(&self.kinds),
            .count = self.kinds.count,
            .codes = &.{
                .source = @backingInt(Target.source),
                .intrinsic = @backingInt(Target.intrinsic),
                .type_only = @backingInt(Import.type_only),
                .function = @backingInt(Import.function),
                .enumeration = @backingInt(Import.enumeration),
            },
        };
    }
};
