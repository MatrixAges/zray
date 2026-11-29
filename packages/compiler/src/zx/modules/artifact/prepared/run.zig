const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const Nodes = @import("../nodes.zig");
const Analysis = @import("../../../analysis/analyze.zig");
const Record = @import("../../module_record.zig");
const Origins = @import("../../nominal_origins.zig");
const Error = @import("../../artifact.zig").Error;
const borrow = @import("zx").columns;
const generated = @import("generated_artifact_extract");
const names = ir.Export;
const Binding = @import("../../function_import.zig");
const Input = std.meta.Child(@FieldType(std.meta.Child(generated.Input), "preparation"));
const Source = std.meta.Child(@FieldType(Input, "source"));
const Constants = std.meta.Child(@typeInfo(@FieldType(Input, "constants")).optional.child);
const Projected = std.meta.Child(@FieldType(Source, "record"));
const Self = @This();

view: RecordView(Projected),
table: std.meta.Child(@FieldType(Source, "table")),
origins: std.meta.Child(@FieldType(Input, "origins")),
functions: std.meta.Child(@FieldType(Source, "functions")),
entry: std.meta.Child(@FieldType(Source, "entry")),
source: Source,
body: std.meta.Child(@FieldType(Input, "body")),
constants: @import("../../../analysis/constants/columns.zig").Pair(Constants),
input: Input,

fn bind(self: *Self, analysis: *const Analysis.Result, record: *const Record) void {
    const program = &analysis.value.ir;

    self.view.init(record.*);

    self.table = ir.TypeTable.borrow(std.meta.Child(@FieldType(Source, "table")), program.types);
    self.origins = Origins.Table.borrow(std.meta.Child(@FieldType(Input, "origins")), analysis.nominal_types);
    self.functions = borrowFunctions(std.meta.Child(@FieldType(Source, "functions")), program);
    self.entry = borrowBody(std.meta.Child(@FieldType(Source, "entry")), program);

    self.source = .{
        .file_name = program.file_name,
        .type_only = program.type_only,
        .table = &self.table,
        .functions = &self.functions,
        .modules = borrow.pointer(@FieldType(Source, "modules"), &program.native_modules),
        .entry = &self.entry,
        .record = &self.view.plan,
    };

    self.body = .{
        .kind = switch (record.body) {
            .types => .Types,
            .entry => .Entry,
            .function => .Function,
        },
        .function_id = if (record.body == .function) @backingInt(record.body.function) else null,
        .own_function = if (record.own_function) |id| @backingInt(id) else null,
    };

    const has_constants = record.constant_exports.len != 0 or record.constant_imports.len != 0;

    if (has_constants) self.constants.init(program.types, record.constant_exports, record.constant_imports);

    self.input = .{
        .source = &self.source,
        .body = &self.body,
        .origins = &self.origins,
        .origin_names = analysis.nominal_types.names,
        .constants = if (has_constants) &self.constants.input else null,
        .scalar_count = std.enums.values(ir.Scalar).len,
        .maximum_count = std.math.maxInt(u32),
    };
}

fn borrowFunctions(comptime Functions: type, program: *const ir.Program) Functions {
    return .{
        .count = program.functions.count(),
        .files = program.functions.files,
        .input_types = program.functions.input_types,
        .output_types = program.functions.output_types,
        .native_modules = program.functions.native_modules,
        .symbols = borrow.slice(@FieldType(Functions, "symbols"), program.functions.symbols),
        .expressions = borrow.slice(@FieldType(Functions, "expressions"), program.functions.expressions),
        .contracts = borrow.slice(@FieldType(Functions, "contracts"), program.functions.contracts),
        .stores = borrow.slice(@FieldType(Functions, "stores"), program.functions.stores),
    };
}

fn borrowBody(comptime Body: type, program: *const ir.Program) Body {
    return .{
        .input_type = @backingInt(program.input_type),
        .output_type = @backingInt(program.output_type),
        .symbols = borrow.pointer(@FieldType(Body, "symbols"), &program.symbols),
        .expressions = borrow.pointer(@FieldType(Body, "expressions"), &program.expressions),
        .contracts = borrow.pointer(@FieldType(Body, "contracts"), &program.contracts),
        .stores = borrow.pointer(@FieldType(Body, "stores"), &program.stores),
    };
}

fn RecordView(comptime Target: type) type {
    const Aliases = std.meta.Child(@FieldType(Target, "exports"));
    const ColumnsView = std.meta.Child(@FieldType(Target, "constant_exports"));
    const Dependencies = std.meta.Child(@FieldType(Target, "dependencies"));
    const Ports = std.meta.Child(@FieldType(Target, "function_imports"));

    return struct {
        export_rows: names.NameRows,
        import_rows: names.NameRows,
        exports: Aliases,
        imports: Aliases,
        dependency_columns: Record.Columns,
        dependencies: Dependencies,
        constants: ColumnsView,
        constant_imports: ColumnsView,
        import_ports: Binding.Readable,
        export_ports: Binding.Readable,
        function_imports: Ports,
        function_exports: Ports,
        plan: Target,
        pub fn init(self: *@This(), record: Record) void {
            self.import_ports = .borrowRows(record.function_imports);
            self.export_ports = .borrowRows(record.reexports.functions);
            self.function_imports = self.import_ports.view(Ports);
            self.function_exports = self.export_ports.view(Ports);
            self.dependency_columns = .borrow(record.imports);
            self.dependencies = self.dependency_columns.view(Dependencies);
            self.export_rows = names.borrowNames(record.exports);
            self.import_rows = names.borrowNames(record.type_imports);
            self.exports = names.viewNames(Aliases, &self.export_rows);
            self.imports = names.viewNames(Aliases, &self.import_rows);
            self.constants = constantRows(record.constant_exports, ColumnsView);
            self.constant_imports = constantRows(record.constant_imports, ColumnsView);

            self.plan = .{
                .path = record.path,
                .start = record.type_range.start,
                .end = record.type_range.end,
                .exports = &self.exports,
                .constant_exports = &self.constants,
                .constant_imports = &self.constant_imports,
                .type_imports = &self.imports,
                .function_imports = &self.function_imports,
                .function_exports = &self.function_exports,
                .dependencies = &self.dependencies,
                .has_body = record.body != .types,
                .function_id = if (record.body == .function) @backingInt(record.body.function) else null,
                .own_function = if (record.own_function) |id| @backingInt(id) else null,
            };
        }
    };
}

fn constantRows(source: []const ir.Constant, comptime Target: type) Target {
    comptime std.debug.assert(@typeInfo(ir.TypeId).@"enum".tag_type == u32);

    return .{
        .data = std.mem.sliceAsBytes(source),
        .rows = source.len,
        .stride = @sizeOf(ir.Constant),
        .field = @offsetOf(ir.Constant, "type_id"),
        .little_endian = @import("builtin").target.cpu.arch.endian() == .little,
    };
}

pub const Materialization = struct {
    const remap = @import("../nodes/remap.zig");
    const surfaces = @import("../surface.zig");
    const memory = zx.memory;
    const MaterializationInput = std.meta.Child(@typeInfo(@FieldType(std.meta.Child(generated.Input), "materialization")).optional.child);
    const Content = std.meta.Child(@FieldType(MaterializationInput, "content"));
    const Surface = std.meta.Child(@FieldType(MaterializationInput, "surface"));
    const Dependencies = std.meta.Child(@FieldType(MaterializationInput, "dependencies"));

    declarations: std.meta.Child(@FieldType(MaterializationInput, "declarations")),
    mapping: std.meta.Child(@FieldType(Content, "type_mapping")),
    function: remap.FunctionRequest,
    content: Content,
    exported: surfaces.Publication(std.meta.Child(@FieldType(Surface, "exported"))),
    imported: surfaces.Publication(std.meta.Child(@FieldType(Surface, "imported"))),
    imports: surfaces.BindingPublication(std.meta.Child(@FieldType(Surface, "function_imports"))),
    members: surfaces.BindingPublication(std.meta.Child(@FieldType(Surface, "members"))),
    dependencies: DependencyInput,
    surface: Surface,
    input: MaterializationInput,
    pub fn bind(self: *Materialization, nodes: *const Nodes, program: *const ir.Program, source: ?*const ir.FunctionView, copy_entry_stores: bool, record: *const Record) void {
        self.declarations = ir.SignatureTable.borrow(@TypeOf(self.declarations), &program.functions);
        self.mapping = remap.typeMapping(@TypeOf(self.mapping), nodes.types);

        if (source) |value| self.function.init(nodes, value, null, .validated);

        self.content = .{
            .function = if (source != null) &self.function.input else null,
            .entry_stores = borrow.pointer(@FieldType(Content, "entry_stores"), &program.stores),
            .type_mapping = &self.mapping,
            .copy_entry_stores = copy_entry_stores,
        };

        self.exported.init(record.exports, record.constant_exports, nodes.types);
        self.imported.init(record.type_imports, record.constant_imports, nodes.types);
        self.imports.init(record.function_imports, nodes);
        self.members.init(record.reexports.functions, nodes);
        self.dependencies.init(record.imports);

        self.surface = .{ .exported = &self.exported.input, .imported = &self.imported.input, .function_imports = &self.imports.input, .members = &self.members.input };

        self.input = .{
            .declarations = &self.declarations,
            .content = &self.content,
            .surface = &self.surface,
            .path = record.path,
            .dependencies = &self.dependencies.input,
        };
    }

    pub fn publishedSurface(self: *const Materialization, imports: []const Binding, members: []const Binding) surfaces.Surface {
        return .{
            .exports = self.exported.exports(),
            .constant_exports = self.exported.constants(),
            .constant_imports = self.imported.constants(),
            .type_imports = self.imported.exports(),
            .function_imports = imports,
            .members = members,
        };
    }

    const DependencyInput = struct {
        const Header = @import("../../module_record.zig").Columns;

        header: Header,
        header_view: std.meta.Child(@FieldType(Dependencies, "header")),
        names: memory.ReadColumn,
        source_names: memory.ReadColumn,
        path: memory.ReadColumn,
        input: Dependencies,
        fn init(self: *DependencyInput, source: []const Record.Import) void {
            self.header = Header.borrow(source);
            self.header_view = self.header.view(@TypeOf(self.header_view));
            self.names = memory.borrowReadColumn([]const []const u8, "names", source);
            self.source_names = memory.borrowReadColumn([]const []const u8, "source_names", source);
            self.path = memory.borrowNestedColumn([]const u8, &.{ "target", "path" }, source);

            self.input = .{
                .header = &self.header_view,
                .names = @ptrCast(&self.names),
                .source_names = @ptrCast(&self.source_names),
                .path = @ptrCast(&self.path),
            };
        }
    };
};

const Frame = struct {
    record: *const Record,
    allocator: std.mem.Allocator,
    materialization: Materialization = undefined,
    rows: Rows = .{},
    pub fn commit(self: *Frame, pending: anytype) std.mem.Allocator.Error!void {
        if (pending.store_0) |entry| {
            if (entry.imported) {
                try self.materialization.imported.publishExport(self.allocator, entry);
            } else try self.materialization.exported.publishExport(self.allocator, entry);
        }

        if (pending.store_1) |entry| try self.rows.bindings(self.allocator, self.record, entry);
        if (pending.store_2) |entry| try self.rows.dependency(self.allocator, self.record.imports, entry);
    }
};

pub fn extract(allocator: std.mem.Allocator, scratch: std.mem.Allocator, analysis: *const Analysis.Result, record: Record) Error!@import("../../artifact.zig").Module {
    var preparation: Self = undefined;

    preparation.bind(analysis, &record);

    var frame: Frame = .{ .record = &record, .allocator = allocator };

    var input: std.meta.Child(generated.Input) = .{
        .preparation = &preparation.input,
        .materialization = null,
        .prepared = null,
    };

    const plan = generated.executeIn(scratch, &input, &frame) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.InvalidModule,
    };

    const prepared = plan.prepared orelse return switch (plan.status) {
        .MissingOrigin => error.MissingNominalOrigin,
        else => error.InvalidModule,
    };

    const program = &analysis.value.ir;
    const body = prepared.body;

    const source = if (body.function_id) |row|
        zx.ir.FunctionView.at(&program.functions, row)

    else if (body.use_entry)
        zx.ir.FunctionView.borrow(program)
    else
        null;

    const nodes: Nodes = .{
        .allocator = allocator,
        .types = .{ .planned = prepared.plan.state.mapping },
        .functions = .{ .planned = prepared.plan.functions.mapping },
        .native_modules = .{ .planned = prepared.plan.natives.mapping },
    };

    frame.materialization.bind(&nodes, program, if (source) |*value| value else null, body.copy_entry_stores, &record);

    input.materialization = &frame.materialization.input;
    input.prepared = prepared;

    const result = generated.executeIn(allocator, &input, &frame) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.InvalidModule,
    };

    const materialized = result.artifact orelse return error.InvalidModule;
    const types = zx.columns.view(zx.ir.TypeTable, materialized.table);
    const origins = zx.columns.view(Origins.Table, materialized.origins);
    const native_modules = zx.columns.view(zx.ir.NativeModuleTable, materialized.natives);
    const functions = zx.columns.view(zx.ir.SignatureTable, materialized.signatures);

    const function = if (materialized.function) |mapped|
        @import("../../artifact.zig").FunctionPublication.Descriptors.function(mapped)

    else
        null;

    const stores: zx.ir.StoreTable = if (materialized.stores) |value| zx.columns.view(zx.ir.StoreTable, value) else .{};
    const surface = frame.materialization.publishedSurface(frame.rows.function_imports, frame.rows.members);

    return .{
        .path = materialized.path,
        .source_digest = record.source_digest,
        .dependencies = frame.rows.dependencies,
        .types = types,
        .nominal_types = origins,
        .exports = surface.exports,
        .constant_exports = surface.constant_exports,
        .constant_imports = surface.constant_imports,
        .type_imports = surface.type_imports,
        .function_imports = surface.function_imports,
        .members = surface.members,
        .functions = functions,
        .native_modules = native_modules,
        .function = function,
        .stores = stores,
    };
}

const Rows = struct {
    function_imports: []Binding = &.{},
    members: []Binding = &.{},
    dependencies: []Record.Import = &.{},
    fn bindings(self: *Rows, allocator: std.mem.Allocator, record: *const Record, entry: anytype) std.mem.Allocator.Error!void {
        const rows = if (entry.member) &self.members else &self.function_imports;

        if (rows.len == 0) {
            rows.* = try allocator.alloc(Binding, if (entry.member) record.reexports.functions.len else record.function_imports.len);
        }

        rows.*[@intCast(entry.row)] = .{
            .name = entry.name,
            .namespace = entry.namespace,
            .id = if (entry.id) |id| @fromBackingInt(id) else null,
            .input_type = if (entry.input_type) |id| @fromBackingInt(id) else null,
            .output_type = if (entry.output_type) |id| @fromBackingInt(id) else null,
            .intrinsic = if (entry.intrinsic) |id| @fromBackingInt(id) else null,
        };
    }

    fn dependency(self: *Rows, allocator: std.mem.Allocator, source: []const Record.Import, entry: anytype) std.mem.Allocator.Error!void {
        if (self.dependencies.len == 0) self.dependencies = try allocator.alloc(Record.Import, source.len);

        const index: usize = @intCast(entry.row);
        var row = source[index];

        row.specifier = entry.specifier;
        row.identity = entry.identity;
        row.names = entry.names;
        row.source_names = entry.source_names;

        if (entry.path) |value| row.target.path = value;

        self.dependencies[index] = row;
    }
};
