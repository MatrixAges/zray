const publication = @import("../construction/publication.zig");
const std = @import("std");
const AstWriterStorage = @import("../construction/publication.zig").Writer;
const zx = @import("zx");
const ir = zx.ir;
const node = @import("../../node.zig");
const Lower = @import("../lower.zig");
const entry = @import("generated_execute_transform");
const Input = std.meta.Child(entry.Input);
const Ast = std.meta.Child(@FieldType(Input, "ast"));
const Elements = std.meta.Child(@FieldType(Ast, "elements"));
const Sort = std.meta.Child(std.meta.Child(@FieldType(Input, "sort")));
const RenewalSource = std.meta.Child(std.meta.Child(@FieldType(Input, "renewal_source")));
const RenewalWorkspace = @import("../growth.zig").RenewalWorkspace;
const Error = Lower.Error;
const ComparatorSlot = comparatorSlot();
const Comparator = std.meta.Child(@FieldType(entry.zx_pending, ComparatorSlot));

fn comparatorSlot() []const u8 {
    inline for (@typeInfo(entry.zx_pending).@"struct".field_names) |slot| {
        const State = std.meta.Child(std.meta.Child(@FieldType(entry.zx_pending, slot)));

        if (@hasField(State, "subject")) return slot;
    }

    unreachable;
}

const Effects = struct {
    lowering: *Lower,
    comparator: *std.meta.Child(Comparator),
    store_0: if (std.mem.eql(u8, ComparatorSlot, "store_0")) *Comparator else void = undefined,
    store_1: if (std.mem.eql(u8, ComparatorSlot, "store_1")) *Comparator else void = undefined,
    store_2: if (std.mem.eql(u8, ComparatorSlot, "store_2")) *Comparator else void = undefined,
    store_3: if (std.mem.eql(u8, ComparatorSlot, "store_3")) *Comparator else void = undefined,
    store_4: if (std.mem.eql(u8, ComparatorSlot, "store_4")) *Comparator else void = undefined,
    store_5: if (std.mem.eql(u8, ComparatorSlot, "store_5")) *Comparator else void = undefined,
    pub fn commit(self: *@This(), pending: anytype) Error!void {
        inline for (@typeInfo(@TypeOf(pending)).@"struct".field_names) |slot| {
            if (@field(pending, slot)) |next| {
                const Change = std.meta.Child(@TypeOf(next));

                if (comptime std.mem.eql(u8, slot, ComparatorSlot)) {
                    const result = try @import("../tasks/worker.zig").lowerComparator(self.lowering, next.subject, next.child, next.errors);
                    self.comparator.* = next.*;
                    self.comparator.declaration = result.declaration;
                    self.comparator.io = result.io;
                    self.comparator.process = result.process;

                    @field(self, slot).* = self.comparator;
                } else if (comptime @hasField(Change, "append")) {
                    try publication.commitFragment(self.lowering, next);
                } else if (comptime @hasField(Change, "allocation")) {
                    self.lowering.recordEffects(next);
                } else if (comptime @hasField(Change, "symbol")) {
                    self.lowering.used[next.symbol] = true;
                } else {
                    self.lowering.state_symbols.current().* = .{
                        .count = next.count,
                        .keys = .{ .items = next.keys, .storage = .plain },
                        .buckets = .{ .items = next.buckets, .storage = .plain },
                    };
                }
            }
        }
    }
};

const Context = struct {
    lowering: *Lower,
    id: ir.ExprId,
    transform: ir.Transform,
};

pub fn lower(self: *Lower, id: ir.ExprId, transform: ir.Transform) Error!node.ExpressionId {
    comptime @import("../../node/view.zig").compatible(@FieldType(ir.Transform, "kind"), @FieldType(Input, "kind"));

    var context: Context = .{
        .lowering = self,
        .id = id,
        .transform = transform,
    };

    if (transform.kind == .reduce and self.plan.renewals.keys.len != 0) {
        const type_id: ir.TypeId = @fromBackingInt(self.program.expressions.types[@backingInt(id)]);

        return RenewalWorkspace.run(&context, RenewalSource, .{ .type_id = type_id, .roots = &.{} }, execute);
    }

    var arena = std.heap.ArenaAllocator.init(self.workspace);
    var buffer: [std.heap.page_size_min]u8 = undefined;
    var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());

    defer arena.deinit();

    return execute(&context, scratch.allocator(), null);
}

fn execute(context: *Context, temporary: std.mem.Allocator, renewal_source: ?*const RenewalSource) Error!node.ExpressionId {
    const self = context.lowering;
    const transform = context.transform;
    const result_type = self.program.expressions.types[@backingInt(context.id)];
    const source_type = self.program.expressions.types[@backingInt(transform.target)];
    const has_context = transform.kind != .reduce and transform.initial != null;
    const context_symbol = if (has_context) @backingInt(transform.parameters[1]) else 0;
    const context_used = has_context and self.used[context_symbol];
    const element_symbol = if (transform.kind == .sort) 0 else @backingInt(transform.parameters[@intFromBool(transform.kind == .reduce)]);
    var types: std.meta.Child(@FieldType(Elements, "types")) = undefined;
    const elements = @import("../state_value/element_emission.zig").borrowSource(Elements, self, &types);
    const ast_writer = AstWriterStorage.init(self);
    const writer = ast_writer.bind();

    const ast: Ast = .{
        .writer = @ptrCast(&writer),
        .lower = @ptrCast(self),
        .elements = &elements,
    };

    const sort: Sort = if (transform.kind == .sort) .{
        .id = @backingInt(context.id),
        .writer = ast.writer,
        .auxiliary_base = self.task_declarations.count(),
        .lower = ast.lower,
        .target = @backingInt(transform.target),
        .environment = @backingInt(transform.initial.?),
        .list_type = source_type,
        .elements = &elements,
        .selected = @import("../state_value/list.zig").selected(self, @fromBackingInt(source_type)),
        .reusable = self.plan.get(context.id).in_place,
        .errors = try @import("../error_effects.zig").expression(self, context.id),
    } else undefined;

    const Parameters = std.meta.Child(@FieldType(Input, "parameters"));
    const Facts = std.meta.Child(@FieldType(Parameters, "facts"));
    const ParameterElements = std.meta.Child(@FieldType(Parameters, "elements"));

    const facts: Facts = .{
        .symbol_types = self.program.symbols.types,
        .queries = zx.columns.slice(@FieldType(Facts, "queries"), self.state_plan.queries),
    };

    const parameter_elements: ParameterElements = .{
        .types = elements.types,
        .selected = elements.selected,
        .element_storage = elements.element_storage,
        .list = source_type,
    };

    const current = self.state_symbols.current();
    const previous = current.*;
    const Index = std.meta.Child(@FieldType(Parameters, "index"));
    const index: Index = zx.columns.view(Index, previous);

    defer if (transform.kind != .sort) {
        current.* = previous;
    };

    const parameters: Parameters = .{
        .facts = &facts,
        .index = &index,
        .active = self.state_active,
        .elements = &parameter_elements,
        .kind = @fromBackingInt(@backingInt(transform.kind)),
        .parameters = @import("../../node/view.zig").slice([]const u32, transform.parameters),
    };

    const program: *const ir.Program = &self.program;
    const Simd = std.meta.Child(@FieldType(Input, "simd"));
    const SimdAnalysis = std.meta.Child(@FieldType(Simd, "analysis"));

    const simd_analysis: SimdAnalysis = .{
        .types = &types,
        .expressions = zx.columns.pointer(@FieldType(SimdAnalysis, "expressions"), &program.expressions),
        .subject = @backingInt(context.id),
        .consumer = null,
    };

    const simd: Simd = .{
        .frame = ast.lower,
        .writer = ast.writer,
        .analysis = &simd_analysis,
        .result_type = result_type,
        .list_selection = &.{
            .active = self.state_active,
            .chosen = self.state_active and self.state_plan.selected[result_type],
            .kind = if (self.state_active) self.program.types.kinds[result_type] else 0,
        },
    };

    const input: Input = .{
        .ast = &ast,
        .sort = if (transform.kind == .sort) &sort else null,
        .simd = &simd,
        .parameters = &parameters,
        .kind = @fromBackingInt(@backingInt(transform.kind)),
        .id = @backingInt(context.id),
        .target = @backingInt(transform.target),
        .source_type = source_type,
        .result_type = result_type,
        .result_selected = @import("../state_value/list.zig").selected(self, @fromBackingInt(result_type)),
        .scratch = self.scratchFor(context.id),
        .body_expr = @backingInt(transform.body),
        .initial = if (transform.initial) |initial| @backingInt(initial) else null,
        .context_used = context_used,
        .context_name = if (context_used) self.names[context_symbol] else &.{},
        .context_type = if (has_context) self.program.symbols.types[context_symbol] else 0,
        .element_symbol = element_symbol,
        .element_name = if (transform.kind == .filter) self.names[element_symbol] else &.{},
        .state_active = self.state_active,
        .inline_lists = if (self.iteration_value) |iteration| iteration.inline_lists else false,
        .may_grow = self.may_grow,
        .shared = self.shared_types,
        .accumulator = if (transform.kind == .reduce) self.names[@backingInt(transform.parameters[0])] else &.{},
        .renewal_source = renewal_source,
    };

    var receipt: std.meta.Child(Comparator) = .{ .subject = 0, .child = 0, .errors = null, .declaration = 0, .io = false, .process = false };
    var observed: Comparator = &receipt;
    var effects: Effects = .{ .lowering = self, .comparator = &receipt };

    @field(effects, ComparatorSlot) = &observed;

    const value = entry.executeIn(temporary, &input, &effects) catch |err| return switch (@as(anyerror, err)) {
        error.OutOfMemory, error.IntegerOverflow, error.Overflow => error.OutOfMemory,
        else => unreachable,
    };

    return @fromBackingInt(value.?);
}
