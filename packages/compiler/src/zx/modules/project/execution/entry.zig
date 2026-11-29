const std = @import("std");
const zx = @import("zx");
const Project = @import("../../project.zig").Project;
const Analysis = @import("../../../analysis/analyze.zig");
const Validate = @import("../../../ir/validate.zig");
const publication = @import("../publication/host.zig");
const cache_publication = @import("../../semantic_cache.zig").Publication;
const generated = @import("parser_options").generated_parser;
const cache_entries = @import("../../semantic_cache/entries.zig");
const Artifact = @import("../../artifact.zig");
const Rule = if (generated) @import("generated_project_execute_entry") else void;
const Input = if (generated) std.meta.Child(Rule.Input) else void;
const Pending = if (generated) Rule.zx_pending else void;
const StoreState = if (generated) stateType(publication_slot) else void;
const CacheState = if (generated) stateType(cache_slot) else void;
const publication_slot = if (generated) slotWith("selected") else "";
const cache_slot = if (generated) slotWith("cache_action") else "";
const CacheStatus = if (generated) std.meta.Child(@FieldType(std.meta.Child(CacheState), "status")) else void;

fn stateType(comptime slot: []const u8) type {
    return std.meta.Child(@FieldType(Pending, slot));
}

fn slotWith(comptime marker: []const u8) []const u8 {
    inline for (@typeInfo(Pending).@"struct".field_names) |slot| {
        if (@hasField(std.meta.Child(stateType(slot)), marker)) return slot;
    }

    @compileError("missing entry store for " ++ marker);
}

const Entry = struct {
    project: *Project,
    root: usize,
    scratch: zx.Arena,
    result: Analysis.Result = undefined,
    pending: ?cache_entries.Pending = null,
};

pub fn run(project: *Project, root: usize) std.mem.Allocator.Error!Analysis.Result {
    var state: Entry = .{ .project = project, .root = root, .scratch = .init(project.arena.child_allocator) };

    defer state.scratch.deinit();

    errdefer if (state.pending) |*slot| {
        slot.cancel();
        if (slot.value) |*value| value.result.deinit();
    };

    prepare(&state);

    if (comptime generated) {
        const unit = &project.units[root];
        const program = &state.result.value.ir;
        program.functions = project.functions.view();

        const Publication = std.meta.Child(@typeInfo(@FieldType(Input, "publication")).optional.child);
        const Original = std.meta.Child(@FieldType(Publication, "original"));
        const functions = zx.columns.view(std.meta.Child(@FieldType(Publication, "functions")), &program.functions);
        const symbols = zx.columns.pointer(@FieldType(Original, "symbols"), @as(*const zx.ir.SymbolTable, &program.symbols));

        const input: Input = .{
            .publication = &.{
                .functions = &functions,
                .linked_count = program.functions.count(),
                .original = &.{
                    .file = program.file_name,
                    .type_only = program.type_only,
                    .own = if (unit.function) |id| @backingInt(id) else null,
                    .input_type = @backingInt(program.input_type),
                    .output_type = @backingInt(program.output_type),
                    .symbols = symbols,
                    .calls = program.expressions.call_functions,
                },
            },
            .verified = project.verified.functions,
            .cache = null,
        };

        var publication_state: StoreState = &.{ .selected = null, .forwarded = null, .recursive = null };

        var cache_snapshot: std.meta.Child(CacheState) = .{
            .cache_action = .Extract,
            .row = null,
            .digest = null,
            .bucket = null,
            .replacement = null,
            .status = null,
            .slot = null,
        };

        var cache_state: CacheState = &cache_snapshot;

        var host: Host = .{
            .entry = &state,
            .cache_snapshot = &cache_snapshot,
            .cache_install = undefined,
            .store_0 = undefined,
            .store_1 = undefined,
        };

        @field(host, publication_slot) = &publication_state;
        @field(host, cache_slot) = &cache_state;

        const published = try execute(project.allocator, &input, &host);

        program.functions = program.functions.prefix(@intCast(published.visible_count.?));
        project.verified.functions = @intCast(published.verified_count.?);

        if (try validate(&state) and project.cache_records.items.len != 0) try publishCache(&state, &host);
    } else {
        try seed(&state);
    }

    return state.result;
}

const Host = struct {
    entry: *Entry,
    cache_snapshot: *std.meta.Child(CacheState),
    cache_install: std.meta.Child(std.meta.Child(@FieldType(std.meta.Child(CacheState), "slot"))),
    store_0: *stateType("store_0"),
    store_1: *stateType("store_1"),
    pub fn commit(self: *Host, pending: Pending) std.mem.Allocator.Error!void {
        if (@field(pending, publication_slot)) |next| {
            const result = &self.entry.result;

            try @import("../../function_body.zig").publishEntry(self.entry.project.allocator, &result.value.ir, next);

            @field(self, publication_slot).* = next;

            if (next.recursive) |id| result.entry_function = @fromBackingInt(id);
        }

        if (@field(pending, cache_slot)) |next| try self.commitCache(next);
    }
    fn commitCache(self: *Host, effect: CacheState) std.mem.Allocator.Error!void {
        const state = self.entry;
        const cache = state.project.semantic_cache.?;

        switch (effect.cache_action) {
            .Extract => {
                const outcome = try extract(state, @intCast(effect.row.?));
                self.cache_snapshot.* = effect.*;
                self.cache_snapshot.status = outcome;

                if (outcome == .Ready) {
                    const pending = &state.pending.?;
                    const value = &pending.value.?;
                    const digest = effect.digest.?;
                    value.context_digest = digest[0..value.context_digest.len].*;
                    self.cache_install = pending.installView(@TypeOf(self.cache_install), value.result.value.path);
                    self.cache_snapshot.slot = &self.cache_install;
                }

                @field(self, cache_slot).* = self.cache_snapshot;
            },
            .Install => {
                const pending = &state.pending.?;

                if (effect.replacement == null) try pending.stage(effect.bucket.?);

                pending.commit(effect.replacement);
            },
            .Uncacheable => cache.uncacheable += 1,
            .Reject => rejectArtifact(state),
        }
    }
};

fn publishCache(state: *Entry, host: *Host) std.mem.Allocator.Error!void {
    const project = state.project;
    const records = project.cache_records.items;

    const record_column: zx.memory.ReadColumn = .{
        .bytes = std.mem.sliceAsBytes(records),
        .count = records.len,
        .stride = @sizeOf(usize),
        .offset = 0,
    };

    const request: Input = .{
        .publication = null,
        .verified = project.verified.functions,
        .cache = &.{
            .records = @ptrCast(&record_column),
            .count = records.len,
            .root = if (project.cache_root) |row| row else null,
            .root_digest = &project.cache_context.root,
            .dependency_digest = &project.cache_context.dependency,
        },
    };

    var buffer: [512]u8 = undefined;
    var arena = std.heap.ArenaAllocator.init(project.arena.child_allocator);
    var temporary = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());

    defer arena.deinit();

    _ = try execute(temporary.allocator(), &request, host);
}

fn execute(allocator: std.mem.Allocator, input: *const Input, host: *Host) std.mem.Allocator.Error!Rule.Output {
    return Rule.executeIn(allocator, input, host) catch |err| return switch (@as(anyerror, err)) {
        error.OutOfMemory, error.IntegerOverflow, error.Overflow => error.OutOfMemory,
        else => unreachable,
    };
}

fn seed(state: *Entry) std.mem.Allocator.Error!void {
    const project = state.project;
    const unit = &project.units[state.root];
    const published = try publication.publishSeedEntry(project.allocator, &state.result.value.ir, unit.function, project.functions.view());

    state.result.entry_function = published.recursive;
    project.verified.functions = @min(published.visible_count, project.verified.functions);

    if (!try validate(state)) return;

    for (project.cache_records.items) |index| {
        const cache = project.semantic_cache.?;
        const status = try cache_publication.storeSeed(cache, &state.scratch, &state.result, index, project.cache_root == index, &project.cache_context);

        switch (status) {
            .Stored => {},
            .MissingOrigin => cache.uncacheable += 1,
            .Invalid => {
                rejectArtifact(state);

                return;
            },
        }
    }
}

fn prepare(entry: *Entry) void {
    const project = entry.project;
    const unit = &project.units[entry.root];
    var program = project.entry_program.?;
    program.types = project.types.view();
    program.exports = unit.exports;
    program.constant_exports = unit.constants;
    program.native_modules = project.native_modules.view();

    entry.result = .{
        .arena = undefined,
        .value = .{ .ir = program },
        .nominal_types = project.nominal_origins.items.view(),
        .modules = project.modules.items,
        .store_initializers = project.store_initializers.items,
    };
}

fn validate(entry: *Entry) std.mem.Allocator.Error!bool {
    const project = entry.project;

    entry.result.arena = project.arena.*;

    if (try Validate.validateProjectPrefix(project.arena.child_allocator, entry.result.value.ir, project.verified)) |issue| {
        entry.result = .{ .arena = project.arena.*, .value = .{ .diagnostic = issue } };

        return false;
    }

    return true;
}

fn extract(entry: *Entry, index: usize) std.mem.Allocator.Error!CacheStatus {
    const cache = entry.project.semantic_cache.?;

    defer entry.scratch.reset(std.math.maxInt(usize));

    const artifact = Artifact.extractValidated(cache.allocator, entry.scratch.allocator(), &entry.result, entry.result.modules[index]) catch |err| return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.MissingNominalOrigin => .MissingOrigin,
        error.InvalidAnalysis, error.InvalidModule, error.InvalidIr => .Invalid,
    };

    entry.pending = .{
        .allocator = cache.allocator,
        .entries = &cache.entries,
        .value = .{ .result = artifact, .context_digest = undefined },
    };

    return .Ready;
}

fn rejectArtifact(entry: *Entry) void {
    entry.result = .{ .arena = entry.project.arena.*, .value = .{ .diagnostic = cache_publication.invalid } };
}
