const Lower = @import("../../lower.zig");
const Frame = @import("frame.zig");
const emission = Declarations;
const Error = Lower.Error;

pub fn emitModuleStandard(frame: *Frame) Error!void {
    const self = frame.lowering;

    if (frame.function == null) return emission.standard(self, &frame.output);

    const std_import = try self.builtin(.import, &.{try self.builder.string("std")});

    try frame.output.append(self.allocator, .{ .constant = .{ .name = "std", .value = std_import } });
}

pub fn emitModuleImports(frame: *Frame) Error!void {
    const self = frame.lowering;

    const selected = frame.function orelse {
        self.native_names = try publishNativeImports(self, &frame.output);

        return;
    };

    const external = self.program.functions.native_modules[@backingInt(selected)].?;
    const modules = self.program.native_modules;
    const module = modules.at(external);
    const native_names = try self.allocator.alloc([]const u8, modules.count());

    @memset(native_names, "");

    native_names[external] = "zx_native";
    self.native_names = native_names;

    const value = try self.builtin(.import, &.{try self.builder.string(module.import_name)});

    try frame.output.append(self.allocator, .{ .constant = .{ .name = "zx_native", .value = value } });
}

pub fn emitModuleTypes(frame: *Frame) Error!void {
    return @import("../../types.zig").lower(frame.lowering, &frame.output, false);
}

pub fn emitModuleExports(frame: *Frame) Error!void {
    return emission.exports(frame.lowering, &frame.output);
}

pub fn emitModuleAliases(frame: *Frame) Error!void {
    return emission.contracts(frame.lowering, &frame.output);
}

pub fn emitModuleStore(frame: *Frame) Error!void {
    return emitPendingStore(frame.lowering, &frame.output);
}

pub fn emitPendingStore(self: *Lower, output: *@import("../../../node/blocks.zig").DeclarationSequence.Output) Lower.Error!void {
    if (!@import("genz_options").generated_analysis) return @import("../../store/transaction_seed.zig").declaration(self, output);

    const std = @import("std");
    const publication = @import("../../construction/publication.zig");
    const entry = @import("generated_store_pending_type");
    const Input = std.meta.Child(entry.Input);
    const Types = std.meta.Child(@FieldType(Input, "types"));

    const request: Types = .{
        .frame = @ptrCast(self),
        .ids = self.program.stores.types,
    };

    const ast_writer = publication.Writer.init(self);
    const writer = ast_writer.bind();

    const input: Input = .{
        .writer = @ptrCast(&writer),
        .types = &request,
        .name = self.pending_name,
    };

    var scratch = std.heap.ArenaAllocator.init(self.workspace);
    var buffer: [std.heap.page_size_min]u8 = undefined;
    var memory = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

    defer scratch.deinit();

    const span = entry.executeIn(memory.allocator(), &input) catch |err| return publication.failure(err);
    const declarations = publication.unpackSpan(span);

    try output.spans.append(.{ .start = declarations.start, .len = declarations.len });
}

pub fn emitModuleEntry(frame: *Frame) Error!void {
    return @import("../../entry.zig").declarations(frame.lowering, &frame.output);
}

pub fn emitModuleValueEntry(frame: *Frame) Error!void {
    return @import("../../entry.zig").Values.declarations(frame.lowering, &frame.output);
}

pub fn emitModuleParallelAllocator(frame: *Frame) Error!void {
    const output = if (frame.function == null) &frame.suffix else &frame.output;

    return ParallelAllocator.append(frame.lowering, output);
}

pub fn emitModuleComparison(frame: *Frame, index: u64) Error!void {
    const self = frame.lowering;
    const type_id = frame.comparisons.rows.items[@intCast(index)];

    const ordering = if (@import("genz_options").generated_analysis)
        try Ordering.lower(self, type_id)
    else
        try @import("../../comparison/seed.zig").ordering(self, type_id);
    try frame.suffix.append(self.allocator, ordering);
}

pub fn suffixSeed(frame: *Frame) Error!void {
    if (frame.lowering.uses_parallel) try emitModuleParallelAllocator(frame);
    for (0..frame.comparisons.rows.items.len) |index| try emitModuleComparison(frame, index);
}

const ParallelAllocator = struct {
    const std = @import("std");

    pub fn append(self: *Lower, output: *@import("../../../node/blocks.zig").DeclarationSequence.Output) Lower.Error!void {
        if (!@import("genz_options").generated_analysis) {
            const value = try @import("../../allocator_seed.zig").lower(self, false);

            return output.append(self.allocator, .{ .constant = .{ .name = "zx_parallel_allocator", .value = value } });
        }

        const value = try @import("../../construction/publication.zig").appendAllocator(self, false);
        const entry = @import("generated_parallel_allocator_alias");
        var scratch = std.heap.ArenaAllocator.init(self.workspace);
        var buffer: [std.heap.page_size_min]u8 = undefined;
        var memory = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

        defer scratch.deinit();

        const columns = entry.executeIn(memory.allocator(), @backingInt(value)) catch |err| return failure(err);

        output.appendColumns(self.allocator, columns, true) catch |err| return failure(err);
    }
    fn failure(err: anyerror) Lower.Error {
        return switch (err) {
            error.OutOfMemory, error.IntegerOverflow, error.Overflow => error.OutOfMemory,
            else => unreachable,
        };
    }
};

const Declarations = struct {
    const std = @import("std");
    const zx = @import("zx");
    const view = @import("../../../node/view.zig");
    const seed = @import("../seed.zig");
    const generated = @import("genz_options").generated_analysis;

    pub fn standard(self: *Lower, output: *@import("../../../node/blocks.zig").DeclarationSequence.Output) Lower.Error!void {
        if (!generated) return seed.standard(self, output);

        const entry = @import("generated_module_standard");
        const input = context(std.meta.Child(entry.Input), self);
        var scratch = std.heap.ArenaAllocator.init(self.workspace);
        var buffer: [std.heap.page_size_min]u8 = undefined;
        var memory = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

        defer scratch.deinit();

        const result = entry.executeIn(memory.allocator(), &input) catch |err| return failure(err);

        try publish(self, output, result);
    }

    pub fn exports(self: *Lower, output: *@import("../../../node/blocks.zig").DeclarationSequence.Output) Lower.Error!void {
        if (!generated) return seed.exports(self, output);

        const entry = @import("generated_module_exports");
        const Input = std.meta.Child(entry.Input);
        var scratch = std.heap.ArenaAllocator.init(self.workspace);
        var buffer: [std.heap.page_size_min]u8 = undefined;
        var memory = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

        defer scratch.deinit();

        const names = try exportNames(memory.allocator(), self);
        const values = try memory.allocator().alloc(u32, self.program.exports.len);

        for (self.program.exports, values) |item, *value| value.* = @backingInt(try self.typeExpr(item.type_id));

        const bases = context(std.meta.Child(@FieldType(Input, "bases")), self);
        const input: Input = .{ .names = names, .values = values, .io = self.entry_flags.io, .process = self.entry_flags.process, .bases = &bases };
        const result = entry.executeIn(memory.allocator(), &input) catch |err| return failure(err);

        try publish(self, output, result);
    }
    pub fn contracts(self: *Lower, output: *@import("../../../node/blocks.zig").DeclarationSequence.Output) Lower.Error!void {
        if (!generated) return seed.contracts(self, output);

        const query = @import("generated_module_contracts");
        const Input = std.meta.Child(query.Input);
        var scratch = std.heap.ArenaAllocator.init(self.workspace);
        var buffer: [std.heap.page_size_min]u8 = undefined;
        var memory = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

        defer scratch.deinit();

        const names = try exportNames(memory.allocator(), self);
        const input: Input = .{ .names = names };
        var empty = std.heap.FixedBufferAllocator.init(&.{});
        const missing = zx.columns.invoke(query.executeValue, empty.allocator(), &input) catch |err| return failure(err);
        const entry = @import("generated_module_aliases");
        const AliasInput = std.meta.Child(entry.Input);

        const aliases: AliasInput = .{
            .input_type = if (missing.input) @backingInt(try self.typeExpr(self.program.input_type)) else null,
            .output_type = if (missing.output) @backingInt(try self.typeExpr(self.program.output_type)) else null,
        };

        const result = entry.executeIn(memory.allocator(), &aliases) catch |err| return failure(err);

        if (!result.valid) return error.OutOfMemory;

        try appendDeclarations(self, output, result.table);
    }
    fn exportNames(allocator: std.mem.Allocator, self: *const Lower) Lower.Error![]const []const u8 {
        const names = try allocator.alloc([]const u8, self.program.exports.len);

        for (self.program.exports, names) |item, *name| name.* = item.name;

        return names;
    }
    fn context(comptime Bases: type, self: *const Lower) Bases {
        return .{
            .capture = null,
            .expression_base = @intCast(self.builder.nodes.expressions.tags.items.len),
            .statement_base = @intCast(self.builder.nodes.statements.tags.items.len),
            .field_base = @intCast(self.builder.nodes.field_columns.count()),
            .serial = self.serial,
        };
    }

    fn publish(self: *Lower, output: *@import("../../../node/blocks.zig").DeclarationSequence.Output, result: anytype) Lower.Error!void {
        if (!result.valid) return error.OutOfMemory;

        const expressions = view.join(result.expressions.*, result.forms.*);
        @import("../../../node/import_payloads.zig").Dense.appendBorrowingText(self.allocator, &self.builder.nodes.expressions, &expressions) catch |err| return failure(err);

        try appendDeclarations(self, output, result.declarations);
    }

    fn appendDeclarations(self: *Lower, output: *@import("../../../node/blocks.zig").DeclarationSequence.Output, source: anytype) Lower.Error!void {
        output.appendColumns(self.allocator, source, true) catch |err| return failure(err);
    }

    fn failure(err: anyerror) Lower.Error {
        return switch (err) {
            error.OutOfMemory, error.IntegerOverflow, error.Overflow => error.OutOfMemory,
            else => unreachable,
        };
    }
};

const Ordering = struct {
    const std = @import("std");
    const zx = @import("zx");
    const node = @import("../../../node.zig");
    const view = @import("../../../node/view.zig");
    const rows = @import("../../../node/import_payloads.zig").Dense;

    pub fn lower(self: *Lower, type_id: zx.ir.TypeId) Lower.Error!node.Declaration {
        const generated = @import("generated_ordering_emit");
        const Input = std.meta.Child(generated.Input);
        const Output = std.meta.Child(generated.Output);
        const Naming = std.meta.Child(@FieldType(Input, "naming"));

        const naming: Naming = .{
            .type_id = @backingInt(type_id),
            .scalar = @backingInt(self.program.typeOf(type_id).scalar),
            .named = self.type_names != null,
        };

        const type_expr = try self.typeExpr(type_id);

        const input: Input = .{
            .naming = &naming,
            .type_expr = @backingInt(type_expr),
            .expression_base = @intCast(self.builder.nodes.expressions.tags.items.len),
            .statement_base = @intCast(self.builder.nodes.statements.tags.items.len),
        };

        var scratch = std.heap.ArenaAllocator.init(self.workspace);
        var buffer: [std.heap.page_size_min]u8 = undefined;
        var buffered = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

        defer scratch.deinit();

        const output = zx.columns.invoke(generated.executeValue, buffered.allocator(), @as(*const Input, &input)) catch |err| switch (err) {
            error.OutOfMemory, error.IntegerOverflow => return error.OutOfMemory,
            else => unreachable,
        };

        if (!output.valid) return error.OutOfMemory;

        const expression_rows = zx.columns.view(std.meta.Child(@FieldType(Output, "expressions")), output.expressions);
        const forms = zx.columns.view(std.meta.Child(@FieldType(Output, "forms")), output.forms);
        const statements = zx.columns.view(std.meta.Child(@FieldType(Output, "statements")), output.statements);
        const expressions = view.join(expression_rows, forms);

        try append(self, &self.builder.nodes.expressions, &expressions);
        try append(self, &self.builder.nodes.statements, &statements);

        const parameters = try self.allocator.alloc(node.Field, output.fields.name.len);

        for (parameters, 0..) |*field, index| field.* = .{
            .name = try self.allocator.dupe(u8, output.fields.name[index]),
            .value = @fromBackingInt(output.fields.value[index]),
            .default_value = if (output.fields.default_value[index]) |id| @fromBackingInt(id) else null,
            .comptime_parameter = output.fields.comptime_parameter[index],
        };

        const declaration = output.declaration;

        return .{ .function = .{
            .name = try self.allocator.dupe(u8, declaration.function_name[0]),
            .parameters = parameters[declaration.function_parameters_start[0]..][0..declaration.function_parameters_len[0]],
            .return_type = @fromBackingInt(declaration.function_return_type[0]),
            .body = .{ .start = declaration.function_body_start[0], .len = declaration.function_body_len[0] },
            .exported = declaration.function_exported[0],
            .abi_export = declaration.function_abi_export[0],
            .inlined = declaration.function_inlined[0],
            .calling_convention = if (declaration.function_calling_convention[0]) |id| @fromBackingInt(id) else null,
        } };
    }

    fn append(self: *Lower, target: anytype, source: anytype) Lower.Error!void {
        rows.append(self.allocator, target, source) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.InvalidAst => unreachable,
        };
    }
};

fn publishNativeImports(self: *Lower, declarations: *@import("../../../node/blocks.zig").DeclarationSequence.Output) Lower.Error![]const []const u8 {
    if (!@import("genz_options").generated_analysis) return @import("../../imports/seed.zig").lower(self, declarations);

    const std = @import("std");
    const view = @import("../../../node/view.zig");
    const generated = @import("generated_native_imports");
    const Input = std.meta.Child(generated.Input);
    var scratch = std.heap.ArenaAllocator.init(self.workspace);

    defer scratch.deinit();

    const prelude = try declarations.spans.finish(self.allocator);
    const expressions = view.rows(std.meta.Child(@FieldType(Input, "expressions")), self.builder.nodes.expressions);
    const previous = view.rows(std.meta.Child(@FieldType(Input, "declarations")), self.builder.nodes.declaration_rows);

    const input = Input{
        .expressions = &expressions,
        .declarations = &previous,
        .first = prelude.start,
        .count = prelude.len,
        .publication_base = @intCast(self.builder.nodes.declaration_rows.tags.items.len),
        .modules = self.program.native_modules.import_names,
        .expression_base = @intCast(self.builder.nodes.expressions.tags.items.len),
    };

    const output = generated.executeIn(scratch.allocator(), &input) catch |err| switch (err) {
        error.OutOfMemory, error.IntegerOverflow => return error.OutOfMemory,
        else => unreachable,
    };

    if (!output.valid) return error.OutOfMemory;

    const imported = view.join(output.expressions.*, output.forms.*);

    @import("../../../node/import_payloads.zig").Dense.append(self.allocator, &self.builder.nodes.expressions, &imported) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidAst => unreachable,
    };

    declarations.appendColumns(self.allocator, output.declarations, false) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidAst => unreachable,
    };

    const names = try self.allocator.alloc([]const u8, output.alias_offsets.len);
    const published = self.builder.nodes.declaration_rows.payloads.constant.fields.name.values.items;

    for (names, output.alias_offsets) |*name, offset| name.* = published[offset];

    return names;
}
