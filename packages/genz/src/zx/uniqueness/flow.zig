const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const Slots = @import("slots.zig");
const Memo = @import("memo.zig");
const Self = @This();
const generated_analysis = @import("genz_options").generated_analysis;
const Seed = @import("flow/seed.zig");
const Body = Seed.Body;
const Walk = Seed.Walk;

/// Which input slots of each function its output may hold and its updates may write in place, closed over the call
/// graph. A value is followed back from where it ends up to the input slots it can come from: through projections,
/// aggregates, bindings, loop state and the inputs of callees that hold them. What an output holds includes the lists
/// stored as elements of its lists; what an update writes is one buffer, and elements are never written in place. A
/// value whose origin the walk cannot follow counts as every input slot.
held: []const []const bool,
text_held: []const []const bool,
written: []const []const bool,
mutable: if (generated_analysis) void else struct { held: [][]bool, text_held: [][]bool, written: [][]bool },
/// `memo` keeps the summaries of each body by its `contents` and its callees' summaries, so a later program walks only
/// the bodies whose content or callees changed.
pub fn create(allocator: std.mem.Allocator, workspace: std.mem.Allocator, program: ir.Program, slots: Slots, texts: []const bool, contents: []const [32]u8, types: [32]u8, memo: ?*Memo) std.mem.Allocator.Error!Self {
    if (generated_analysis) return @import("flow/execution.zig").solve(.{
        .allocator = allocator,
        .workspace = workspace,
        .program = &program,
        .slots = slots,
        .texts = texts,
        .contents = contents,
        .types = types,
        .memo = memo,
    });

    var scratch = std.heap.ArenaAllocator.init(workspace);

    defer scratch.deinit();

    const temporary = scratch.allocator();
    const self = try InitialFacts.seed(allocator, program, slots, texts);

    try self.settleSeed(temporary, program, slots);

    return self;
}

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

pub const InitialFacts = struct {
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
