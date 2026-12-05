const std = @import("std");
const zx = @import("zx");
const Project = @import("../../project.zig").Project;
const Analysis = @import("../../../analysis/analyze.zig");
const Validate = @import("../../../ir/validate.zig");
const cache_publication = @import("../../semantic_cache.zig").Publication;
const cache_entries = @import("../../semantic_cache/entries.zig");
const Artifact = @import("../../artifact.zig");
const Rule = zx.facade.Operation(@import("generated_execution_frontend_facade"), "ProjectExecuteEntry", "project_execute_entry");
const Input = std.meta.Child(Rule.Input);
const CacheRule = zx.facade.Operation(@import("generated_execution_frontend_facade"), "ProjectPublishEntryCache", "project_publish_entry_cache");
const ExtractStatus = enum { Ready, MissingOrigin, Invalid };

const Entry = struct {
    project: *Project,
    root: usize,
    result: Analysis.Result = undefined,
    pending: ?cache_entries.Pending = null,
};

pub fn run(project: *Project, root: usize) std.mem.Allocator.Error!Analysis.Result {
    var state: Entry = .{ .project = project, .root = root };

    errdefer if (state.pending) |*slot| {
        slot.cancel();
        if (slot.value) |*value| value.result.deinit();
    };

    prepare(&state);

    {
        const unit = &project.units[root];
        const program = &state.result.value.ir;
        program.functions = project.functions.view();

        const Publication = std.meta.Child(@FieldType(Input, "publication"));
        const Original = std.meta.Child(@FieldType(Publication, "original"));
        const functions = zx.columns.view(std.meta.Child(@FieldType(Publication, "functions")), &program.functions);
        const symbols = zx.columns.pointer(@FieldType(Original, "symbols"), @as(*const zx.ir.SymbolTable, &program.symbols));
        const calls = zx.columns.view(std.meta.Child(@FieldType(Original, "call_rows")), program.expressions);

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
                    .call_rows = &calls,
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
    }

    return state.result;
}

fn publishCache(state: *Entry) std.mem.Allocator.Error!void {
    const project = state.project;
    const cache = project.semantic_cache.?;
    var buffer: [512]u8 = undefined;
    var arena = std.heap.ArenaAllocator.init(project.scratch());

    defer arena.deinit();

    var origin_arena = std.heap.ArenaAllocator.init(project.scratch());

    defer origin_arena.deinit();

    const origin_index = try Artifact.buildOriginIndex(origin_arena.allocator(), &state.result);

    for (project.cache_records.items) |row| {
        if (!arena.reset(.retain_capacity)) return error.OutOfMemory;

        var temporary = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());
        const digest = if (project.cache_root == row) project.cache_context.root else project.cache_context.dependency;

        switch (try extract(state, row, digest, origin_index)) {
            .Invalid => {
                state.result = .{ .arena = project.arena.*, .value = .{ .diagnostic = cache_publication.invalid } };

                return;
            },
            .MissingOrigin => {
                cache.uncacheable += 1;

                continue;
            },
            .Ready => {},
        }

        const pending = &state.pending.?;
        const value = &pending.value.?;
        const slot_input = pending.installView(std.meta.Child(CacheRule.Input), value.result.value.path);

        const plan = CacheRule.executeIn(temporary.allocator(), &slot_input) catch |err| return switch (@as(anyerror, err)) {
            error.OutOfMemory, error.IntegerOverflow, error.Overflow => error.OutOfMemory,
            else => unreachable,
        };

        if (plan.replacement == null) try pending.stage(plan.bucket);

        pending.commit(plan.replacement);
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

    if (try Validate.validateProjectPrefix(project.scratch(), entry.result.value.ir, project.verified)) |issue| {
        entry.result = .{ .arena = project.arena.*, .value = .{ .diagnostic = issue } };

        return false;
    }

    return true;
}

fn extract(entry: *Entry, index: usize, context_digest: [32]u8, origin_index: Artifact.OriginIndex) std.mem.Allocator.Error!ExtractStatus {
    const cache = entry.project.semantic_cache.?;
    const compiled_context = entry.project.cacheContextDigest(context_digest);

    const artifact = Artifact.extractWithOriginIndex(cache.allocator, &entry.result, entry.result.modules[index], compiled_context, origin_index) catch |err| return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.MissingNominalOrigin => .MissingOrigin,
        error.InvalidAnalysis, error.InvalidModule, error.InvalidIr => .Invalid,
    };

    entry.pending = .{
        .allocator = cache.allocator,
        .entries = &cache.entries,
        .value = .{ .result = artifact, .context_digest = context_digest },
    };

    return .Ready;
}
