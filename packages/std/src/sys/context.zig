const std = @import("std");
const request_context = @import("../request_context.zig");

fn abi() type {
    return @import("zxc_abi").native.@"std:sys/context";
}

pub const requestMethod = request_context.requestMethod;
pub const requestPath = request_context.requestPath;
pub const requestQuery = request_context.requestQuery;

pub fn requestHeaders(allocator: std.mem.Allocator, io: std.Io) std.mem.Allocator.Error![]const abi().Header {
    return request_context.requestHeadersAs(abi().Header, allocator, io);
}

pub const requestHeader = request_context.requestHeader;
pub const signalIsAborted = request_context.isAborted;
pub const signalCheck = request_context.checkSignal;
pub const deadlineRemainingMs = request_context.remainingMs;
pub const deadlineIsExpired = request_context.isExpired;
pub const deadlineNs = request_context.deadlineNs;
pub const deadlineCheck = request_context.checkDeadline;
