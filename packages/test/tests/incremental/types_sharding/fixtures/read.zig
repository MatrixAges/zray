const std = @import("std");
const abi = @import("zxc_abi");

extern fn first(weight: u32) u32;
extern fn second() u32;
extern fn third() u32;

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const expected = try std.fmt.parseInt(u32, args[1], 10);
    const edge: abi.Edge = .{ .back = null };
    const head: abi.Node = .{ .next = &edge, .weight = 6 };

    if (head.next.?.back != null or first(head.weight) != 7) return error.WrongRecursiveType;
    if (abi.Edge == abi.CoincidentLayout) return error.DistinctTypesMerged;
    if (second() != expected or @bitSizeOf(abi.Unrelated) != expected) return error.WrongUpdatedType;
    if (third() != 16 or abi.native.sample.Value != abi.layouts.sample.Value) return error.WrongNativeAbi;
}
