const std = @import("std");
const api = @import("zxc_abi").native.@"std:json";
const core = @import("root.zig");
pub const JsonValue = api.JsonValue;
pub const JsonMember = api.JsonMember;
pub const PrettyOptions = api.PrettyOptions;

pub fn parse(allocator: std.mem.Allocator, input: []const u8) core.ParseError!api.JsonValue {
    return core.parseInto(api.JsonValue, api.JsonMember, allocator, input);
}

pub fn tryParse(allocator: std.mem.Allocator, input: []const u8) error{OutOfMemory}!?api.JsonValue {
    return core.parseInto(api.JsonValue, api.JsonMember, allocator, input) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return null,
    };
}

pub fn stringify(allocator: std.mem.Allocator, input: api.JsonValue) core.StringifyError![]const u8 {
    return core.stringifyInto(api.JsonValue, allocator, input, null);
}

pub fn stringifyPretty(allocator: std.mem.Allocator, input: api.PrettyOptions) core.StringifyError![]const u8 {
    return core.stringifyInto(api.JsonValue, allocator, input.value, input.indent);
}
