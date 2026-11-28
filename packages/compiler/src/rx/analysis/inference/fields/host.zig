const std = @import("std");
const zx = @import("zx");
const Graph = @import("../types.zig");
const Nodes = @import("../nodes.zig");
const execution = @import("../../project/workflow/execute.zig");
const rule = @import("generated_rx_read_field");
const Input = std.meta.Child(rule.Input);
const Site = std.meta.Child(@FieldType(Input, "site"));
const Receiver = std.meta.Child(@FieldType(Site, "receiver"));
const Members = std.meta.Child(@FieldType(Site, "members"));

pub const Frame = struct {
    graph: *Graph,
    target: Graph.Id,
    root: Graph.Id,
    span: zx.Span,
    site: Site = undefined,
    receiver: Receiver = undefined,
    members: Members = undefined,
    inferred: Graph.Fields = .{},
    pub fn bind(self: *Frame) View.Shape {
        const graph = self.graph;
        const shape = View.describe(graph, self.root);
        const types = &graph.types.items;
        const known = shape.kind == .Known;
        const argument = if (known) types.first.items[shape.argument] else 0;

        self.inferred = if (shape.kind == .Object)
            graph.mutableFields(graph.nodes.items(.members)[@backingInt(self.root)])

        else
            Graph.Fields{};

        const layout = Graph.Fields.layout(self.inferred);

        self.members = if (known and shape.type_kind == @backingInt(@as(std.meta.Tag(zx.ir.Type), .object))) members: {
            const count = types.second.items[shape.argument];

            break :members .{
                .names = types.field_names.items[argument..][0..count],
                .values = types.field_types.items[argument..][0..count],
            };
        } else .{ .names = self.inferred.names(), .values = @ptrCast(self.inferred.values()) };

        self.receiver = .{
            .kind = zx.columns.view(@FieldType(Receiver, "kind"), shape.kind),
            .type_kind = shape.type_kind,
            .type_argument = argument,
            .restricted = shape.restricted,
        };

        self.site = .{
            .receiver = &self.receiver,
            .members = &self.members,
            .prefix = layout.prefix,
            .capacity = layout.capacity,
            .published = layout.published,
        };

        return shape;
    }
};

fn read(graph: *Graph, target: Graph.Id, root: Graph.Id, name: []const u8, span: zx.Span, allow_open: bool) zx.Error!Graph.Id {
    var frame: Frame = .{ .graph = graph, .target = target, .root = root, .span = span };

    _ = frame.bind();

    const input: Input = .{ .site = &frame.site, .name = name, .open = allow_open };
    const Store = std.meta.Child(@FieldType(rule.zx_pending, "store_0"));

    const Host = struct {
        frame: *Frame,
        reply: *std.meta.Child(Store),
        store_0: *Store,
        pub fn commit(host: *@This(), pending: rule.zx_pending) zx.Error!void {
            const effect = pending.store_0 orelse return;

            try apply(host.frame, effect, host.reply);
        }
    };

    var reply = execution.snapshot(std.meta.Child(Store), .{ .object_step = .AddNode, .id = 0, .ready = false });
    var store: Store = &reply;
    var host: Host = .{ .frame = &frame, .reply = &reply, .store_0 = &store };
    var arena = std.heap.ArenaAllocator.init(graph.scratch);

    defer arena.deinit();

    var bytes: [512]u8 = undefined;
    var scratch = std.heap.BufferFirstAllocator.init(&bytes, arena.allocator());

    const outcome = rule.executeIn(scratch.allocator(), &input, &host) catch |err| return switch (@as(anyerror, err)) {
        error.Overflow, error.IntegerOverflow => error.OutOfMemory,
        else => @import("frontend").project.executionError(err),
    };

    if (outcome.revised) graph.revision += 1;

    return @fromBackingInt(outcome.value);
}

pub fn apply(frame: *Frame, effect: anytype, reply: anytype) zx.Error!void {
    switch (effect.object_step) {
        .AddNode => reply.id = @backingInt(try frame.graph.add(.unknown, frame.span)),
        .AppendMember => reply.id = try appendFieldMember(frame, effect.name.?, effect.capacity),
        .RegisterType => reply.id = @backingInt(try frame.graph.known(@fromBackingInt(effect.type_id.?), frame.span)),
        .RequireList => _ = try frame.graph.payload(frame.target, .list, frame.span),
        .AppendLength => try appendLengthProjection(frame, effect.source.?),
        .RejectAccess => return frame.graph.reporter.fail(.type_mismatch, frame.span, effect.message.?),
        else => unreachable,
    }
}

fn appendFieldMember(frame: *Frame, name: []const u8, capacity: ?u64) zx.Error!u32 {
    const graph = frame.graph;
    const value = try graph.add(.unknown, frame.span);
    const owned_name = try graph.types.allocator.dupe(u8, name);
    const existing = frame.inferred;
    const count = existing.len + 1;
    const next = try Graph.Fields.grow(&graph.field_buffers, graph.allocator, existing, count, if (capacity) |size| std.math.cast(usize, size) orelse return error.OutOfMemory else null);

    next.set(existing.len, owned_name, value);
    Nodes.setShape(graph.nodes.slice(), @backingInt(frame.root), .{ .object = next.view() });

    return @backingInt(value);
}

fn appendLengthProjection(frame: *Frame, value: u32) std.mem.Allocator.Error!void {
    const pending = &frame.graph.pending;

    try pending.lengths.append(pending.allocator, .{
        .target = frame.target,
        .value = @fromBackingInt(value),
        .span = frame.span,
    });
}

pub const length_name = "length";

pub fn field(graph: *Graph, target: Graph.Id, name: []const u8, span: zx.Span) zx.Error!Graph.Id {
    return at(graph, target, graph.root(target), name, span);
}

pub fn at(graph: *Graph, target: Graph.Id, root: Graph.Id, name: []const u8, span: zx.Span) zx.Error!Graph.Id {
    if (comptime !@import("rx_options").generated_graph) return @import("seed.zig").at(graph, target, root, name, span);

    return read(graph, target, root, name, span, false);
}

pub fn open(graph: *Graph, root: Graph.Id, name: []const u8, span: zx.Span) zx.Error!Graph.Id {
    return read(graph, root, root, name, span, true);
}

pub const View = struct {
    const entry = @import("generated_rx_object_view");
    const Self = @This();
    const ViewInput = std.meta.Child(entry.Input);
    const ViewOutput = @typeInfo(@TypeOf(entry.executeValue(undefined, undefined))).error_union.payload;
    pub const Mode = @FieldType(ViewOutput, "mode");
    const Extent = std.meta.Child(@typeInfo(@FieldType(ViewInput, "previous")).optional.child);

    pub const Shape = struct {
        kind: Nodes.Kind,
        type_kind: u8,
        argument: u32,
        restricted: bool,
    };
    mode: Mode,
    names: []const []const u8 = &.{},
    values: []const u32 = &.{},
    pub fn describe(graph: *const Graph, root: Graph.Id) Shape {
        const index = @backingInt(root);
        const rows = graph.nodes.slice();
        const kind = rows.items(.kind)[index];
        const argument = rows.items(.argument)[index];

        return .{
            .kind = kind,
            .type_kind = if (kind == .Known) graph.types.items.kinds.items[argument] else 0,
            .argument = argument,
            .restricted = rows.items(.allowed)[index] != null,
        };
    }
    pub fn read(graph: *const Graph, root: Graph.Id) Self {
        return readMode(graph, root, classify(describe(graph, root), 0, null).mode);
    }
    fn classify(shape: Shape, count: usize, previous: ?*const Extent) ViewOutput {
        const input: ViewInput = .{
            .kind = shape.kind,
            .type_kind = shape.type_kind,
            .count = count,
            .previous = previous,
        };

        var buffer: [64]u8 = undefined;
        var scratch = std.heap.FixedBufferAllocator.init(&buffer);

        return zx.columns.invoke(entry.executeValue, scratch.allocator(), &input) catch unreachable;
    }

    pub fn readMode(graph: *const Graph, root: Graph.Id, mode: Mode) Self {
        switch (mode) {
            .Inferred => {
                const members = graph.nodes.items(.members)[@backingInt(root)];
                const fields = Graph.Fields.viewFromValues(@ptrCast(members));

                return .{ .mode = mode, .names = fields.names(), .values = members };
            },
            .Declared => {
                const types = &graph.types.items;
                const type_id = graph.nodes.items(.argument)[@backingInt(root)];
                const first = types.first.items[type_id];
                const count = types.second.items[type_id];

                return .{ .mode = mode, .names = types.field_names.items[first..][0..count], .values = types.field_types.items[first..][0..count] };
            },
            else => return .{ .mode = mode },
        }
    }
};

const ReplayInput = @import("../object_closure/replay.zig").SelectionRow;
const ReplayBinding = std.meta.Child(@FieldType(ReplayInput, "field_view"));
const ReplayObject = std.meta.Child(@FieldType(ReplayBinding, "object"));
const ReplayKnown = std.meta.Child(@FieldType(ReplayBinding, "known"));

pub const Replay = struct {
    graph: *Graph,
    result: Graph.Id,
    span: zx.Span,
    access: Frame = undefined,
    view: ReplayBinding = undefined,
    object: ReplayObject = undefined,
    known: ReplayKnown = undefined,
    bound: bool = false,
    fn refresh(self: *Replay) void {
        const previous: View.Extent = if (self.bound) .{
            .kind = zx.columns.view(@FieldType(View.Extent, "kind"), self.access.receiver.kind),
            .count = self.access.members.values.len,
        } else undefined;

        self.access = .{
            .graph = self.graph,
            .target = self.result,
            .root = self.graph.root(self.result),
            .span = self.span,
        };

        const shape = self.access.bind();
        const classification = View.classify(shape, self.access.members.values.len, if (self.bound) &previous else null);

        self.object = .{
            .mode = @fromBackingInt(@backingInt(classification.mode)),
            .restricted = shape.restricted,
            .names = self.access.members.names,
            .values = self.access.members.values,
        };

        self.known = self.graph.pending.known_types.borrow(ReplayKnown);
        self.view = .{ .object = &self.object, .parents = self.graph.parents(), .known = &self.known, .site = &self.access.site };
        self.bound = true;

        if (classification.revised) self.graph.revision += 1;
    }
};

pub fn applyReplay(frame: *Replay, effect: anytype, reply: anytype) zx.Error!void {
    switch (effect.object_step) {
        .RefreshFields => frame.refresh(),
        .ExpectField => try frame.graph.expect(@fromBackingInt(effect.source.?), @fromBackingInt(effect.target.?), frame.span),
        .RegisterFields => try @import("../known.zig").registerMembers(frame.graph, effect.members.?, frame.span),
        .UnifyFields => try frame.graph.unify(@fromBackingInt(effect.target.?), @fromBackingInt(effect.source.?), frame.span),
        .RejectField => return frame.graph.reporter.fail(if (effect.name_error.?) .name else .type_mismatch, frame.span, effect.message.?),
        else => try apply(&frame.access, effect, reply),
    }
}
