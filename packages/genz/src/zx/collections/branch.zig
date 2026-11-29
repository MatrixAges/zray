const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const node = @import("../../node.zig");
const AstWriterStorage = @import("../construction/publication.zig").Writer;
const Lower = @import("../lower.zig");
const Error = Lower.Error;
const Sequence = @import("../../node/blocks.zig").Sequence;
const entry = @import("generated_run_list_update");
const Self = @This();
pub const View = std.meta.Child(@FieldType(entry.zx_pending, "store_0"));
const State = std.meta.Child(View);
const Request = std.meta.Child(@FieldType(State, "request"));

lowering: *Lower,
sequence: *Sequence,

state: State = .{ .request = null, .result = 0, .parts = &.{}, .last = 0 },

pub fn lowerUpdate(self: *Lower, id: ir.ExprId) Error!node.ExpressionId {
    const update = self.program.expression(id).value.list_update;
    const Input = std.meta.Child(entry.Input);
    const Ast = std.meta.Child(@FieldType(Input, "ast"));
    const Elements = std.meta.Child(@FieldType(Ast, "elements"));
    var scratch = std.heap.ArenaAllocator.init(self.workspace);
    var buffer: [std.heap.page_size_min]u8 = undefined;
    var memory = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());
    const source_type: ir.TypeId = @fromBackingInt(self.program.expressions.types[@backingInt(update.target)]);
    var body = self.builder.statementSequence(self.workspace);
    const represented = @import("../state_value/list.zig").selected(self, source_type);
    const flags = self.plan.get(id);
    const Buffer = std.meta.Child(@FieldType(Input, "buffer"));
    const types = ir.TypeTable.borrow(std.meta.Child(@FieldType(Buffer, "types")), self.program.types);
    const cache = self.cache.view(std.meta.Child(@FieldType(Buffer, "cache")));

    defer scratch.deinit();
    defer body.deinit();

    var element_types: std.meta.Child(@FieldType(Elements, "types")) = undefined;
    const elements = @import("../state_value/element_emission.zig").borrowSource(Elements, self, &element_types);
    const ast_writer = AstWriterStorage.init(self);
    const writer = ast_writer.bind();

    const input: Input = .{
        .ast = &.{
            .lower = @ptrCast(self),
            .writer = @ptrCast(&writer),
            .elements = &elements,
        },
        .represented = represented,
        .buffer = &.{
            .types = &types,
            .table = zx.columns.pointer(@FieldType(Buffer, "table"), @as(*const ir.ExpressionTable, &self.program.expressions)),
            .cache = &cache,
            .first = self.plan.slot_first,
            .transfers = self.plan.transfers,
            .deferred_lists = self.deferred_lists,
            .in_place = flags.in_place,
            .grow = flags.grow,
            .iteration = self.iteration_value != null or self.loop_fields != null,
        },
        .exact = !self.may_grow,
        .shared = self.shared_types,
        .source_type = @backingInt(source_type),
        .target = @backingInt(update.target),
        .index = @backingInt(update.index),
        .value = @backingInt(update.value),
    };

    var work: Self = .{ .lowering = self, .sequence = &body };
    const view: View = &work.state;
    const host: Host = .{ .work = &work, .store_0 = &view };

    return @fromBackingInt(entry.executeIn(memory.allocator(), &input, host) catch |err| return @import("../construction/publication.zig").failure(err));
}

pub const Host = struct {
    work: *Self,
    store_0: *const View,
    pub fn commit(self: Host, pending: anytype) Lower.Error!void {
        try self.work.runCollectionWork(pending.store_0);
    }
};

pub fn runCollectionWork(self: *Self, pending: ?View) Lower.Error!void {
    const state = pending orelse return;

    self.state.result = try self.resolve(state.request orelse unreachable);
    self.state.parts = self.sequence.parts.items;
    self.state.last = self.sequence.last;
}

fn resolve(self: *Self, request: Request) Lower.Error!u32 {
    const lowering = self.lowering;
    const sequence = self.sequence;

    if (request.spans) |spans| {
        const publication = @import("../construction/publication.zig");

        for (spans) |span| try sequence.append(publication.unpackSpan(span));

        return 0;
    }

    if (request.write) |write| return @backingInt(try @import("../state_value/element_emission.zig").Elements.write(lowering, sequence, @fromBackingInt(write.source_type), @fromBackingInt(write.value)));
    if (request.target) |target| return @backingInt(try lowering.expr(@fromBackingInt(target)));

    if (request.clip) |clip| return @backingInt(try @import("../state_value/ownership.zig").clip(
        lowering,
        sequence,
        @fromBackingInt(clip.target),
        @fromBackingInt(clip.value),
    ));

    if (request.pop) |pop| return @backingInt(try Pop.lower(lowering, sequence, .{
        .type_id = @fromBackingInt(pop.source_type),
        .result_type = @fromBackingInt(pop.result_type),
        .items = @fromBackingInt(pop.items),
        .value = @fromBackingInt(pop.value),
        .header = @fromBackingInt(pop.header),
        .element = @fromBackingInt(pop.element),
        .length = @fromBackingInt(pop.length),
        .retract = pop.retract,
    }));

    const construct = request.construct orelse unreachable;

    return @backingInt(try @import("../construction/build.zig").lower(
        lowering,
        @fromBackingInt(construct.type_id),
        @fromBackingInt(construct.value),
        if (construct.layout) |layout| @fromBackingInt(layout) else null,
    ));
}

const Pop = struct {
    const elements = @import("../state_value/element_emission.zig");
    const conversion = @import("../state_value/conversion.zig").Emission;

    pub const PopInput = struct {
        type_id: ir.TypeId,
        result_type: ir.TypeId,
        items: node.ExpressionId,
        value: node.ExpressionId,
        header: node.ExpressionId,
        element: node.ExpressionId,
        length: node.ExpressionId,
        retract: bool,
    };
    pub fn lower(self: *Lower, body: *@import("../../node/blocks.zig").Sequence, args: PopInput) Lower.Error!node.ExpressionId {
        const pop_entry = @import("generated_collection_pop");
        const Call = std.meta.Child(pop_entry.Input);
        const Input = std.meta.Child(@FieldType(Call, "pop"));
        const Bases = std.meta.Child(@FieldType(Input, "bases"));
        const Element = std.meta.Child(@typeInfo(@FieldType(Input, "element")).optional.child);
        const serial = self.serial;
        const declarations = self.task_declarations.count();
        const statements = self.builder.nodes.statements.tags.items.len;
        const dynamic = @import("../state_value/list.zig").selected(self, args.type_id);
        const layout = if (dynamic) try @import("../types.zig").get(self, self.state_types, args.type_id) else null;
        const decision = elements.choice(self, args.type_id, .Read, false);
        var scratch = std.heap.ArenaAllocator.init(self.workspace);
        var buffer: [std.heap.page_size_min]u8 = undefined;
        var memory = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

        defer scratch.deinit();

        const element_layout = if (!decision.passthrough and decision.stored) try elements.storedLayout(self, decision) else null;
        var boundary: conversion.Capture = undefined;
        const capture = conversion.captureBoundary(self, &boundary);
        const preparation = if (!decision.passthrough) try elements.prepare(self, memory.allocator(), decision, 0, element_layout, capture) else null;
        const bases = @import("../construction/publication.zig").snapshot(Bases, self);
        const ast = @import("../state_value/list.zig").Emission.borrow(self);
        const origin_ast = @import("../construction/publication.zig").borrowExpressionColumns(std.meta.Child(@FieldType(Input, "origin_ast")), self);
        const selected_result = self.state_active and self.state_plan.selected[@backingInt(args.result_type)];

        std.debug.assert(serial == self.serial and declarations == self.task_declarations.count());
        std.debug.assert(statements == self.builder.nodes.statements.tags.items.len);

        const element: Element = if (preparation) |*prepared| prepared.input(Element, &bases, 0, &.{}) else undefined;

        const input: Input = .{
            .items = @backingInt(args.items),
            .value = @backingInt(args.value),
            .header = @backingInt(args.header),
            .element_type = @backingInt(args.element),
            .length = @backingInt(args.length),
            .dynamic = dynamic,
            .layout = if (layout) |value| @backingInt(value) else 0,
            .retract = args.retract,
            .shared = self.shared_types,
            .element = if (!decision.passthrough) &element else null,
            .origin = selected_result,
            .arity = self.program.typeOf(args.result_type).tuple.len,
            .origin_ast = &origin_ast,
            .ast = @import("zx").columns.pointer(@FieldType(Input, "ast"), &ast),
            .bases = &bases,
        };

        const ast_writer = AstWriterStorage.init(self);
        const writer = ast_writer.bind();

        const call: Call = .{
            .frame = @ptrCast(self),
            .writer = @ptrCast(&writer),
            .pop = &input,
        };

        const published = pop_entry.executeIn(memory.allocator(), &call) catch |err| return @import("../construction/publication.zig").failure(err);
        const unpackSpan = @import("../construction/publication.zig").unpackSpan;

        try body.append(unpackSpan(published.binding));
        try body.append(unpackSpan(published.body));

        return @fromBackingInt(published.root);
    }
};
