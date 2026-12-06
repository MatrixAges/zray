const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const NominalOrigins = @import("../../../modules/nominal_origins.zig");
const ConstantRows = @import("../../constants/input.zig").Rows;
const FunctionImport = @import("../../../modules/function_import.zig");
const ConstructionIndex = @import("../../types/hash_index.zig");

pub const Context = struct {
    allocator: std.mem.Allocator,
    scratch_allocator: ?std.mem.Allocator = null,
    reporter: *zx.Reporter,
    mode: enum { standalone, resolved, project },
    body_scratch: ?*zx.Arena = null,
    base_types: zx.ir.TypeTable,
    base_index: ?*ConstructionIndex = null,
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
const entry = zx.facade.Operation(@import("generated_execution_frontend_facade"), "AnalysisPublishModule", "analysis_publish_module");
const generated = zx.facade.Operation(@import("generated_frontend_modules_facade"), "Analyzer", "analyzer");
const borrow = @import("zx").columns;
const diagnostic = @import("../../../frontend/parse.zig").Diagnostics;
const Input = generated.ValueInput;
const AnalysisContext = zx.facade.DerefOne(@FieldType(Input, "context"));
pub const BaseIndex = zx.facade.DerefOne(@typeInfo(@FieldType(AnalysisContext, "base_index")).optional.child);
const PublishInput = entry.ValueInput;
const EntryInput = zx.facade.DerefOne(@typeInfo(@FieldType(PublishInput, "entry")).optional.child);

fn ptrOrVal(comptime T: type, value: anytype) T {
    return if (comptime @typeInfo(T) == .pointer and @typeInfo(T).pointer.size == .one) value else value.*;
}

fn deref(value: anytype) zx.facade.DerefOne(@TypeOf(value)) {
    return if (comptime @typeInfo(@TypeOf(value)) == .pointer and @typeInfo(@TypeOf(value)).pointer.size == .one) value.* else value;
}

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
    var arena = zx.Arena.init(analyzer.scratch_allocator orelse analyzer.allocator);

    defer arena.deinit();

    const scratch = analyzer.body_scratch orelse &arena;
    const aliases = ir.Export.borrowNames(analyzer.aliases);
    const constants = ConstantRows.borrow(analyzer.constant_imports);
    const imports = FunctionImport.borrowColumns(analyzer.function_imports);
    const stores = zx.memory.borrowReadFields(store_columns, analyzer.store_bindings);
    const Origin = zx.facade.DerefOne(@FieldType(AnalysisContext, "nominal_origin"));

    const origin: Origin = switch (analyzer.origin) {
        .source => |owner| .{ .kind = 0, .owner = owner, .member = "" },
        .native => |owner| .{ .kind = 1, .owner = owner, .member = "" },
        .external => |item| .{ .kind = 2, .owner = item.module, .member = item.member },
    };

    const base_index = if (analyzer.base_index) |index| index.view(BaseIndex) else null;
    const CompleteFunctions = zx.facade.DerefOne(@FieldType(AnalysisContext, "complete_functions"));
    const CompleteExternal = zx.facade.DerefOne(@FieldType(CompleteFunctions, "external"));
    var complete_functions: CompleteFunctions = undefined;
    var complete_external: CompleteExternal = undefined;

    try ir.FunctionTable.bindAlloc(CompleteFunctions, arena.allocator(), &complete_functions, &complete_external, &analyzer.functions);

    const type_base = ir.TypeTable.borrow(zx.facade.DerefOne(@FieldType(AnalysisContext, "type_base")), analyzer.base_types);
    const constant_rows = constants.view(zx.facade.DerefOne(@FieldType(AnalysisContext, "constant_rows")));
    const nominal_base = NominalOrigins.Table.borrow(zx.facade.DerefOne(@FieldType(AnalysisContext, "nominal_base")), analyzer.base_origins);
    const import_columns = imports.bind(zx.facade.DerefOne(@FieldType(AnalysisContext, "import_columns")));
    const native_modules = borrow.columns(zx.facade.DerefOne(@FieldType(AnalysisContext, "native_modules")), analyzer.native_modules);
    const store_bindings = stores.bind(zx.facade.DerefOne(@FieldType(AnalysisContext, "store_bindings")));

    const context: AnalysisContext = .{
        .mode = @fromBackingInt(@backingInt(analyzer.mode)),
        .type_base = ptrOrVal(@FieldType(AnalysisContext, "type_base"), &type_base),
        .base_index = if (base_index) |*index| ptrOrVal(@typeInfo(@FieldType(AnalysisContext, "base_index")).optional.child, index) else null,
        .alias_rows = borrow.pointer(@FieldType(AnalysisContext, "alias_rows"), &aliases),
        .constant_rows = ptrOrVal(@FieldType(AnalysisContext, "constant_rows"), &constant_rows),
        .nominal_base = ptrOrVal(@FieldType(AnalysisContext, "nominal_base"), &nominal_base),
        .nominal_names = analyzer.base_origins.names,
        .nominal_origin = ptrOrVal(@FieldType(AnalysisContext, "nominal_origin"), &origin),
        .import_columns = ptrOrVal(@FieldType(AnalysisContext, "import_columns"), &import_columns),
        .complete_functions = ptrOrVal(@FieldType(AnalysisContext, "complete_functions"), &complete_functions),
        .native_modules = ptrOrVal(@FieldType(AnalysisContext, "native_modules"), &native_modules),
        .store_bindings = ptrOrVal(@FieldType(AnalysisContext, "store_bindings"), &store_bindings),
        .store_type_count = analyzer.store_type_count,
    };

    const input: Input = .{
        .bytes = source,
        .source_text = source,
        .file_name = file_name,
        .syntax = borrow.pointer(@FieldType(Input, "syntax"), syntax),
        .context = ptrOrVal(@FieldType(Input, "context"), &context),
        .borrow_body = analyzer.body_scratch != null,
    };

    const output = generated.executeCanonical(scratch.allocator(), input) catch |err| switch (err) {
        error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
        else => return analyzer.reporter.fail(.contract, .{ .start = 0, .end = 0 }, try std.fmt.allocPrint(analyzer.allocator, "internal compiler error: generated analyzer failed with {s}", .{@errorName(err)})),
    };

    if (output.analysis.diagnostic) |issue| return diagnostic.report(analyzer.allocator, analyzer.reporter, issue);

    const table = @import("../../semantic/merging/commit.zig");
    const allocator = analyzer.allocator;

    if (output.prefix_publication) |plan| {
        analyzer.types.* = try table.snapshotPlan(allocator, plan);

        try analyzer.origins.copyValidated(analyzer.types.view(), analyzer.base_origins);
    }

    try table.commitPlan(allocator, analyzer.types, &analyzer.origins.items, output.type_publication.?);
    if (output.index_update) |update| if (analyzer.base_index) |index| try index.apply(analyzer.scratch_allocator orelse allocator, update.refreshed, update.rows);

    const initializers = if (finish) |request| request.initializers else &.{};
    const column = zx.memory.borrowReadColumn(ir.FunctionId, "function", initializers);

    const module_entry: ?EntryInput = if (finish != null) .{
        .base_count = analyzer.functions.count(),
        .declared = syntax.function_name != null,
        .resolved = analyzer.mode == .resolved,
        .native_modules = borrow.pointer(@FieldType(EntryInput, "native_modules"), &native_modules),
        .initializers = borrow.pointer(@FieldType(EntryInput, "initializers"), &column),
    } else null;

    const publication: PublishInput = .{
        .analysis = borrow.pointer(@FieldType(PublishInput, "analysis"), if (comptime @typeInfo(@TypeOf(output.analysis)) == .pointer) output.analysis else &output.analysis),
        .file_name = file_name,
        .borrow_body = input.borrow_body,
        .entry = if (module_entry) |*value| ptrOrVal(@typeInfo(@FieldType(PublishInput, "entry")).optional.child, value) else null,
    };

    const published = entry.executeCanonical(allocator, publication) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
        else => unreachable,
    };

    const body = try interface.bodyView(allocator, published.body);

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
        .contracts = if (published.contracts) |rows| try borrow.viewAlloc(ir.ContractTable, analyzer.allocator, deref(rows), false) else .{},
        .exports = try interface.exportRows(analyzer.allocator, published.exports),
        .constant_exports = if (published.constants) |rows| try interface.constantRows(analyzer.allocator, rows) else &.{},
        .type_only = output.analysis.type_only,
    } };

    if (published.entry) |plan| {
        const program = &result.program;

        program.functions = analyzer.functions;
        program.native_modules = if (plan.native_modules) |modules| borrow.columns(ir.NativeModuleTable, deref(modules)) else analyzer.native_modules;

        if (plan.registration) |registration| {
            const rows = try borrow.viewAlloc(ir.FunctionTable, analyzer.allocator, deref(registration.functions), false);

            if (rows.control.len == 1) @constCast(rows.control)[0] = body.control.control;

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
    pub fn bodyView(allocator: std.mem.Allocator, result: anytype) std.mem.Allocator.Error!Body {
        const control: *const ir.ControlTable = if (comptime @typeInfo(@TypeOf(result.control)) == .pointer)
            columns.pointer(*const ir.ControlTable, result.control)

        else blk: {
            const ptr = try allocator.create(ir.ControlTable);

            ptr.* = columns.columns(ir.ControlTable, result.control);

            break :blk ptr;
        };

        return .{
            .symbols = columns.columns(ir.SymbolTable, deref(result.symbols)),
            .expressions = columns.columns(ir.ExpressionTable, deref(result.expressions)),
            .stores = columns.columns(ir.StoreTable, deref(result.stores)),
            .control = .{
                .control = control,
                .root = if (result.root) |id| @fromBackingInt(id) else null,
            },
        };
    }
};
