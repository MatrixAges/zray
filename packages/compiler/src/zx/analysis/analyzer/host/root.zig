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
    retain_body_scratch: bool = true,
    base_types: zx.ir.TypeTable,
    base_index: ?*ConstructionIndex = null,
    readonly_base_index: ?*const ConstructionIndex = null,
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
    generator_modules: []const @import("../../../modules/project.zig").GeneratorModule = &.{},
    generator_imports: []const @import("../../../modules/project.zig").GeneratorImport = &.{},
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
const AnalysisContext = @FieldType(Input, "context");
pub const BaseIndex = @typeInfo(@FieldType(AnalysisContext, "base_index")).optional.child;
const PublishInput = entry.ValueInput;
const EntryInput = @typeInfo(@FieldType(PublishInput, "entry")).optional.child;

pub const Entry = struct {
    initializers: []const @import("../../../modules/compiled.zig").StoreInitializer,
    verified: ?ir.FunctionTable,
};

pub const Analysis = struct {
    program: ir.Program,
    entry: ?ir.FunctionId = null,
    suffix: ?*const ir.FunctionTable = null,
    generator_constants: []const ir.Constant = &.{},
    named_exports: []const FunctionImport = &.{},
};

pub fn analyze(analyzer: *Context, source: []const u8, syntax: anytype, file_name: []const u8, finish: ?Entry) zx.Error!Analysis {
    var arena = zx.Arena.init(analyzer.scratch_allocator orelse analyzer.allocator);

    defer arena.deinit();

    const scratch = analyzer.body_scratch orelse &arena;
    const aliases = ir.Export.borrowNames(analyzer.aliases);
    const constants = ConstantRows.borrow(analyzer.constant_imports);
    const imports = FunctionImport.borrowColumns(analyzer.function_imports);
    const stores = zx.memory.borrowReadFields(store_columns, analyzer.store_bindings);
    const Origin = @FieldType(AnalysisContext, "nominal_origin");

    const origin: Origin = switch (analyzer.origin) {
        .source => |owner| .{ .kind = 0, .owner = owner, .member = "" },
        .native => |owner| .{ .kind = 1, .owner = owner, .member = "" },
        .external => |item| .{ .kind = 2, .owner = item.module, .member = item.member },
    };

    const base_index = if (analyzer.base_index) |index| index.view(BaseIndex) else if (analyzer.readonly_base_index) |index| index.view(BaseIndex) else null;
    const CompleteFunctions = @FieldType(AnalysisContext, "complete_functions");
    const CompleteExternal = @FieldType(CompleteFunctions, "external");
    var complete_functions: CompleteFunctions = undefined;
    var complete_external: CompleteExternal = undefined;

    ir.FunctionTable.bind(CompleteFunctions, &complete_functions, &complete_external, &analyzer.functions);

    const type_base = ir.TypeTable.borrow(@FieldType(AnalysisContext, "type_base"), analyzer.base_types);
    const constant_rows = constants.view(@FieldType(AnalysisContext, "constant_rows"));
    const nominal_base = NominalOrigins.Table.borrow(@FieldType(AnalysisContext, "nominal_base"), analyzer.base_origins);
    const import_columns = imports.bind(@FieldType(AnalysisContext, "import_columns"));
    const native_modules = borrow.columns(@FieldType(AnalysisContext, "native_modules"), analyzer.native_modules);
    const store_bindings = stores.bind(@FieldType(AnalysisContext, "store_bindings"));
    const ExtGen = std.meta.Elem(@FieldType(AnalysisContext, "generator_modules"));
    var gen_mods: []ExtGen = &.{};
    var gen_names: []const []const u8 = &.{};
    var gen_targets: []const u32 = &.{};

    if (analyzer.generator_imports.len != 0 and analyzer.generator_modules.len != 0) {
        const scratch_alloc = arena.allocator();
        const mod_buf = try scratch_alloc.alloc(ExtGen, analyzer.generator_modules.len);

        for (analyzer.generator_modules, mod_buf) |m, *slot| slot.* = try marshalGenMod(scratch_alloc, ExtGen, m);

        gen_mods = mod_buf;

        gen_names, gen_targets = try marshalGenImports(scratch_alloc, analyzer.generator_imports);
    }

    const context: AnalysisContext = .{
        .mode = @fromBackingInt(@backingInt(analyzer.mode)),
        .type_base = type_base,
        .base_index = base_index,
        .alias_rows = borrow.pointer(@FieldType(AnalysisContext, "alias_rows"), &aliases),
        .constant_rows = constant_rows,
        .nominal_base = nominal_base,
        .nominal_names = analyzer.base_origins.names,
        .nominal_origin = origin,
        .import_columns = import_columns,
        .complete_functions = complete_functions,
        .native_modules = native_modules,
        .store_bindings = store_bindings,
        .store_type_count = analyzer.store_type_count,
        .generator_modules = gen_mods,
        .gen_import_names = gen_names,
        .gen_import_targets = gen_targets,
    };

    const input: Input = .{
        .bytes = source,
        .source_text = source,
        .file_name = file_name,
        .syntax = borrow.pointer(@FieldType(Input, "syntax"), syntax),
        .context = context,
        .borrow_body = analyzer.body_scratch != null,
    };

    const output = generated.executeCanonical(scratch.allocator(), input) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory => return error.OutOfMemory,
        error.IntegerOverflow, error.Overflow, error.TableFull => return error.InternalOverflow,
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
        .analysis = borrow.pointer(@FieldType(PublishInput, "analysis"), &output.analysis),
        .file_name = file_name,
        .borrow_body = input.borrow_body and analyzer.retain_body_scratch,
        .entry = module_entry,
    };

    const published = entry.executeCanonical(allocator, publication) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Overflow, error.IntegerOverflow, error.TableFull => return error.InternalOverflow,
        else => unreachable,
    };

    const body = try interface.bodyView(allocator, published.body);

    var result: Analysis = .{
        .program = .{
            .file_name = published.file_name,
            .types = if (analyzer.body_scratch == null) analyzer.types.view() else .{},
            .input_type = @fromBackingInt(output.analysis.input_type),
            .output_type = @fromBackingInt(output.analysis.output_type),
            .output_ownership = @fromBackingInt(@backingInt(output.analysis.output_ownership)),
            .mut_mask = output.analysis.mut_mask,
            .symbols = body.symbols,
            .expressions = body.expressions,
            .body = body.control,
            .stores = body.stores,
            .contracts = if (published.contracts) |rows| borrow.view(ir.ContractTable, rows) else .{},
            .exports = try interface.exportRows(analyzer.allocator, published.exports),
            .constant_exports = if (published.constants) |rows| try interface.constantRows(analyzer.allocator, rows) else &.{},
            .c_exports = try interface.cExportRows(allocator, output.analysis.c_exports),
            .type_only = output.analysis.type_only,
        },
        .named_exports = try interface.namedExportRows(allocator, output.analysis.named_exports),
    };

    if (published.entry) |plan| {
        const program = &result.program;

        program.functions = analyzer.functions;
        program.native_modules = if (plan.native_modules) |modules| borrow.columns(ir.NativeModuleTable, modules) else analyzer.native_modules;

        if (plan.registration) |registration| {
            const rows = borrow.view(ir.FunctionTable, registration.functions);

            if (registration.split) {
                const suffix = try allocator.create(ir.FunctionTable);

                suffix.* = rows;
                result.suffix = suffix;
            } else if (analyzer.functions.count() != 0) {
                program.functions = try @import("../../../modules/link/function_table.zig").join(allocator, analyzer.functions, rows);
            } else program.functions = rows;
        }

        const checks = @import("../../../ir/validate.zig");

        if (checks.internal) if (finish.?.verified) |verified| {
            var temporary = std.heap.ArenaAllocator.init(allocator);

            defer temporary.deinit();

            var checked = program.*;

            // The generator signature belongs to consumer fusion, not to an executable entry.
            if (syntax.generator and checked.type_only) {
                const void_type = @import("../../types.zig").scalarId(.void);

                checked.input_type = void_type;
                checked.output_type = void_type;
            }

            if (checked.c_exports.len != 0 and checked.types.kinds.len == 0) checked.types = analyzer.types.view();
            if (result.suffix) |rows| checked.functions = try @import("../../../modules/link/function_table.zig").join(temporary.allocator(), program.functions, rows.*);
            if (try checks.validateExtending(temporary.allocator(), checked, verified)) |issue| return analyzer.reporter.fail(issue.code, issue.span, issue.message);
        };

        if (plan.diagnostic) |issue| return diagnostic.report(allocator, analyzer.reporter, issue);
        if (plan.forwarded) |forwarded| try @import("../../../modules/function_body.zig").applyForward(allocator, program, forwarded);

        result.entry = if (plan.entry) |id| @fromBackingInt(id) else null;
    } else if (published.private_functions) |privates| {
        result.program.functions = borrow.view(ir.FunctionTable, privates);
    }

    if (syntax.generator) if (output.analysis.constant_scope) |scope| {
        result.generator_constants = try copyGenConstants(allocator, scope);
    };

    return result;
}

fn marshalGenImports(allocator: std.mem.Allocator, items: []const @import("../../../modules/project.zig").GeneratorImport) std.mem.Allocator.Error!struct { []const []const u8, []const u32 } {
    const names = try allocator.alloc([]const u8, items.len);
    const targets = try allocator.alloc(u32, items.len);

    for (items, names, targets) |item, *n, *t| {
        n.* = item.name;
        t.* = item.module_idx;
    }

    return .{ names, targets };
}

fn marshalGenMod(allocator: std.mem.Allocator, comptime ExtGen: type, m: @import("../../../modules/project.zig").GeneratorModule) std.mem.Allocator.Error!ExtGen {
    const PrivRow = std.meta.Elem(@FieldType(ExtGen, "private_bindings"));
    const Holder = struct { aliases: @TypeOf(ir.Export.borrowNames(m.aliases)), constants: ConstantRows, imports: FunctionImport.Columns };
    const h = try allocator.create(Holder);

    h.* = .{ .aliases = ir.Export.borrowNames(m.aliases), .constants = ConstantRows.borrow(m.constants), .imports = FunctionImport.borrowColumns(m.function_imports) };
    const privs = try allocator.alloc(PrivRow, m.privates.len);

    for (m.privates, privs) |*p, *slot| slot.* = p.borrow(PrivRow);

    const g_names, const g_targets = try marshalGenImports(allocator, m.generator_imports);

    return .{
        .path = m.path,
        .bytes = m.bytes,
        .syntax = switch (m.parsed.result.*) {
            .native => |*r| borrow.pointer(@FieldType(ExtGen, "syntax"), &r.value.parsed.output),
            .indexed => |*r| borrow.pointer(@FieldType(ExtGen, "syntax"), &r.output),
        },
        .input_type = @backingInt(m.input_type),
        .element_type = @backingInt(m.element_type),
        .alias_rows = borrow.pointer(@FieldType(ExtGen, "alias_rows"), &h.aliases),
        .constant_rows = h.constants.view(@FieldType(ExtGen, "constant_rows")),
        .import_columns = h.imports.bind(@FieldType(ExtGen, "import_columns")),
        .private_bindings = privs,
        .gen_import_names = g_names,
        .gen_import_targets = g_targets,
    };
}

fn copyGenConstants(allocator: std.mem.Allocator, scope: anytype) std.mem.Allocator.Error![]const ir.Constant {
    if (scope.names.len == 0) return &.{};

    const rows = try allocator.alloc(ir.Constant, scope.names.len);

    for (scope.names, scope.values, rows) |name, row, *slot| slot.* = try Published.ownedConstant(allocator, name, row);

    return rows;
}

pub const Published = struct {
    const columns = zx.columns;

    pub fn exportRows(allocator: std.mem.Allocator, rows: anytype) std.mem.Allocator.Error![]const zx.ir.Export {
        return columns.bridge([]const ir.Export, allocator, rows);
    }
    pub fn exportRowsOwned(allocator: std.mem.Allocator, rows: anytype) std.mem.Allocator.Error![]const ir.Export {
        const result = try allocator.alloc(ir.Export, rows.len);

        for (rows, result) |row, *slot| {
            slot.* = .{ .name = try allocator.dupe(u8, row.name), .type_id = @fromBackingInt(row.type_id) };
        }

        return result;
    }
    pub fn cExportRows(allocator: std.mem.Allocator, rows: anytype) std.mem.Allocator.Error![]const ir.CExport {
        if (rows.len == 0) return &.{};

        const out = try allocator.alloc(ir.CExport, rows.len);

        for (rows, out) |ce, *slot| {
            const pnames = try allocator.alloc([]const u8, ce.param_names.len);

            for (ce.param_names, pnames) |pn, *dst| dst.* = try allocator.dupe(u8, pn);

            const ptypes = try allocator.alloc(ir.TypeId, ce.param_types.len);

            for (ce.param_types, ptypes) |pt, *dst| dst.* = @fromBackingInt(pt);

            slot.* = .{
                .symbol_name = try allocator.dupe(u8, ce.symbol_name),
                .function_id = @fromBackingInt(ce.function_id),
                .param_names = pnames,
                .param_types = ptypes,
                .return_type = @fromBackingInt(ce.return_type),
                .convention = .c,
            };
        }

        return out;
    }
    pub fn namedExportRows(allocator: std.mem.Allocator, rows: anytype) std.mem.Allocator.Error![]const FunctionImport {
        if (rows.len == 0) return &.{};

        const out = try allocator.alloc(FunctionImport, rows.len);

        for (rows, out) |row, *slot| {
            slot.* = .{
                .name = try allocator.dupe(u8, row.name),
                .id = @fromBackingInt(row.function_id),
                .input_type = @fromBackingInt(row.input_type),
                .output_type = @fromBackingInt(row.output_type),
                .mut_mask = row.mut_mask,
            };
        }

        return out;
    }
    pub fn constantRows(allocator: std.mem.Allocator, output: anytype) std.mem.Allocator.Error![]const zx.ir.Constant {
        if (!output.valid) unreachable;
        if (output.rows.len == 0) return &.{};

        const result = try allocator.alloc(zx.ir.Constant, output.rows.len);
        const input = @import("../../constants/input.zig");

        for (output.rows, result) |row, *slot| {
            slot.* = .{
                .name = row.name,
                .type_id = @fromBackingInt(row.type_id),
                .value = try input.viewAlloc(allocator, row, false),
            };
        }

        return result;
    }
    pub fn ownedConstant(allocator: std.mem.Allocator, name: []const u8, row: anytype) std.mem.Allocator.Error!ir.Constant {
        const input = @import("../../constants/input.zig");

        return .{
            .name = try allocator.dupe(u8, name),
            .type_id = @fromBackingInt(row.type_id),
            .value = try input.viewAlloc(allocator, row, true),
        };
    }
    pub fn constantRowsOwned(allocator: std.mem.Allocator, output: anytype) std.mem.Allocator.Error![]const zx.ir.Constant {
        if (!output.valid) unreachable;

        const result = try allocator.alloc(ir.Constant, output.rows.len);

        for (output.rows, result) |row, *slot| slot.* = try ownedConstant(allocator, row.name, row);

        return result;
    }
    const Body = struct {
        symbols: ir.SymbolTable,
        expressions: ir.ExpressionTable,
        stores: ir.StoreTable,
        control: ir.ControlBody,
    };
    pub fn bodyView(allocator: std.mem.Allocator, result: anytype) std.mem.Allocator.Error!Body {
        const control = try allocator.create(ir.ControlTable);

        control.* = columns.columns(ir.ControlTable, result.control);

        return .{
            .symbols = columns.columns(ir.SymbolTable, result.symbols),
            .expressions = columns.columns(ir.ExpressionTable, result.expressions),
            .stores = columns.columns(ir.StoreTable, result.stores),
            .control = .{
                .control = control,
                .root = if (result.root) |id| @fromBackingInt(id) else null,
            },
        };
    }
};
