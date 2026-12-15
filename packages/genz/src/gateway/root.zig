pub const Route = struct { method: ?[]const u8, path: []const u8, service: u64, timeout_ms: u32 = 0 };
