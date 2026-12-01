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
const Conversion = @import("../state_value/conversion.zig").Emission;
const Sort = std.meta.Child(std.meta.Child(@FieldType(Input, "sort")));
const SortErrors = std.meta.Child(@FieldType(Sort, "error_source"));
const Facts = std.meta.Child(@FieldType(Input, "facts"));
const Index = std.meta.Child(@FieldType(Input, "index"));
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

    comptime @import("../../node/view.zig").compatible(@FieldType(ir.Transform, "kind"), @FieldType(Input, "kind"));

    var types: std.meta.Child(@FieldType(Elements, "types")) = undefined;
    const elements = @import("../state_value/element_emission.zig").borrowSource(Elements, self, &types);
    const ast_writer = AstWriterStorage.init(self);
    const writer = ast_writer.bind();
    var conversion_types: Conversion.Types = undefined;
    var conversion_tables: Conversion.Tables = undefined;
    const conversion = Conversion.borrowSource(self, &writer, &conversion_types, &conversion_tables);
    const current = self.state_symbols.current();
    const previous = current.*;

    defer if (transform.kind != .sort) {
        current.* = previous;
    };

    const program: *const ir.Program = &self.program;

    const input: Input = .{
        .ast = &.{
            .writer = @ptrCast(&writer),
            .lower = @ptrCast(self),
            .elements = &elements,
            .conversion = zx.columns.pointer(@FieldType(Ast, "conversion"), &conversion),
            .names = self.names,
            .used = self.used,
        },
        .sort = if (transform.kind == .sort) &@as(Sort, .{
            .auxiliary_base = self.task_declarations.count(),
            .environment = @backingInt(transform.initial.?),
            .reusable = self.plan.get(context.id).in_place,
            .error_source = &.{
                .functions = &zx.columns.borrow(std.meta.Child(@FieldType(SortErrors, "functions")), &program.functions),
                .contracts = zx.columns.pointer(@FieldType(SortErrors, "contracts"), &program.contracts),
                .known = self.function_errors,
            },
            .control = zx.columns.pointer(@FieldType(Sort, "control"), program.body.control),
            .root = if (program.body.root) |root| @backingInt(root) else null,
            .stores = program.stores.count() != 0,
        }) else null,
        .expressions = zx.columns.pointer(@FieldType(Input, "expressions"), &program.expressions),
        .facts = &.{
            .symbol_types = program.symbols.types,
            .queries = zx.columns.slice(@FieldType(Facts, "queries"), self.state_plan.queries),
        },
        .index = &zx.columns.view(Index, previous),
        .parameters = @import("../../node/view.zig").slice([]const u32, transform.parameters),
        .kind = @fromBackingInt(@backingInt(transform.kind)),
        .id = @backingInt(context.id),
        .target = @backingInt(transform.target),
        .scratch = self.scratchFor(context.id),
        .body_expr = @backingInt(transform.body),
        .initial = if (transform.initial) |initial| @backingInt(initial) else null,
        .inline_lists = if (self.iteration_value) |iteration| iteration.inline_lists else false,
        .may_grow = self.may_grow,
        .shared = self.shared_types,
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
