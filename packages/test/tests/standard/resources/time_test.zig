const std = @import("std");
const standard = @import("standard");
const time = standard.time;
const http = standard.http;
const process = standard.process;
const request_context = standard.request_context;

test "time.monotonicNs is non-decreasing and advances across sleepMs" {
    const start = time.monotonicNs(std.testing.io);

    try time.sleepMs(std.testing.io, 0);

    const mid = time.monotonicNs(std.testing.io);

    try std.testing.expect(mid >= start);
    try time.sleepMs(std.testing.io, 5);

    const end = time.monotonicNs(std.testing.io);

    try std.testing.expect(end >= mid);
    try std.testing.expect(end > start);
}

test "time.nowUnixNs returns a plausible positive Unix epoch timestamp" {
    const now = time.nowUnixNs(std.testing.io);

    // 2023-11-14T22:13:20Z in nanoseconds
    try std.testing.expect(now > 1_700_000_000_000_000_000);
}

test "request_context.Scope forwards metadata, deadline expiry, and cancellation through std.Io" {
    const allocator = std.testing.allocator;
    const raw_head = "POST /items/list?page=2&sort=asc HTTP/1.1\r\nX-Trace-Id: abc-123\r\nContent-Type: application/json\r\n\r\n";
    var scope = request_context.Scope.initBorrowed(std.testing.io, "POST", "/items/list?page=2&sort=asc", raw_head, null, 60);
    const req_io = scope.io();
    const m = try http.method(allocator, req_io);

    defer allocator.free(m);

    try std.testing.expectEqualStrings("POST", m);

    const p = try http.path(allocator, req_io);

    defer allocator.free(p);

    try std.testing.expectEqualStrings("/items/list", p);

    const q = try http.query(allocator, req_io);

    defer allocator.free(q);

    try std.testing.expectEqualStrings("page=2&sort=asc", q);

    const hdr_val = (try http.header(allocator, req_io, "x-trace-id")).?;

    defer allocator.free(hdr_val);

    try std.testing.expectEqualStrings("abc-123", hdr_val);
    try std.testing.expect((try http.header(allocator, req_io, "x-missing")) == null);

    const all_hdrs = try http.headers(allocator, req_io);

    defer {
        for (all_hdrs) |h| {
            allocator.free(h.name);
            allocator.free(h.value);
        }

        allocator.free(all_hdrs);
    }

    try std.testing.expectEqual(@as(usize, 2), all_hdrs.len);
    try std.testing.expect(time.deadlineNs(req_io) != null);
    try std.testing.expect(!time.isExpired(req_io));
    try std.testing.expect(time.remainingMs(req_io).? > 0);
    try time.check(req_io);
    try std.testing.expect(!process.isAborted(req_io));
    try process.check(req_io);
    // Triggering sleep longer than 60ms deadline hits error.Timeout
    try std.testing.expectError(error.Timeout, time.sleepMs(req_io, 500));
    try std.testing.expect(time.isExpired(req_io));
    try std.testing.expectEqual(@as(?u64, 0), time.remainingMs(req_io));
    try std.testing.expectError(error.Timeout, time.check(req_io));

    // Pre-aborted scope fails with error.Canceled
    var aborted_scope = request_context.Scope.initBorrowed(std.testing.io, "GET", "/abort", "", null, 500);

    aborted_scope.canceled.store(true, .release);

    const aborted_io = aborted_scope.io();

    try std.testing.expect(process.isAborted(aborted_io));
    try std.testing.expectError(error.Canceled, process.check(aborted_io));
    try std.testing.expectError(error.Canceled, time.sleepMs(aborted_io, 50));
}
