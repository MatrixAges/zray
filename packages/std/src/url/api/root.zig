const std = @import("std");
const core = @import("../root.zig");
const parser = @import("../parser/root.zig");
const api = @import("zxc_abi").native.@"std:url";
const record = @import("record.zig");
pub const domainToASCII = @import("domain.zig").domainToASCII;
pub const domainToUnicode = @import("domain.zig").domainToUnicode;
const stack_buffer_capacity = 512;

fn parseRecord(allocator: std.mem.Allocator, input: []const u8, base: ?[]const u8) !api.Url {
    var stack_buf: [stack_buffer_capacity]u8 = undefined;
    var fallback = std.heap.ArenaAllocator.init(allocator);

    defer fallback.deinit();

    var scratch = std.heap.BufferFirstAllocator.init(&stack_buf, fallback.allocator());
    const memory = scratch.allocator();
    const parent = if (base) |text| try parser.parse(memory, text, null) else null;
    const value = try parser.parse(memory, input, parent);

    return record.copy(allocator, value);
}

pub fn parse(allocator: std.mem.Allocator, input: []const u8) !api.Url {
    return parseRecord(allocator, input, null);
}

pub fn resolve(allocator: std.mem.Allocator, input: api.Resolve) !api.Url {
    return parseRecord(allocator, input.input, input.base);
}

pub fn tryParse(allocator: std.mem.Allocator, input: api.Resolve) !?api.Url {
    return parseRecord(allocator, input.input, input.base) catch |err| switch (err) {
        error.OutOfMemory => return err,
        else => return null,
    };
}

pub fn canParse(allocator: std.mem.Allocator, input: api.Resolve) !bool {
    return core.canParse(allocator, input.input, input.base);
}

pub fn stringify(allocator: std.mem.Allocator, input: api.Url) ![]const u8 {
    return core.serialize(allocator, record.read(input), false);
}

pub fn pathname(allocator: std.mem.Allocator, input: api.Url) ![]const u8 {
    return core.serializePath(allocator, record.read(input));
}

pub fn origin(allocator: std.mem.Allocator, input: api.Url) ![]const u8 {
    return core.origin(allocator, record.read(input));
}

pub fn pathToFileURL(allocator: std.mem.Allocator, input: api.FilePath) ![]const u8 {
    return core.pathToFileUrl(allocator, input.path, input.platform == .Windows, input.cwd);
}

pub fn fileURLToPath(allocator: std.mem.Allocator, input: api.FileUrl) ![]const u8 {
    return core.fileUrlToPath(allocator, record.read(input.url), input.platform == .Windows);
}

pub fn fileURLToBytes(allocator: std.mem.Allocator, input: api.FileUrl) ![]const u8 {
    return core.fileUrlToBytes(allocator, record.read(input.url), input.platform == .Windows);
}
