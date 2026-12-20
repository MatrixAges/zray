const std = @import("std");
const standard = @import("standard");
const sys_io = standard.sys.io;
const sys_context = standard.sys.context;
const request_context = standard.request_context;

const TestHeader = struct {
    name: []const u8,
    value: []const u8,
};

test "time.monotonicNs is non-decreasing and advances across sleepMs" {
    const start = sys_io.monotonicNs(std.testing.io);

    try sys_io.sleepMs(std.testing.io, 0);

    const mid = sys_io.monotonicNs(std.testing.io);

    try std.testing.expect(mid >= start);
    try sys_io.sleepMs(std.testing.io, 5);

    const end = sys_io.monotonicNs(std.testing.io);

    try std.testing.expect(end >= mid);
    try std.testing.expect(end > start);
}

test "time.nowUnixNs returns a plausible positive Unix epoch timestamp" {
    const now = sys_io.nowUnixNs(std.testing.io);

    // 2023-11-14T22:13:20Z in nanoseconds
    try std.testing.expect(now > 1_700_000_000_000_000_000);
}

test "request_context.Scope forwards metadata, deadline expiry, and cancellation through std.Io" {
    const allocator = std.testing.allocator;
    const raw_head = "POST /items/list?page=2&sort=asc HTTP/1.1\r\nX-Trace-Id: abc-123\r\nContent-Type: application/json\r\n\r\n";
    var scope = request_context.Scope.initBorrowed(std.testing.io, "POST", "/items/list?page=2&sort=asc", raw_head, null, 60);
    const req_io = scope.io();
    const m = try sys_context.requestMethod(allocator, req_io);

    defer allocator.free(m);

    try std.testing.expectEqualStrings("POST", m);

    const p = try sys_context.requestPath(allocator, req_io);

    defer allocator.free(p);

    try std.testing.expectEqualStrings("/items/list", p);

    const q = try sys_context.requestQuery(allocator, req_io);

    defer allocator.free(q);

    try std.testing.expectEqualStrings("page=2&sort=asc", q);

    const hdr_val = (try sys_context.requestHeader(allocator, req_io, "x-trace-id")).?;

    defer allocator.free(hdr_val);

    try std.testing.expectEqualStrings("abc-123", hdr_val);
    try std.testing.expect((try sys_context.requestHeader(allocator, req_io, "x-missing")) == null);

    const all_hdrs = try request_context.requestHeadersAs(TestHeader, allocator, req_io);

    defer {
        for (all_hdrs) |h| {
            allocator.free(h.name);
            allocator.free(h.value);
        }

        allocator.free(all_hdrs);
    }

    try std.testing.expectEqual(@as(usize, 2), all_hdrs.len);
    try std.testing.expect(sys_context.deadlineNs(req_io) != null);
    try std.testing.expect(!sys_context.deadlineIsExpired(req_io));
    try std.testing.expect(sys_context.deadlineRemainingMs(req_io).? > 0);
    try sys_context.deadlineCheck(req_io);
    try std.testing.expect(!sys_context.signalIsAborted(req_io));
    try sys_context.signalCheck(req_io);
    // Triggering sleep longer than 60ms deadline hits error.Timeout
    try std.testing.expectError(error.Timeout, sys_io.sleepMs(req_io, 500));
    try std.testing.expect(sys_context.deadlineIsExpired(req_io));
    try std.testing.expectEqual(@as(?u64, 0), sys_context.deadlineRemainingMs(req_io));
    try std.testing.expectError(error.Timeout, sys_context.deadlineCheck(req_io));

    // Pre-aborted scope fails with error.Canceled
    var aborted_scope = request_context.Scope.initBorrowed(std.testing.io, "GET", "/abort", "", null, 500);

    aborted_scope.canceled.store(true, .release);

    const aborted_io = aborted_scope.io();

    try std.testing.expect(sys_context.signalIsAborted(aborted_io));
    try std.testing.expectError(error.Canceled, sys_context.signalCheck(aborted_io));
    try std.testing.expectError(error.Canceled, sys_io.sleepMs(aborted_io, 50));
}
