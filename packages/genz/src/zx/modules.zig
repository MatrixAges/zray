const std = @import("std");
const zx = @import("zx");
const ir = @import("zx").ir;
const Lower = @import("lower.zig");
pub const Analysis = @import("function_analysis.zig");
pub const Names = struct { types: []const []const u8, functions: []const []const u8 };
/// `function` is one function's file; a value function's file holds only its value variant. `regular` is the same file
/// with the pointer-ABI `call` as well, for value functions some caller reaches through it.
pub const Unit = union(enum) { entry, function: ir.FunctionId, types, regular: ir.FunctionId };

pub const FunctionUnit = struct {
    id: ir.FunctionId,
    regular: bool,
    pub fn unit(self: FunctionUnit) Unit {
        return if (self.regular) .{ .regular = self.id } else .{ .function = self.id };
    }
};

pub const abi_view = AbiView;
pub const typeNames = @import("types.zig").ExportNames.build;
pub const Error = std.mem.Allocator.Error || error{ InvalidNames, InvalidFunction, InternalOverflow };
pub const PublicMember = struct { name: []const u8, function: ir.FunctionId };
pub const TypeScratch = @import("types.zig").TypeScratch;

pub fn renderDeclarationSlices(allocator: std.mem.Allocator, workspace: std.mem.Allocator, bundle: *const PureAstBundle, rows: []const u32) @import("../render.zig").Error![]const []const u8 {
    return @import("../render.zig").renderPureSlices(allocator, workspace, bundle, rows);
}

pub const PureAstBundle = struct {
    const schema = @import("../node/columns.zig").Schema;

    expressions: schema.Expressions,
    statements: schema.Statements,
    declarations: schema.Declarations,
    fields: schema.Fields,
    arms: schema.Arms,
    range_starts: []const u32,
    range_lens: []const u32,
    pub fn fromSource(source: anytype, range_starts: []const u32, range_lens: []const u32) PureAstBundle {
        return .{ .expressions = zx.columns.view(schema.Expressions, source.expressions), .statements = zx.columns.view(schema.Statements, source.statements), .declarations = zx.columns.view(schema.Declarations, source.declarations), .fields = zx.columns.view(schema.Fields, source.fields), .arms = zx.columns.view(schema.Arms, source.arms), .range_starts = range_starts, .range_lens = range_lens };
    }

    pub fn Borrowed(comptime Target: type) type {
        return struct {
            expressions: zx.facade.DerefField(Target, "expressions"),
            statements: zx.facade.DerefField(Target, "statements"),
            declarations: zx.facade.DerefField(Target, "declarations"),
            fields: zx.facade.DerefField(Target, "fields"),
            arms: zx.facade.DerefField(Target, "arms"),
            pub fn bind(self: *const @This()) Target {
                return .{ .expressions = zx.facade.ref(@FieldType(Target, "expressions"), &self.expressions), .statements = zx.facade.ref(@FieldType(Target, "statements"), &self.statements), .declarations = zx.facade.ref(@FieldType(Target, "declarations"), &self.declarations), .fields = zx.facade.ref(@FieldType(Target, "fields"), &self.fields), .arms = zx.facade.ref(@FieldType(Target, "arms"), &self.arms) };
            }
        };
    }

    pub fn borrow(self: *const PureAstBundle, comptime Target: type) Borrowed(Target) {
        const B = Borrowed(Target);

        return .{ .expressions = zx.columns.view(@FieldType(B, "expressions"), self.expressions), .statements = zx.columns.view(@FieldType(B, "statements"), self.statements), .declarations = zx.columns.view(@FieldType(B, "declarations"), self.declarations), .fields = zx.columns.view(@FieldType(B, "fields"), self.fields), .arms = zx.columns.view(@FieldType(B, "arms"), self.arms) };
    }
    pub fn asPrinterAst(self: *const PureAstBundle) schema.Ast {
        return .{ .expressions = zx.facade.ref(@FieldType(schema.Ast, "expressions"), &self.expressions), .statements = zx.facade.ref(@FieldType(schema.Ast, "statements"), &self.statements), .declarations = zx.facade.ref(@FieldType(schema.Ast, "declarations"), &self.declarations), .fields = zx.facade.ref(@FieldType(schema.Ast, "fields"), &self.fields), .arms = zx.facade.ref(@FieldType(schema.Ast, "arms"), &self.arms) };
    }
};

pub fn renderPureOp(allocator: std.mem.Allocator, backing: std.mem.Allocator, comptime op: type, input: anytype) Lower.Error![]u8 {
    var arena = std.heap.ArenaAllocator.init(backing);

    defer arena.deinit();

    const output = op.executeCanonical(arena.allocator(), input) catch |err| return @import("construction/publication.zig").failure(err);

    if (!output.valid) return error.OutOfMemory;

    const bundle = output.bundle orelse return error.OutOfMemory;
    const pure = PureAstBundle.fromSource(bundle.ast, bundle.range_starts, bundle.range_lens);

    return @import("../render.zig").renderPureSpans(allocator, backing, &pure);
}

pub fn functionSignatureDeclarations(allocator: std.mem.Allocator, backing: std.mem.Allocator, program: ir.Program, names: Names, facts: Analysis, units: []const FunctionUnit, thread_needed: []const bool) Error!PureAstBundle {
    _ = backing;

    if (names.types.len != program.types.count() or names.functions.len != program.functions.count()) return error.InvalidNames;

    const entry_op = zx.facade.Operation(@import("generated_execution_genz_facade"), "LowerModuleSignatures", "lower_module_signatures");
    const Input = zx.facade.DerefOne(entry_op.Input);
    const Program = zx.facade.DerefField(Input, "program");
    const columns = zx.memory.borrowReadFields(.{ .ids = "id", .regular = "regular" }, units);
    const types_view = ir.TypeTable.borrow(zx.facade.DerefField(Program, "types"), program.types);
    const FunctionsView = zx.facade.DerefField(Program, "functions");
    const FunctionsExtField = @FieldType(FunctionsView, "external");
    var functions_view: FunctionsView = undefined;
    var functions_ext: zx.facade.DerefOne(FunctionsExtField) = undefined;

    ir.FunctionTable.bind(FunctionsView, &functions_view, &functions_ext, &program.functions);

    const NativeSignatures = zx.facade.DerefField(Input, "native_signatures");
    const NativeSigExtField = @FieldType(NativeSignatures, "external");
    var native_signatures: NativeSignatures = undefined;
    var native_signatures_ext: zx.facade.DerefOne(NativeSigExtField) = undefined;

    ir.SignatureTable.bind(NativeSignatures, &native_signatures, &native_signatures_ext, &program.functions);

    const units_view = columns.bind(zx.facade.DerefField(Input, "units"));
    const known_errors: ?[]const ?[]const []const u8 = if (facts.errors.len == program.functions.count()) facts.errors else null;

    const program_val: Program = .{
        .types = zx.facade.ref(@FieldType(Program, "types"), &types_view),
        .functions = zx.facade.ref(@FieldType(Program, "functions"), &functions_view),
        .local = facts.value.local,
        .pure = facts.value.pure,
        .io = facts.io,
        .process = facts.process,
        .tasks = facts.tasks,
        .state_queries = zx.columns.slice(@FieldType(Program, "state_queries"), facts.value.state.queries),
        .borrowed = facts.value.state.borrowed,
        .known_errors = known_errors,
    };

    const input: Input = .{
        .units = zx.facade.ref(@FieldType(Input, "units"), &units_view),
        .names = names.functions,
        .externals = program.functions.externals,
        .value_functions = facts.value.values,
        .thread_needed = thread_needed,
        .native_signatures = zx.facade.ref(@FieldType(Input, "native_signatures"), &native_signatures),
        .program = zx.facade.ref(@FieldType(Input, "program"), &program_val),
        .type_names = names.types,
        .state_selected = facts.value.state.selected,
        .state_borrowed = facts.value.state.borrowed,
        .state_keys = std.mem.sliceAsBytes(facts.value.state.keys),
    };

    const output = entry_op.executeCanonical(allocator, input) catch |err| return @import("construction/publication.zig").failure(err);

    if (!output.valid) return error.InvalidFunction;

    const bundle = output.bundle orelse return error.OutOfMemory;

    return PureAstBundle.fromSource(bundle.ast, bundle.range_starts, bundle.range_lens);
}

pub fn typeDeclarationNodes(allocator: std.mem.Allocator, backing: std.mem.Allocator, program: ir.Program, names: Names, facts: Analysis) Error!PureAstBundle {
    if (names.types.len != program.types.count() or names.functions.len != program.functions.count()) return error.InvalidNames;

    return TypeBundle.build(allocator, backing, program, names.types, facts.value.state);
}

pub fn publicEntry(allocator: std.mem.Allocator, backing: std.mem.Allocator, program: ir.Program, names: Names, facts: Analysis, members: []const PublicMember) Error![]u8 {
    return entryWithMembers(allocator, backing, program, names, facts, members);
}

pub fn entry(allocator: std.mem.Allocator, program: ir.Program, names: Names) Error![]u8 {
    return generate(allocator, program, names, .entry);
}

pub fn types(allocator: std.mem.Allocator, program: ir.Program, names: Names) Error![]u8 {
    return generate(allocator, program, names, .types);
}

pub fn function(allocator: std.mem.Allocator, program: ir.Program, id: ir.FunctionId, names: Names) Error![]u8 {
    return generate(allocator, program, names, .{ .function = id });
}

fn generate(allocator: std.mem.Allocator, program: ir.Program, names: Names, unit: Unit) Error![]u8 {
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    return prepared(allocator, try @import("render.zig").prepare(arena.allocator(), program), names, unit);
}

pub fn prepared(allocator: std.mem.Allocator, program: ir.Program, names: Names, unit: Unit) Error![]u8 {
    if (unit == .function and @backingInt(unit.function) >= program.functions.count()) return error.InvalidFunction;
    if (names.types.len != program.types.count() or names.functions.len != program.functions.count()) return error.InvalidNames;

    var analysis = try Analysis.create(allocator, program);

    defer analysis.deinit();

    return analyzed(allocator, allocator, program, names, unit, analysis.value);
}

pub fn analyzed(allocator: std.mem.Allocator, backing: std.mem.Allocator, program: ir.Program, names: Names, unit: Unit, facts: Analysis) Error![]u8 {
    return analyzedWithScratch(allocator, backing, program, names, unit, facts, null);
}

pub fn analyzedWithScratch(allocator: std.mem.Allocator, backing: std.mem.Allocator, program: ir.Program, names: Names, unit: Unit, facts: Analysis, scratch: ?*TypeScratch) Error![]u8 {
    return analyzedWithThread(allocator, backing, program, names, unit, facts, scratch, &.{});
}

pub fn analyzedWithThread(allocator: std.mem.Allocator, backing: std.mem.Allocator, program: ir.Program, names: Names, unit: Unit, facts: Analysis, scratch: ?*TypeScratch, thread_needed_list: []const bool) Error![]u8 {
    return switch (unit) {
        .entry => entryPrepared(allocator, backing, program, names, facts),
        .types => typesPrepared(allocator, backing, program, names, facts),
        .function => |id| functionPrepared(allocator, backing, program, id, names, facts, false, thread_needed_list, scratch),
        .regular => |id| functionPrepared(allocator, backing, program, id, names, facts, true, thread_needed_list, scratch),
    };
}

pub fn threadNeededFor(program: ir.Program, facts: Analysis, id: ir.FunctionId, thread_needed_list: []const bool) bool {
    const index = @backingInt(id);

    if (index >= program.functions.count()) return false;
    if (index < thread_needed_list.len) return thread_needed_list[index];
    if (!facts.value.values[index]) return false;

    const input_type = program.functions.input_types[index];
    const output_type = program.functions.output_types[index];

    return input_type == output_type and program.types.kinds[output_type] == @backingInt(ir.TypeTable.Rows.Kind.object);
}

fn entryPrepared(allocator: std.mem.Allocator, backing: std.mem.Allocator, program: ir.Program, names: Names, facts: Analysis) Error![]u8 {
    return entryWithMembers(allocator, backing, program, names, facts, &.{});
}

fn entryWithMembers(allocator: std.mem.Allocator, backing: std.mem.Allocator, program: ir.Program, names: Names, facts: Analysis, members: []const PublicMember) Error![]u8 {
    if (names.types.len != program.types.count() or names.functions.len != program.functions.count()) return error.InvalidNames;
    if (program.type_only and program.c_exports.len == 0) return @import("module/execution/frame.zig").lowerTypeOnly(allocator, backing, program, names.types, names.functions, facts, false, members);

    var arena = std.heap.ArenaAllocator.init(backing);

    defer arena.deinit();

    var lower = try initialize(arena.allocator(), backing, program, names, facts, null, !program.type_only or program.c_exports.len != 0);
    const range = try @import("module/execution/frame.zig").lowerPublic(&lower, members);

    return @import("../render.zig").renderStored(allocator, lower.builder.nodes, range);
}

fn typesPrepared(allocator: std.mem.Allocator, backing: std.mem.Allocator, program: ir.Program, names: Names, facts: Analysis) Error![]u8 {
    if (names.types.len != program.types.count() or names.functions.len != program.functions.count()) return error.InvalidNames;

    return TypeBundle.renderPrepared(allocator, backing, program, names.types, facts.value.state);
}

fn lowerNativeFunction(allocator: std.mem.Allocator, backing: std.mem.Allocator, program: ir.Program, index: u32, ext: u32, names: Names, facts: Analysis) Error![]u8 {
    const op = zx.facade.Operation(@import("generated_execution_genz_facade"), "LowerNativeFunction", "lower_native_function");
    const Input = zx.facade.DerefOne(op.Input);
    const types_view = ir.TypeTable.borrow(zx.facade.DerefField(Input, "types"), program.types);
    const Sigs = zx.facade.DerefField(Input, "native_signatures");
    var sigs: Sigs = undefined;
    var sigs_ext: zx.facade.DerefOne(@FieldType(Sigs, "external")) = undefined;

    ir.SignatureTable.bind(Sigs, &sigs, &sigs_ext, &program.functions);

    const input: Input = .{ .id = index, .native_modules = program.native_modules.import_names, .native_module = program.functions.external.modules[ext], .native_signatures = zx.facade.ref(@FieldType(Input, "native_signatures"), &sigs), .types = zx.facade.ref(@FieldType(Input, "types"), &types_view), .type_names = names.types, .state_selected = facts.value.state.selected, .state_borrowed = facts.value.state.borrowed, .state_keys = std.mem.sliceAsBytes(facts.value.state.keys), .store_types = program.functions.stores[index].types, .pending_name = "zx_pending" };

    return renderPureOp(allocator, backing, op, input);
}

fn functionPrepared(allocator: std.mem.Allocator, backing: std.mem.Allocator, program: ir.Program, id: ir.FunctionId, names: Names, facts: Analysis, regular: bool, thread_needed: []const bool, scratch: ?*TypeScratch) Error![]u8 {
    const index = @backingInt(id);

    if (index >= program.functions.count()) return error.InvalidFunction;
    if (names.types.len != program.types.count() or names.functions.len != program.functions.count()) return error.InvalidNames;
    if (program.functions.externals[index]) |ext| return lowerNativeFunction(allocator, backing, program, index, ext, names, facts);

    var arena = std.heap.ArenaAllocator.init(backing);

    defer arena.deinit();
    defer if (scratch) |storage| storage.reset();

    var lower = try initialize(arena.allocator(), backing, program, names, facts, scratch, false);
    const declarations = try @import("module/execution/frame.zig").lowerFunction(&lower, id, regular, thread_needed);

    return @import("../render.zig").renderStored(allocator, lower.builder.nodes, declarations);
}

fn initialize(allocator: std.mem.Allocator, backing: std.mem.Allocator, program: ir.Program, names: Names, facts: Analysis, scratch: ?*TypeScratch, body: bool) Error!Lower {
    if (names.types.len != program.types.count() or names.functions.len != program.functions.count()) return error.InvalidNames;

    var lower = try @import("render.zig").initializeAnalyzed(allocator, backing, program, facts, scratch, body);

    lower.type_names = names.types;
    lower.function_modules = names.functions;
    lower.shared_types = true;

    return lower;
}

const AbiView = struct {
    const printer = @import("../render.zig").Generated;
    const abi_generator = zx.facade.Operation(@import("generated_genz_analysis_facade"), "AbiView", "abi_view");
    const AbiInput = zx.facade.DerefOne(abi_generator.Input);
    pub const Alias = zx.facade.DerefOne(std.meta.Elem(@FieldType(AbiInput, "aliases")));

    pub fn render(allocator: std.mem.Allocator, type_names: []const []const u8, aliases: []const Alias, imported: bool) @import("../render.zig").Error![]u8 {
        var arena = std.heap.ArenaAllocator.init(allocator);

        defer arena.deinit();

        const temporary = arena.allocator();
        const input: AbiInput = .{ .names = type_names, .aliases = aliases, .imported = imported };

        const output = abi_generator.executeCanonical(temporary, input) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory => return error.OutOfMemory,
            error.IntegerOverflow, error.Overflow, error.TableFull => return error.InternalOverflow,
            else => unreachable,
        };

        if (!output.valid) return error.OutOfMemory;

        return printer.render(allocator, temporary, zx.facade.DerefOne(abi_generator.Output), output);
    }
};

pub const TypeBundle = struct {
    const printer = @import("../render.zig");

    pub fn render(allocator: std.mem.Allocator, self: *Lower) Lower.Error![]u8 {
        return renderPrepared(allocator, self.workspace, self.program, self.type_names, self.state_plan);
    }
    pub fn renderPrepared(allocator: std.mem.Allocator, backing: std.mem.Allocator, program: ir.Program, type_names: ?[]const []const u8, state_plan: @import("state_value/analysis.zig")) Lower.Error![]u8 {
        var arena = std.heap.ArenaAllocator.init(backing);

        defer arena.deinit();

        const bundle = try build(arena.allocator(), backing, program, type_names, state_plan);

        return printer.renderPureSpans(allocator, backing, &bundle);
    }
    pub fn build(allocator: std.mem.Allocator, backing: std.mem.Allocator, program: ir.Program, type_names: ?[]const []const u8, state_plan: @import("state_value/analysis.zig")) Lower.Error!PureAstBundle {
        const generated = zx.facade.OperationWith(@import("generated_genz_analysis_facade"), "AbiDefinitions", "abi_definitions", .{ .wrap_out = true });
        const Input = zx.facade.DerefOne(generated.Input);
        const types_view = ir.TypeTable.borrow(zx.facade.DerefField(Input, "types"), program.types);
        const origin: zx.facade.DerefField(Input, "origin") = .{ .expression_base = 0, .statement_base = 0, .field_base = 0, .serial = 0, .capture = null };
        var input_scratch = std.heap.ArenaAllocator.init(backing);

        defer input_scratch.deinit();

        const GrowthScan = zx.facade.DerefOptionalField(Input, "growth_scan");
        var scan_ext: zx.facade.DerefOne(@FieldType(@FieldType(GrowthScan, "functions"), "external")) = undefined;
        var growth_scan: GrowthScan = undefined;
        growth_scan.types = ir.TypeTable.borrow(@FieldType(GrowthScan, "types"), program.types);
        growth_scan.body_symbols = zx.columns.borrow(@FieldType(GrowthScan, "body_symbols"), &program.symbols);
        growth_scan.body_expressions = zx.columns.borrow(@FieldType(GrowthScan, "body_expressions"), &program.expressions);

        ir.FunctionTable.bind(@FieldType(GrowthScan, "functions"), &growth_scan.functions, &scan_ext, &program.functions);

        const fn_syms = try input_scratch.allocator().alloc(std.meta.Elem(@FieldType(GrowthScan, "function_symbols")), program.functions.symbols.len);

        for (program.functions.symbols, 0..) |*sym, i| fn_syms[i] = zx.columns.borrow(@TypeOf(fn_syms[i]), @as(*const ir.SymbolTable, sym));

        growth_scan.function_symbols = fn_syms;

        const NativeNs = zx.facade.DerefOptionalField(Input, "native_namespaces");
        const ns_modules = zx.columns.borrow(zx.facade.DerefField(NativeNs, "modules"), @as(*const ir.NativeModuleTable, &program.native_modules));
        const NsFunctions = zx.facade.DerefField(NativeNs, "functions");
        const NsFunctionsExt = @FieldType(NsFunctions, "external");
        var ns_functions: NsFunctions = undefined;
        var ns_functions_ext: zx.facade.DerefOne(NsFunctionsExt) = undefined;

        ir.FunctionTable.bind(NsFunctions, &ns_functions, &ns_functions_ext, &program.functions);

        const native_namespaces: NativeNs = .{
            .modules = zx.facade.ref(@FieldType(NativeNs, "modules"), &ns_modules),
            .functions = zx.facade.ref(@FieldType(NativeNs, "functions"), &ns_functions),
        };

        const input: Input = .{
            .types = zx.facade.ref(@FieldType(Input, "types"), &types_view),
            .selected = state_plan.selected,
            .element_storage = state_plan.element_storage,
            .borrowed = state_plan.borrowed,
            .unboxed = state_plan.unboxed,
            .keys = std.mem.sliceAsBytes(state_plan.keys),
            .names = type_names,
            .origin = zx.facade.ref(@FieldType(Input, "origin"), &origin),
            .exported = true,
            .declaration_base = 0,
            .shared_types = false,
            .reuse_workspace = false,
            .force_growth = false,
            .growth_scan = zx.facade.ref(@FieldType(Input, "growth_scan"), &growth_scan),
            .has_stores = program.stores.count() != 0,
            .native_namespaces = zx.facade.ref(@FieldType(Input, "native_namespaces"), &native_namespaces),
        };

        const result = (zx.columns.invoke(generated.executeValue, allocator, &input) catch |err|
            return @import("construction/publication.zig").failure(err)) orelse return error.OutOfMemory;

        const bundle = result.bundle orelse return error.OutOfMemory;
        const range_starts = try allocator.alloc(u32, bundle.root_spans.len);
        const range_lens = try allocator.alloc(u32, bundle.root_spans.len);

        for (bundle.root_spans, range_starts, range_lens) |span, *s, *l| {
            s.* = span.start;
            l.* = span.len;
        }

        return PureAstBundle.fromSource(bundle, range_starts, range_lens);
    }
};
