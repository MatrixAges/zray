const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
pub const Error = artifact.Error || error{ConflictingInterface};
const memory = zx.memory;
const native = @import("../../../native.zig").Publication;
const function_destination = @import("../../../artifact.zig").FunctionPublication.Descriptors;
const Input = zx.facade.DerefOne(@FieldType(Binding, "signatures"));
const SignatureBody = zx.facade.DerefOne(@FieldType(Binding, "empty"));
const signature_body = function_destination.emptyBody(SignatureBody);
const Providers = zx.facade.DerefOne(@FieldType(Input, "providers"));
const Linked = zx.facade.DerefOne(@FieldType(Input, "linked"));
const Source = zx.facade.DerefOne(@typeInfo(@FieldType(Binding, "source")).optional.child);
const binding_entry = zx.facade.Operation(@import("generated_frontend_modules_facade"), "ArtifactBinding", "artifact_binding");
pub const Binding = binding_entry.ValueInput;
pub const Retained = @typeInfo(@FieldType(binding_entry.ValueOutput, "entry")).optional.child;
const NativeBase = zx.facade.DerefOne(@FieldType(Binding, "native_base"));

fn ptrOrVal(comptime T: type, value: anytype) T {
    return if (comptime @typeInfo(T) == .pointer and @typeInfo(T).pointer.size == .one) value else value.*;
}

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
        try self.view.borrow(self, module, index, entry, targets, graph, mappings, functions);

        const bound = binding_entry.executeCanonical(self.owned.allocator(), self.view.input) catch |err| return if (err == error.OutOfMemory or err == error.Overflow or err == error.IntegerOverflow) error.OutOfMemory else error.InvalidModule;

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

const Natives = zx.facade.DerefOne(@FieldType(Layout, "native_modules"));
const Signatures = zx.facade.DerefOne(@FieldType(Layout, "signatures"));
const TypeRows = zx.facade.DerefOne(@FieldType(Surface, "exports"));
const Names = @TypeOf(Export.borrowNames(@as([]const ir.Export, &.{})));
const artifact = @import("../../../artifact.zig");
const Module = artifact.Module;
const Export = ir.Export;
const AdmissionInput = zx.facade.DerefOne(@FieldType(Binding, "admission"));
const Layout = zx.facade.DerefOne(@FieldType(AdmissionInput, "layout"));
const Surface = zx.facade.DerefOne(@FieldType(AdmissionInput, "surface"));
const Constants = zx.facade.DerefOne(@FieldType(AdmissionInput, "constants"));
const SignaturesExternal = zx.facade.DerefOne(@FieldType(Signatures, "external"));
const LinkedExternal = zx.facade.DerefOne(@FieldType(Linked, "external"));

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

        self.layout = .{ .native_modules = ptrOrVal(@FieldType(Layout, "native_modules"), &self.natives), .signatures = ptrOrVal(@FieldType(Layout, "signatures"), &self.signatures) };
        self.export_rows = Export.borrowNames(module.exports);
        self.import_rows = Export.borrowNames(module.type_imports);
        self.exports = Export.viewNames(TypeRows, &self.export_rows);
        self.imports = Export.viewNames(TypeRows, &self.import_rows);
        self.surface = .{ .exports = ptrOrVal(@FieldType(Surface, "exports"), &self.exports), .imports = ptrOrVal(@FieldType(Surface, "imports"), &self.imports), .type_count = type_count };

        self.constants.init(module.types, module.constant_exports, module.constant_imports);

        self.input = .{
            .layout = ptrOrVal(@FieldType(AdmissionInput, "layout"), &self.layout),
            .surface = ptrOrVal(@FieldType(AdmissionInput, "surface"), &self.surface),
            .constants = ptrOrVal(@FieldType(AdmissionInput, "constants"), &self.constants.input),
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
    registry: zx.facade.DerefOne(@FieldType(Input, "registry")),
    source: Source,
    fn borrow(self: *View, window: *const Window, module: *const Module, index: usize, entry: bool, targets: []const u64, graph: anytype, mappings: []const []const u32, functions: []const ?u32) std.mem.Allocator.Error!void {
        const types = mappings[index];

        self.admission_view.init(module, types.len);

        self.native_base = zx.columns.columns(NativeBase, window.native_modules.view());

        if (module.function) |*value| self.source = .{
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
            .contracts = try zx.columns.viewAlloc(@FieldType(Source, "contracts"), window.scratch.allocator(), &value.contracts, true),
            .control = zx.columns.pointer(@FieldType(Source, "control"), value.body.control),
        };

        self.providers = window.providers.signature(graph.paths);

        try ir.FunctionTable.bindAlloc(Linked, window.scratch.allocator(), &self.linked, &self.linked_external, &window.functions);

        self.registry = .{ .keys = graph.paths, .buckets = graph.buckets, .values = &.{} };

        self.signatures = .{
            .providers = ptrOrVal(@FieldType(Input, "providers"), &self.providers),
            .linked = ptrOrVal(@FieldType(Input, "linked"), &self.linked),
            .registry = ptrOrVal(@FieldType(Input, "registry"), &self.registry),
        };

        self.dependency_view.init(module, targets, &window.functions, window.providers.tables, mappings, functions);

        self.input = .{
            .admission = ptrOrVal(@FieldType(Binding, "admission"), &self.admission_view.input),
            .empty = ptrOrVal(@FieldType(Binding, "empty"), &signature_body),
            .native_base = ptrOrVal(@FieldType(Binding, "native_base"), &self.native_base),
            .types = types,
            .path = module.path,
            .entry = entry,
            .stores = module.stores.count(),
            .max_offset = std.math.maxInt(usize),
            .signatures = ptrOrVal(@FieldType(Binding, "signatures"), &self.signatures),
            .dependencies = ptrOrVal(@FieldType(Binding, "dependencies"), &self.dependency_view.input),
            .source = if (module.function != null) ptrOrVal(@typeInfo(@FieldType(Binding, "source")).optional.child, &self.source) else null,
        };
    }
};

const ConstantRows = @import("../../../../analysis/constants/input.zig").Rows;
const member_fields = @import("../../../function_import.zig").member_fields;
const BindingColumns = memory.ReadFields(member_fields);
const DependencyInput = zx.facade.DerefOne(@FieldType(Binding, "dependencies"));
const Walk = zx.facade.DerefOne(@FieldType(DependencyInput, "walk"));
const Checks = zx.facade.DerefOne(@FieldType(Walk, "checks"));
const Imports = zx.facade.DerefOne(@FieldType(Walk, "imports"));
const Tables = zx.facade.DerefOne(@FieldType(Walk, "providers"));
const Bindings = zx.facade.DerefOne(@FieldType(Checks, "imports"));
const Aliases = zx.facade.DerefOne(@FieldType(Walk, "aliases"));
const ConstantView = zx.facade.DerefOne(@FieldType(Walk, "constants"));
const DependencySignatures = zx.facade.DerefOne(@FieldType(Checks, "linked"));
const Ownership = ir.SymbolTable.Ownership;
const alias_fields = .{ .names = "name", .ids = "type_id" };
const import_fields = .{ .specifiers = "specifier", .names = "names", .source_names = "source_names", .exported = "exported", .wildcard = "wildcard" };
const constant_fields = .{ .names = "name", .types = "type_id", .values = "value" };

const DependencyView = struct {
    const EdgeTable = zx.facade.DerefOne(@FieldType(Imports, "edges"));
    const EdgeCodes = zx.facade.DerefOne(@FieldType(EdgeTable, "codes"));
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
        self.linked = .{ .files = source.files, .input_types = source.input_types, .output_types = source.output_types, .ownership = std.mem.sliceAsBytes(source.ownership) };
        self.edge_columns = .{ .targets = targets, .target_kinds = memory.borrowNestedColumn(Target, &.{ "target", "kind" }, dependencies), .kinds = memory.borrowReadColumn(Import, "kind", dependencies) };

        self.edges = .{
            .targets = self.edge_columns.targets,
            .target_kinds = zx.columns.pointer(@FieldType(EdgeTable, "target_kinds"), @as(*const memory.ReadColumn, &self.edge_columns.target_kinds)),
            .kinds = zx.columns.pointer(@FieldType(EdgeTable, "kinds"), @as(*const memory.ReadColumn, &self.edge_columns.kinds)),
            .count = self.edge_columns.kinds.count,
            .codes = ptrOrVal(@FieldType(EdgeTable, "codes"), &edge_codes),
        };

        self.dependency_columns = memory.borrowReadFields(import_fields, dependencies);

        self.dependency_columns.fill(&self.imports);

        self.imports.edges = ptrOrVal(@FieldType(Imports, "edges"), &self.edges);

        self.checks = .{
            .imports = ptrOrVal(@FieldType(Checks, "imports"), &self.imported),
            .members = ptrOrVal(@FieldType(Checks, "members"), &self.members),
            .linked = ptrOrVal(@FieldType(Checks, "linked"), &self.linked),
        };

        self.providers = sources;
        self.providers.types = types;
        self.providers.functions = bound;

        self.walk = .{
            .checks = ptrOrVal(@FieldType(Walk, "checks"), &self.checks),
            .aliases = ptrOrVal(@FieldType(Walk, "aliases"), &self.aliases),
            .constants = ptrOrVal(@FieldType(Walk, "constants"), &self.constants),
            .imports = ptrOrVal(@FieldType(Walk, "imports"), &self.imports),
            .providers = ptrOrVal(@FieldType(Walk, "providers"), &self.providers),
        };

        self.input = .{ .walk = ptrOrVal(@FieldType(DependencyInput, "walk"), &self.walk) };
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
    members: zx.facade.DerefOne(@FieldType(Tables, "members")),
    signatures: zx.facade.DerefOne(@FieldType(Tables, "signatures")),
    aliases: zx.facade.DerefOne(@FieldType(Tables, "aliases")),
    constants: zx.facade.DerefOne(@FieldType(Tables, "constants")),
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
        self.kinds = memory.borrowSliceColumn(&.{ "types", "kinds" }, modules);

        const SignatureView = @TypeOf(self.signatures);

        self.signatures = .{ .files = zx.columns.pointer(@FieldType(SignatureView, "files"), @as(*const memory.ListColumn, &self.files)), .input_types = zx.columns.pointer(@FieldType(SignatureView, "input_types"), @as(*const memory.ListColumn, &self.inputs)), .output_types = zx.columns.pointer(@FieldType(SignatureView, "output_types"), @as(*const memory.ListColumn, &self.outputs)), .ownership = zx.columns.pointer(@FieldType(SignatureView, "ownership"), @as(*const memory.ListColumn, &self.ownership)) };
        self.members = self.member_columns.bind(@TypeOf(self.members));
        self.aliases = self.alias_columns.bind(@TypeOf(self.aliases));
        self.constants = self.constant_columns.bind(@TypeOf(self.constants));

        self.tables = .{
            .members = ptrOrVal(@FieldType(Tables, "members"), &self.members),
            .signatures = ptrOrVal(@FieldType(Tables, "signatures"), &self.signatures),
            .aliases = ptrOrVal(@FieldType(Tables, "aliases"), &self.aliases),
            .constants = ptrOrVal(@FieldType(Tables, "constants"), &self.constants),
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
