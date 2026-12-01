const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const NominalOrigins = @import("../../../modules/nominal_origins.zig");
const ConstantRows = @import("../../constants/input.zig").Rows;
const FunctionImport = @import("../../../modules/function_import.zig");

pub const Context = struct {
    allocator: std.mem.Allocator,
    reporter: *zx.Reporter,
    mode: enum { standalone, resolved, project },
    body_scratch: ?*zx.Arena = null,
    base_types: zx.ir.TypeTable,
    base_origins: NominalOrigins.Table,
    native_modules: zx.ir.NativeModuleTable = .{},
    types: *zx.ir.TypeStorage,
    origins: *NominalOrigins,
    origin: NominalOrigins.Origin,
    aliases: []const zx.ir.Export = &.{},
    constant_imports: []const zx.ir.Constant = &.{},
    functions: zx.ir.FunctionTable = .{},
    function_imports: []const FunctionImport = &.{},
    store_bindings: []const @import("../../analyze.zig").StoreBinding = &.{},
    store_type_count: usize = 0,
};

const store_columns = .{
    .handles = "handle",
    .paths = "path",
    .type_names = "type_name",
    .type_ids = "type_id",
    .readable = "readable",
    .writable = "writable",
};

const interface = Published;
const entry = @import("generated_analysis_publish_module");
const generated = @import("generated_analyzer");
const borrow = @import("zx").columns;
const diagnostic = @import("../../../frontend/parse.zig").Diagnostics;
const Input = std.meta.Child(generated.Input);
const AnalysisContext = std.meta.Child(@FieldType(Input, "context"));
const PublishInput = std.meta.Child(entry.Input);
const EntryInput = std.meta.Child(@typeInfo(@FieldType(PublishInput, "entry")).optional.child);

pub const Entry = struct {
    initializers: []const @import("../../../modules/compiled.zig").StoreInitializer,
    verified: ?ir.FunctionTable,
};

pub const Analysis = struct {
    program: ir.Program,
    entry: ?ir.FunctionId = null,
    suffix: ?*const ir.FunctionTable = null,
};

pub fn analyze(analyzer: *Context, source: []const u8, syntax: anytype, file_name: []const u8, finish: ?Entry) zx.Error!Analysis {
    var arena = zx.Arena.init(analyzer.allocator);

    defer arena.deinit();

    const scratch = analyzer.body_scratch orelse &arena;
    const aliases = ir.Export.borrowNames(analyzer.aliases);
    const constants = ConstantRows.borrow(analyzer.constant_imports);
    const imports = FunctionImport.borrowColumns(analyzer.function_imports);
    const stores = zx.memory.borrowReadFields(store_columns, analyzer.store_bindings);
    const Origin = std.meta.Child(@FieldType(AnalysisContext, "nominal_origin"));

    const origin: Origin = switch (analyzer.origin) {
        .source => |owner| .{ .kind = 0, .owner = owner, .member = "" },
        .native => |owner| .{ .kind = 1, .owner = owner, .member = "" },
        .external => |item| .{ .kind = 2, .owner = item.module, .member = item.member },
    };

    const context: AnalysisContext = .{
        .mode = @fromBackingInt(@backingInt(analyzer.mode)),
        .type_base = &ir.TypeTable.borrow(std.meta.Child(@FieldType(AnalysisContext, "type_base")), analyzer.base_types),
        .alias_rows = borrow.pointer(@FieldType(AnalysisContext, "alias_rows"), &aliases),
        .constant_rows = &constants.view(std.meta.Child(@FieldType(AnalysisContext, "constant_rows"))),
        .nominal_base = &NominalOrigins.Table.borrow(std.meta.Child(@FieldType(AnalysisContext, "nominal_base")), analyzer.base_origins),
        .nominal_names = analyzer.base_origins.names,
        .nominal_origin = &origin,
        .import_columns = &imports.bind(std.meta.Child(@FieldType(AnalysisContext, "import_columns"))),
        .complete_functions = &borrow.view(std.meta.Child(@FieldType(AnalysisContext, "complete_functions")), analyzer.functions),
        .native_modules = &borrow.columns(std.meta.Child(@FieldType(AnalysisContext, "native_modules")), analyzer.native_modules),
        .store_bindings = &stores.bind(std.meta.Child(@FieldType(AnalysisContext, "store_bindings"))),
        .store_type_count = analyzer.store_type_count,
    };

    const input: Input = .{
        .bytes = source,
        .source_text = source,
        .file_name = file_name,
        .syntax = borrow.pointer(@FieldType(Input, "syntax"), syntax),
        .context = &context,
        .borrow_body = analyzer.body_scratch != null,
    };

    const output = generated.executeIn(scratch.allocator(), &input) catch |err| switch (err) {
        error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
        else => return analyzer.reporter.fail(.contract, .{ .start = 0, .end = 0 }, try std.fmt.allocPrint(analyzer.allocator, "internal compiler error: generated analyzer failed with {s}", .{@errorName(err)})),
    };

    if (output.analysis.diagnostic) |issue| return diagnostic.report(analyzer.allocator, analyzer.reporter, issue);

    const table = @import("../../semantic/merging/commit.zig");
    const allocator = analyzer.allocator;

    if (output.borrow_prefix) |borrowed| {
        // The resolved project's type names outlive this program.
        analyzer.types.* = try if (borrowed) table.columns(allocator, analyzer.base_types) else table.storage(allocator, analyzer.base_types);

        try analyzer.origins.copyValidated(analyzer.types.view(), analyzer.base_origins);
    }

    try table.commitPlan(allocator, analyzer.types, &analyzer.origins.items, output.type_publication.?);

    const initializers = if (finish) |request| request.initializers else &.{};
    const column = zx.memory.borrowReadColumn(ir.FunctionId, "function", initializers);

    const module_entry: ?EntryInput = if (finish != null) .{
        .base_count = analyzer.functions.count(),
        .declared = syntax.function_name != null,
        .resolved = analyzer.mode == .resolved,
        .native_modules = borrow.pointer(@FieldType(EntryInput, "native_modules"), context.native_modules),
        .initializers = borrow.pointer(@FieldType(EntryInput, "initializers"), &column),
    } else null;

    const publication: PublishInput = .{
        .analysis = borrow.pointer(@FieldType(PublishInput, "analysis"), output.analysis),
        .file_name = file_name,
        .borrow_body = input.borrow_body,
        .entry = if (module_entry) |*value| value else null,
    };

    const published = entry.executeIn(allocator, &publication) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
        else => unreachable,
    };

    const body = interface.bodyView(published.body);

    var result: Analysis = .{ .program = .{
        .file_name = published.file_name,
        .types = if (analyzer.body_scratch == null) analyzer.types.view() else .{},
        .input_type = @fromBackingInt(output.analysis.input_type),
        .output_type = @fromBackingInt(output.analysis.output_type),
        .output_ownership = @fromBackingInt(@backingInt(output.analysis.output_ownership)),
        .symbols = body.symbols,
        .expressions = body.expressions,
        .body = body.control,
        .stores = body.stores,
        .contracts = if (published.contracts) |rows| borrow.columns(ir.ContractTable, rows.*) else .{},
        .exports = try interface.exportRows(analyzer.allocator, published.exports),
        .constant_exports = if (published.constants) |rows| try interface.constantRows(analyzer.allocator, rows) else &.{},
        .type_only = output.analysis.type_only,
    } };

    if (published.entry) |plan| {
        const program = &result.program;

        program.functions = analyzer.functions;
        program.native_modules = if (plan.native_modules) |modules| borrow.columns(ir.NativeModuleTable, modules.*) else analyzer.native_modules;

        if (plan.registration) |registration| {
            const rows = borrow.columns(ir.FunctionTable, registration.functions.*);

            if (registration.split) {
                const suffix = try allocator.create(ir.FunctionTable);

                suffix.* = rows;
                result.suffix = suffix;
            } else program.functions = rows;
        }

        const checks = @import("../../../ir/validate.zig");

        if (checks.internal) if (finish.?.verified) |verified| {
            var temporary = std.heap.ArenaAllocator.init(allocator);

            defer temporary.deinit();

            var checked = program.*;

            if (result.suffix) |rows| checked.functions = try @import("../../../modules/link/function_table.zig").join(temporary.allocator(), program.functions, rows.*);
            if (try checks.validateExtending(temporary.allocator(), checked, verified)) |issue| return analyzer.reporter.fail(issue.code, issue.span, issue.message);
        };

        if (plan.diagnostic) |issue| return diagnostic.report(allocator, analyzer.reporter, issue);
        if (plan.forwarded) |forwarded| try @import("../../../modules/function_body.zig").applyForward(allocator, program, forwarded);

        result.entry = if (plan.entry) |id| @fromBackingInt(id) else null;
    }

    return result;
}

pub const Published = struct {
    const columns = zx.columns;

    pub fn exportRows(allocator: std.mem.Allocator, rows: anytype) std.mem.Allocator.Error![]const zx.ir.Export {
        return columns.bridge([]const ir.Export, allocator, rows);
    }
    pub fn constantRows(allocator: std.mem.Allocator, output: anytype) std.mem.Allocator.Error![]const zx.ir.Constant {
        if (!output.valid) unreachable;
        if (output.rows.len == 0) return &.{};

        const result = try allocator.alloc(zx.ir.Constant, output.rows.len);

        for (output.rows, result) |row, *slot| {
            slot.* = .{
                .name = row.name,
                .type_id = @fromBackingInt(row.type_id),
                .value = @import("../../constants/input.zig").view(row),
            };
        }

        return result;
    }
    const Body = struct {
        symbols: ir.SymbolTable,
        expressions: ir.ExpressionTable,
        stores: ir.StoreTable,
        control: ir.ControlBody,
    };
    const BodyOptions = struct {
        values_only: bool,
        file_name: []const u8,
        native_modules: ir.NativeModuleTable,
        borrow_native_modules: bool,
    };
    const PublishedBody = struct {
        body: Body,
        file_name: []const u8,
        native_modules: ?ir.NativeModuleTable,
    };
    pub fn body(allocator: std.mem.Allocator, source: anytype, options: BodyOptions) std.mem.Allocator.Error!PublishedBody {
        const rule = @import("generated_analysis_publish_body");
        const Value = @typeInfo(@TypeOf(rule.executeValue)).@"fn".param_types[1].?;
        const Native = std.meta.Child(@FieldType(Value, "native_modules"));
        const native = columns.columns(Native, options.native_modules);

        const result = rule.executeValue(allocator, .{
            .body = columns.borrow(@FieldType(Value, "body"), source),
            .values_only = options.values_only,
            .file_name = options.file_name,
            .native_modules = &native,
            .borrow_native_modules = options.borrow_native_modules,
        }) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
            else => unreachable,
        };

        return .{
            .body = bodyView(result.body),
            .file_name = result.file_name,
            .native_modules = if (result.native_modules) |modules| columns.view(ir.NativeModuleTable, modules) else null,
        };
    }

    pub fn bodyView(result: anytype) Body {
        return .{
            .symbols = columns.columns(ir.SymbolTable, result.symbols.*),
            .expressions = columns.columns(ir.ExpressionTable, result.expressions.*),
            .stores = columns.columns(ir.StoreTable, result.stores.*),
            .control = .{
                .control = columns.pointer(*const ir.ControlTable, result.control),
                .root = if (result.root) |id| @fromBackingInt(id) else null,
            },
        };
    }
};
