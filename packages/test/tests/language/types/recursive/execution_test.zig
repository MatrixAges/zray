const std = @import("std");
const program = @import("program");

test "slice-guarded recursive JsonValue, Tree, and mutual NodeA/NodeB execute accurately" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const raw = try program.execute(&arena, .{
        .seed = 7,
        .scale = 3,
    });

    const out = if (@typeInfo(@TypeOf(raw)) == .pointer) raw.* else raw;

    // JsonValue: Null(1) + Object([7, Bool(true)=>2, "abc"=>3] => 12) + Number(3) = 16
    try std.testing.expectEqual(@as(i64, 16), out.json_score);

    // Tree: 100 + (7*2) + (3*2) = 120
    try std.testing.expectEqual(@as(i64, 120), out.tree_sum);

    // Mutual: root_a(7) + mid_b(10) + leaf_a(5) = 22
    try std.testing.expectEqual(@as(i64, 22), out.mutual_sum);
    try std.testing.expectEqual(@as(u64, 2), out.tree_children_len);
}
