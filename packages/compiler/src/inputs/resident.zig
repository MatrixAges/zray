const std = @import("std");
const facade_scratch = @import("../backends/facade/scratch.zig");
const zx = @import("zx");
const constants = @import("generated_bootstrap_constants").@"zx.constants";

pub const settings = struct {
    pub const abi_command = constants.resident_abi_command;
    pub const manifest_command = constants.resident_manifest_command;
    pub const serve_command = constants.resident_serve_command;
    pub const partitions_option = constants.resident_partitions_option;
    pub const command_count = constants.resident_command_count;
    pub const abi_count = constants.resident_abi_count;
    pub const manifest_count = constants.resident_manifest_count;
    pub const partitioned_count = constants.resident_partitioned_count;
    pub const serve_count = constants.resident_serve_count;
    pub const warm_count = constants.resident_warm_count;
    pub const socket_name = constants.resident_socket_name;
    pub const enabled_name = constants.resident_enabled_name;
    pub const memory_name = constants.resident_memory_name;
    pub const disabled_value = constants.resident_disabled_value;
    pub const memory_value = constants.resident_memory_value;
    pub const idle_nanoseconds = constants.resident_idle_nanoseconds;
    pub const check_interval_seconds = constants.resident_check_interval_seconds;
    pub const reply_timeout_seconds = constants.resident_reply_timeout_seconds;
    pub const done_code = constants.resident_done_code;
    pub const failed_code = constants.resident_failed_code;
    pub const stale_code = constants.resident_stale_code;
    pub const declined_code = constants.resident_declined_code;
    pub const request_text_fields = constants.resident_request_text_fields;
    pub const request_identity_width = constants.resident_request_identity_width;
    pub const request_options_width = constants.resident_request_options_width;
    pub const request_write_chunks = constants.resident_request_write_chunks;
    pub const reply_write_chunks = constants.resident_reply_write_chunks;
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

pub fn command(arguments: []const [:0]const u8) Command {
    const rule = zx.facade.Operation(@import("generated_compiler_facade"), "ResidentCommand", "resident_command");

    const input: std.meta.Child(rule.Input) = .{
        .count = arguments.len,
        .command = if (arguments.len > 1) arguments[1] else "",
        .option = if (arguments.len > 5) arguments[5] else "",
    };

    var buffer: [facade_scratch.compiler]u8 = undefined;
    var scratch = std.heap.FixedBufferAllocator.init(&buffer);
    const selected = zx.columns.invoke(rule.executeIn, scratch.allocator(), &input) catch unreachable;

    return @fromBackingInt(@intCast(@backingInt(selected)));
}

pub fn receive(allocator: std.mem.Allocator, reader: *std.Io.Reader) !Envelope {
    const rule = zx.facade.Operation(@import("generated_compiler_facade"), "ResidentReceive", "resident_receive");
    var identity: [settings.request_identity_width]u8 = undefined;

    try reader.readSliceAll(&identity);

    var fields: [settings.request_text_fields][]const u8 = undefined;
    var count: usize = 0;

    errdefer for (fields[0..count]) |field| allocator.free(field);

    for (&fields) |*slot| {
        slot.* = try readText(allocator, reader);
        count += 1;
    }

    var options: [settings.request_options_width]u8 = undefined;

    try reader.readSliceAll(&options);

    var buffer: [2048]u8 = undefined;
    var scratch = std.heap.BufferFirstAllocator.init(&buffer, allocator);
    var arena: std.heap.ArenaAllocator = .init(scratch.allocator());

    defer arena.deinit();

    const input: std.meta.Child(rule.Input) = .{
        .identity = &identity,
        .fields = &fields,
        .options = &options,
    };

    return zx.columns.view(Envelope, try rule.executeIn(arena.allocator(), &input));
}

pub fn send(allocator: std.mem.Allocator, writer: *std.Io.Writer, identity: Identity, cwd: []const u8, request: Request) !void {
    const rule = zx.facade.Operation(@import("generated_compiler_facade"), "ResidentSend", "resident_send");
    const Input = std.meta.Child(rule.Input);
    const caller = zx.columns.view(std.meta.Child(@FieldType(Input, "caller")), &identity);
    const arguments = zx.columns.view(std.meta.Child(@FieldType(Input, "request")), &request);

    try writeFrame(rule, settings.request_write_chunks, 2048, allocator, writer, &.{ .caller = &caller, .cwd = cwd, .request = &arguments });
}

pub fn admit(own: *const Identity, message: *const Envelope, here: []const u8) Status {
    const rule = zx.facade.Operation(@import("generated_compiler_facade"), "ResidentAdmit", "resident_admit");
    const Input = std.meta.Child(rule.Input);
    const Peer = std.meta.Child(@FieldType(Input, "own"));
    const expected = zx.columns.view(Peer, own);
    const caller = zx.columns.view(Peer, &message.caller);
    const input: Input = .{ .own = &expected, .caller = &caller, .cwd = message.cwd, .here = here };
    var buffer: [facade_scratch.compiler]u8 = undefined;
    var scratch = std.heap.FixedBufferAllocator.init(&buffer);
    const status = zx.columns.invoke(rule.executeIn, scratch.allocator(), &input) catch unreachable;

    return @fromBackingInt(@intCast(@backingInt(status)));
}

pub fn reply(allocator: std.mem.Allocator, writer: *std.Io.Writer, status: Status, summary: []const u8) !void {
    const rule = zx.facade.Operation(@import("generated_compiler_facade"), "ResidentReply", "resident_reply");
    const input: std.meta.Child(rule.Input) = .{ .status = @fromBackingInt(@intCast(@backingInt(status))), .summary = summary };

    try writeFrame(rule, settings.reply_write_chunks, 512, allocator, writer, &input);
}

fn writeFrame(comptime rule: type, comptime chunk_count: usize, comptime capacity: usize, allocator: std.mem.Allocator, writer: *std.Io.Writer, input: rule.Input) !void {
    var buffer: [capacity]u8 = undefined;
    var backing = std.heap.BufferFirstAllocator.init(&buffer, allocator);
    var arena = std.heap.ArenaAllocator.init(backing.allocator());

    defer arena.deinit();

    const payload = try rule.executeIn(arena.allocator(), input);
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
    const input: std.meta.Child(rule.Input) = .{ .last = last, .now = now };
    var buffer: [facade_scratch.compiler]u8 = undefined;
    var scratch = std.heap.FixedBufferAllocator.init(&buffer);

    return zx.columns.invoke(rule.executeIn, scratch.allocator(), &input) catch unreachable;
}
