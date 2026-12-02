const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const Slots = @import("slots.zig");
const Memo = @import("memo.zig");
const Self = @This();

/// Which input slots of each function its output may hold and its updates may write in place, closed over the call
/// graph. A value is followed back from where it ends up to the input slots it can come from: through projections,
/// aggregates, bindings, loop state and the inputs of callees that hold them. What an output holds includes the lists
/// stored as elements of its lists; what an update writes is one buffer, and elements are never written in place. A
/// value whose origin the walk cannot follow counts as every input slot.
held: []const []const bool,
text_held: []const []const bool,
written: []const []const bool,
/// `memo` keeps the summaries of each body by its `contents` and its callees' summaries, so a later program walks only
/// the bodies whose content or callees changed.
pub fn create(allocator: std.mem.Allocator, workspace: std.mem.Allocator, program: ir.Program, slots: Slots, texts: []const bool, contents: []const [32]u8, types: [32]u8, memo: ?*Memo) std.mem.Allocator.Error!Self {
    return @import("flow/execution.zig").solve(.{
        .allocator = allocator,
        .workspace = workspace,
        .program = &program,
        .slots = slots,
        .texts = texts,
        .contents = contents,
        .types = types,
        .memo = memo,
    });
}
