const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
pub const Error = artifact.Error || error{ConflictingInterface};
const memory = zx.memory;
const native = @import("../../../native.zig").Publication;
const function_destination = @import("../../../artifact.zig").FunctionPublication.Descriptors;
const Input = std.meta.Child(@FieldType(Binding, "signatures"));
const SignatureBody = std.meta.Child(@FieldType(Binding, "empty"));
const signature_body = function_destination.emptyBody(SignatureBody);
const Providers = std.meta.Child(@FieldType(Input, "providers"));
const Linked = std.meta.Child(@FieldType(Input, "linked"));
const Source = std.meta.Child(@typeInfo(@FieldType(Binding, "source")).optional.child);
const binding_entry = zx.facade.Operation(@import("generated_frontend_modules_facade"), "ArtifactBinding", "artifact_binding");
pub const Binding = std.meta.Child(binding_entry.Input);
pub const Retained = @typeInfo(@FieldType(std.meta.Child(binding_entry.Output), "entry")).optional.child;
const NativeBase = std.meta.Child(@FieldType(Binding, "native_base"));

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

        const prepared = binding_entry.executeIn(self.owned.allocator(), &self.view.input) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
            else => return error.InvalidModule,
        };

        try checkBindingStatus(prepared.status);

        if (prepared.native_rows) |rows| {
            try native.publishRows(self.owned.allocator(), &self.native_modules, rows);

            self.view.native_base = zx.columns.columns(NativeBase, self.native_modules.view());
        }

        const native_ids = prepared.native_ids.?;
        const signature_count = module.functions.count();
        const signature_ids = try self.scratch.allocator().alloc(?u32, signature_count);

        for (0..signature_count) |row| {
            self.view.input.phase = .Signature;
            self.view.input.native_ids = native_ids;
            self.view.input.signature_row = row;

            const sig = binding_entry.executeIn(self.owned.allocator(), &self.view.input) catch |err| switch (@as(anyerror, err)) {
                error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
                else => return error.InvalidModule,
            };

            try checkBindingStatus(sig.status);

            signature_ids[row] = sig.linked_row;

            if (sig.signature_row) |pub_row| {
                try self.functions.reserve(self.owned.allocator(), self.functions.count() + 1);

                self.functions.publishColumns(pub_row, null);

                self.view.linked = zx.columns.view(Linked, self.functions.view());
                self.view.dependency_view.refreshLinked(&self.functions);
            }
        }

        self.view.input.phase = .Finalize;
        self.view.input.native_ids = native_ids;
        self.view.input.signature_ids = signature_ids;

        const bound = binding_entry.executeIn(self.owned.allocator(), &self.view.input) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
            else => return error.InvalidModule,
        };

        try checkBindingStatus(bound.status);

        if (bound.body) |body| {
            try self.functions.reserve(self.owned.allocator(), self.functions.count() + 1);

            self.functions.publishBody(body);
        }

        if (bound.entry) |retained| self.entry = retained;

        if (!self.view.input.entry) {
            if (!self.scratch.reset(.retain_capacity)) return error.OutOfMemory;
        }

        return bound.linked;
    }
};

fn checkBindingStatus(status: anytype) Error!void {
    switch (status) {
        .Ready => {},
        .Invalid => return error.InvalidModule,
        .Conflict => return error.ConflictingInterface,
        .Full => return error.OutOfMemory,
    }
}

const Natives = std.meta.Child(@FieldType(Layout, "native_modules"));
const Signatures = std.meta.Child(@FieldType(Layout, "signatures"));
const TypeRows = std.meta.Child(@FieldType(Surface, "exports"));
const Names = @TypeOf(Export.borrowNames(@as([]const ir.Export, &.{})));
const artifact = @import("../../../artifact.zig");
const Module = artifact.Module;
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
    native_base: NativeBase,
    dependency_view: DependencyView,
    signatures: Input,
    providers: Providers,
    linked: Linked,
    registry: std.meta.Child(@FieldType(Input, "registry")),
    source: Source,
    fn borrow(self: *View, window: *const Window, module: *const Module, index: usize, entry: bool, targets: []const u64, graph: anytype, mappings: []const []const u32, functions: []const ?u32) void {
        const providers = &window.providers;
        const types = mappings[index];

        self.admission_view.init(module, types.len);

        self.native_base = zx.columns.columns(NativeBase, window.native_modules.view());

        if (module.function) |*value| {
            self.source = .{
                .file = value.file_name,
                .input_type = @backingInt(value.input_type),
                .output_type = @backingInt(value.output_type),
                .external = value.external != null,
                .ownership = @fromBackingInt(@intCast(@backingInt(value.output_ownership))),
                .store_mode = @fromBackingInt(@intCast(@backingInt(value.store_mode))),
                .root = if (value.body.root) |id| @backingInt(id) else null,
                .stores = zx.columns.pointer(@FieldType(Source, "stores"), &value.stores),
                .symbols = zx.columns.pointer(@FieldType(Source, "symbols"), &value.symbols),
                .expressions = zx.columns.pointer(@FieldType(Source, "expressions"), &value.expressions),
                .contracts = zx.columns.pointer(@FieldType(Source, "contracts"), &value.contracts),
                .control = zx.columns.pointer(@FieldType(Source, "control"), value.body.control),
            };
        }

        self.providers = providers.signature(graph.paths);
        self.linked = zx.columns.view(Linked, window.functions.view());
        self.registry = .{ .keys = graph.paths, .buckets = graph.buckets, .values = &.{} };
        self.signatures = .{ .providers = &self.providers, .linked = &self.linked, .registry = &self.registry };

        self.dependency_view.init(module, targets, &window.functions, providers.tables, mappings, functions);

        self.input = .{
            .phase = .Prepare,
            .signature_row = 0,
            .native_ids = &.{},
            .signature_ids = &.{},
            .admission = &self.admission_view.input,
            .empty = &signature_body,
            .native_base = &self.native_base,
            .types = types,
            .path = module.path,
            .entry = entry,
            .stores = module.stores.count(),
            .max_offset = std.math.maxInt(usize),
            .signatures = &self.signatures,
            .dependencies = &self.dependency_view.input,
            .source = if (module.function != null) &self.source else null,
        };
    }
};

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
    providers: Tables,
    pub fn init(self: *DependencyView, module: *const Module, targets: []const u64, functions: *const ir.FunctionStorage, sources: Tables, types: []const []const u32, bound: []const ?u32) void {
        comptime std.debug.assert(@sizeOf(Ownership) == @sizeOf(u8));

        const dependencies = module.dependencies;

        self.import_columns = memory.borrowReadFields(member_fields, module.function_imports);
        self.member_columns = memory.borrowReadFields(member_fields, module.members);
        self.imported = self.import_columns.bind(Bindings);
        self.members = self.member_columns.bind(Bindings);
        self.constant_columns = ConstantRows.borrow(module.constant_imports);
        self.constants = self.constant_columns.view(ConstantView);
        self.alias_columns = memory.borrowReadFields(alias_fields, module.type_imports);
        self.aliases = self.alias_columns.bind(Aliases);

        self.refreshLinked(functions);

        self.edge_columns = Edges.borrow(dependencies, targets);
        self.edges = self.edge_columns.view(@FieldType(DependencyView, "edges"));
        self.dependency_columns = memory.borrowReadFields(import_fields, dependencies);

        self.dependency_columns.fill(&self.imports);

        self.imports.edges = &self.edges;

        self.checks = .{
            .imports = &self.imported,
            .members = &self.members,
            .linked = &self.linked,
        };

        self.providers = sources;
        self.providers.types = types;
        self.providers.functions = bound;

        self.walk = .{
            .checks = &self.checks,
            .aliases = &self.aliases,
            .constants = &self.constants,
            .imports = &self.imports,
            .providers = &self.providers,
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

    fn init(self: *DependencyTables, modules: []const Module) void {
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
            .types = &.{},
            .functions = &.{},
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
