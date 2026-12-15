const std = @import("std");
pub const MAX_BODY_SIZE: usize = 262144;
pub const SCRATCH_RETAIN_LIMIT: usize = 512 * 1024;

pub const large_128k: []const u8 = blk: {
    @setEvalBranchQuota(20000);

    var buf: [131072]u8 = undefined;
    const chunk = "0123456789abcdef";

    for (0..8192) |i| @memcpy(buf[i * 16 ..][0..16], chunk);

    const final = buf;

    break :blk &final;
};

pub const categories = [_][]const u8{ "compute", "storage", "network", "gateway" };

pub const EchoPayload = struct {
    count: i32,
    message: []const u8,
};

pub const OrderItem = struct {
    active: bool,
    category: []const u8,
    id: u64,
    price_cents: u64,
    qty: u64,
    sku: []const u8,
    title: []const u8,
};

pub const BizListResponse = struct {
    items: []const OrderItem,
    page: u64,
    total: u64,
};

pub const BizSubmitInput = struct {
    customer_id: []const u8,
    items: []const OrderItem,
    note: []const u8,
    order_id: []const u8,
};

pub const BizSubmitOutput = struct {
    customer_id: []const u8,
    item_count: u64,
    items: []const OrderItem,
    order_id: []const u8,
    status: []const u8,
    total_cents: u64,
};

pub const LargeGetOutput = struct {
    bytes: u64,
    data: []const u8,
};

pub const LargePostInput = struct {
    data: []const u8,
    id: u64,
};

pub const LargePostOutput = struct {
    bytes: u64,
    data: []const u8,
    id: u64,
};
