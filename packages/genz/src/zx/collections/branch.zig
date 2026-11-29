const std = @import("std");
const Lower = @import("../lower.zig");
const Sequence = @import("../../node/blocks.zig").Sequence;
const entry = @import("generated_run_list_update");
const Self = @This();
pub const View = std.meta.Child(@FieldType(entry.zx_pending, "store_0"));
const State = std.meta.Child(View);
const Request = std.meta.Child(@FieldType(State, "request"));

lowering: *Lower,
sequence: *Sequence,

state: State = .{ .request = null, .result = 0, .parts = &.{}, .last = 0 },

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
    const ir = @import("zx").ir;
    const node = @import("../../node.zig");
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

        const call: Call = .{
            .frame = @ptrCast(self),
            .writer = @ptrCast(self),
            .pop = &input,
        };

        const published = pop_entry.executeIn(memory.allocator(), &call) catch |err| return @import("../construction/publication.zig").failure(err);
        const unpackSpan = @import("../construction/publication.zig").unpackSpan;

        try body.append(unpackSpan(published.binding));
        try body.append(unpackSpan(published.body));

        return @fromBackingInt(published.root);
    }
};
