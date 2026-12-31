const h = @import("check.zig");

test "RX automatic contract empty module" {
    try h.run(.{ .source = "<Module/>" });
}

test "RX automatic contract constant return" {
    try h.run(.{ .source = "<Module><Return value={true}/></Module>", .output = .bool, .returned = true });
}

test "RX automatic contract input constrained by function" {
    try h.run(.{ .source = "<Module><Call fn='number' in={$in}/><Return value={$ctx.number}/></Module>", .input = .u64, .output = .u64, .calls = 1, .returned = true });
}

test "RX automatic contract nested input fields" {
    try h.run(.{ .source = "<Module><Call fn='number' in={$in.user.id}/><Return value={$ctx.number}/></Module>", .input = .u64, .input_path = &.{ "user", "id" }, .output = .u64, .calls = 1, .returned = true });
}

test "RX automatic contract sequential result binding" {
    try h.run(.{ .source = "<Module><Call fn='text' in={$in}/><Call fn='length' in={$ctx.text}/><Return value={$ctx.length}/></Module>", .input = .string, .output = .u64, .calls = 2, .returned = true });
}

test "RX automatic contract unresolved input" {
    try h.run(.{ .source = "<Module><Return value={$in}/></Module>", .code = "type_mismatch" });
}

test "RX automatic contract incompatible shared input" {
    try h.run(.{
        .source = "<Module><Call fn='number' in={$in}/><Call fn='text' in={$in}/></Module>",
        .code = "type_mismatch",
        .message_contains = &.{ "input uses require different concrete types", "u64", "string" },
    });
}

test "RX automatic contract concrete object mismatch diagnostic" {
    try h.run(.{
        .source = "<Module><Call fn='number' in={$in}/><Call fn='discard' in={$in.count}/></Module>",
        .code = "type_mismatch",
        .message_contains = &.{ "input object requirements conflict with its complete type", "count", "u64" },
    });
}

test "RX automatic contract concrete container mismatch diagnostic" {
    try h.run(.{
        .source = "<Module><Call fn='map_fn' in={$in}/><Call fn='text' in={$ctx.map_fn.values}/></Module>",
        .code = "type_mismatch",
        .message_contains = &.{ "input container requirements conflict with its complete type", "u64[]", "string" },
    });
}

test "RX automatic contract sequence mismatch diagnostic" {
    try h.run(.{
        .source = "<Module><Call fn='number' in={[1, 2]}/></Module>",
        .code = "type_mismatch",
        .message_contains = &.{ "a sequence requires a list or tuple type", "u64" },
    });
}

test "RX automatic contract shape mismatch diagnostic" {
    try h.run(.{
        .source = "<Module><Call fn='discard' in={$in.count}/><Call fn='number' in={$in ?? 7}/></Module>",
        .code = "type_mismatch",
        .message_contains = &.{ "incompatible inferred input shapes", "count" },
    });
}

test "RX automatic contract missing field diagnostic" {
    try h.run(.{
        .source = "<Module><Call fn='user' in={$in}/><Call fn='number' in={$in.missing_prop}/></Module>",
        .code = "type_mismatch",
        .message_contains = &.{ "the complete input type does not contain a required field", "'missing_prop'", "id: u64" },
    });
}

test "RX automatic contract unreachable after return" {
    try h.run(.{ .source = "<Module><Return value={true}/><Call fn='number' in={1}/></Module>", .code = "return_path" });
}
