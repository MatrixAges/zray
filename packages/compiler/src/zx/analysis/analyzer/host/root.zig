const std = @import("std");
const zx = @import("zx");
const Context = @import("context.zig");
const model = Abi;
const ir = zx.ir;
const NominalOrigins = @import("../../../modules/nominal_origins.zig");
const AliasRows = @import("../../semantic/resolving/host/aliases.zig");
const bindings = @import("bindings.zig");
const interface = @import("../../publication/interface.zig");
const entry = @import("generated_analysis_publish_module");
const generated = @import("generated_analyzer");
const borrow = @import("../../../ir/canonical/borrow.zig");
const diagnostic = @import("../../../frontend/diagnostic.zig");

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
    const prepared = try PreparedInput.init(arena.allocator(), analyzer);
    const aliases = prepared.aliases.view(model.Aliases);
    const context = prepared.context(analyzer, &aliases);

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
    aliases: AliasRows.Rows,
    constants: model.Constants,
    origins: model.Origins,
    origin: model.Origin,
    functions: model.Functions,
    complete_functions: model.CompleteFunctions,
    native_modules: model.NativeModules,
    imports: model.FunctionImports,
    stores: model.StoreBindings,
    fn init(allocator: std.mem.Allocator, analyzer: *const Context) std.mem.Allocator.Error!Self {
        const origin = analyzer.origin;

        return .{
            .types = ir.TypeTable.borrow(model.Types, analyzer.base_types),
            .aliases = AliasRows.borrow(analyzer.aliases),
            .constants = try @import("../../constants/input.zig").marshal(std.meta.Child(@typeInfo(model.Constants).optional.child), allocator, analyzer.constant_imports),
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
            .functions = @import("../../../ir/canonical/functions/input.zig").view(model.Functions, analyzer.functions),
            .complete_functions = @import("../../../ir/canonical/functions/input.zig").view(model.CompleteFunctions, analyzer.functions),
            .native_modules = @import("../../../ir/canonical/borrow.zig").columns(model.NativeModules, analyzer.native_modules),
            .imports = try bindings.imports(allocator, analyzer.function_imports),
            .stores = try bindings.stores(allocator, analyzer.store_bindings),
        };
    }
    fn context(self: *const Self, analyzer: *const Context, alias_view: *const model.Aliases) model.AnalysisContext {
        return .{
            .mode = switch (analyzer.mode) {
                .standalone => .Standalone,
                .resolved => .Resolved,
                .project => .Project,
            },
            .type_base = &self.types,
            .aliases = alias_view,
            .constant_imports = self.constants,
            .nominal_base = &self.origins,
            .nominal_names = analyzer.base_origins.names,
            .nominal_origin = &self.origin,
            .shared = true,
            .function_imports = &self.imports,
            .functions = &self.functions,
            .complete_functions = &self.complete_functions,
            .native_modules = &self.native_modules,
            .scalar_count = std.enums.values(ir.Scalar).len,
            .maximum_count = std.math.maxInt(u32),
            .store_bindings = &self.stores,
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
    pub const Constants = @FieldType(AnalysisContext, "constant_imports");
    pub const Origins = std.meta.Child(@FieldType(AnalysisContext, "nominal_base"));
    pub const Origin = std.meta.Child(@FieldType(AnalysisContext, "nominal_origin"));
    pub const Functions = std.meta.Child(@FieldType(AnalysisContext, "functions"));
    pub const CompleteFunctions = std.meta.Child(@FieldType(AnalysisContext, "complete_functions"));
    pub const NativeModules = std.meta.Child(@FieldType(AnalysisContext, "native_modules"));
    pub const FunctionImports = std.meta.Child(@FieldType(AnalysisContext, "function_imports"));
    pub const StoreBindings = std.meta.Child(@FieldType(AnalysisContext, "store_bindings"));
};

const StoreState = std.meta.Child(@FieldType(entry.zx_pending, "store_0"));

const Publication = struct {
    analyzer: *Context,
    output: *const model.Output,
    store_0: *StoreState,
    exports: []const ir.Export = &.{},
    constants: []const ir.Constant = &.{},
    pub fn commit(self: *Publication, pending: anytype) std.mem.Allocator.Error!void {
        const next = pending.store_0 orelse return;
        const analyzer = self.analyzer;
        const output = self.output;

        switch (next.action.?) {
            .InitializeOwned => try self.initializeTypes(false),
            .InitializeBorrowed => try self.initializeTypes(true),
            .AppendTypes => try self.appendTypes(),
            .Exports => self.exports = try interface.types(analyzer.allocator, output.export_names, output.export_types),
            .Constants => self.constants = try interface.constants(analyzer.allocator, output.constant_scope, output.constant_first),
        }

        self.store_0.* = next;
    }
    fn initializeTypes(self: *Publication, borrowed: bool) std.mem.Allocator.Error!void {
        const analyzer = self.analyzer;
        const allocator = analyzer.allocator;
        const table = @import("../../type_table.zig");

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
        .exports = host.exports,
        .constant_exports = host.constants,
        .type_only = output.type_only,
    };
}
