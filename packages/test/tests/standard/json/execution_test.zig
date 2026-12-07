const std = @import("std");
const program = @import("program");

test "std:json parses, transforms recursive JsonValue, and stringifies in ZX" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const input_json =
        \\{"name":"hi\n\uD83D\uDE00","flag":false,"nums":[1,2.5],"empty":null}
    ;

    const raw = try program.execute(&arena, .{
        .text = input_json,
        .probe = "{broken",
    });

    const out = if (@typeInfo(@TypeOf(raw)) == .pointer) raw.* else raw;

    try std.testing.expect(out.probe_null);

    try std.testing.expectEqualStrings(
        "{\"root\":{\"name\":\"hi\\n\u{1F600}\",\"flag\":true,\"nums\":[2,5],\"empty\":null},\"valid_probe\":false}",
        out.compact,
    );

    try std.testing.expect(std.mem.indexOf(u8, out.pretty, "\n  \"root\": {") != null);

    // Invalid input propagates ParseError cleanly through ZX execution.
    try std.testing.expectError(error.UnexpectedToken, program.execute(&arena, .{
        .text = "[1,]",
        .probe = "null",
    }));
}
