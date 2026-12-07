const std = @import("std");
const parse_impl = @import("parse.zig");
const stringify_impl = @import("stringify.zig");
pub const max_depth = parse_impl.max_depth;
pub const ParseError = parse_impl.Error;
pub const StringifyError = stringify_impl.Error;

pub const Member = struct {
    key: []const u8,
    value: Value,
};

pub const Value = union(enum) {
    Null,
    Bool: bool,
    Number: f64,
    String: []const u8,
    Array: []const Value,
    Object: []const Member,
};

pub const parseInto = parse_impl.parseInto;
pub const deinitValueInto = parse_impl.deinitValueInto;
pub const stringifyInto = stringify_impl.stringifyInto;

pub fn parse(allocator: std.mem.Allocator, input: []const u8) ParseError!Value {
    return parseInto(Value, Member, allocator, input);
}

pub fn tryParse(allocator: std.mem.Allocator, input: []const u8) error{OutOfMemory}!?Value {
    return parseInto(Value, Member, allocator, input) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return null,
    };
}

pub fn stringify(allocator: std.mem.Allocator, value: Value) StringifyError![]const u8 {
    return stringifyInto(Value, allocator, value, null);
}

pub fn stringifyPretty(allocator: std.mem.Allocator, value: Value, indent: u8) StringifyError![]const u8 {
    return stringifyInto(Value, allocator, value, indent);
}

pub fn deinitValue(allocator: std.mem.Allocator, value: Value, source: []const u8) void {
    deinitValueInto(Value, allocator, value, source);
}
