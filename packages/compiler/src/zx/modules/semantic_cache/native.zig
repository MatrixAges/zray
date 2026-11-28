const std = @import("std");
const zx = @import("zx");
const Native = @import("../interface.zig").Native;
const Loaded = @import("../native.zig");
const ir = zx.ir;
const Artifact = @import("../artifact/model.zig");
const Types = @import("../link/types.zig");
const Origins = @import("../nominal_origins.zig");
const entries = @import("entries.zig");
const Self = @This();

pub const Current = struct {
    module: ir.NativeModuleId,
    types: *ir.TypeStorage,
    origins: *Origins,
    functions: *ir.FunctionStorage,
    modules: *ir.NativeModuleStorage,
    backing: std.mem.Allocator,
};

pub const RestoreError = Types.Error || Artifact.Error;

fn restore(allocator: std.mem.Allocator, artifact: *const Artifact.Module, entry: Native, current: Current, admitted: bool) RestoreError!Loaded.Result {
    if (!@import("parser_options").generated_parser) return @import("seed_native_restore.zig").restore(allocator, artifact.*, entry, current);

    return @import("host/native.zig").restore(allocator, artifact, entry, current, admitted);
}

pub const empty_context: [32]u8 = @splat(0);

allocator: std.mem.Allocator,
items: entries.Map = .empty,
analyzed: usize = 0,
reused: usize = 0,
pub fn deinit(self: *Self) void {
    entries.deinit(self.allocator, &self.items);

    self.* = undefined;
}

const Request = struct {
    cache: *Self,
    allocator: std.mem.Allocator,
    native: *const Native,
    current: Current,
    reporter: *zx.Reporter,
    span: zx.Span,
    fingerprint: [32]u8,
    slot: entries.Pending,
    result: Loaded.Result = undefined,
};

pub fn load(self: *Self, allocator: std.mem.Allocator, entry: Native, current: Current, reporter: *zx.Reporter, span: zx.Span) zx.Error!Loaded.Result {
    var request: Request = .{
        .cache = self,
        .allocator = allocator,
        .native = &entry,
        .current = current,
        .reporter = reporter,
        .span = span,
        .fingerprint = try digest(allocator, entry),
        .slot = .{ .allocator = self.allocator, .entries = &self.items },
    };

    errdefer if (request.slot.value) |*value| value.result.deinit();
    errdefer request.slot.cancel();

    if (comptime @import("parser_options").generated_parser) {
        const generated = @import("generated_semantic_cache_load_native");
        const Input = std.meta.Child(generated.Input);
        const Lookup = std.meta.Child(@typeInfo(@FieldType(Input, "lookup")).optional.child);
        const Candidate = std.meta.Child(@FieldType(Lookup, "candidate"));
        const Slot = std.meta.Child(@typeInfo(@FieldType(Input, "slot")).optional.child);
        const cached = self.items.get(entry.key());
        const candidate = if (cached) |stored| stored.digestView(std.meta.Child(Candidate)) else null;

        var input: Input = .{
            .slot = null,
            .lookup = &.{
                .candidate = if (candidate) |*value| value else null,
                .source = &request.fingerprint,
                .context = &empty_context,
            },
            .restored = null,
        };

        var arena = std.heap.ArenaAllocator.init(current.backing);

        defer arena.deinit();

        var buffer: [256]u8 = undefined;
        var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());
        const errorSet = @import("../project.zig").executionError;
        const found = generated.executeIn(scratch.allocator(), &input) catch |err| return errorSet(err);
        const restored = found.candidate and try restoreEntry(&request, cached.?);

        input.lookup = null;
        input.restored = restored;

        const observed = generated.executeIn(scratch.allocator(), &input) catch |err| return errorSet(err);

        switch (observed.usage.?) {
            .Analyzed => self.analyzed += 1,
            .Reused => self.reused += 1,
        }

        if (restored) {
            cached.?.native_admitted = true;
        } else {
            try buildNativeCacheEntry(&request);

            const view = request.slot.installView(Slot, entry.key());

            input.restored = null;
            input.slot = &view;

            const outcome = generated.executeIn(scratch.allocator(), &input) catch |err| return errorSet(err);
            const prepared = outcome.pending.?;

            if (prepared.replacement == null) try request.slot.stage(prepared.bucket);
            try validateNativeCacheEntry(&request);

            request.slot.commit(prepared.replacement);
        }
    } else {
        try seed(&request);
    }

    return request.result;
}

fn seed(request: *Request) zx.Error!void {
    if (entries.find(&request.cache.items, request.native.key(), &request.fingerprint, &empty_context)) |cached| {
        if (try restoreEntry(request, cached)) {
            cached.native_admitted = true;
            request.cache.reused += 1;

            return;
        }
    }

    request.cache.analyzed += 1;

    try buildNativeCacheEntry(request);

    const replacement = try entries.prepareSeed(&request.slot);

    try validateNativeCacheEntry(request);

    request.slot.commit(replacement);
}

fn restoreEntry(request: *Request, cached: *const entries.Entry) std.mem.Allocator.Error!bool {
    const entry = request.native.*;

    request.result = restore(request.allocator, &cached.result.value, entry, request.current, cached.native_admitted) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return false,
    };

    return true;
}

fn buildNativeCacheEntry(request: *Request) zx.Error!void {
    const artifact = try @import("native_artifact.zig").create(request.cache.allocator, request.native.*, request.fingerprint, request.allocator, request.reporter, request.span);

    request.slot.value = .{
        .result = artifact,
        .context_digest = empty_context,
        .native_admitted = true,
    };
}

fn validateNativeCacheEntry(request: *Request) zx.Error!void {
    const artifact = &request.slot.value.?.result.value;

    request.result = restore(request.allocator, artifact, request.native.*, request.current, false) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidIr => return request.reporter.fail(.module, request.span, "native declarations produced invalid interface IR"),
        else => return request.reporter.fail(.module, request.span, "native interface artifact could not be mapped into the project"),
    };
}

fn digest(allocator: std.mem.Allocator, entry: Native) std.mem.Allocator.Error![32]u8 {
    const fields = [_][]const u8{ entry.key(), entry.specifier, entry.path, entry.source, entry.module };

    if (comptime @import("parser_options").generated_parser) {
        const generated = @import("generated_semantic_cache_native_fingerprint");
        var buffer: [2048]u8 = undefined;
        var backing = std.heap.BufferFirstAllocator.init(&buffer, allocator);
        var arena = std.heap.ArenaAllocator.init(backing.allocator());

        defer arena.deinit();

        const input: std.meta.Child(generated.Input) = .{ .fields = &fields, .namespace = entry.namespace };

        const result = generated.executeIn(arena.allocator(), &input) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => unreachable,
        };

        std.debug.assert(result.len == 32);

        return result[0..32].*;
    }

    var hash = zx.Sha256.init(.{});

    field(&hash, "zxc.native.interface.v2");

    for (fields) |part| field(&hash, part);
    for (entry.namespace) |part| field(&hash, part);

    var result: [32]u8 = undefined;

    hash.final(&result);

    return result;
}

fn field(hash: *@import("zx").Sha256, bytes: []const u8) void {
    var length: [8]u8 = undefined;

    std.mem.writeInt(u64, &length, @intCast(bytes.len), .little);
    hash.update(&length);
    hash.update(bytes);
}
