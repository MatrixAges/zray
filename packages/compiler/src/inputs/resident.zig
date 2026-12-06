const std = @import("std");
const facade_scratch = @import("../backends/facade/scratch.zig");
const zx = @import("zx");
const constants = @import("generated_bootstrap_constants").@"zx.constants";

pub const settings = struct {
    pub const serve_command = constants.resident_serve_command;
    pub const socket_name = constants.resident_socket_name;
    pub const enabled_name = constants.resident_enabled_name;
    pub const memory_name = constants.resident_memory_name;
    pub const disabled_value = constants.resident_disabled_value;
    pub const memory_value = constants.resident_memory_value;
    pub const idle_nanoseconds = constants.resident_idle_nanoseconds;
    pub const check_interval_seconds = constants.resident_check_interval_seconds;
    pub const reply_timeout_seconds = constants.resident_reply_timeout_seconds;
};

pub const Command = enum { Missing, Unknown, Incomplete, StandardAbi, Manifest, Partitioned, Serve, Warm };
pub const Status = enum(u8) { Done, Failed, Stale, Declined };

pub const Request = struct {
    manifest: []const u8,
    output: []const u8,
    cache: []const u8,
    partitions: u32,
    write: bool = true,
};

pub const Identity = struct {
    size: u64,
    mtime_low: u64,
    mtime_high: u64,
    path: []const u8,
    pub fn init(size: u64, modified: i128, path: []const u8) Identity {
        const bits: u128 = @bitCast(modified);

        return .{ .size = size, .mtime_low = @truncate(bits), .mtime_high = @truncate(bits >> @bitSizeOf(u64)), .path = path };
    }
};

pub const Envelope = struct { caller: Identity, cwd: []const u8, request: Request };

fn ptrOrVal(comptime T: type, value: anytype) T {
    return if (comptime @typeInfo(T) == .pointer and @typeInfo(T).pointer.size == .one) value else value.*;
}

fn invokeFixed(comptime rule: type, input: rule.ValueInput) rule.ValueOutput {
    var buffer: [facade_scratch.compiler]u8 = undefined;
    var scratch = std.heap.FixedBufferAllocator.init(&buffer);

    return zx.columns.invoke(rule.executeCanonical, scratch.allocator(), &input) catch unreachable;
}

pub fn command(arguments: []const [:0]const u8) Command {
    const rule = zx.facade.Operation(@import("generated_compiler_facade"), "ResidentCommand", "resident_command");

    const selected = invokeFixed(rule, .{
        .count = arguments.len,
        .command = if (arguments.len > 1) arguments[1] else "",
        .option = if (arguments.len > 5) arguments[5] else "",
    });

    return @fromBackingInt(@intCast(@backingInt(selected)));
}

pub fn receive(allocator: std.mem.Allocator, reader: *std.Io.Reader) !Envelope {
    const rule = zx.facade.Operation(@import("generated_compiler_facade"), "ResidentReceive", "resident_receive");
    var identity: [constants.resident_request_identity_width]u8 = undefined;

    try reader.readSliceAll(&identity);

    var fields: [constants.resident_request_text_fields][]const u8 = undefined;
    var count: usize = 0;

    errdefer for (fields[0..count]) |field| allocator.free(field);

    for (&fields) |*slot| {
        slot.* = try readText(allocator, reader);
        count += 1;
    }

    var options: [constants.resident_request_options_width]u8 = undefined;

    try reader.readSliceAll(&options);

    var buffer: [2048]u8 = undefined;
    var scratch = std.heap.BufferFirstAllocator.init(&buffer, allocator);
    var arena: std.heap.ArenaAllocator = .init(scratch.allocator());

    defer arena.deinit();

    return zx.columns.view(Envelope, try rule.executeCanonical(arena.allocator(), .{ .identity = &identity, .fields = &fields, .options = &options }));
}

pub fn send(allocator: std.mem.Allocator, writer: *std.Io.Writer, identity: Identity, cwd: []const u8, request: Request) !void {
    const rule = zx.facade.Operation(@import("generated_compiler_facade"), "ResidentSend", "resident_send");
    const Input = rule.ValueInput;
    const caller = zx.columns.view(zx.facade.DerefOne(@FieldType(Input, "caller")), &identity);
    const arguments = zx.columns.view(zx.facade.DerefOne(@FieldType(Input, "request")), &request);

    try writeFrame(rule, constants.resident_request_write_chunks, 2048, allocator, writer, .{
        .caller = ptrOrVal(@FieldType(Input, "caller"), &caller),
        .cwd = cwd,
        .request = ptrOrVal(@FieldType(Input, "request"), &arguments),
    });
}

pub fn admit(own: *const Identity, message: *const Envelope, here: []const u8) Status {
    const rule = zx.facade.Operation(@import("generated_compiler_facade"), "ResidentAdmit", "resident_admit");
    const Input = rule.ValueInput;
    const Peer = zx.facade.DerefOne(@FieldType(Input, "own"));
    const expected = zx.columns.view(Peer, own);
    const caller = zx.columns.view(Peer, &message.caller);

    const status = invokeFixed(rule, .{
        .own = ptrOrVal(@FieldType(Input, "own"), &expected),
        .caller = ptrOrVal(@FieldType(Input, "caller"), &caller),
        .cwd = message.cwd,
        .here = here,
    });

    return @fromBackingInt(@intCast(@backingInt(status)));
}

pub fn reply(allocator: std.mem.Allocator, writer: *std.Io.Writer, status: Status, summary: []const u8) !void {
    const rule = zx.facade.Operation(@import("generated_compiler_facade"), "ResidentReply", "resident_reply");

    try writeFrame(rule, constants.resident_reply_write_chunks, 512, allocator, writer, .{ .status = @fromBackingInt(@intCast(@backingInt(status))), .summary = summary });
}

fn writeFrame(comptime rule: type, comptime chunk_count: usize, comptime capacity: usize, allocator: std.mem.Allocator, writer: *std.Io.Writer, input: rule.ValueInput) !void {
    var buffer: [capacity]u8 = undefined;
    var backing = std.heap.BufferFirstAllocator.init(&buffer, allocator);
    var arena = std.heap.ArenaAllocator.init(backing.allocator());

    defer arena.deinit();

    const payload = try rule.executeCanonical(arena.allocator(), input);
    var chunks: [chunk_count][]const u8 = undefined;

    @memcpy(&chunks, payload);

    try writer.writeVecAll(&chunks);
}

pub fn readSummary(allocator: std.mem.Allocator, reader: *std.Io.Reader) !?[]const u8 {
    var buffer: [facade_scratch.compiler]u8 = undefined;
    var scratch = std.heap.FixedBufferAllocator.init(&buffer);
    const code = try reader.takeByte();

    switch (try zx.facade.Operation(@import("generated_compiler_facade"), "ResidentSummary", "resident_summary").executeIn(scratch.allocator(), code)) {
        .None => {},
        .Read => return try readText(allocator, reader),
        .Discard => try reader.discardAll(try reader.takeInt(u32, .little)),
    }

    return null;
}

fn readText(allocator: std.mem.Allocator, reader: *std.Io.Reader) ![]const u8 {
    return reader.readAlloc(allocator, try reader.takeInt(u32, .little));
}

pub fn expired(last: u64, now: u64) bool {
    const rule = zx.facade.Operation(@import("generated_compiler_facade"), "ResidentExpired", "resident_expired");

    return invokeFixed(rule, .{ .last = last, .now = now });
}
