const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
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
constants: @import("../../../analysis/constants/input.zig").Pair(Constants),
input: Input,

fn bind(self: *Self, analysis: *const Analysis.Result, record: *const Record) void {
    const program = &analysis.value.ir;

    self.view.init(record.*);

    self.table = ir.TypeTable.borrow(std.meta.Child(@FieldType(Source, "table")), program.types);
    self.origins = Origins.Table.borrow(std.meta.Child(@FieldType(Input, "origins")), analysis.nominal_types);
    self.functions = borrow.view(@TypeOf(self.functions), program.functions);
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

fn borrowBody(comptime Body: type, program: *const ir.Program) Body {
    return .{
        .input_type = @backingInt(program.input_type),
        .output_type = @backingInt(program.output_type),
        .symbols = borrow.pointer(@FieldType(Body, "symbols"), &program.symbols),
        .expressions = borrow.pointer(@FieldType(Body, "expressions"), &program.expressions),
        .contracts = borrow.pointer(@FieldType(Body, "contracts"), &program.contracts),
        .stores = borrow.pointer(@FieldType(Body, "stores"), &program.stores),
        .ownership = @fromBackingInt(@intCast(@backingInt(program.output_ownership))),
        .store_mode = @fromBackingInt(@intCast(@backingInt(program.store_mode))),
        .control = borrow.pointer(@FieldType(Body, "control"), program.body.control),
        .root = if (program.body.root) |id| @backingInt(id) else null,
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
            self.constants = zx.columns.view(ColumnsView, zx.memory.borrowReadColumn(ir.TypeId, "type_id", record.constant_exports));
            self.constant_imports = zx.columns.view(ColumnsView, zx.memory.borrowReadColumn(ir.TypeId, "type_id", record.constant_imports));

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

pub const Materialization = struct {
    const surfaces = @import("../surface.zig");
    const memory = zx.memory;
    const MaterializationInput = std.meta.Child(@FieldType(std.meta.Child(generated.Input), "materialization"));
    const Surface = std.meta.Child(@FieldType(MaterializationInput, "surface"));
    const Dependencies = std.meta.Child(@FieldType(MaterializationInput, "dependencies"));

    exported: surfaces.Publication(std.meta.Child(@FieldType(Surface, "exported"))),
    imported: surfaces.Publication(std.meta.Child(@FieldType(Surface, "imported"))),
    imports: surfaces.BindingPublication(std.meta.Child(@FieldType(Surface, "function_imports"))),
    members: surfaces.BindingPublication(std.meta.Child(@FieldType(Surface, "members"))),
    dependencies: DependencyInput,
    surface: Surface,
    input: MaterializationInput,
    pub fn bind(self: *Materialization, record: *const Record) void {
        self.exported.init(record.exports, record.constant_exports, .{ .mapped = &.{} });
        self.imported.init(record.type_imports, record.constant_imports, .{ .mapped = &.{} });
        self.imports.init(record.function_imports);
        self.members.init(record.reexports.functions);
        self.dependencies.init(record.imports);

        self.surface = .{ .exported = &self.exported.input, .imported = &self.imported.input, .function_imports = &self.imports.input, .members = &self.members.input };

        self.input = .{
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
    scratch: std.mem.Allocator,
    pub fn zxScratchBacking(self: *const Frame) std.mem.Allocator {
        return self.scratch;
    }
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

    var frame: Frame = .{ .record = &record, .allocator = allocator, .scratch = scratch };

    frame.materialization.bind(&record);

    const input: std.meta.Child(generated.Input) = .{
        .preparation = &preparation.input,
        .materialization = &frame.materialization.input,
        .max_offset = std.math.maxInt(usize),
    };

    const result = generated.executeIn(allocator, &input, &frame) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.InvalidModule,
    };

    const materialized = result.artifact orelse return switch (result.status) {
        .MissingOrigin => error.MissingNominalOrigin,
        else => error.InvalidModule,
    };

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
