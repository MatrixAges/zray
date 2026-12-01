const Lower = @import("lower.zig");
const node = @import("../node.zig");
const Declarations = @import("../node/blocks.zig").DeclarationSequence.Batch;

pub const Emission = struct {
    const state_value = @import("state_value/root.zig");
    pub const ViewScope = ?state_value.Scope.Frame(.Represented);
    const std = @import("std");
    const zx = @import("zx");

    pub fn body(comptime Wrapper: type, self: *Lower, output: *Declarations, temporary: std.mem.Allocator, scope: *ViewScope, request: anytype) Lower.Error!?*const Wrapper {
        self.public_value_output = request.public_value_output;
        defer self.public_value_output = false;

        var declaration = if (request.aggregate) try self.functionValue(request.name) else try self.function(request.name, request.exported);

        declaration.function.exported = true;

        try output.append(self.allocator, declaration);

        return if (request.wrapper) try wrapper(Wrapper, self, temporary, scope, declaration.function, request.state) else null;
    }

    fn wrapper(comptime Wrapper: type, self: *Lower, temporary: std.mem.Allocator, scope: *ViewScope, inner: node.Function, view: bool) Lower.Error!*const Wrapper {
        const result = try temporary.create(Wrapper);

        if (view) {
            scope.* = try state_value.enter(self);

            @import("functions/context.zig").reset(self, .StateView);
        }

        const errors = if (view) self.builder.nodes.get(inner.return_type).error_union else null;

        result.* = .{
            .name = inner.name,
            .parameters = try fields(std.meta.Child(@FieldType(Wrapper, "parameters")), temporary, inner.parameters),
            .return_type = @backingInt(inner.return_type),
            .inlined = inner.inlined,
            .errors = if (errors) |value| value.errors else null,
            .inferred = if (errors) |value| value.inferred else false,
        };

        return result;
    }
    fn fields(comptime Fields: type, allocator: std.mem.Allocator, original: []const node.Field) Lower.Error!*const Fields {
        const mapping = .{ .name = "name", .value = "value", .default_value = "default_value", .comptime_parameter = "comptime_parameter" };
        const columns = try allocator.create(zx.memory.ReadFields(mapping));
        columns.* = zx.memory.borrowReadFields(mapping, original);
        const view = try allocator.create(Fields);
        view.* = columns.bind(Fields);

        return view;
    }
};

pub const Policy = struct {
    const std = @import("std");
    const zx = @import("zx");
    const ir = zx.ir;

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
    pub fn forwardReference(self: *Lower) Lower.Error!?u32 {
        const publication = @import("construction/publication.zig");
        const requests = @import("functions/requests.zig");
        const entry = @import("generated_public_entry_forward");
        const Input = std.meta.Child(entry.Input);
        const Source = std.meta.Child(@FieldType(Input, "source"));
        const Functions = std.meta.Child(@FieldType(Source, "functions"));
        const Facts = std.meta.Child(@FieldType(Source, "ownership"));
        const types = ir.TypeTable.borrow(std.meta.Child(@FieldType(Facts, "types")), self.program.types);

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

        const source: Source = .{
            .represented_output = self.state_plan.represented(self.program, self.program.output_type),
            .control = zx.columns.pointer(@FieldType(Source, "control"), self.program.body.control),
            .root = if (self.program.body.root) |id| @backingInt(id) else null,
            .expressions = &zx.columns.borrow(std.meta.Child(@FieldType(Source, "expressions")), @as(*const ir.ExpressionTable, &self.program.expressions)),
            .stores = self.program.stores.count(),
            .contracts = self.program.contracts.count(),
            .functions = &functions,
            .values = self.value_functions,
            .flags = std.mem.sliceAsBytes(self.plan.flags),
            .ownership = &facts,
            .input_type = @backingInt(self.program.input_type),
            .output_type = @backingInt(self.program.output_type),
        };

        comptime std.debug.assert(@bitSizeOf(@import("uniqueness/root.zig").Flags) == @bitSizeOf(u8));

        const ast_writer = publication.Writer.init(self);
        const writer = ast_writer.bind();

        const input: Input = .{
            .source = &source,
            .writer = @ptrCast(&writer),
            .target = &.{
                .modules = self.function_modules,
                .self_function = if (self.self_function) |id| @backingInt(id) else null,
                .local_regular = self.local_regular_function,
            },
        };

        var scratch = std.heap.ArenaAllocator.init(self.workspace);
        var buffer: [std.heap.page_size_min]u8 = undefined;
        var memory = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

        defer scratch.deinit();

        const temporary = memory.allocator();
        var publisher: requests.Publisher = .{ .lowering = self, .allocator = temporary };

        return entry.executeIn(temporary, &input, &publisher) catch |err| return publication.failure(err);
    }
};
