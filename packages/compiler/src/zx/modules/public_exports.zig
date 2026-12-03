const std = @import("std");
const zx = @import("zx");

pub fn merge(comptime T: type, allocator: std.mem.Allocator, own: []const T, forwarded: []const T) std.mem.Allocator.Error![]const T {
    if (own.len == 0) return forwarded;
    if (forwarded.len == 0) return own;

    return joinRows(T, allocator, own, forwarded, own.len + forwarded.len);
}

fn joinRows(comptime Row: type, allocator: std.mem.Allocator, own: []const Row, forwarded: []const Row, count: usize) std.mem.Allocator.Error![]Row {
    const result = try allocator.alloc(Row, count);

    @memcpy(result[0..own.len], own);
    @memcpy(result[own.len..], forwarded);

    return result;
}

pub fn prepend(comptime T: type, allocator: std.mem.Allocator, own: ?T, forwarded: []const T) std.mem.Allocator.Error![]const T {
    const value = own orelse return forwarded;
    const result = try allocator.alloc(T, forwarded.len + 1);

    result[0] = value;

    @memcpy(result[1..], forwarded);

    return result;
}

pub fn reportDuplicate(allocator: std.mem.Allocator, reporter: *zx.Reporter, name: []const u8) zx.Error {
    const message = std.fmt.allocPrint(allocator, "duplicate public export: {s}", .{if (name.len == 0) "default" else name}) catch return error.OutOfMemory;

    return reporter.fail(.name, .{ .start = 0, .end = 0 }, message);
}

pub fn invalidRootName(allocator: std.mem.Allocator, roots: anytype) std.mem.Allocator.Error!?usize {
    if (roots.len == 0) return null;

    const generated = zx.facade.OperationWith(@import("generated_frontend_modules_facade"), "ProjectPublicExports", "project_public_exports", .{ .wrap_out = true });
    const names = zx.memory.borrowTextColumn("name", roots);
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    var buffer: [512]u8 = undefined;
    var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());

    const invalid = zx.columns.invoke(generated.executeIn, scratch.allocator(), &names) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
        error.IndexOutOfBounds => unreachable,
        else => unreachable,
    };

    return if (invalid) |index| @intCast(index) else null;
}
