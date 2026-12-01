const std = @import("std");
const zx = @import("zx");
const Native = @import("../interface.zig").Native;
const Loaded = @import("../native.zig");
const ir = zx.ir;
const Artifact = @import("../artifact.zig");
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
        .slot = .{ .allocator = self.allocator, .entries = &self.items },
    };

    errdefer if (request.slot.value) |*value| value.result.deinit();
    errdefer request.slot.cancel();

    const generated = @import("generated_semantic_cache_load_native");
    const Input = std.meta.Child(generated.Input);
    const Lookup = std.meta.Child(@FieldType(Input, "lookup"));
    const Candidate = std.meta.Child(@FieldType(Lookup, "candidate"));
    const Slot = std.meta.Child(@FieldType(Input, "slot"));
    const State = std.meta.Child(@FieldType(generated.zx_pending, "store_0"));
    const Effect = std.meta.Child(State);
    const cached = self.items.get(entry.key());
    const candidate = if (cached) |stored| stored.digestView(std.meta.Child(Candidate)) else null;
    const slot = request.slot.installView(Slot, entry.key());

    const input: Input = .{
        .slot = &slot,
        .fingerprint = &.{ .fields = &.{ entry.key(), entry.specifier, entry.path, entry.source, entry.module }, .namespace = entry.namespace },
        .lookup = &.{
            .candidate = if (candidate) |*value| value else null,
            .context = &empty_context,
        },
    };

    const Host = struct {
        request: *Request,
        cached: ?*entries.Entry,
        snapshot: *Effect,
        store_0: *State,
        pub fn commit(host: *@This(), pending: anytype) zx.Error!void {
            const effect = pending.store_0 orelse return;
            const job = host.request;

            switch (effect.step) {
                .Restore => {
                    host.snapshot.* = effect.*;
                    host.snapshot.restored = try restoreEntry(job, host.cached.?);
                    host.store_0.* = host.snapshot;
                },
                .Reuse => {
                    host.cached.?.native_admitted = true;
                    job.cache.reused += 1;
                },
                .Build => {
                    job.cache.analyzed += 1;

                    try buildNativeCacheEntry(job, effect.digest.?[0..32].*);
                },
                .Reserve => try job.slot.stage(effect.bucket.?),
                .Validate => try validateNativeCacheEntry(job),
                .Publish => job.slot.commit(effect.row),
            }
        }
    };

    var snapshot: Effect = .{ .step = .Restore, .restored = null, .row = null, .bucket = null, .digest = null };
    var store: State = &snapshot;
    var host: Host = .{ .request = &request, .cached = cached, .snapshot = &snapshot, .store_0 = &store };
    var arena = std.heap.ArenaAllocator.init(current.backing);

    defer arena.deinit();

    var buffer: [256]u8 = undefined;
    var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());

    generated.executeIn(scratch.allocator(), &input, &host) catch |err| return @import("../project.zig").executionError(err);

    return request.result;
}

fn restoreEntry(request: *Request, cached: *const entries.Entry) std.mem.Allocator.Error!bool {
    const entry = request.native.*;

    request.result = @import("host/native.zig").restore(request.allocator, &cached.result.value, entry, request.current, cached.native_admitted) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return false,
    };

    return true;
}

fn buildNativeCacheEntry(request: *Request, fingerprint: [32]u8) zx.Error!void {
    const rule = @import("generated_native_artifact_publish");
    const TypeTail = @import("../../analysis/semantic/merging/publication/view.zig");
    const native = request.native;
    var arena = std.heap.ArenaAllocator.init(request.cache.allocator);

    errdefer arena.deinit();

    const payload = arena.allocator();
    var types: ir.TypeStorage = .{};
    var nominal: Origins.Storage = .{};
    var tail: TypeTail = undefined;

    tail.init(.{ .allocator = payload, .payload = payload, .types = &types, .origins = &nominal, .precise = true });

    const target = zx.columns.pointer(@FieldType(std.meta.Child(rule.Input), "target"), @as(*const TypeTail.Target, &tail.target));

    const outcome = rule.executeIn(payload, &.{
        .declaration = &.{ .identity = native.identity, .specifier = native.specifier, .path = native.path, .import_name = native.module, .namespace = native.namespace },
        .source = native.source,
        .namespace_bytes = native.namespace,
        .target = target,
    }) catch |err| switch (err) {
        error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
        else => unreachable,
    };

    const value = outcome.published orelse {
        const issue = outcome.diagnostic;
        const code = std.meta.stringToEnum(@FieldType(zx.Diagnostic, "code"), issue.code) orelse unreachable;

        return request.reporter.fail(code, request.span, try request.allocator.dupe(u8, issue.message));
    };

    try tail.commit(value.publication);

    const exports = try payload.alloc(ir.Export, value.exports.names.len);

    for (exports, value.exports.names, value.exports.ids) |*slot, name, id| slot.* = .{ .name = name, .type_id = @fromBackingInt(id) };

    request.slot.value = .{
        .result = .{ .arena = arena, .value = .{
            .path = value.path,
            .source_digest = fingerprint,
            .types = types.view(),
            .nominal_types = nominal.view(),
            .exports = exports,
            .function_imports = try @import("../function_import.zig").takePublished(payload, value.members.bindings),
            .functions = zx.columns.view(ir.SignatureTable, value.members.signatures),
            .native_modules = zx.columns.view(ir.NativeModuleTable, value.modules),
            .dependencies = &.{},
            .type_imports = &.{},
            .function = null,
            .stores = .{},
        } },
        .context_digest = empty_context,
        .native_admitted = true,
    };
}

fn validateNativeCacheEntry(request: *Request) zx.Error!void {
    const artifact = &request.slot.value.?.result.value;

    request.result = @import("host/native.zig").restore(request.allocator, artifact, request.native.*, request.current, false) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidIr => return request.reporter.fail(.module, request.span, "native declarations produced invalid interface IR"),
        else => return request.reporter.fail(.module, request.span, "native interface artifact could not be mapped into the project"),
    };
}
