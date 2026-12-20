const std = @import("std");
const compiler = @import("compiler");
const testing = std.testing;

fn compileVerified(source: []const u8) !compiler.Result {
    var sink: std.Io.Writer.Discarding = .init(&.{});
    var type_sink: std.Io.Writer.Discarding = .init(&.{});

    return compiler.compileProjectVerified(testing.allocator, .{
        .io = testing.io,
        .sources = &.{.{ .path = "main.zx", .source = source }},
        .project = .{ .entry = "main.zx", .root_dir = "/project" },
        .writer = &sink.writer,
        .type_output = &type_sink.writer,
    });
}

fn expectMissingCapacity(source: []const u8) !void {
    const result = try compileVerified(source);

    defer result.deinit(testing.allocator);

    try testing.expect(result == .diagnostic);
    try testing.expectEqual(.ownership, result.diagnostic.code);

    const msg = result.diagnostic.message;

    if (std.mem.indexOf(u8, msg, "error[ownership-conflict]") == null or
        std.mem.indexOf(u8, msg, "Array.withCapacity") == null or
        std.mem.indexOf(u8, msg, "wrap with explicit copy(") != null)
    {
        std.debug.print("unexpected missing-capacity diagnostic: {s}\n", .{msg});

        return error.TestExpectedMissingCapacity;
    }
}

test "DX-4: non-preallocated lists reject appendAssumeCapacity with MissingCapacity" {
    try expectMissingCapacity(
        \\export type Input = u8
        \\
        \\export type Output = u8[]
        \\
        \\export default function (in: Input): Output {
        \\    const xs: u8[] = [1, 2]
        \\
        \\    return xs.appendAssumeCapacity(in)
        \\}
    );

    try expectMissingCapacity(
        \\export type Input = u8[]
        \\
        \\export type Output = u8[]
        \\
        \\export default function (in: Input): Output {
        \\    const xs = copy(in)
        \\
        \\    return xs.appendAssumeCapacity(1)
        \\}
    );

    try expectMissingCapacity(
        \\export type Input = u8
        \\
        \\export type Output = u8[]
        \\
        \\export default function (in: Input): Output {
        \\    const xs: u8[] = []
        \\
        \\    return xs.appendAssumeCapacity(in)
        \\}
    );

    try expectMissingCapacity(
        \\export type Input = bool
        \\
        \\export type Output = u8[]
        \\
        \\export default function (in: Input): Output {
        \\    const xs: u8[] = match {
        \\        in => [],
        \\        _ => []
        \\    }
        \\
        \\    return xs.appendAssumeCapacity(1)
        \\}
    );
}

test "DX-4: guarded lazy-init buffer with Array.withCapacity compiles cleanly" {
    const result = try compileVerified(
        \\export type Input = bool
        \\
        \\export type Output = u8[]
        \\
        \\export default function (in: Input): Output {
        \\    const buf: u8[] = match {
        \\        in => Array.withCapacity(4),
        \\        _ => []
        \\    }
        \\
        \\    return buf.appendAssumeCapacity(1)
        \\}
    );

    defer result.deinit(testing.allocator);

    try testing.expect(result == .source);
    try testing.expect(std.mem.indexOf(u8, result.source, "ownership-conflict") == null);
}

test "DX-4: empty list literal in push loop compiles cleanly without perf-loop-copy" {
    const result = try compileVerified(
        \\export type Input = u64
        \\
        \\export type Output = u64[]
        \\
        \\export default function (in: Input): Output {
        \\    const initial: u64[] = []
        \\
        \\    return loop({
        \\        i: 0,
        \\        xs: initial
        \\    }, {
        \\        while: s => s.i < in,
        \\        next: s => {
        \\            s.xs = s.xs.push(s.i).value
        \\            s.i += 1
        \\        },
        \\        return: s => s.xs
        \\    })
        \\}
    );

    defer result.deinit(testing.allocator);

    try testing.expect(result == .source);
    try testing.expect(std.mem.indexOf(u8, result.source, "perf-loop-copy") == null);
    try testing.expect(std.mem.indexOf(u8, result.source, "ownership-conflict") == null);
}

test "DX-6(1): Atomic, AlignedSlice, and PageRegion compile cleanly in structs and loops" {
    const result = try compileVerified(
        \\export type Input = {
        \\    counter: Atomic<u64>,
        \\    view: AlignedSlice<u8, 16>,
        \\    page: PageRegion
        \\}
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const base = in.counter.load(MemoryOrder.Monotonic)
        \\
        \\    return base + in.view.length + in.page.length
        \\}
    );

    defer result.deinit(testing.allocator);

    try testing.expect(result == .source);
}
