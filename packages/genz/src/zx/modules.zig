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

pub const AstBundle = struct {
    const view = @import("../node/view.zig");
    nodes: @import("../node/storage.zig"),
    range_starts: []const u32,
    range_lens: []const u32,
    text: []const u8,
    pub fn Borrowed(comptime Target: type) type {
        return struct {
            expressions: std.meta.Child(@FieldType(Target, "expressions")),
            statements: std.meta.Child(@FieldType(Target, "statements")),
            declarations: std.meta.Child(@FieldType(Target, "declarations")),
            fields: std.meta.Child(@FieldType(Target, "fields")),
            arms: std.meta.Child(@FieldType(Target, "arms")),
            pub fn bind(self: *const @This()) Target {
                return .{ .expressions = &self.expressions, .statements = &self.statements, .declarations = &self.declarations, .fields = &self.fields, .arms = &self.arms };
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

/// Function types for separately compiled files, with no dependency on their bodies.
pub fn functionSignatures(allocator: std.mem.Allocator, backing: std.mem.Allocator, program: ir.Program, names: Names, facts: Analysis, units: []const FunctionUnit) Error![]u8 {
    var arena = std.heap.ArenaAllocator.init(backing);

    defer arena.deinit();

    var lower = try initialize(arena.allocator(), backing, program, names, facts, null, false);
    const declarations = try @import("modules/signature.zig").lowerUnits(&lower, names.functions, units);

    return @import("../render.zig").renderStored(allocator, lower.builder.nodes, declarations);
}

pub fn functionSignatureDeclarations(allocator: std.mem.Allocator, backing: std.mem.Allocator, program: ir.Program, names: Names, facts: Analysis, units: []const FunctionUnit) Error!AstBundle {
    var lower = try initialize(allocator, backing, program, names, facts, null, false);
    const decls = try @import("modules/signature.zig").lowerUnits(&lower, names.functions, units);
    const text = try @import("../render.zig").renderStored(allocator, lower.builder.nodes, decls);

    return .{ .nodes = lower.builder.nodes.*, .range_starts = try allocator.dupe(u32, &.{decls.start}), .range_lens = try allocator.dupe(u32, &.{decls.len}), .text = text };
}

pub fn typeDeclarations(allocator: std.mem.Allocator, backing: std.mem.Allocator, program: ir.Program, names: Names, facts: Analysis) Error!AstBundle {
    var lower = try initialize(allocator, backing, program, names, facts, null, false);

    lower.shared_types = false;

    return TypeBundle.extract(allocator, &lower);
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
    const Input = std.meta.Child(entry_module.Input);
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
        .writer = @ptrCast(&writer),
    };

    const span = ast.unpackSpan(entry_module.executeIn(lower.allocator, &input) catch |err| return ast.failure(err));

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
    return switch (unit) {
        .entry => entryPrepared(allocator, backing, program, names, facts),
        .types => typesPrepared(allocator, backing, program, names, facts),
        .function => |id| functionPrepared(allocator, backing, program, id, names, facts, false, scratch),
        .regular => |id| functionPrepared(allocator, backing, program, id, names, facts, true, scratch),
    };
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

fn functionPrepared(allocator: std.mem.Allocator, backing: std.mem.Allocator, program: ir.Program, id: ir.FunctionId, names: Names, facts: Analysis, regular: bool, scratch: ?*TypeScratch) Error![]u8 {
    if (@backingInt(id) >= program.functions.count()) return error.InvalidFunction;

    var arena = std.heap.ArenaAllocator.init(backing);

    defer arena.deinit();

    const working = scratch;

    defer if (working) |storage| storage.reset();

    const temporary = arena.allocator();
    var lower = try initialize(temporary, backing, program, names, facts, working, false);
    const declarations = try @import("module/execution/frame.zig").lowerFunction(&lower, id, regular);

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
    const AbiInput = std.meta.Child(abi_generator.Input);
    pub const Alias = std.meta.Child(std.meta.Child(@FieldType(AbiInput, "aliases")));

    pub fn render(allocator: std.mem.Allocator, type_names: []const []const u8, aliases: []const Alias, imported: bool) std.mem.Allocator.Error![]u8 {
        return renderGenerated(allocator, type_names, aliases, imported);
    }
    fn renderGenerated(allocator: std.mem.Allocator, type_names: []const []const u8, source: []const Alias, imported: bool) std.mem.Allocator.Error![]u8 {
        var arena = std.heap.ArenaAllocator.init(allocator);

        defer arena.deinit();

        const temporary = arena.allocator();
        const Rows = @FieldType(AbiInput, "aliases");
        const aliases = try zx.columns.pointers(Rows, temporary, source);
        const input: AbiInput = .{ .names = type_names, .aliases = aliases, .imported = imported };

        const output = abi_generator.executeIn(temporary, &input) catch |err| switch (err) {
            error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
            else => unreachable,
        };

        if (!output.valid) return error.OutOfMemory;

        return printer.render(allocator, temporary, std.meta.Child(abi_generator.Output), output);
    }
};

pub const TypeBundle = struct {
    const printer = @import("../render.zig");
    const Range = @import("../node/stored.zig").Declarations;

    pub fn render(allocator: std.mem.Allocator, self: *Lower) Lower.Error![]u8 {
        const first = self.builder.nodes.declaration_rows.tags.items.len;

        try @import("types.zig").lower(self, null, true);

        const end = self.builder.nodes.declaration_rows.tags.items.len;
        const roots = try appendNamespaces(self);

        return printer.renderStoredScoped(allocator, self.workspace, self.builder.nodes, &.{
            .{ .start = @intCast(first), .len = @intCast(end - first) },
            roots,
        });
    }
    pub fn extract(allocator: std.mem.Allocator, self: *Lower) Lower.Error!AstBundle {
        const first: u32 = @intCast(self.builder.nodes.declaration_rows.tags.items.len);

        try @import("types.zig").lower(self, null, true);

        const len: u32 = @intCast(self.builder.nodes.declaration_rows.tags.items.len - first);
        const roots = try appendNamespaces(self);
        const text = try printer.renderStoredScoped(allocator, self.workspace, self.builder.nodes, &.{ .{ .start = first, .len = len }, roots });

        return .{ .nodes = self.builder.nodes.*, .range_starts = try allocator.dupe(u32, &.{ first, roots.start }), .range_lens = try allocator.dupe(u32, &.{ len, roots.len }), .text = text };
    }
    fn appendNamespaces(self: *Lower) Lower.Error!Range {
        const ast = @import("construction/publication.zig");
        const entry_module = zx.facade.Operation(@import("generated_execution_genz_facade"), "NativeDeclarations", "native_declarations");
        const Input = std.meta.Child(entry_module.Input);
        const modules = zx.columns.borrow(std.meta.Child(@FieldType(Input, "modules")), @as(*const ir.NativeModuleTable, &self.program.native_modules));
        const functions = zx.columns.borrow(std.meta.Child(@FieldType(Input, "functions")), @as(*const ir.FunctionTable, &self.program.functions));
        const storage = ast.Writer.init(self);
        const writer = storage.bind();
        var scratch = std.heap.ArenaAllocator.init(self.workspace);

        defer scratch.deinit();

        const span = entry_module.executeIn(scratch.allocator(), &.{
            .writer = @ptrCast(&writer),
            .modules = &modules,
            .functions = &functions,
            .types = @ptrCast(self.types),
            .layouts = @ptrCast(self.layouts),
        }) catch |err| return ast.failure(err);

        const range = ast.unpackSpan(span);

        return .{ .start = range.start, .len = range.len };
    }
};
