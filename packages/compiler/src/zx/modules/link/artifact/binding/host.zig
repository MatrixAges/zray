const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
pub const Error = artifact.Error || error{ConflictingInterface};
const memory = zx.memory;
const native = @import("../../../native.zig").Publication;
const function_destination = @import("../../../artifact.zig").FunctionPublication.Descriptors;
const Input = @FieldType(Binding, "signatures");
const SignatureBody = @FieldType(Binding, "empty");
const signature_body = function_destination.emptyBody(SignatureBody);
const Providers = @FieldType(Input, "providers");
const Linked = @FieldType(Input, "linked");
const Source = @typeInfo(@FieldType(Binding, "source")).optional.child;
const binding_entry = zx.facade.Operation(@import("generated_frontend_modules_facade"), "ArtifactBinding", "artifact_binding");
pub const Binding = binding_entry.ValueInput;
pub const Retained = @typeInfo(@FieldType(binding_entry.ValueOutput, "entry")).optional.child;
const NativeBase = @FieldType(Binding, "native_base");

pub const Window = struct {
    providers: DependencyTables,
    scratch: *std.heap.ArenaAllocator,
    owned: *std.heap.ArenaAllocator,
    view: View,
    functions: ir.FunctionStorage,
    native_modules: ir.NativeModuleStorage,
    entry: ?Retained,
    pub fn init(self: *Window, modules: []const Module, scratch: *std.heap.ArenaAllocator, owned: *std.heap.ArenaAllocator) void {
        self.providers.init(modules);

        self.scratch = scratch;
        self.owned = owned;
        self.functions = .{};
        self.native_modules = .{};
        self.entry = null;
    }

    pub fn bind(self: *Window, module: *const Module, index: usize, entry: bool, targets: []const u64, graph: anytype, mappings: []const []const u32, functions: []const ?u32) Error!?u32 {
        self.view.borrow(self, module, index, entry, targets, graph, mappings, functions);

        const bound = binding_entry.executeCanonical(self.owned.allocator(), self.view.input) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else if (err == error.Overflow or err == error.IntegerOverflow or err == error.TableFull) error.InternalOverflow else error.InvalidModule;

        switch (bound.status) {
            .Ready => {},
            .Invalid => return error.InvalidModule,
            .Conflict => return error.ConflictingInterface,
            .Full => return error.OutOfMemory,
        }

        if (bound.native_rows) |rows| try native.publishRows(self.owned.allocator(), &self.native_modules, rows);

        if (bound.signatures) |published| if (published.len != 0) {
            const first = self.functions.count();

            try self.functions.reserve(self.owned.allocator(), first + published.len);
            for (published, 0..) |row, offset| try self.functions.publishColumns(self.owned.allocator(), row, offset);

            artifact.FunctionPublication.publishLengths(&self.functions, first + published.len);
        };

        if (bound.body) |body| {
            try self.functions.reserve(self.owned.allocator(), self.functions.count() + 1);
            try self.functions.publishBody(self.owned.allocator(), body);
        }

        if (bound.entry) |retained| self.entry = retained;
        if (!self.view.input.entry and !self.scratch.reset(.retain_capacity)) return error.OutOfMemory;

        return bound.linked;
    }
};

const Natives = @FieldType(Layout, "native_modules");
const Signatures = @FieldType(Layout, "signatures");
const TypeRows = @FieldType(Surface, "exports");
const Names = @TypeOf(Export.borrowNames(@as([]const ir.Export, &.{})));
const artifact = @import("../../../artifact.zig");
const Module = artifact.Module;
const Export = ir.Export;
const AdmissionInput = @FieldType(Binding, "admission");
const Layout = @FieldType(AdmissionInput, "layout");
const Surface = @FieldType(AdmissionInput, "surface");
const Constants = @FieldType(AdmissionInput, "constants");
const SignaturesExternal = @FieldType(Signatures, "external");
const LinkedExternal = @FieldType(Linked, "external");

const Admission = struct {
    input: AdmissionInput,
    natives: Natives,
    signatures: Signatures,
    signatures_external: SignaturesExternal,
    layout: Layout,
    surface: Surface,
    export_rows: Names,
    import_rows: Names,
    exports: TypeRows,
    imports: TypeRows,
    constants: @import("../../../../analysis/constants/input.zig").Pair(Constants),
    pub fn init(self: *Admission, module: *const Module, type_count: usize) void {
        self.natives = zx.columns.columns(Natives, module.native_modules);

        ir.SignatureTable.bind(Signatures, &self.signatures, &self.signatures_external, &module.functions);

        self.layout = .{ .native_modules = self.natives, .signatures = self.signatures };
        self.export_rows = Export.borrowNames(module.exports);
        self.import_rows = Export.borrowNames(module.type_imports);
        self.exports = Export.viewNames(TypeRows, &self.export_rows);
        self.imports = Export.viewNames(TypeRows, &self.import_rows);
        self.surface = .{ .exports = self.exports, .imports = self.imports, .type_count = type_count };

        self.constants.init(module.types, module.constant_exports, module.constant_imports);

        self.input = .{
            .layout = self.layout,
            .surface = self.surface,
            .constants = self.constants.input,
        };
    }
};

const View = struct {
    input: Binding,
    admission_view: Admission,
    native_base: NativeBase,
    dependency_view: DependencyView,
    signatures: Input,
    providers: Providers,
    linked: Linked,
    linked_external: LinkedExternal,
    registry: @FieldType(Input, "registry"),
    source: Source,
    fn borrow(self: *View, window: *const Window, module: *const Module, index: usize, entry: bool, targets: []const u64, graph: anytype, mappings: []const []const u32, functions: []const ?u32) void {
        const types = mappings[index];

        self.admission_view.init(module, types.len);

        self.native_base = zx.columns.columns(NativeBase, window.native_modules.view());

        if (module.function) |*value| self.source = .{
            .file = value.file_name,
            .input_type = @backingInt(value.input_type),
            .output_type = @backingInt(value.output_type),
            .external = value.external != null,
            .ownership = @fromBackingInt(@intCast(@backingInt(value.output_ownership))),
            .mut_mask = value.mut_mask,
            .store_mode = @fromBackingInt(@intCast(@backingInt(value.store_mode))),
            .root = if (value.body.root) |id| @backingInt(id) else null,
            .stores = zx.columns.pointer(@FieldType(Source, "stores"), &value.stores),
            .symbols = zx.columns.pointer(@FieldType(Source, "symbols"), &value.symbols),
            .expressions = zx.columns.pointer(@FieldType(Source, "expressions"), &value.expressions),
            .contracts = zx.columns.borrow(@FieldType(Source, "contracts"), &value.contracts),
            .control = zx.columns.pointer(@FieldType(Source, "control"), value.body.control),
        };

        self.providers = window.providers.signature(graph.paths);

        ir.FunctionTable.bind(Linked, &self.linked, &self.linked_external, &window.functions);

        self.registry = .{ .keys = graph.paths, .buckets = graph.buckets, .values = &.{} };

        self.signatures = .{
            .providers = self.providers,
            .linked = self.linked,
            .registry = self.registry,
        };

        self.dependency_view.init(module, targets, &window.functions, window.providers.tables, mappings, functions);

        self.input = .{
            .admission = self.admission_view.input,
            .empty = signature_body,
            .native_base = self.native_base,
            .types = types,
            .path = module.path,
            .entry = entry,
            .stores = module.stores.count(),
            .max_offset = std.math.maxInt(usize),
            .signatures = self.signatures,
            .dependencies = self.dependency_view.input,
            .source = if (module.function != null) self.source else null,
        };
    }
};

const ConstantRows = @import("../../../../analysis/constants/input.zig").Rows;
const member_fields = @import("../../../function_import.zig").member_fields;
const BindingColumns = memory.ReadFields(member_fields);
const DependencyInput = @FieldType(Binding, "dependencies");
const Walk = @FieldType(DependencyInput, "walk");
const Checks = @FieldType(Walk, "checks");
const Imports = @FieldType(Walk, "imports");
const Tables = @FieldType(Walk, "providers");
const Bindings = @FieldType(Checks, "imports");
const Aliases = @FieldType(Walk, "aliases");
const ConstantView = @FieldType(Walk, "constants");
const DependencySignatures = @FieldType(Checks, "linked");
const Ownership = ir.SymbolTable.Ownership;
const alias_fields = .{ .names = "name", .ids = "type_id" };
const import_fields = .{ .specifiers = "specifier", .names = "names", .source_names = "source_names", .exported = "exported", .wildcard = "wildcard" };
const constant_fields = .{ .names = "name", .types = "type_id", .values = "value" };

const DependencyView = struct {
    const EdgeTable = @FieldType(Imports, "edges");
    const EdgeCodes = @FieldType(EdgeTable, "codes");
    const edge_codes: EdgeCodes = .{ .source = @backingInt(Target.source), .intrinsic = @backingInt(Target.intrinsic), .type_only = @backingInt(Import.type_only), .function = @backingInt(Import.function), .enumeration = @backingInt(Import.enumeration) };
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
    edges: EdgeTable,
    dependency_columns: memory.ReadFields(import_fields),
    providers: Tables,
    pub fn init(self: *DependencyView, module: *const Module, targets: []const u64, functions: *const ir.FunctionStorage, sources: Tables, types: []const []const u32, bound: []const ?u32) void {
        comptime std.debug.assert(@sizeOf(Ownership) == @sizeOf(u8));

        const dependencies = module.dependencies;
        const source = functions.view();
        self.import_columns = memory.borrowReadFields(member_fields, module.function_imports);
        self.member_columns = memory.borrowReadFields(member_fields, module.members);
        self.imported = self.import_columns.bind(Bindings);
        self.members = self.member_columns.bind(Bindings);
        self.constant_columns = ConstantRows.borrow(module.constant_imports);
        self.constants = self.constant_columns.view(ConstantView);
        self.alias_columns = memory.borrowReadFields(alias_fields, module.type_imports);
        self.aliases = self.alias_columns.bind(Aliases);
        self.linked = .{ .files = source.files, .input_types = source.input_types, .output_types = source.output_types, .ownership = std.mem.sliceAsBytes(source.ownership), .mut_masks = source.mut_masks };
        self.edge_columns = .{ .targets = targets, .target_kinds = memory.borrowNestedColumn(Target, &.{ "target", "kind" }, dependencies), .kinds = memory.borrowReadColumn(Import, "kind", dependencies) };

        self.edges = .{
            .targets = self.edge_columns.targets,
            .target_kinds = zx.columns.pointer(@FieldType(EdgeTable, "target_kinds"), @as(*const memory.ReadColumn, &self.edge_columns.target_kinds)),
            .kinds = zx.columns.pointer(@FieldType(EdgeTable, "kinds"), @as(*const memory.ReadColumn, &self.edge_columns.kinds)),
            .count = self.edge_columns.kinds.count,
            .codes = edge_codes,
        };

        self.dependency_columns = memory.borrowReadFields(import_fields, dependencies);

        self.dependency_columns.fill(&self.imports);

        self.imports.edges = self.edges;

        self.checks = .{
            .imports = self.imported,
            .members = self.members,
            .linked = self.linked,
        };

        self.providers = sources;
        self.providers.types = types;
        self.providers.functions = bound;

        self.walk = .{
            .checks = self.checks,
            .aliases = self.aliases,
            .constants = self.constants,
            .imports = self.imports,
            .providers = self.providers,
        };

        self.input = .{ .walk = self.walk };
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
    mut_masks: memory.ListColumn,
    kinds: memory.ListColumn,
    tables: Tables,
    members: @FieldType(Tables, "members"),
    signatures: @FieldType(Tables, "signatures"),
    aliases: @FieldType(Tables, "aliases"),
    constants: @FieldType(Tables, "constants"),
    fn signature(self: *const DependencyTables, paths: []const []const u8) Providers {
        return .{ .paths = paths, .files = zx.columns.pointer(@FieldType(Providers, "files"), &self.signature_files), .ids = zx.columns.pointer(@FieldType(Providers, "ids"), self.member_columns.column("ids")), .inputs = zx.columns.pointer(@FieldType(Providers, "inputs"), self.member_columns.column("inputs")), .outputs = zx.columns.pointer(@FieldType(Providers, "outputs"), self.member_columns.column("outputs")), .intrinsics = zx.columns.pointer(@FieldType(Providers, "intrinsics"), self.member_columns.column("intrinsics")) };
    }
    fn init(self: *DependencyTables, modules: []const Module) void {
        self.signature_files = memory.borrowNestedColumn([]const []const u8, &.{ "functions", "files" }, modules);
        self.member_columns = memory.borrowListFields(&.{"members"}, member_fields, modules);
        self.alias_columns = memory.borrowListFields(&.{"exports"}, alias_fields, modules);
        self.constant_columns = memory.borrowListFields(&.{"constant_exports"}, constant_fields, modules);
        self.files = memory.borrowSliceColumn(&.{ "functions", "files" }, modules);
        self.inputs = memory.borrowSliceColumn(&.{ "functions", "input_types" }, modules);
        self.outputs = memory.borrowSliceColumn(&.{ "functions", "output_types" }, modules);
        self.ownership = memory.borrowSliceColumn(&.{ "functions", "ownership" }, modules);
        self.mut_masks = memory.borrowSliceColumn(&.{ "functions", "mut_masks" }, modules);
        self.kinds = memory.borrowSliceColumn(&.{ "types", "kinds" }, modules);

        const SignatureView = @TypeOf(self.signatures);

        self.signatures = .{ .files = zx.columns.pointer(@FieldType(SignatureView, "files"), @as(*const memory.ListColumn, &self.files)), .input_types = zx.columns.pointer(@FieldType(SignatureView, "input_types"), @as(*const memory.ListColumn, &self.inputs)), .output_types = zx.columns.pointer(@FieldType(SignatureView, "output_types"), @as(*const memory.ListColumn, &self.outputs)), .ownership = zx.columns.pointer(@FieldType(SignatureView, "ownership"), @as(*const memory.ListColumn, &self.ownership)), .mut_masks = zx.columns.pointer(@FieldType(SignatureView, "mut_masks"), @as(*const memory.ListColumn, &self.mut_masks)) };
        self.members = self.member_columns.bind(@TypeOf(self.members));
        self.aliases = self.alias_columns.bind(@TypeOf(self.aliases));
        self.constants = self.constant_columns.bind(@TypeOf(self.constants));

        self.tables = .{
            .members = self.members,
            .signatures = self.signatures,
            .aliases = self.aliases,
            .constants = self.constants,
            .kinds = zx.columns.pointer(@FieldType(Tables, "kinds"), @as(*const memory.ListColumn, &self.kinds)),
            .types = &.{},
            .functions = &.{},
        };
    }
};

const Record = @import("../../../module_record.zig");
const Target = Record.Target.Kind;
const Import = @FieldType(Record.Import, "kind");
const Edges = struct { targets: []const u64, target_kinds: memory.ReadColumn, kinds: memory.ReadColumn };
