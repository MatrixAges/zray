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
    target: Loaded.Installation,
    origins: *Origins,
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

fn ptrOrVal(comptime T: type, value: anytype) T {
    return if (comptime @typeInfo(T) == .pointer and @typeInfo(T).pointer.size == .one) value else value.*;
}

pub fn load(self: *Self, allocator: std.mem.Allocator, entry: Native, current: Current, reporter: *zx.Reporter, span: zx.Span) zx.Error!Loaded.Result {
    var slot: entries.Pending = .{ .allocator = self.allocator, .entries = &self.items };

    errdefer if (slot.value) |*value| value.result.deinit();
    errdefer slot.cancel();

    const generated = zx.facade.Operation(@import("generated_execution_frontend_facade"), "SemanticCacheLoadNative", "semantic_cache_load_native");
    const Input = generated.ValueInput;
    const Lookup = zx.facade.DerefOne(@FieldType(Input, "lookup"));
    const CandidateOpt = @typeInfo(@FieldType(Lookup, "candidate")).optional.child;
    const cached = self.items.get(entry.key());
    const candidate = if (cached) |stored| stored.digestView(zx.facade.DerefOne(CandidateOpt)) else null;
    const slot_view = slot.installView(zx.facade.DerefOne(@FieldType(Input, "slot")), entry.key());
    var scratch_arena = std.heap.ArenaAllocator.init(current.backing);

    defer scratch_arena.deinit();

    var buffer: [256]u8 = undefined;
    var scratch = std.heap.BufferFirstAllocator.init(&buffer, scratch_arena.allocator());
    const fingerprint_view: zx.facade.DerefOne(@FieldType(Input, "fingerprint")) = .{ .fields = &.{ entry.key(), entry.specifier, entry.path, entry.source, entry.module }, .namespace = entry.namespace };
    const lookup_view: Lookup = .{ .candidate = if (candidate) |*value| ptrOrVal(CandidateOpt, value) else null, .context = &empty_context };

    const plan = generated.executeCanonical(scratch.allocator(), .{
        .slot = ptrOrVal(@FieldType(Input, "slot"), &slot_view),
        .fingerprint = ptrOrVal(@FieldType(Input, "fingerprint"), &fingerprint_view),
        .lookup = ptrOrVal(@FieldType(Input, "lookup"), &lookup_view),
    }) catch |err| return @import("../project.zig").executionError(err);

    if (plan.matched) {
        if (current.target.restore(current.origins, &cached.?.result.value, entry, cached.?.native_admitted)) |restored| {
            cached.?.native_admitted = true;
            self.reused += 1;

            return restored;
        } else |err| if (err == error.OutOfMemory) return error.OutOfMemory;
    }

    self.analyzed += 1;

    const rule = zx.facade.Operation(@import("generated_frontend_modules_facade"), "NativeArtifactPublish", "native_artifact_publish");
    const TypeTail = @import("../../analysis/semantic/merging/publication/view.zig");
    var arena = std.heap.ArenaAllocator.init(self.allocator);

    errdefer arena.deinit();

    const payload = arena.allocator();
    var types: ir.TypeStorage = .{};
    var nominal: Origins.Storage = .{};
    var tail: TypeTail = undefined;

    tail.init(.{ .allocator = payload, .payload = payload, .types = &types, .origins = &nominal, .precise = true });

    const decl_view: zx.facade.DerefOne(@FieldType(rule.ValueInput, "declaration")) = .{ .identity = entry.identity, .specifier = entry.specifier, .path = entry.path, .import_name = entry.module, .namespace = entry.namespace };

    const outcome = rule.executeCanonical(payload, .{
        .declaration = ptrOrVal(@FieldType(rule.ValueInput, "declaration"), &decl_view),
        .source = entry.source,
        .namespace_bytes = entry.namespace,
        .target = zx.columns.pointer(@FieldType(rule.ValueInput, "target"), @as(*const TypeTail.Target, &tail.target)),
    }) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
        else => unreachable,
    };

    const value = outcome.published orelse {
        const issue = outcome.diagnostic;

        return reporter.fail(std.meta.stringToEnum(@FieldType(zx.Diagnostic, "code"), issue.code) orelse unreachable, span, try allocator.dupe(u8, issue.message));
    };

    try tail.commit(value.publication);

    const exports = try payload.alloc(ir.Export, value.exports.names.len);

    for (exports, value.exports.names, value.exports.ids) |*dst, name, id| dst.* = .{ .name = name, .type_id = @fromBackingInt(id) };

    slot.value = .{
        .result = .{ .arena = arena, .value = .{
            .path = value.path,
            .source_digest = plan.digest[0..32].*,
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

    if (plan.replacement == null) try slot.stage(plan.bucket);

    const restored = current.target.restore(current.origins, &slot.value.?.result.value, entry, false) catch |err| return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.InvalidIr => reporter.fail(.module, span, "native declarations produced invalid interface IR"),
        else => reporter.fail(.module, span, "native interface artifact could not be mapped into the project"),
    };

    slot.commit(plan.replacement);

    return restored;
}
