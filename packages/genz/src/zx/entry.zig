const Lower = @import("lower.zig");
const emit = Emission;

pub fn declarations(lowering: *Lower, output: *@import("../node/blocks.zig").DeclarationSequence.Output) Lower.Error!void {
    if (!emit.generated) return @import("entry/seed.zig").declarations(lowering, output);

    const route = Policy.base(lowering);
    var inner = try lowering.function(route.name, route.exported);

    inner.function.exported = true;

    try output.append(lowering.allocator, inner);
    if (route.forward) try emit.arena(lowering, output, inner.function);
}

const State = struct {
    const node = @import("../node.zig");
    const types = @import("types.zig");
    const aggregate = @import("aggregate.zig");
    const conversion = @import("state_value/conversion.zig");

    pub fn declarations(self: *Lower, output: *@import("../node/blocks.zig").DeclarationSequence.Output, name: []const u8) Lower.Error!bool {
        if (!emit.generated) return @import("entry/state_seed.zig").declarations(self, output);

        if (Policy.forwarded(self)) |function| {
            try emit.alias(self, output, true, try self.requestFunction(function, .value));

            return false;
        }

        var state = try self.functionValue(name);

        state.function.exported = true;

        try output.append(self.allocator, state);
        try view(self, output, state.function);

        return true;
    }
    fn view(self: *Lower, output: *@import("../node/blocks.zig").DeclarationSequence.Batch, state: node.Function) Lower.Error!void {
        const saved = try @import("state_value/root.zig").enter(self);

        defer if (saved) |scope| scope.restore();

        @import("functions/context.zig").reset(self, .StateView);

        const input_type = try types.get(self, self.view_types, self.program.input_type);
        const prepared = try emit.prepare(self, state.parameters, input_type);
        const arguments = prepared.arguments;
        var body = self.builder.statementSequence(self.workspace);

        defer body.deinit();

        arguments[1] = try conversion.convert(self, &body, self.program.input_type, arguments[1], .view_value);

        const result = try aggregate.bind(self, &body, try emit.call(self, state.name, arguments));
        const returned = try conversion.convert(self, &body, self.program.output_type, result, .view_layout);
        const output_type = try types.get(self, self.view_types, self.program.output_type);
        const references = try self.referenceBlock();
        const values = try body.block(self.allocator);

        const statements = try @import("../node/blocks.zig").tail(
            self.allocator,
            self.builder.nodes,
            &.{ references.start, values.start },
            &.{ references.len, values.len },
        );

        try emit.finish(self, output, .{
            .state = state,
            .value = returned,
            .output_type = output_type,
            .parameters = prepared.parameters,
            .body = statements,
        });
    }
};

pub const Values = struct {
    pub fn declarations(lowering: *Lower, output: *@import("../node/blocks.zig").DeclarationSequence.Output) Lower.Error!void {
        if (!emit.generated) return @import("entry/values_seed.zig").declarations(lowering, output);
        if (!lowering.entry_flags.value) return;

        const route = Policy.value(lowering);

        if (route.state and try State.declarations(lowering, output, route.state_name)) return;
        if (route.value == .Alias) return emit.alias(lowering, output, false, null);

        lowering.public_value_output = route.public_value_output;
        defer lowering.public_value_output = false;
        var value = if (route.value == .Aggregate) try lowering.functionValue(route.name) else try lowering.function(route.name, false);

        value.function.exported = true;

        try output.append(lowering.allocator, value);
    }
};

const Emission = struct {
    const std = @import("std");
    const zx = @import("zx");
    const node = @import("../node.zig");
    const rows = @import("../node/import_payloads.zig").Dense;
    const field_rows = @import("../node/import_payloads.zig").Plain;
    const view = @import("../node/view.zig");
    const Declarations = @import("../node/blocks.zig").DeclarationSequence.Batch;
    const StoredFields = @import("../node/stored.zig").Fields;
    pub const generated = @import("genz_options").generated_analysis;
    pub const Prepared = struct { parameters: StoredFields, arguments: []node.ExpressionId };

    pub fn arena(self: *Lower, target_declarations: *Declarations, inner: node.Function) Lower.Error!void {
        const entry = @import("generated_public_entry_arena");
        const Input = std.meta.Child(entry.Input);
        var scratch = std.heap.ArenaAllocator.init(self.workspace);
        var buffer: [std.heap.page_size_min]u8 = undefined;
        var memory = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

        defer scratch.deinit();

        const parameters = try fields(std.meta.Child(@FieldType(Input, "parameters")), memory.allocator(), inner.parameters);
        const bases = context(std.meta.Child(@FieldType(Input, "bases")), self);

        const input: Input = .{
            .name = inner.name,
            .parameters = &parameters,
            .return_type = @backingInt(inner.return_type),
            .bases = &bases,
            .declaration_base = @intCast(self.builder.nodes.declaration_rows.tags.items.len),
        };

        const output = entry.executeIn(memory.allocator(), &input) catch |err| return failure(err);

        if (!output.valid) return error.OutOfMemory;

        const expressions = view.join(output.expressions.*, output.forms.*);

        try append(self, &expressions);

        _ = field_rows.appendFields(self.allocator, &self.builder.nodes.field_columns, output.parameters, true) catch |err| return failure(err);
        _ = try self.builder.publishStatements(output.statements);

        target_declarations.appendColumns(self.allocator, output.declarations, true) catch |err| return failure(err);
    }
    pub fn alias(self: *Lower, target_declarations: *Declarations, state: bool, target: ?node.ExpressionId) Lower.Error!void {
        const entry = @import("generated_public_entry_alias");
        const Input = std.meta.Child(entry.Input);
        const bases = context(std.meta.Child(@FieldType(Input, "bases")), self);
        const input: Input = .{ .state = state, .target = if (target) |id| @backingInt(id) else null, .bases = &bases };
        var scratch = std.heap.ArenaAllocator.init(self.workspace);
        var buffer: [std.heap.page_size_min]u8 = undefined;
        var memory = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

        defer scratch.deinit();

        const output = entry.executeIn(memory.allocator(), &input) catch |err| return failure(err);

        if (!output.valid) return error.OutOfMemory;

        try append(self, output.expressions);

        target_declarations.appendColumns(self.allocator, output.declarations, true) catch |err| return failure(err);
    }
    pub fn prepare(self: *Lower, original: []const node.Field, input_type: node.ExpressionId) Lower.Error!Prepared {
        const entry = @import("generated_public_entry_prepare");
        const Input = std.meta.Child(entry.Input);
        var scratch = std.heap.ArenaAllocator.init(self.workspace);
        var buffer: [std.heap.page_size_min]u8 = undefined;
        var memory = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

        defer scratch.deinit();

        const parameters = try fields(std.meta.Child(@FieldType(Input, "parameters")), memory.allocator(), original);
        const bases = context(std.meta.Child(@FieldType(Input, "bases")), self);
        const input: Input = .{ .parameters = &parameters, .input_type = @backingInt(input_type), .bases = &bases };
        const output = entry.executeIn(memory.allocator(), &input) catch |err| return failure(err);

        if (!output.valid) return error.OutOfMemory;

        try append(self, output.expressions);

        const arguments = try self.allocator.alloc(node.ExpressionId, output.arguments.len);

        for (arguments, output.arguments) |*argument, id| argument.* = @fromBackingInt(id);

        return .{
            .parameters = field_rows.appendFields(self.allocator, &self.builder.nodes.field_columns, output.parameters, true) catch |err| return failure(err),
            .arguments = arguments,
        };
    }
    pub fn call(self: *Lower, name: []const u8, arguments: []const node.ExpressionId) Lower.Error!node.ExpressionId {
        const entry = @import("generated_public_entry_call");
        const Input = std.meta.Child(entry.Input);
        var bases = context(std.meta.Child(@FieldType(Input, "bases")), self);
        bases.capture = if (self.capture) |capture| &.{ .name = capture.name, .label = capture.label, .failure = @backingInt(capture.failure) } else null;
        const input: Input = .{ .name = name, .arguments = view.slice(@FieldType(Input, "arguments"), arguments), .bases = &bases };
        var scratch = std.heap.ArenaAllocator.init(self.workspace);
        var buffer: [std.heap.page_size_min]u8 = undefined;
        var memory = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

        defer scratch.deinit();

        const output = entry.executeIn(memory.allocator(), &input) catch |err| return failure(err);

        if (!output.valid) return error.OutOfMemory;

        try append(self, output.expressions);

        return @fromBackingInt(output.root);
    }

    pub const View = struct {
        state: node.Function,
        value: node.ExpressionId,
        output_type: node.ExpressionId,
        parameters: StoredFields,
        body: node.Block,
    };
    pub fn finish(self: *Lower, target_declarations: *Declarations, args: View) Lower.Error!void {
        const entry = @import("generated_public_entry_finish");
        const Input = std.meta.Child(entry.Input);
        const errors = self.builder.nodes.get(args.state.return_type).error_union;
        const bases = context(std.meta.Child(@FieldType(Input, "bases")), self);

        const input: Input = .{
            .value = @backingInt(args.value),
            .output_type = @backingInt(args.output_type),
            .errors = errors.errors,
            .inferred = errors.inferred,
            .inlined = args.state.inlined,
            .bases = &bases,
            .parameters_start = args.parameters.start,
            .parameters_count = args.parameters.len,
            .body_start = args.body.start,
            .body_count = args.body.len,
            .declaration_base = @intCast(self.builder.nodes.declaration_rows.tags.items.len),
        };

        var scratch = std.heap.ArenaAllocator.init(self.workspace);
        var buffer: [std.heap.page_size_min]u8 = undefined;
        var memory = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

        defer scratch.deinit();

        const output = entry.executeIn(memory.allocator(), &input) catch |err| return failure(err);

        if (!output.valid) return error.OutOfMemory;

        const expressions = view.join(output.expressions.*, output.extra.*);

        try append(self, &expressions);

        _ = try self.builder.publishStatements(output.statements);

        target_declarations.appendColumns(self.allocator, output.declarations, true) catch |err| return failure(err);
    }
    fn fields(comptime Fields: type, allocator: std.mem.Allocator, original: []const node.Field) Lower.Error!Fields {
        const names = try allocator.alloc([]const u8, original.len);
        const values = try allocator.alloc(u32, original.len);
        const defaults = try allocator.alloc(?u32, original.len);
        const comptimes = try allocator.alloc(bool, original.len);

        for (original, 0..) |field, index| {
            names[index] = field.name;
            values[index] = @backingInt(field.value);
            defaults[index] = if (field.default_value) |id| @backingInt(id) else null;
            comptimes[index] = field.comptime_parameter;
        }

        return .{ .name = names, .value = values, .default_value = defaults, .comptime_parameter = comptimes };
    }
    fn context(comptime Bases: type, self: *const Lower) Bases {
        return .{ .capture = null, .expression_base = @intCast(self.builder.nodes.expressions.tags.items.len), .statement_base = @intCast(self.builder.nodes.statements.tags.items.len), .field_base = @intCast(self.builder.nodes.field_columns.count()), .serial = self.serial };
    }

    fn append(self: *Lower, source: anytype) Lower.Error!void {
        rows.appendBorrowingText(self.allocator, &self.builder.nodes.expressions, source) catch |err| return failure(err);
    }

    fn failure(err: anyerror) Lower.Error {
        return switch (err) {
            error.OutOfMemory, error.IntegerOverflow, error.Overflow => error.OutOfMemory,
            else => unreachable,
        };
    }
};

pub const Policy = struct {
    const std = @import("std");
    const zx = @import("zx");
    const ir = zx.ir;

    pub fn base(self: *const Lower) std.meta.Child(@import("generated_public_entry_base").Output) {
        const entry = @import("generated_public_entry_base");
        const input: std.meta.Child(entry.Input) = .{ .tasks = self.entry_flags.tasks };
        var empty = std.heap.FixedBufferAllocator.init(&.{});
        const output = zx.columns.invoke(entry.executeValue, empty.allocator(), &input) catch unreachable;

        return zx.columns.view(std.meta.Child(entry.Output), output);
    }

    pub fn value(self: *const Lower) std.meta.Child(@import("generated_public_entry_policy").Output) {
        const entry = @import("generated_public_entry_policy");

        const input: std.meta.Child(entry.Input) = .{
            .tasks = self.entry_flags.tasks,
            .enabled = self.entry_flags.value,
            .type_only = self.program.type_only,
            .represented_input = self.state_plan.represented(self.program, self.program.input_type) or self.state_plan.inlineRows(self.program, self.program.input_type),
            .represented_output = self.state_plan.represented(self.program, self.program.output_type),
            .output_kind = @fromBackingInt(@intCast(self.program.types.kinds[@backingInt(self.program.output_type)])),
        };

        return select(input);
    }

    pub fn select(input: std.meta.Child(@import("generated_public_entry_policy").Input)) std.meta.Child(@import("generated_public_entry_policy").Output) {
        const entry = @import("generated_public_entry_policy");
        var empty = std.heap.FixedBufferAllocator.init(&.{});
        const output = zx.columns.invoke(entry.executeValue, empty.allocator(), &input) catch unreachable;

        return zx.columns.view(std.meta.Child(entry.Output), output);
    }
    pub fn allocator(tasks: bool) bool {
        const entry = @import("generated_public_entry_base");
        const input: std.meta.Child(entry.Input) = .{ .tasks = tasks };
        var empty = std.heap.FixedBufferAllocator.init(&.{});
        const output = zx.columns.invoke(entry.executeValue, empty.allocator(), &input) catch unreachable;

        return output.forward;
    }
    pub fn forwarded(self: *const Lower) ?ir.FunctionId {
        const entry = @import("generated_public_entry_forward");
        const Input = std.meta.Child(entry.Input);
        const Functions = std.meta.Child(@FieldType(Input, "functions"));
        const Facts = std.meta.Child(@FieldType(Input, "ownership"));
        const types = ir.TypeTable.borrow(std.meta.Child(@FieldType(Input, "types")), self.program.types);

        const functions: Functions = .{
            .input_types = self.program.functions.input_types,
            .output_types = self.program.functions.output_types,
            .stores = zx.columns.slice(@FieldType(Functions, "stores"), self.program.functions.stores),
        };

        const facts: Facts = .{
            .types = &types,
            .selected = self.state_plan.selected,
            .counts = self.slot_counts,
            .first = self.plan.slot_first,
            .transfers = self.plan.transfers,
        };

        const input: Input = .{
            .represented_output = self.state_plan.represented(self.program, self.program.output_type),
            .types = &types,
            .control = zx.columns.pointer(@FieldType(Input, "control"), self.program.body.control),
            .root = if (self.program.body.root) |id| @backingInt(id) else null,
            .expressions = zx.columns.pointer(@FieldType(Input, "expressions"), &self.program.expressions),
            .stores = self.program.stores.count(),
            .contracts = self.program.contracts.count(),
            .functions = &functions,
            .values = self.value_functions,
            .flags = @as([*]const u8, @ptrCast(self.plan.flags.ptr))[0..self.plan.flags.len],
            .ownership = &facts,
            .input_type = @backingInt(self.program.input_type),
            .output_type = @backingInt(self.program.output_type),
        };

        comptime std.debug.assert(@bitSizeOf(@import("uniqueness/root.zig").Flags) == @bitSizeOf(u8));

        var empty = std.heap.FixedBufferAllocator.init(&.{});
        const output = zx.columns.invoke(entry.executeValue, empty.allocator(), &input) catch unreachable;

        return if (output) |id| @fromBackingInt(id) else null;
    }
};
