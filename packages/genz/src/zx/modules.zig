const std = @import("std");
const ir = @import("zx").ir;
const node = @import("../node.zig");
const Lower = @import("lower.zig");
const publication = @import("../node/blocks.zig").DeclarationSequence;
const generated = @import("genz_options").generated_analysis;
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

/// Function types for separately compiled files. Bodies are deliberately absent: importing a type
/// must not pull the owning function and its dependency graph into another compilation unit.
pub fn signatures(allocator: std.mem.Allocator, backing: std.mem.Allocator, program: ir.Program, names: Names, facts: Analysis, units: []const Unit) Error![]u8 {
    return signatureFiles(allocator, backing, program, names, facts, units);
}

pub fn functionSignatures(allocator: std.mem.Allocator, backing: std.mem.Allocator, program: ir.Program, names: Names, facts: Analysis, units: []const FunctionUnit) Error![]u8 {
    return signatureFiles(allocator, backing, program, names, facts, units);
}

fn signatureFiles(allocator: std.mem.Allocator, backing: std.mem.Allocator, program: ir.Program, names: Names, facts: Analysis, units: anytype) Error![]u8 {
    var arena = std.heap.ArenaAllocator.init(backing);

    defer arena.deinit();

    const temporary = arena.allocator();
    var lower = try initialize(temporary, backing, program, names, facts, null, false);
    var output = publication.init(lower.builder.nodes, lower.workspace);

    defer if (generated) output.deinit();

    try output.append(temporary, .{ .constant = .{ .name = "std", .value = try lower.builtin(.import, &.{try lower.builder.string("std")}) } });
    try @import("types.zig").lower(&lower, &output, false);

    if (generated) {
        try @import("modules/signature.zig").lowerUnits(&lower, &output, names.functions, units);
    } else {
        try signatureSeed(&lower, &output, names, units);
    }

    return @import("../render.zig").renderStored(allocator, lower.builder.nodes, try publication.finish(&output, lower.builder.nodes, temporary));
}

fn signatureSeed(lower: *Lower, output: *publication.Output, names: Names, units: anytype) Error!void {
    const temporary = lower.allocator;
    var emitted: std.StringHashMapUnmanaged(void) = .empty;

    for (units) |item| {
        const unit = if (@TypeOf(item) == FunctionUnit) item.unit() else item;

        const id = switch (unit) {
            .function, .regular => |id| id,
            else => continue,
        };

        const path = names.functions[@backingInt(id)];
        const name = std.fs.path.stem(path);

        if ((try emitted.getOrPut(temporary, name)).found_existing) continue;

        var selected = lower.*;
        const index = @backingInt(id);

        if (index >= selected.program.functions.count()) return error.InvalidFunction;
        try selected.selectFunction(id);

        const native = selected.program.functions.native_modules[index] != null;
        const value = !native and selected.value_functions[index];
        var variants: std.ArrayList(node.Declaration) = .empty;

        if (!value or unit == .regular) {
            const prototype = if (native) native_prototype: {
                const signature = ir.SignatureTable.read(&selected.program.functions, index);

                break :native_prototype try @import("external.zig").prototype(&selected, &signature, index);
            } else try selected.prototype("signature", false);

            try variants.append(temporary, try signatureType(&selected, "call", prototype));
        }

        if (value) try variants.append(temporary, try signatureType(&selected, "callValue", try selected.valuePrototype("signature")));
        try output.append(temporary, .{ .constant = .{ .name = name, .exported = true, .value = try lower.builder.expression(.{ .namespace_type = variants.items }) } });
    }
}

fn signatureType(lower: *Lower, name: []const u8, prototype: node.Function) Error!node.Declaration {
    var function_type = prototype;
    function_type.name = "signature";
    function_type.exported = false;
    function_type.inlined = false;
    function_type.body = try lower.builder.statements(&.{.unreachable_stmt});

    const parameters = try lower.allocator.dupe(node.Field, prototype.parameters);

    for (parameters) |*parameter| parameter.name = "_";

    function_type.parameters = parameters;

    const declarations = try lower.allocator.dupe(node.Declaration, &.{.{ .function = function_type }});
    const container = try lower.builder.expression(.{ .namespace_type = declarations });

    return .{ .constant = .{ .name = name, .exported = true, .value = try lower.builtin(.TypeOf, &.{try lower.builder.field(container, "signature")}) } };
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
    if (comptime !@import("genz_options").generated_analysis) return @import("public_exports_seed.zig").append(lower, names, members);

    const publicationFailure = @import("construction/publication.zig").failure;
    const entry_module = @import("generated_public_exports");
    const Input = std.meta.Child(entry_module.Input);
    const zx = @import("zx");
    const member_names = zx.memory.borrowTextColumn("name", members);
    const functions = zx.memory.borrowReadColumn(ir.FunctionId, "function", members);
    const start: u32 = @intCast(lower.builder.nodes.declaration_rows.tags.items.len);

    const input: Input = .{
        .names = zx.columns.pointer(@FieldType(Input, "names"), &member_names),
        .functions = zx.columns.pointer(@FieldType(Input, "functions"), &functions),
        .count = members.len,
        .paths = names.functions,
        .expression_base = @intCast(lower.builder.nodes.expressions.tags.items.len),
        .declaration_base = start,
    };

    const output = zx.columns.invoke(entry_module.executeValue, lower.allocator, &input) catch |err| return publicationFailure(err);

    if (!output.valid) return error.OutOfMemory;

    const Output = std.meta.Child(entry_module.Output);
    const Expressions = std.meta.Child(@FieldType(Output, "expressions"));
    const Declarations = std.meta.Child(@FieldType(Output, "declarations"));
    const columns = zx.columns;
    const expressions = columns.view(Expressions, output.expressions);
    const declarations = columns.view(Declarations, output.declarations);
    const rows = @import("../node/import_payloads.zig").Dense;

    rows.appendBorrowed(lower.allocator, &lower.builder.nodes.expressions, &expressions) catch |err| return publicationFailure(err);
    rows.appendBorrowed(lower.allocator, &lower.builder.nodes.declaration_rows, &declarations) catch |err| return publicationFailure(err);

    return .{ .start = start, .len = @intCast(output.declarations.tags.len) };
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

    const working = if (@import("genz_options").generated_analysis) scratch else null;

    defer if (working) |storage| storage.reset();

    const temporary = arena.allocator();
    var lower = try initialize(temporary, backing, program, names, facts, working, false);
    const native = program.functions.native_modules[@backingInt(id)] != null;

    if (!generated) {
        const context = @import("functions/context.zig");

        try lower.selectFunction(id);

        context.selectPlan(&lower, id);

        if (!native) try context.reserve(&lower);
    }

    const workflow = Workflow;
    const form = workflow.functionForm(native, lower.value_functions[@backingInt(id)], regular);
    const declarations = try @import("module/execution/frame.zig").lowerFunction(&lower, id, form);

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
    const Builder = @import("../builder.zig");
    const zx = @import("zx");
    const printer = @import("../render.zig").Generated;
    const abi_generator = @import("generated_abi_view");
    const AbiInput = std.meta.Child(abi_generator.Input);

    pub const Alias = if (@import("genz_options").generated_analysis)
        std.meta.Child(std.meta.Child(@FieldType(AbiInput, "aliases")))
    else
        struct { name: []const u8, identity: []const u8 };

    pub fn render(allocator: std.mem.Allocator, type_names: []const []const u8, aliases: []const Alias, imported: bool) std.mem.Allocator.Error![]u8 {
        if (@import("genz_options").generated_analysis) return renderGenerated(allocator, type_names, aliases, imported);

        var arena = std.heap.ArenaAllocator.init(allocator);

        defer arena.deinit();

        const temporary = arena.allocator();
        const builder = try Builder.init(temporary);
        var declarations: std.ArrayList(node.Declaration) = .empty;
        const canonical = try builder.identifier("canonical");

        if (imported) {
            try declarations.append(temporary, .{ .constant = .{ .name = "canonical", .value = try builder.expression(.{ .builtin = .{ .name = .import, .arguments = try temporary.dupe(node.ExpressionId, &.{try builder.string("zxc_abi_canonical")}) } }) } });
            for (type_names) |name| try declarations.append(temporary, .{ .constant = .{ .name = name, .value = try builder.expression(.{ .field = .{ .target = canonical, .name = name } }), .exported = true } });
        }

        for ([_][]const u8{ "native", "layouts" }) |namespace| {
            const name = try std.fmt.allocPrint(temporary, "{s}_by_identity", .{namespace});
            const target = if (imported) try builder.expression(.{ .field = .{ .target = canonical, .name = name } }) else try builder.identifier(name);
            const members = try temporary.alloc(node.Declaration, aliases.len);

            for (aliases, members) |alias, *member| member.* = .{ .constant = .{ .name = alias.name, .value = try builder.expression(.{ .field = .{ .target = target, .name = alias.identity } }), .exported = true } };
            try declarations.append(temporary, .{ .constant = .{ .name = namespace, .value = try builder.expression(.{ .namespace_type = members }), .exported = true } });
        }

        return @import("../render.zig").render(allocator, builder.nodes, declarations.items);
    }
    /// Renders a generated alias list while its row pointers are still borrowed.
    pub fn renderBorrowed(allocator: std.mem.Allocator, type_names: []const []const u8, aliases: anytype, imported: bool) std.mem.Allocator.Error![]u8 {
        if (comptime @import("genz_options").generated_analysis) return renderGeneratedBorrowed(allocator, type_names, aliases, imported, null);

        const values = try allocator.alloc(Alias, aliases.len);

        defer allocator.free(values);

        for (aliases, values) |source, *target| target.* = .{ .name = source.name, .identity = source.identity };

        return render(allocator, type_names, values, imported);
    }
    pub fn renderRootBorrowed(allocator: std.mem.Allocator, canonical: []const u8, aliases: anytype) std.mem.Allocator.Error![]u8 {
        if (comptime @import("genz_options").generated_analysis) return renderGeneratedBorrowed(allocator, &.{}, aliases, false, canonical);

        const root = try renderBorrowed(allocator, &.{}, aliases, false);

        defer allocator.free(root);

        return std.mem.concat(allocator, u8, &.{ canonical, "\n", root });
    }
    fn renderGenerated(allocator: std.mem.Allocator, type_names: []const []const u8, aliases: []const Alias, imported: bool) std.mem.Allocator.Error![]u8 {
        var arena = std.heap.ArenaAllocator.init(allocator);

        defer arena.deinit();

        const temporary = arena.allocator();
        const borrowed = try zx.columns.pointers(@FieldType(AbiInput, "aliases"), temporary, aliases);

        return printGenerated(allocator, temporary, type_names, borrowed, imported, null);
    }
    fn renderGeneratedBorrowed(allocator: std.mem.Allocator, type_names: []const []const u8, aliases: anytype, imported: bool, canonical: ?[]const u8) std.mem.Allocator.Error![]u8 {
        var arena = std.heap.ArenaAllocator.init(allocator);

        defer arena.deinit();

        return printGenerated(allocator, arena.allocator(), type_names, zx.columns.slice(@FieldType(AbiInput, "aliases"), aliases), imported, canonical);
    }
    fn printGenerated(allocator: std.mem.Allocator, temporary: std.mem.Allocator, type_names: []const []const u8, aliases: @FieldType(AbiInput, "aliases"), imported: bool, canonical: ?[]const u8) std.mem.Allocator.Error![]u8 {
        const input: AbiInput = .{ .names = type_names, .aliases = aliases, .imported = imported };

        const output = abi_generator.executeIn(temporary, &input) catch |err| switch (err) {
            error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
            else => unreachable,
        };

        if (!output.valid) return error.OutOfMemory;

        var writer: zx.memory.ByteWriter = .{ .allocator = allocator };

        defer writer.deinit();

        if (canonical) |canonical_types| {
            try writer.buffer.ensureUnusedCapacity(allocator, canonical_types.len + 1);
            try zx.memory.ByteWriter.appendBytes(&writer, canonical_types);
            try zx.memory.ByteWriter.appendByte(&writer, '\n');
        }

        try printer.write(&writer, temporary, std.meta.Child(abi_generator.Output), output);

        return writer.finish();
    }
};

pub const Workflow = struct {
    const signature_selection = if (generated) @import("generated_signature_module_select") else void;

    pub const FunctionForm = if (generated)
        @import("expressions/evaluate.zig").Api.ModuleFunctionForm
    else
        enum { Native, Regular, RegularAndValue, Value };

    pub fn functionForm(external: bool, value: bool, regular: bool) FunctionForm {
        if (!generated) {
            if (external) return .Native;
            if (!value) return .Regular;

            return if (regular) .RegularAndValue else .Value;
        }

        const table = comptime variants();
        const index = variantIndex(external, value, regular);

        return table[index];
    }
    fn variantIndex(external: bool, value: bool, regular: bool) usize {
        return @as(usize, @intFromBool(external)) << 2 | @as(usize, @intFromBool(value)) << 1 | @intFromBool(regular);
    }

    fn variants() [8]FunctionForm {
        var forms: [8]FunctionForm = undefined;

        for (&forms, 0..) |*form, index| {
            var fixed = std.heap.FixedBufferAllocator.init(&.{});

            const input: std.meta.Child(signature_selection.Input) = .{
                .external = index & 4 != 0,
                .value_function = index & 2 != 0,
                .pointer_variant = index & 1 != 0,
            };

            const selection = signature_selection.executeValue(fixed.allocator(), &input) catch unreachable;

            form.* = @fromBackingInt(@backingInt(selection));
        }

        return forms;
    }
};

pub const TypeBundle = struct {
    const zx = @import("zx");
    const printer = @import("../render.zig");
    const Range = @import("../node/stored.zig").Declarations;

    pub fn render(allocator: std.mem.Allocator, self: *Lower) Lower.Error![]u8 {
        if (!@import("genz_options").generated_analysis) {
            const declarations = try @import("type_bundle/seed.zig").declarations(self);
            const stored = try self.builder.nodes.declarations(self.allocator, declarations);

            return printer.renderStoredScoped(allocator, self.workspace, self.builder.nodes, &.{stored});
        }

        const first = self.builder.nodes.declaration_rows.tags.items.len;

        try @import("types.zig").lower(self, null, true);

        const end = self.builder.nodes.declaration_rows.tags.items.len;
        const roots = try appendNamespaces(self, @intCast(end));

        const ranges = [_]Range{
            .{ .start = @intCast(first), .len = @intCast(end - first) },
            roots,
        };

        return printer.renderStoredScoped(allocator, self.workspace, self.builder.nodes, &ranges);
    }
    fn appendNamespaces(self: *Lower, declaration_base: u32) Lower.Error!Range {
        const native_entry = @import("generated_native_declarations");
        const Input = std.meta.Child(native_entry.Input);
        const Modules = std.meta.Child(@FieldType(Input, "modules"));
        const Functions = std.meta.Child(@FieldType(Input, "functions"));
        var scratch = std.heap.ArenaAllocator.init(self.workspace);

        defer scratch.deinit();

        var modules: Modules = undefined;
        var functions: Functions = undefined;

        inline for (@typeInfo(Modules).@"struct".field_names) |name| {
            @field(modules, name) = zx.columns.slice(@FieldType(Modules, name), @field(self.program.native_modules, name));
        }

        inline for (@typeInfo(Functions).@"struct".field_names) |name| {
            @field(functions, name) = zx.columns.slice(@FieldType(Functions, name), @field(self.program.functions, name));
        }

        const input = Input{
            .modules = &modules,
            .functions = &functions,
            .types = @ptrCast(self.types),
            .layouts = @ptrCast(self.layouts),
            .expression_base = @intCast(self.builder.nodes.expressions.tags.items.len),
            .declaration_base = declaration_base,
        };

        const output = native_entry.executeIn(scratch.allocator(), &input) catch |err| switch (err) {
            error.OutOfMemory, error.IntegerOverflow => return error.OutOfMemory,
            else => unreachable,
        };

        if (!output.valid) return error.OutOfMemory;

        @import("../node/import_module.zig").appendBorrowed(self.allocator, self.builder.nodes, std.meta.Child(native_entry.Output), output) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.InvalidAst => unreachable,
        };

        return .{ .start = output.root_start, .len = output.root_count };
    }
};
