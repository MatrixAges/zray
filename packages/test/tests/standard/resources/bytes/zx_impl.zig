const std = @import("std");
const program = @import("program");
const Allocator = std.mem.Allocator;

const Args = struct {
    op: u8,
    data: []const u8 = &.{},
    other: []const u8 = &.{},
    text: []const u8 = "",
    chunks: []const []const u8 = &.{},
    u32s: []const u32 = &.{},
    u64s: []const u64 = &.{},
    offset: u64 = 0,
    value: u64 = 0,
    byte: u8 = 0,
    flag: bool = false,
};

fn invoke(arena: *std.heap.ArenaAllocator, args: Args) !program.Output {
    const raw = try program.execute(arena, .{
        .op = args.op,
        .data = args.data,
        .other = args.other,
        .text = args.text,
        .chunks = args.chunks,
        .u32s = args.u32s,
        .u64s = args.u64s,
        .offset = args.offset,
        .value = args.value,
        .byte = args.byte,
        .flag = args.flag,
    });

    return if (@typeInfo(@TypeOf(raw)) == .pointer) raw.* else raw;
}

fn callRead(args: Args) !u64 {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const out = try invoke(&arena, args);

    return out.value;
}

fn callWrite(
    allocator: Allocator,
    op: u8,
    buf: []u8,
    offset: u64,
    value: u64,
    other: []const u8,
    u32s: []const u32,
    u64s: []const u64,
) !void {
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const out = try invoke(&arena, .{
        .op = op,
        .data = buf,
        .other = other,
        .u32s = u32s,
        .u64s = u64s,
        .offset = offset,
        .value = value,
    });

    @memcpy(buf, out.data);
}

pub fn indexOfAny(data: []const u8, start: u64, needles: []const u8) ?u64 {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const out = invoke(&arena, .{ .op = 0, .data = data, .offset = start, .other = needles }) catch |err| @panic(@errorName(err));

    return out.found;
}

pub fn spanAsciiWhitespace(data: []const u8, start: u64) u64 {
    return callRead(.{ .op = 1, .data = data, .offset = start }) catch |err| @panic(@errorName(err));
}

pub fn readU16(data: []const u8, offset: u64, little_endian: bool) !u16 {
    return @intCast(try callRead(.{ .op = 2, .data = data, .offset = offset, .flag = little_endian }));
}

pub fn readU16Le(data: []const u8, offset: u64) !u16 {
    return @intCast(try callRead(.{ .op = 3, .data = data, .offset = offset }));
}

pub fn readU16Native(data: []const u8, offset: u64) !u16 {
    return @intCast(try callRead(.{ .op = 4, .data = data, .offset = offset }));
}

pub fn readU32Le(data: []const u8, offset: u64) !u32 {
    return @intCast(try callRead(.{ .op = 5, .data = data, .offset = offset }));
}

pub fn readU32Native(data: []const u8, offset: u64) !u32 {
    return @intCast(try callRead(.{ .op = 6, .data = data, .offset = offset }));
}

pub fn readU64Le(data: []const u8, offset: u64) !u64 {
    return callRead(.{ .op = 7, .data = data, .offset = offset });
}

pub fn readU64Native(data: []const u8, offset: u64) !u64 {
    return callRead(.{ .op = 8, .data = data, .offset = offset });
}

pub fn concatAll(allocator: Allocator, chunks: []const []const u8) ![]u8 {
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const out = try invoke(&arena, .{ .op = 9, .chunks = chunks });

    return allocator.dupe(u8, out.data);
}

pub fn count(data: []const u8, needle: u8) u64 {
    return callRead(.{ .op = 10, .data = data, .byte = needle }) catch |err| @panic(@errorName(err));
}

pub fn indexOfSlice(data: []const u8, start: u64, needle: []const u8) ?u64 {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const out = invoke(&arena, .{ .op = 11, .data = data, .offset = start, .other = needle }) catch |err| @panic(@errorName(err));

    return out.found;
}

pub fn startsWith(data: []const u8, start: u64, prefix: []const u8) bool {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const out = invoke(&arena, .{ .op = 12, .data = data, .offset = start, .other = prefix }) catch |err| @panic(@errorName(err));

    return out.flag;
}

pub fn lastIndexOfSlice(data: []const u8, needle: []const u8) ?u64 {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const out = invoke(&arena, .{ .op = 13, .data = data, .other = needle }) catch |err| @panic(@errorName(err));

    return out.found;
}

pub fn lastIndexOfText(data: []const u8, needle: []const u8) ?u64 {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const out = invoke(&arena, .{ .op = 14, .data = data, .text = needle }) catch |err| @panic(@errorName(err));

    return out.found;
}

pub fn writeU16Le(buf: []u8, offset: u64, value: u16) !void {
    return callWrite(std.testing.allocator, 15, buf, offset, value, &.{}, &.{}, &.{});
}

pub fn writeU32Le(buf: []u8, offset: u64, value: u32) !void {
    return callWrite(std.testing.allocator, 16, buf, offset, value, &.{}, &.{}, &.{});
}

pub fn writeU64Le(buf: []u8, offset: u64, value: u64) !void {
    return callWrite(std.testing.allocator, 17, buf, offset, value, &.{}, &.{}, &.{});
}

pub fn writeU32sLe(buf: []u8, offset: u64, values: []const u32) !void {
    return callWrite(std.testing.allocator, 18, buf, offset, 0, &.{}, values, &.{});
}

pub fn writeU64sLe(buf: []u8, offset: u64, values: []const u64) !void {
    return callWrite(std.testing.allocator, 19, buf, offset, 0, &.{}, &.{}, values);
}

pub fn writeBytes(buf: []u8, offset: u64, data: []const u8) !void {
    return callWrite(std.testing.allocator, 20, buf, offset, 0, data, &.{}, &.{});
}

pub fn writeBatchInPlace(backing: Allocator, reps: u64, payload: []const u8) ![]u8 {
    var arena = std.heap.ArenaAllocator.init(backing);

    defer arena.deinit();

    const out = try invoke(&arena, .{
        .op = 21,
        .offset = reps,
        .other = payload,
    });

    return backing.dupe(u8, out.data);
}
