const std = @import("std");
const zx = @import("zx");
const model = Abi;
const ir = zx.ir;
const NominalOrigins = @import("../../../modules/nominal_origins.zig");
const type_batch = @import("../../types/resolve.zig").Batch;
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

pub fn analyze(analyzer: *Context, source: []const u8, syntax: anytype, file_name: []const u8) zx.Error!zx.ir.Program {
    const view = borrow.pointer(@FieldType(model.Input, "syntax"), syntax);

    if (analyzer.body_scratch) |scratch| return run(analyzer, scratch, source, view, null, file_name);

    var arena = zx.Arena.init(analyzer.allocator);

    defer arena.deinit();

    return run(analyzer, &arena, source, view, null, file_name);
}

pub fn analyzeNative(analyzer: *Context, source: []const u8, program: zx.ast.Program, file_name: []const u8) zx.Error!zx.ir.Program {
    var arena = zx.Arena.init(analyzer.allocator);

    defer arena.deinit();

    const input = try @import("native/root.zig").convert(.full, arena.allocator(), program);

    return run(analyzer, &arena, source, input.syntax, input.native, file_name);
}

fn run(analyzer: *Context, arena: *zx.Arena, source: []const u8, syntax: @FieldType(model.Input, "syntax"), native: @FieldType(model.Input, "native"), file_name: []const u8) zx.Error!zx.ir.Program {
    const prepared = PreparedInput.init(analyzer);
    const aliases = type_batch.viewAliasRows(model.Aliases, &prepared.aliases);
    const constants = prepared.constants.view(model.Constants);
    const columns = prepared.imports.bind(model.ImportColumns);
    const imports: model.FunctionImports = .{ .columns = &columns, .locals = &.{}, .count = columns.count };
    const stores = prepared.stores.bind(model.StoreBindings);
    const context = prepared.context(analyzer, &aliases, &constants, &imports, &stores);

    const input = model.Input{
        .bytes = source,
        .source_text = source,
        .file_name = file_name,
        .syntax = syntax,
        .native = native,
        .context = &context,
    };

    const output = generated.executeIn(arena.allocator(), &input) catch |err| switch (err) {
        error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
        else => return analyzer.reporter.fail(.contract, .{ .start = 0, .end = 0 }, try std.fmt.allocPrint(analyzer.allocator, "internal compiler error: generated analyzer failed with {s}", .{@errorName(err)})),
    };

    if (output.diagnostic) |issue| return diagnostic.report(analyzer.allocator, analyzer.reporter, issue);

    return publish(analyzer, context.mode, output, file_name);
}

const PreparedInput = struct {
    const Self = @This();
    types: model.Types,
    aliases: ir.Export.NameRows,
    constants: ConstantRows,
    origins: model.Origins,
    origin: model.Origin,
    functions: model.Functions,
    complete_functions: model.CompleteFunctions,
    native_modules: model.NativeModules,
    imports: FunctionImport.Columns,
    stores: zx.memory.ReadFields(store_columns),
    fn init(analyzer: *const Context) Self {
        const origin = analyzer.origin;

        return .{
            .types = ir.TypeTable.borrow(model.Types, analyzer.base_types),
            .aliases = ir.Export.borrowNames(analyzer.aliases),
            .constants = ConstantRows.borrow(analyzer.constant_imports),
            .origins = NominalOrigins.Table.borrow(model.Origins, analyzer.base_origins),
            .origin = .{
                .kind = switch (origin) {
                    .source => 0,
                    .native => 1,
                    .external => 2,
                },
                .owner = switch (origin) {
                    .source, .native => |name| name,
                    .external => |value| value.module,
                },
                .member = if (origin == .external) origin.external.member else "",
            },
            .functions = @import("zx").columns.view(model.Functions, analyzer.functions),
            .complete_functions = @import("zx").columns.view(model.CompleteFunctions, analyzer.functions),
            .native_modules = @import("zx").columns.columns(model.NativeModules, analyzer.native_modules),
            .imports = FunctionImport.borrowColumns(analyzer.function_imports),
            .stores = zx.memory.borrowReadFields(store_columns, analyzer.store_bindings),
        };
    }
    fn context(self: *const Self, analyzer: *const Context, alias_view: *const model.Aliases, constants: *const model.Constants, imports: *const model.FunctionImports, stores: *const model.StoreBindings) model.AnalysisContext {
        return .{
            .mode = switch (analyzer.mode) {
                .standalone => .Standalone,
                .resolved => .Resolved,
                .project => .Project,
            },
            .type_base = &self.types,
            .aliases = alias_view,
            .constant_rows = constants,
            .nominal_base = &self.origins,
            .nominal_names = analyzer.base_origins.names,
            .nominal_origin = &self.origin,
            .shared = true,
            .function_imports = imports,
            .functions = &self.functions,
            .complete_functions = &self.complete_functions,
            .native_modules = &self.native_modules,
            .scalar_count = std.enums.values(ir.Scalar).len,
            .maximum_count = std.math.maxInt(u32),
            .store_bindings = stores,
            .store_type_count = analyzer.store_type_count,
        };
    }
};

pub const Abi = struct {
    pub const Input = std.meta.Child(generated.Input);
    pub const Output = std.meta.Child(generated.Output);
    pub const AnalysisContext = std.meta.Child(@FieldType(Input, "context"));
    pub const Types = std.meta.Child(@FieldType(AnalysisContext, "type_base"));
    pub const Aliases = std.meta.Child(@FieldType(AnalysisContext, "aliases"));
    pub const Constants = std.meta.Child(@FieldType(AnalysisContext, "constant_rows"));
    pub const Origins = std.meta.Child(@FieldType(AnalysisContext, "nominal_base"));
    pub const Origin = std.meta.Child(@FieldType(AnalysisContext, "nominal_origin"));
    pub const Functions = std.meta.Child(@FieldType(AnalysisContext, "functions"));
    pub const CompleteFunctions = std.meta.Child(@FieldType(AnalysisContext, "complete_functions"));
    pub const NativeModules = std.meta.Child(@FieldType(AnalysisContext, "native_modules"));
    pub const FunctionImports = std.meta.Child(@FieldType(AnalysisContext, "function_imports"));
    pub const ImportColumns = std.meta.Child(@typeInfo(@FieldType(FunctionImports, "columns")).optional.child);
    pub const StoreBindings = std.meta.Child(@FieldType(AnalysisContext, "store_bindings"));
};

const StoreState = std.meta.Child(@FieldType(entry.zx_pending, "store_0"));

const Publication = struct {
    analyzer: *Context,
    output: *const model.Output,
    store_0: *StoreState,
    pub fn commit(self: *Publication, pending: anytype) std.mem.Allocator.Error!void {
        const next = pending.store_0 orelse return;

        switch (next.action.?) {
            .InitializeOwned => try self.initializeTypes(false),
            .InitializeBorrowed => try self.initializeTypes(true),
            .AppendTypes => try self.appendTypes(),
        }

        self.store_0.* = next;
    }
    fn initializeTypes(self: *Publication, borrowed: bool) std.mem.Allocator.Error!void {
        const analyzer = self.analyzer;
        const allocator = analyzer.allocator;
        const table = @import("../../semantic/merging/commit.zig");

        // The resolved project's type names outlive this program.
        analyzer.types.* = try if (borrowed) table.columns(allocator, analyzer.base_types) else table.storage(allocator, analyzer.base_types);

        try analyzer.origins.copyValidated(analyzer.types.view(), analyzer.base_origins);
    }
    fn appendTypes(self: *Publication) std.mem.Allocator.Error!void {
        const analyzer = self.analyzer;
        const output = self.output;
        const storage = @import("../../semantic/merging/commit.zig");

        if (analyzer.body_scratch == null) {
            try storage.append(analyzer.allocator, analyzer.types, &analyzer.origins.items, output.type_delta.*, output.nominal_delta.*);
        } else {
            try storage.retainSuffix(analyzer.allocator, analyzer.types, &analyzer.origins.items, &analyzer.base_types.labels, output.type_delta.*, output.nominal_delta.*);
        }
    }
};

fn publish(analyzer: *Context, mode: @FieldType(model.AnalysisContext, "mode"), output: *const model.Output, file_name: []const u8) zx.Error!ir.Program {
    const PublishInput = std.meta.Child(entry.Input);
    var state: std.meta.Child(StoreState) = .{ .action = null };
    var state_ptr: StoreState = &state;
    var host: Publication = .{ .analyzer = analyzer, .output = output, .store_0 = &state_ptr };

    const input: PublishInput = .{
        .analysis = zx.columns.pointer(@FieldType(PublishInput, "analysis"), output),
        .mode = @fromBackingInt(@backingInt(mode)),
        .file_name = file_name,
        .borrow_body = analyzer.body_scratch != null,
    };

    const published = entry.executeIn(analyzer.allocator, &input, &host) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
        else => unreachable,
    };

    const body = interface.bodyView(published.body);

    return .{
        .file_name = published.file_name,
        .types = if (analyzer.body_scratch == null) analyzer.types.view() else .{},
        .input_type = @fromBackingInt(output.input_type),
        .output_type = @fromBackingInt(output.output_type),
        .output_ownership = switch (output.output_ownership) {
            .Copy => .copy,
            .Borrowed => .borrowed,
            .Owned => .owned,
        },
        .symbols = body.symbols,
        .expressions = body.expressions,
        .body = body.control,
        .stores = body.stores,
        .contracts = if (published.contracts) |rows| zx.columns.columns(ir.ContractTable, rows.*) else .{},
        .exports = try interface.exportRows(analyzer.allocator, published.exports),
        .constant_exports = if (published.constants) |rows| try interface.constantRows(analyzer.allocator, rows) else &.{},
        .type_only = output.type_only,
    };
}

pub const Published = struct {
    const columns = zx.columns;

    pub fn exportRows(allocator: std.mem.Allocator, rows: anytype) std.mem.Allocator.Error![]const zx.ir.Export {
        if (rows.len == 0) return &.{};

        const result = try allocator.alloc(zx.ir.Export, rows.len);

        for (rows, result) |row, *slot| {
            slot.* = .{ .name = row.name, .type_id = @fromBackingInt(row.type_id) };
        }

        return result;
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
    pub fn body(allocator: std.mem.Allocator, source: anytype, values_only: bool) std.mem.Allocator.Error!Body {
        const rule = @import("generated_analysis_publish_body");
        const Input = std.meta.Child(rule.Input);
        const BodyInput = std.meta.Child(@FieldType(Input, "body"));

        const body_input: BodyInput = .{
            .symbols = columns.pointer(@FieldType(BodyInput, "symbols"), source.symbols),
            .expressions = columns.pointer(@FieldType(BodyInput, "expressions"), source.expressions),
            .stores = columns.pointer(@FieldType(BodyInput, "stores"), source.stores),
            .control = columns.pointer(@FieldType(BodyInput, "control"), source.control),
            .root = source.root,
        };

        const input: Input = .{ .body = &body_input, .values_only = values_only };

        const result = columns.invoke(rule.executeValue, allocator, &input) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
            else => unreachable,
        };

        return bodyView(result);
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
