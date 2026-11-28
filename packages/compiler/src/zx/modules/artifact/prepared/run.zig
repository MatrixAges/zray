const std = @import("std");
const ir = @import("zx").ir;
const Analysis = @import("../../../analysis/analyze.zig");
const Record = @import("../../module_record.zig");
const Origins = @import("../../nominal_origins.zig");
const Error = @import("../../artifact.zig").Error;
const borrow = @import("../../../ir/canonical/borrow.zig");
const generated = @import("generated_artifact_extract");
const names = @import("../../../ir/canonical/validation/names/view.zig");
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
pub fn bind(self: *Self, temporary: std.mem.Allocator, analysis: *const Analysis.Result, record: *const Record) Error!void {
    _ = temporary;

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
        export_rows: names.Rows,
        import_rows: names.Rows,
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
            self.export_rows = names.borrow(record.exports);
            self.import_rows = names.borrow(record.type_imports);
            self.exports = names.view(Aliases, &self.export_rows);
            self.imports = names.view(Aliases, &self.import_rows);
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
    const zx = @import("zx");
    const Nodes = @import("../nodes.zig");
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
