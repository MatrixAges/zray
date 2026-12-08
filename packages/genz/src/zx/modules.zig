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
pub const Error = std.mem.Allocator.Error || error{ InvalidNames, InvalidFunction };
pub const PublicMember = struct { name: []const u8, function: ir.FunctionId };
pub const TypeScratch = @import("types.zig").TypeScratch;

pub fn renderDeclarationSlices(allocator: std.mem.Allocator, workspace: std.mem.Allocator, nodes: *const @import("../node/storage.zig"), rows: []const u32) std.mem.Allocator.Error![]const []const u8 {
    return @import("../render.zig").renderDeclarationSlices(allocator, workspace, nodes, rows);
}

pub const AstBundle = struct {
    const view = @import("../node/view.zig");

    nodes: @import("../node/storage.zig"),
    range_starts: []const u32,
    range_lens: []const u32,
    text: []const u8,
    pub fn Borrowed(comptime Target: type) type {
        return struct {
            expressions: zx.facade.DerefField(Target, "expressions"),
            statements: zx.facade.DerefField(Target, "statements"),
            declarations: zx.facade.DerefField(Target, "declarations"),
            fields: zx.facade.DerefField(Target, "fields"),
            arms: zx.facade.DerefField(Target, "arms"),
            pub fn bind(self: *const @This()) Target {
                return .{
                    .expressions = zx.facade.ref(@FieldType(Target, "expressions"), &self.expressions),
                    .statements = zx.facade.ref(@FieldType(Target, "statements"), &self.statements),
                    .declarations = zx.facade.ref(@FieldType(Target, "declarations"), &self.declarations),
                    .fields = zx.facade.ref(@FieldType(Target, "fields"), &self.fields),
                    .arms = zx.facade.ref(@FieldType(Target, "arms"), &self.arms),
                };
            }
        };
    }

    pub fn borrow(self: *const AstBundle, comptime Target: type) Borrowed(Target) {
        const B = Borrowed(Target);

        return .{
            .expressions = view.rows(@FieldType(B, "expressions"), &self.nodes.expressions),
            .statements = view.rows(@FieldType(B, "statements"), &self.nodes.statements),
            .declarations = view.rows(@FieldType(B, "declarations"), &self.nodes.declaration_rows),
            .fields = view.members(@FieldType(B, "fields"), &self.nodes.field_columns),
            .arms = view.members(@FieldType(B, "arms"), &self.nodes.arm_columns),
        };
    }
};

pub fn functionSignatureDeclarations(allocator: std.mem.Allocator, backing: std.mem.Allocator, program: ir.Program, names: Names, facts: Analysis, units: []const FunctionUnit, thread_needed: []const bool) Error!AstBundle {
    var lower = try initialize(allocator, backing, program, names, facts, null, false);
    const entry_op = zx.facade.Operation(@import("generated_execution_genz_facade"), "LowerModuleSignatures", "lower_module_signatures");
    const Input = zx.facade.DerefOne(entry_op.Input);
    const Program = zx.facade.DerefField(Input, "program");
    const columns = zx.memory.borrowReadFields(.{ .ids = "id", .regular = "regular" }, units);
    const storage = @import("construction/publication.zig").Writer.init(&lower);
    const writer = storage.bind();
    const types_view = ir.TypeTable.borrow(zx.facade.DerefField(Program, "types"), lower.program.types);
    const FunctionsView = zx.facade.DerefField(Program, "functions");
    const FunctionsExtField = @FieldType(FunctionsView, "external");
    var functions_view: FunctionsView = undefined;
    var functions_ext: zx.facade.DerefOne(FunctionsExtField) = undefined;

    ir.FunctionTable.bind(FunctionsView, &functions_view, &functions_ext, &lower.program.functions);

    const NativeSignatures = zx.facade.DerefField(Input, "native_signatures");
    const NativeSigExtField = @FieldType(NativeSignatures, "external");
    var native_signatures: NativeSignatures = undefined;
    var native_signatures_ext: zx.facade.DerefOne(NativeSigExtField) = undefined;

    ir.SignatureTable.bind(NativeSignatures, &native_signatures, &native_signatures_ext, &lower.program.functions);

    var frame = @import("module/execution/frame.zig").init(&lower);

    defer frame.deinit();
    frame.install();

    const units_view = columns.bind(zx.facade.DerefField(Input, "units"));

    const program_val: Program = .{
        .types = zx.facade.ref(@FieldType(Program, "types"), &types_view),
        .functions = zx.facade.ref(@FieldType(Program, "functions"), &functions_view),
        .local = lower.local_functions,
        .pure = lower.pure_functions,
        .io = lower.io_functions,
        .process = lower.process_functions,
        .tasks = lower.task_functions,
        .state_queries = zx.columns.slice(@FieldType(Program, "state_queries"), lower.state_plan.queries),
        .borrowed = lower.state_plan.borrowed,
        .known_errors = lower.function_errors,
    };

    if (!try frame.run(entry_op, .{
        .@"resume" = null,
        .writer = zx.columns.pointer(@FieldType(Input, "writer"), &writer),
        .frame = @ptrCast(&lower),
        .units = zx.facade.ref(@FieldType(Input, "units"), &units_view),
        .names = names.functions,
        .externals = lower.program.functions.externals,
        .native_signatures = zx.facade.ref(@FieldType(Input, "native_signatures"), &native_signatures),
        .value_functions = lower.value_functions,
        .thread_needed = thread_needed,
        .program = zx.facade.ref(@FieldType(Input, "program"), &program_val),
    })) return error.InvalidFunction;

    const decls = try frame.output.spans.finish(lower.allocator);
    const text = try @import("../render.zig").renderStored(allocator, lower.builder.nodes, decls);

    return .{ .nodes = lower.builder.nodes.*, .range_starts = try allocator.dupe(u32, &.{decls.start}), .range_lens = try allocator.dupe(u32, &.{decls.len}), .text = text };
}

pub fn typeDeclarations(allocator: std.mem.Allocator, backing: std.mem.Allocator, program: ir.Program, names: Names, facts: Analysis) Error!AstBundle {
    return typeDeclarationsWithText(allocator, backing, program, names, facts, true);
}

pub fn typeDeclarationNodes(allocator: std.mem.Allocator, backing: std.mem.Allocator, program: ir.Program, names: Names, facts: Analysis) Error!AstBundle {
    return typeDeclarationsWithText(allocator, backing, program, names, facts, false);
}

fn typeDeclarationsWithText(allocator: std.mem.Allocator, backing: std.mem.Allocator, program: ir.Program, names: Names, facts: Analysis, render_text: bool) Error!AstBundle {
    var lower = try initialize(allocator, backing, program, names, facts, null, false);

    lower.shared_types = false;

    return TypeBundle.extractWithText(allocator, &lower, render_text);
}

pub fn publicEntry(allocator: std.mem.Allocator, backing: std.mem.Allocator, program: ir.Program, names: Names, facts: Analysis, members: []const PublicMember) Error![]u8 {
    var arena = std.heap.ArenaAllocator.init(backing);

    defer arena.deinit();

    const temporary = arena.allocator();
    var lower = try initialize(temporary, backing, program, names, facts, null, !program.type_only);
    const prefix = try lower.declarations();
    const suffix = try appendPublicExports(&lower, names, members);

    std.debug.assert(prefix.start + prefix.len == suffix.start);

    return @import("../render.zig").renderStored(allocator, lower.builder.nodes, .{ .start = prefix.start, .len = prefix.len + suffix.len });
}

fn appendPublicExports(lower: *Lower, names: Names, members: []const PublicMember) Error!@import("../node/stored.zig").Declarations {
    const ast = @import("construction/publication.zig");
    const entry_module = zx.facade.Operation(@import("generated_execution_genz_facade"), "PublicExports", "public_exports");
    const Input = zx.facade.DerefOne(entry_module.Input);
    const member_names = zx.memory.borrowTextColumn("name", members);
    const functions = zx.memory.borrowReadColumn(ir.FunctionId, "function", members);
    const constant_names = zx.memory.borrowTextColumn("name", lower.program.constant_exports);
    const type_names = zx.memory.borrowTextColumn("name", lower.program.exports);
    const storage = ast.Writer.init(lower);
    const writer = storage.bind();

    const input: Input = .{
        .names = zx.columns.pointer(@FieldType(Input, "names"), &member_names),
        .functions = zx.columns.pointer(@FieldType(Input, "functions"), &functions),
        .count = members.len,
        .paths = names.functions,
        .values = lower.value_functions,
        .type_only = lower.program.type_only,
        .constants = zx.columns.pointer(@FieldType(Input, "constants"), &constant_names),
        .constant_count = lower.program.constant_exports.len,
        .types = zx.columns.pointer(@FieldType(Input, "types"), &type_names),
        .type_count = lower.program.exports.len,
        .writer = zx.columns.pointer(@FieldType(Input, "writer"), &writer),
    };

    const span = ast.unpackSpan(entry_module.executeCanonical(lower.allocator, input) catch |err| return ast.failure(err));

    return .{ .start = span.start, .len = span.len };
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
        .function => |id| functionPrepared(allocator, backing, program, id, names, facts, false, threadNeededFor(program, facts, id, thread_needed_list), scratch),
        .regular => |id| functionPrepared(allocator, backing, program, id, names, facts, true, threadNeededFor(program, facts, id, thread_needed_list), scratch),
    };
}

pub fn threadNeededFor(program: ir.Program, facts: Analysis, id: ir.FunctionId, thread_needed_list: []const bool) bool {
    const index = @backingInt(id);

    if (index >= program.functions.count()) return false;
    if (index < thread_needed_list.len) return thread_needed_list[index];
    if (!facts.value.values[index]) return false;

    const input_type = program.functions.input_types[index];
    const output_type = program.functions.output_types[index];

    return input_type == output_type and program.types.kinds[output_type] == @intFromEnum(ir.TypeTable.Rows.Kind.object);
}

fn entryPrepared(allocator: std.mem.Allocator, backing: std.mem.Allocator, program: ir.Program, names: Names, facts: Analysis) Error![]u8 {
    var arena = std.heap.ArenaAllocator.init(backing);

    defer arena.deinit();

    var lower = try initialize(arena.allocator(), backing, program, names, facts, null, !program.type_only);

    return @import("../render.zig").renderStored(allocator, lower.builder.nodes, try lower.declarations());
}

fn typesPrepared(allocator: std.mem.Allocator, backing: std.mem.Allocator, program: ir.Program, names: Names, facts: Analysis) Error![]u8 {
    var arena = std.heap.ArenaAllocator.init(backing);

    defer arena.deinit();

    var lower = try initialize(arena.allocator(), backing, program, names, facts, null, false);

    lower.shared_types = false;

    return TypeBundle.render(allocator, &lower);
}

fn functionPrepared(allocator: std.mem.Allocator, backing: std.mem.Allocator, program: ir.Program, id: ir.FunctionId, names: Names, facts: Analysis, regular: bool, thread: bool, scratch: ?*TypeScratch) Error![]u8 {
    if (@backingInt(id) >= program.functions.count()) return error.InvalidFunction;

    var arena = std.heap.ArenaAllocator.init(backing);

    defer arena.deinit();

    const working = scratch;

    defer if (working) |storage| storage.reset();

    const temporary = arena.allocator();
    var lower = try initialize(temporary, backing, program, names, facts, working, false);
    const declarations = try @import("module/execution/frame.zig").lowerFunction(&lower, id, regular, thread);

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

    pub fn render(allocator: std.mem.Allocator, type_names: []const []const u8, aliases: []const Alias, imported: bool) std.mem.Allocator.Error![]u8 {
        return renderGenerated(allocator, type_names, aliases, imported);
    }
    fn renderGenerated(allocator: std.mem.Allocator, type_names: []const []const u8, source: []const Alias, imported: bool) std.mem.Allocator.Error![]u8 {
        var arena = std.heap.ArenaAllocator.init(allocator);

        defer arena.deinit();

        const temporary = arena.allocator();
        const input: AbiInput = .{ .names = type_names, .aliases = source, .imported = imported };

        const output = abi_generator.executeCanonical(temporary, input) catch |err| switch (err) {
            error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
            else => unreachable,
        };

        if (!output.valid) return error.OutOfMemory;

        return printer.render(allocator, temporary, zx.facade.DerefOne(abi_generator.Output), output);
    }
};

pub const TypeBundle = struct {
    const printer = @import("../render.zig");
    const Range = @import("../node/stored.zig").Declarations;

    pub fn render(allocator: std.mem.Allocator, self: *Lower) Lower.Error![]u8 {
        const type_range = try lowerTypes(self);
        const roots = try appendNamespaces(self);

        return printer.renderStoredScoped(allocator, self.workspace, self.builder.nodes, &.{ type_range, roots });
    }
    pub fn extract(allocator: std.mem.Allocator, self: *Lower) Lower.Error!AstBundle {
        return extractWithText(allocator, self, true);
    }
    pub fn extractWithText(allocator: std.mem.Allocator, self: *Lower, render_text: bool) Lower.Error!AstBundle {
        const type_range = try lowerTypes(self);
        const roots = try appendNamespaces(self);
        const text = if (render_text) try printer.renderStoredScoped(allocator, self.workspace, self.builder.nodes, &.{ type_range, roots }) else &.{};

        return .{ .nodes = self.builder.nodes.*, .range_starts = try allocator.dupe(u32, &.{ type_range.start, roots.start }), .range_lens = try allocator.dupe(u32, &.{ type_range.len, roots.len }), .text = text };
    }
    fn lowerTypes(self: *Lower) Lower.Error!Range {
        var declarations = @import("../node/blocks.zig").DeclarationSequence.init(self.builder.nodes, self.workspace);

        defer declarations.deinit();

        try @import("types.zig").lower(self, &declarations, true);

        return declarations.spans.finish(self.allocator);
    }
    fn appendNamespaces(self: *Lower) Lower.Error!Range {
        const ast = @import("construction/publication.zig");
        const entry_module = zx.facade.Operation(@import("generated_execution_genz_facade"), "NativeDeclarations", "native_declarations");
        const Input = zx.facade.DerefOne(entry_module.Input);
        const modules = zx.columns.borrow(zx.facade.DerefField(Input, "modules"), @as(*const ir.NativeModuleTable, &self.program.native_modules));
        const FunctionsView = zx.facade.DerefField(Input, "functions");
        const FunctionsExtField = @FieldType(FunctionsView, "external");
        var functions: FunctionsView = undefined;
        var functions_ext: zx.facade.DerefOne(FunctionsExtField) = undefined;

        ir.FunctionTable.bind(FunctionsView, &functions, &functions_ext, &self.program.functions);

        const storage = ast.Writer.init(self);
        const writer = storage.bind();
        var scratch = std.heap.ArenaAllocator.init(self.workspace);

        defer scratch.deinit();

        const span = entry_module.executeCanonical(scratch.allocator(), .{
            .writer = zx.columns.pointer(@FieldType(Input, "writer"), &writer),
            .modules = zx.facade.ref(@FieldType(Input, "modules"), &modules),
            .functions = zx.facade.ref(@FieldType(Input, "functions"), &functions),
            .types = @ptrCast(self.types),
            .layouts = @ptrCast(self.layouts),
        }) catch |err| return ast.failure(err);

        const range = ast.unpackSpan(span);

        return .{ .start = range.start, .len = range.len };
    }
};
