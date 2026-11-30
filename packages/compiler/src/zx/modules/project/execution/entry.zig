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
const CacheRule = if (generated) @import("generated_project_publish_entry_cache") else void;
const Pending = if (generated) CacheRule.zx_pending else void;
const CacheState = if (generated) std.meta.Child(@FieldType(Pending, "store_0")) else void;
const CacheStatus = if (generated) std.meta.Child(@FieldType(std.meta.Child(CacheState), "status")) else void;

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

        const Publication = std.meta.Child(@FieldType(Input, "publication"));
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
        };

        const published = Rule.executeIn(project.allocator, &input) catch |err| return switch (@as(anyerror, err)) {
            error.OutOfMemory, error.IntegerOverflow, error.Overflow => error.OutOfMemory,
            else => unreachable,
        };

        if (published.update) |update| {
            try @import("../../function_body.zig").publishEntry(project.allocator, program, update);
            if (update.recursive) |id| state.result.entry_function = @fromBackingInt(id);
        }

        program.functions = program.functions.prefix(@intCast(published.visible_count));
        project.verified.functions = @intCast(published.verified_count);

        if (try validate(&state) and project.cache_records.items.len != 0) try publishCache(&state);
    } else {
        try seed(&state);
    }

    return state.result;
}

const Host = struct {
    entry: *Entry,
    cache_snapshot: *std.meta.Child(CacheState),
    cache_install: std.meta.Child(std.meta.Child(@FieldType(std.meta.Child(CacheState), "slot"))),
    store_0: *CacheState,
    pub fn commit(self: *Host, changes: Pending) std.mem.Allocator.Error!void {
        const effect = changes.store_0 orelse return;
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

                self.store_0.* = self.cache_snapshot;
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

fn publishCache(state: *Entry) std.mem.Allocator.Error!void {
    const project = state.project;
    const records = project.cache_records.items;

    const record_column: zx.memory.ReadColumn = .{
        .bytes = std.mem.sliceAsBytes(records),
        .count = records.len,
        .stride = @sizeOf(usize),
        .offset = 0,
    };

    const request: std.meta.Child(CacheRule.Input) = .{
        .records = @ptrCast(&record_column),
        .count = records.len,
        .root = if (project.cache_root) |row| row else null,
        .root_digest = &project.cache_context.root,
        .dependency_digest = &project.cache_context.dependency,
    };

    var snapshot = std.mem.zeroInit(std.meta.Child(CacheState), .{ .cache_action = .Extract });
    var store: CacheState = &snapshot;
    var host: Host = .{ .entry = state, .cache_snapshot = &snapshot, .cache_install = undefined, .store_0 = &store };
    var buffer: [512]u8 = undefined;
    var arena = std.heap.ArenaAllocator.init(project.arena.child_allocator);
    var temporary = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());

    defer arena.deinit();

    CacheRule.executeIn(temporary.allocator(), &request, &host) catch |err| return switch (@as(anyerror, err)) {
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
    _ = try validate(state);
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
