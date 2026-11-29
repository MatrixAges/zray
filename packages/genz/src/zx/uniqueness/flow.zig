const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const Slots = @import("slots.zig");
const Memo = @import("memo.zig");
const Self = @This();
const generated_analysis = @import("genz_options").generated_analysis;
const Seed = @import("flow/seed.zig");
const Body = if (generated_analysis) GeneratedBody else Seed.Body;
const Walk = if (generated_analysis) GeneratedWalk else Seed.Walk;

/// Which input slots of each function its output may hold and its updates may write in place, closed over the call
/// graph. A value is followed back from where it ends up to the input slots it can come from: through projections,
/// aggregates, bindings, loop state and the inputs of callees that hold them. What an output holds includes the lists
/// stored as elements of its lists; what an update writes is one buffer, and elements are never written in place. A
/// value whose origin the walk cannot follow counts as every input slot.
held: []const []const bool,
text_held: []const []const bool,
written: []const []const bool,
mutable: struct { held: [][]bool, text_held: [][]bool, written: [][]bool },
/// `memo` keeps the summaries of each body by its `contents` and its callees' summaries, so a later program walks only
/// the bodies whose content or callees changed.
pub fn create(allocator: std.mem.Allocator, workspace: std.mem.Allocator, program: ir.Program, slots: Slots, texts: []const bool, contents: []const [32]u8, types: [32]u8, memo: ?*Memo) std.mem.Allocator.Error!Self {
    var scratch = std.heap.ArenaAllocator.init(workspace);

    defer scratch.deinit();

    const temporary = scratch.allocator();

    if (generated_analysis) return @import("flow/execution.zig").solve(.{
        .allocator = allocator,
        .workspace = workspace,
        .temporary = temporary,
        .program = &program,
        .slots = slots,
        .texts = texts,
        .contents = contents,
        .types = types,
        .memo = memo,
    });

    const self = try InitialFacts.build(allocator, program, slots, texts);

    if (try buildLayers(temporary, &program.functions, self.held, memo != null)) |found| {
        const remembered = if (memo) |value|
            try Remembered.init(temporary, value, types, contents, program.functions.count())
        else
            null;

        try self.layeredSeed(&program.functions, slots, found, remembered);
    } else try self.settleSeed(temporary, program, slots);

    return self;
}

pub const Layers = struct { order: []const u32, ends: []const u64 };

/// What looking bodies up in a memo needs: the digests of the types and of each body, and per body its key and whether
/// the memo held it.
pub const Remembered = struct {
    memo: *Memo,
    types: [32]u8,
    contents: []const [32]u8,
    keys: []Memo.Digest,
    found: []bool,
    pub fn init(allocator: std.mem.Allocator, memo: *Memo, types: [32]u8, contents: []const [32]u8, count: usize) std.mem.Allocator.Error!Remembered {
        return .{
            .memo = memo,
            .types = types,
            .contents = contents,
            .keys = try allocator.alloc(Memo.Digest, count),
            .found = try allocator.alloc(bool, count),
        };
    }

    /// The key of a body: its content within the types, and the summaries of each function it calls.
    fn key(self: Remembered, flow: Self, expressions: *const ir.ExpressionTable, index: usize) Memo.Digest {
        if (generated_analysis) return generatedMemoKey(flow, expressions.call_functions, &self.types, &self.contents[index]);

        var hash = @import("zx").Sha256.init(.{});
        var result: Memo.Digest = undefined;

        hash.update("zxc.uniqueness.flow.v5");
        hash.update(&self.types);
        hash.update(&self.contents[index]);

        for (expressions.kinds, 0..) |_, expression| {
            const callee = @backingInt(expressions.callee(expression) orelse continue);

            hash.update(std.mem.asBytes(&@as(u32, @intCast(flow.held[callee].len))));
            hash.update(std.mem.sliceAsBytes(flow.held[callee]));
            hash.update(std.mem.asBytes(&@as(u32, @intCast(flow.text_held[callee].len))));
            hash.update(std.mem.sliceAsBytes(flow.text_held[callee]));
            hash.update(std.mem.sliceAsBytes(flow.written[callee]));
        }

        hash.final(&result);

        return result;
    }
};

fn layeredSeed(self: Self, functions: *const ir.FunctionTable, slots: Slots, found: Layers, remembered: ?Remembered) std.mem.Allocator.Error!void {
    if (found.order.len == 0) return;

    const walkers = try Walker.open();

    defer Walker.close(walkers);

    var start: usize = 0;

    for (found.ends) |boundary| {
        const end: usize = @intCast(boundary);

        if (start == end) continue;

        var layer = Layer{ .flow = self, .table = functions, .slots = slots, .functions = found.order[start..end], .walkers = walkers, .remembered = remembered };

        start = end;

        try layer.spread();

        const kept = remembered orelse continue;

        for (layer.functions) |index| {
            if (functions.native_modules[index] != null) continue;
            if (kept.found[index]) kept.memo.keepFlowed(kept.keys[index]) else try kept.memo.putFlowed(kept.keys[index], self.held[index], self.text_held[index], self.written[index]);
        }
    }
}

pub const Walker = struct {
    bodies: if (generated_analysis) void else std.heap.ArenaAllocator,
    lasting: std.heap.ArenaAllocator,
    walk: ?Walk = null,
    pub fn open() std.mem.Allocator.Error![]Walker {
        const allocator = std.heap.page_allocator;
        const walkers = try allocator.alloc(Walker, @import("zx").parallel.width());

        for (walkers) |*walker| walker.* = .{
            .bodies = if (generated_analysis) {} else .init(allocator),
            .lasting = .init(allocator),
        };

        return walkers;
    }

    pub fn close(walkers: []Walker) void {
        for (walkers) |*walker| {
            if (walker.walk) |*walk| walk.deinit();
            if (!generated_analysis) walker.bodies.deinit();

            walker.lasting.deinit();
        }

        std.heap.page_allocator.free(walkers);
    }
};

/// Walks the bodies of one layer, each participant with its own arenas.
pub const Layer = struct {
    flow: Self,
    table: *const ir.FunctionTable,
    slots: Slots,
    functions: []const u32,
    walkers: []Walker,
    remembered: ?Remembered,
    next: std.atomic.Value(usize) = .init(0),
    failed: std.atomic.Value(bool) = .init(false),
    pub fn spread(self: *Layer) std.mem.Allocator.Error!void {
        @import("zx").parallel.spread(Layer, self, run, @min(self.walkers.len, self.functions.len));

        if (self.failed.load(.monotonic)) return error.OutOfMemory;
    }
    fn claim(self: *Layer) ?u32 {
        const position = self.next.fetchAdd(1, .monotonic);

        return if (position < self.functions.len) self.functions[position] else null;
    }
    fn run(self: *Layer, participant: usize) void {
        const walker = &self.walkers[participant];

        if (walker.walk == null) walker.walk = .{ .allocator = walker.lasting.allocator(), .flow = self.flow, .slots = self.slots };

        if (generated_analysis) {
            const entry = @import("generated_uniqueness_flow_worker");
            var empty = std.heap.FixedBufferAllocator.init(&.{});
            const walk = &walker.walk.?;

            while (self.claim()) |index| {
                const input: std.meta.Child(entry.Input) = .{
                    .remembered = self.remembered != null,
                    .held = self.flow.held[index],
                };

                const action = entry.executeValue(empty.allocator(), &input) catch unreachable;

                if (action.adopt and self.adoptMemo(walk, index)) continue;
                if (!action.walk) continue;

                _ = walk.visit(index, Body.View.at(self.table, index), null) catch {
                    self.failed.store(true, .monotonic);

                    return;
                };
            }

            return;
        }

        while (self.claim()) |index| {
            self.stepSeed(walker, index) catch {
                self.failed.store(true, .monotonic);

                return;
            };
        }
    }
    fn stepSeed(self: *Layer, walker: *Walker, index: u32) std.mem.Allocator.Error!void {
        if (self.table.native_modules[index] != null) return;

        if (self.remembered) |kept| {
            const key = kept.key(self.flow, self.table.expressions[index], index);

            kept.keys[index] = key;

            kept.found[index] = if (kept.memo.getFlowed(key)) |value|
                Seed.adopt(self.flow, index, value)

            else
                false;

            if (kept.found[index]) return;
        }

        if (self.flow.held[index].len == 0) return;

        const function = self.table.at(index);
        defer _ = walker.bodies.reset(.retain_capacity);
        const body = try Body.create(walker.bodies.allocator(), function, self.slots);
        const walk = &walker.walk.?;

        _ = try walk.analyze(index, &body, self.flow.mutable.held[index], self.flow.mutable.text_held[index], self.flow.mutable.written[index]);
    }
    fn adoptMemo(layer: *Layer, walk: *Walk, index: u32) bool {
        const remembered = layer.remembered.?;
        const key = remembered.key(layer.flow, layer.table.expressions[index], index);
        remembered.keys[index] = key;
        const adopted = if (remembered.memo.getFlowed(key)) |value| walk.adopt(index, value) else false;

        remembered.found[index] = adopted;

        return adopted;
    }
};

/// Settles summaries over a call graph with cycles: a body is walked again whenever a callee's summary grows.
fn settleSeed(self: Self, allocator: std.mem.Allocator, program: ir.Program, slots: Slots) std.mem.Allocator.Error!void {
    const count = program.functions.count();
    const bodies = try allocator.alloc(?Body, count);
    const callers = try allocator.alloc(std.ArrayList(u32), count);

    for (callers) |*list| list.* = .empty;

    for (0..count) |index| {
        const function = program.functions.at(index);

        bodies[index] = if (function.external == null and self.held[index].len != 0) try Body.create(allocator, function, slots) else null;

        if (bodies[index] == null) continue;

        for (function.expressions.kinds, 0..) |_, expression| {
            const callee = function.expressions.callee(expression) orelse continue;

            try callers[@backingInt(callee)].append(allocator, @intCast(index));
        }
    }

    var queued = try allocator.alloc(bool, count);
    var queue: std.ArrayList(u32) = .empty;

    // Callees come before their callers in the table, and the queue pops from its end, so it starts with the first
    // function on top: most bodies then read finished callee summaries and are walked once.
    for (0..count) |position| {
        const index = count - 1 - position;

        queued[index] = bodies[index] != null;

        if (queued[index]) try queue.append(allocator, @intCast(index));
    }

    var walk = Walk{ .allocator = allocator, .flow = self, .slots = slots };

    defer walk.deinit();

    while (queue.pop()) |index| {
        queued[index] = false;
        const body = &bodies[index].?;
        const text_held = self.mutable.text_held[index];

        if (!try walk.analyze(index, body, self.mutable.held[index], text_held, self.mutable.written[index])) continue;

        for (callers[index].items) |caller| {
            if (queued[caller]) continue;

            queued[caller] = true;

            try queue.append(allocator, caller);
        }
    }
}

pub const GeneratedBody = struct {
    const generated = @import("generated_uniqueness_flow_facts");
    const saving = @import("generated_uniqueness_flow_save_facts");
    const Input = std.meta.Child(generated.Input);
    pub const Facts = std.meta.Child(saving.Output);

    pub const View = struct {
        expressions: *const ir.ExpressionTable,
        block: ir.Block,
        symbols: usize,
        pub fn at(functions: *const ir.FunctionTable, index: u32) View {
            return .{
                .expressions = functions.expressions[index],
                .block = functions.controlAt(index).block(),
                .symbols = functions.symbols[index].count(),
            };
        }
    };

    pub fn source(comptime Target: type, view: View) Target {
        return .{
            .expressions = zx.columns.pointer(@FieldType(Target, "expressions"), view.expressions),
            .control = zx.columns.pointer(@FieldType(Target, "control"), view.block.control),
            .symbols = view.symbols,
            .first = @intCast(view.block.first),
            .count = @intCast(view.block.len),
        };
    }
    /// A worklist can revisit a function after its preparation arena has been reset.
    pub fn keep(owner: std.mem.Allocator, temporary: std.mem.Allocator, view: View, slots: Slots) std.mem.Allocator.Error!*const Facts {
        const order = source(std.meta.Child(@FieldType(Input, "source")), view);
        const input: Input = .{ .source = &order, .counts = slots.counts };

        const facts = generated.executeIn(temporary, &input) catch |err| switch (err) {
            error.OutOfMemory, error.Overflow => return error.OutOfMemory,
            else => unreachable,
        };

        return saving.executeIn(owner, zx.columns.pointer(saving.Input, facts)) catch |err| switch (err) {
            error.OutOfMemory, error.Overflow => return error.OutOfMemory,
            else => unreachable,
        };
    }
};

pub const InitialFacts = struct {
    pub fn build(allocator: std.mem.Allocator, program: ir.Program, slots: Slots, texts: []const bool) std.mem.Allocator.Error!Self {
        if (!@import("genz_options").generated_analysis) return seed(allocator, program, slots, texts);

        const generated = @import("generated_uniqueness_flow_initial");
        const Input = std.meta.Child(generated.Input);
        const Layout = std.meta.Child(@FieldType(Input, "layout"));
        const layout = Layout{ .offsets = slots.offsets, .members = @ptrCast(slots.members), .unwrapped = @ptrCast(slots.unwrapped) };

        const input = Input{
            .input_types = @ptrCast(program.functions.input_types),
            .output_types = @ptrCast(program.functions.output_types),
            .native_modules = program.functions.native_modules,
            .texts = texts,
            .counts = slots.counts,
            .kinds = slots.types.kinds,
            .layout = &layout,
        };

        var scratch = std.heap.ArenaAllocator.init(allocator);

        defer scratch.deinit();

        const output = generated.executeIn(scratch.allocator(), &input) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => unreachable,
        };

        const held = try bindRows(allocator, output.held, output.ends);
        const text_held = try bindRows(allocator, output.text_held, output.text_ends);
        const written = try bindRows(allocator, output.written, output.ends);

        return .{
            .held = held.views,
            .text_held = text_held.views,
            .written = written.views,
            .mutable = .{ .held = held.rows, .text_held = text_held.rows, .written = written.rows },
        };
    }
    fn bindRows(allocator: std.mem.Allocator, source: []const bool, ends: []const u64) std.mem.Allocator.Error!struct { rows: [][]bool, views: [][]const bool } {
        const bits = try allocator.dupe(bool, source);
        const rows = try allocator.alloc([]bool, ends.len);
        const views = try allocator.alloc([]const bool, ends.len);
        var first: usize = 0;

        for (ends, rows, views) |limit, *row, *view| {
            const end: usize = @intCast(limit);
            row.* = bits[first..end];
            view.* = row.*;
            first = end;
        }

        return .{ .rows = rows, .views = views };
    }
    fn seed(allocator: std.mem.Allocator, program: ir.Program, slots: Slots, texts: []const bool) std.mem.Allocator.Error!Self {
        const count = program.functions.count();
        const held = try allocator.alloc([]bool, count);
        const text_held = try allocator.alloc([]bool, count);
        const written = try allocator.alloc([]bool, count);
        var scratch = std.heap.ArenaAllocator.init(allocator);

        defer scratch.deinit();

        const temporary = scratch.allocator();

        for (0..count) |index| {
            const function = program.functions.at(index);
            const size = slots.count(function.input_type);
            held[index] = try allocator.alloc(bool, size);
            written[index] = try allocator.alloc(bool, size);
            text_held[index] = try allocator.alloc(bool, if (texts[@backingInt(function.output_type)]) size else 0);

            @memset(held[index], false);
            @memset(text_held[index], false);
            @memset(written[index], false);

            if (function.external == null) continue;

            @memset(text_held[index], true);

            for (text_held[index], 0..) |value, slot| held[index][slot] = value;

            const outputs = try @import("basis.zig").lists(temporary, slots, function.output_type);

            for (held[index], 0..) |*value, slot| value.* = value.* or std.mem.indexOfScalar(ir.TypeId, outputs, slots.listType(function.input_type, @intCast(slot))) != null;
        }

        const held_views = try allocator.alloc([]const bool, count);
        const text_held_views = try allocator.alloc([]const bool, count);
        const written_views = try allocator.alloc([]const bool, count);

        for (0..count) |index| {
            held_views[index] = held[index];
            text_held_views[index] = text_held[index];
            written_views[index] = written[index];
        }

        return .{
            .held = held_views,
            .text_held = text_held_views,
            .written = written_views,
            .mutable = .{ .held = held, .text_held = text_held, .written = written },
        };
    }
};

pub const GeneratedWalk = struct {
    const generated = @import("generated_uniqueness_flow_visit");
    const Input = std.meta.Child(generated.Input);
    const Environment = std.meta.Child(@FieldType(Input, "environment"));
    const Layout = std.meta.Child(@FieldType(Environment, "layout"));
    const Current = std.meta.Child(@FieldType(Input, "current"));

    allocator: std.mem.Allocator,
    flow: Self,
    slots: Slots,
    scratch: ?std.heap.ArenaAllocator = null,
    pub fn deinit(self: *GeneratedWalk) void {
        if (self.scratch) |*scratch| scratch.deinit();
    }

    fn copyRow(dest: []bool, src: []const bool) void {
        if (dest.ptr != src.ptr) @memcpy(dest, src);
    }

    pub fn adopt(self: *const GeneratedWalk, index: u32, cached: Memo.Flowed) bool {
        const entry = @import("generated_uniqueness_flow_adopt");
        const Adoption = std.meta.Child(entry.Input);
        const current = self.row(index);

        const input: Adoption = .{
            .current = zx.columns.pointer(@FieldType(Adoption, "current"), &current),
            .cached = &.{ .held = cached.held, .text_held = cached.text_held, .written = cached.written },
        };

        var empty = std.heap.FixedBufferAllocator.init(&.{});
        const ok = zx.columns.invoke(entry.executeValue, empty.allocator(), &input) catch unreachable;

        if (ok) {
            copyRow(self.flow.mutable.held[index], cached.held);
            copyRow(self.flow.mutable.text_held[index], cached.text_held);
            copyRow(self.flow.mutable.written[index], cached.written);
        }

        return ok;
    }
    fn row(self: *const GeneratedWalk, index: u32) Current {
        const flow = self.flow;

        return .{ .held = flow.held[index], .text_held = flow.text_held[index], .written = flow.written[index] };
    }
    fn workspace(self: *GeneratedWalk) std.mem.Allocator {
        if (self.scratch == null) self.scratch = .init(self.allocator);

        const scratch = &self.scratch.?;

        _ = scratch.reset(.retain_capacity);

        return scratch.allocator();
    }
    pub fn keep(self: *GeneratedWalk, owner: std.mem.Allocator, view: GeneratedBody.View) std.mem.Allocator.Error!*const GeneratedBody.Facts {
        return GeneratedBody.keep(owner, self.workspace(), view, self.slots);
    }
    pub fn visit(self: *GeneratedWalk, index: u32, view: GeneratedBody.View, saved: ?*const GeneratedBody.Facts) std.mem.Allocator.Error!bool {
        const slots = self.slots;
        const layout = Layout{ .offsets = slots.offsets, .members = @ptrCast(slots.members), .unwrapped = @ptrCast(slots.unwrapped) };
        const environment = Environment{ .layout = &layout, .type_kinds = slots.types.kinds, .type_first = slots.types.first, .counts = slots.counts };
        const source = GeneratedBody.source(std.meta.Child(@FieldType(Input, "source")), view);
        var current = self.row(index);

        const input: Input = .{
            .function_index = index,
            .source = &source,
            .environment = &environment,
            .facts = if (saved) |facts|
                zx.columns.pointer(std.meta.Child(@FieldType(Input, "facts")), facts)
            else
                null,
            .held = self.flow.held,
            .text_held = self.flow.text_held,
            .written = self.flow.written,
            .current = &current,
        };

        const res = zx.columns.invoke(generated.executeValue, self.workspace(), &input) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => unreachable,
        };

        copyRow(self.flow.mutable.held[index], res.held);
        copyRow(self.flow.mutable.text_held[index], res.text_held);
        copyRow(self.flow.mutable.written[index], res.written);

        return res.changed;
    }
};

fn buildLayers(allocator: std.mem.Allocator, functions: *const ir.FunctionTable, held: []const []const bool, remembered: bool) std.mem.Allocator.Error!?Layers {
    if (!@import("genz_options").generated_analysis) return @import("flow/layers/seed.zig").build(Layers, allocator, functions.*);

    const generated = @import("generated_uniqueness_layers");
    const Input = std.meta.Child(generated.Input);

    const input: Input = .{
        .native_modules = functions.native_modules,
        .expressions = zx.columns.slice(@FieldType(Input, "expressions"), functions.expressions),
        .held = held,
        .remembered = remembered,
    };

    const output = (zx.columns.invoke(generated.executeValue, allocator, &input) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => unreachable,
    }) orelse return null;

    return .{ .order = output.order, .ends = output.ends };
}

fn generatedMemoKey(flow: Self, callees: []const u32, types: *const [32]u8, content: *const [32]u8) [32]u8 {
    const builtin = @import("builtin");
    const generated = @import("generated_uniqueness_flow_key");
    const Input = std.meta.Child(generated.Input);

    const input: Input = .{
        .types = types,
        .content = content,
        .call_functions = callees,
        .held = @ptrCast(flow.held),
        .text_held = @ptrCast(flow.text_held),
        .written = @ptrCast(flow.written),
        .little_endian = builtin.cpu.arch.endian() == .little,
    };

    var pending: [2048]u8 = undefined;
    var backing = std.heap.ArenaAllocator.init(std.heap.page_allocator);

    defer backing.deinit();

    var scratch = std.heap.BufferFirstAllocator.init(&pending, backing.allocator());
    const digest = generated.executeIn(scratch.allocator(), &input) catch |err| std.debug.panic("flow key failed: {s}", .{@errorName(err)});

    std.debug.assert(digest.len == 32);

    return digest[0..32].*;
}
