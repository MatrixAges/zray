const std = @import("std");
const request_context = @import("../request_context.zig");
const Io = std.Io;
const Client = std.http.Client;
pub const max_idle_connections: usize = 64;
pub const idle_timeout_ns: i96 = 60 * std.time.ns_per_s;
pub const initial_head_buffer_size: usize = 8192;
pub const default_timeout_ms: u64 = 30_000;

/// Immutable template client used as the owner reference for pooled connections.
/// `std.http.Client.Connection.destroy` only reads `allocator`, `read_buffer_size`,
/// `write_buffer_size`, and `tls_buffer_size` from `connection.client`.
pub var pool_client_template: Client = .{
    .allocator = std.heap.smp_allocator,
    .io = Io.failing,
    .read_buffer_size = initial_head_buffer_size,
    .write_buffer_size = 1024,
};

pub fn canPool(io: Io) bool {
    const base = request_context.unwrapIo(io);

    return base.vtable.now != Io.failing.vtable.now;
}

pub fn canTime(io: Io) bool {
    const base = request_context.unwrapIo(io);

    return base.vtable.now != Io.failing.vtable.now and
        base.vtable.sleep != Io.failing.vtable.sleep and
        base.vtable.groupConcurrent != Io.failing.vtable.groupConcurrent;
}

const Once = struct {
    const State = enum(u8) {
        uninitialized = 0,
        initialized = 1,
    };

    state: std.atomic.Value(u8) = .init(@intFromEnum(State.uninitialized)),
    mutex: Io.Mutex = .init,
    fn isInitialized(self: *const Once) bool {
        return self.state.load(.acquire) == @intFromEnum(State.initialized);
    }
    fn markInitialized(self: *Once) void {
        self.state.store(@intFromEnum(State.initialized), .release);
    }
};

pub const RootCaCache = struct {
    once: Once = .{},
    bundle: if (Client.disable_tls) void else std.crypto.Certificate.Bundle = if (Client.disable_tls) {} else .empty,
    loads: std.atomic.Value(usize) = .init(0),
    pub fn get(self: *RootCaCache, io: Io) !if (Client.disable_tls) void else std.crypto.Certificate.Bundle {
        if (Client.disable_tls) return error.TlsDisabled;
        if (self.once.isInitialized()) return self.bundle;
        try self.once.mutex.lock(io);

        defer self.once.mutex.unlock(io);

        if (self.once.isInitialized()) return self.bundle;

        var scanned: std.crypto.Certificate.Bundle = .empty;

        errdefer scanned.deinit(std.heap.smp_allocator);

        const now = Io.Clock.real.now(io);

        scanned.rescan(std.heap.smp_allocator, io, now) catch |err| switch (err) {
            error.Canceled => |cancel| return cancel,
            else => return error.CertificateBundleLoadFailure,
        };

        self.bundle = scanned;
        _ = self.loads.fetchAdd(1, .monotonic);

        self.once.markInitialized();

        return self.bundle;
    }
    pub fn loadCount(self: *const RootCaCache) usize {
        return self.loads.load(.acquire);
    }
};

var process_ca_cache: RootCaCache = .{};

pub fn getRootCaBundle(io: Io) !if (Client.disable_tls) void else std.crypto.Certificate.Bundle {
    return process_ca_cache.get(io);
}

pub fn rootCaLoadCount() usize {
    return process_ca_cache.loadCount();
}

pub const ConnectionPool = struct {
    const Slot = struct {
        occupied: bool = false,
        io: Io = Io.failing,
        connection: *Client.Connection = undefined,
        idle_since: Io.Timestamp = .{ .nanoseconds = 0 },
    };
    mutex: Io.Mutex = .init,
    slots: [max_idle_connections]Slot = @splat(.{}),
    pub fn acquire(
        self: *ConnectionPool,
        io: Io,
        protocol: Client.Protocol,
        host: Io.net.HostName,
        port: u16,
    ) ?*Client.Connection {
        const base = request_context.unwrapIo(io);
        const now = Io.Clock.awake.now(base);

        self.mutex.lockUncancelable(base);

        defer self.mutex.unlock(base);

        _ = self.evictExpiredLocked(now);

        var best_index: ?usize = null;

        for (&self.slots, 0..) |*slot, index| {
            if (!slot.occupied) continue;
            if (slot.io.vtable != base.vtable or slot.io.userdata != base.userdata) continue;
            if (slot.connection.protocol != protocol) continue;
            if (slot.connection.port != port) continue;
            if (!slot.connection.host().eql(host)) continue;

            if (best_index) |current| {
                if (slot.idle_since.nanoseconds > self.slots[current].idle_since.nanoseconds) {
                    best_index = index;
                }
            } else {
                best_index = index;
            }
        }

        if (best_index) |index| {
            const connection = self.slots[index].connection;

            self.slots[index].occupied = false;

            return connection;
        }

        return null;
    }

    pub fn release(self: *ConnectionPool, io: Io, connection: *Client.Connection) void {
        const base = request_context.unwrapIo(io);

        if (connection.closing) {
            connection.destroy(base);

            return;
        }

        const now = Io.Clock.awake.now(base);

        connection.client = &pool_client_template;

        self.mutex.lockUncancelable(base);

        defer self.mutex.unlock(base);

        _ = self.evictExpiredLocked(now);

        var free_index: ?usize = null;
        var oldest_index: usize = 0;

        for (&self.slots, 0..) |*slot, index| {
            if (!slot.occupied) {
                free_index = index;

                break;
            }

            if (slot.idle_since.nanoseconds < self.slots[oldest_index].idle_since.nanoseconds) {
                oldest_index = index;
            }
        }

        const target = free_index orelse blk: {
            const victim = &self.slots[oldest_index];

            victim.connection.destroy(victim.io);

            victim.occupied = false;

            break :blk oldest_index;
        };

        self.slots[target] = .{
            .occupied = true,
            .io = base,
            .connection = connection,
            .idle_since = now,
        };
    }

    pub fn evictExpiredAt(self: *ConnectionPool, io: Io, now: Io.Timestamp) usize {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);

        return self.evictExpiredLocked(now);
    }
    pub fn idleCount(self: *ConnectionPool, io: Io) usize {
        self.mutex.lockUncancelable(io);

        defer self.mutex.unlock(io);

        var count: usize = 0;

        for (self.slots) |slot| {
            if (slot.occupied) count += 1;
        }

        return count;
    }

    pub fn clear(self: *ConnectionPool, io: Io) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);

        for (&self.slots) |*slot| {
            if (!slot.occupied) continue;

            slot.connection.destroy(slot.io);

            slot.occupied = false;
        }
    }

    fn evictExpiredLocked(self: *ConnectionPool, now: Io.Timestamp) usize {
        var evicted: usize = 0;

        for (&self.slots) |*slot| {
            if (!slot.occupied) continue;

            if (slot.idle_since.durationTo(now).nanoseconds >= idle_timeout_ns) {
                slot.connection.destroy(slot.io);

                slot.occupied = false;
                evicted += 1;
            }
        }

        return evicted;
    }
};

var process_connection_pool: ConnectionPool = .{};

pub fn globalPool() *ConnectionPool {
    return &process_connection_pool;
}
