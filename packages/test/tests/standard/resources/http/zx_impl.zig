const std = @import("std");
const program = @import("program");
const standard = @import("standard");
const Allocator = std.mem.Allocator;
pub const Options = program.Input;
pub const Response = program.Output;
pub const Method = @FieldType(Options, "method");
pub const Header = std.meta.Elem(@FieldType(Options, "headers"));
const ResponseHeader = std.meta.Elem(@FieldType(Response, "headers"));
pub const transport = standard.sys.http.transport;

pub fn request(allocator: Allocator, io: std.Io, input: Options) !Response {
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const raw = try program.execute(&arena, input, io);
    const out = if (@typeInfo(@TypeOf(raw)) == .pointer) raw.* else raw;
    const headers = try allocator.alloc(ResponseHeader, out.headers.len);
    var copied: usize = 0;

    errdefer {
        for (headers[0..copied]) |entry| {
            allocator.free(entry.name);
            allocator.free(entry.value);
        }

        allocator.free(headers);
    }

    for (out.headers, headers) |src, *dst| {
        const name = try allocator.dupe(u8, src.name);

        errdefer allocator.free(name);

        const value = try allocator.dupe(u8, src.value);

        dst.* = .{ .name = name, .value = value };
        copied += 1;
    }

    const body = try allocator.dupe(u8, out.body);

    return .{
        .status = out.status,
        .headers = headers,
        .body = body,
    };
}
