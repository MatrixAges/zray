const std = @import("std");
const zx = @import("zx");
const Project = @import("../../project.zig").Project;
const Analysis = @import("../../../analysis/analyze.zig");
const Validate = @import("../../../ir/validate.zig");
const cache_publication = @import("../../semantic_cache.zig").Publication;
const cache_entries = @import("../../semantic_cache/entries.zig");
const Artifact = @import("../../artifact.zig");
const Rule = zx.facade.Operation(@import("generated_execution_frontend_facade"), "ProjectExecuteEntry", "project_execute_entry");
const Input = Rule.ValueInput;
const CacheRule = zx.facade.Operation(@import("generated_execution_frontend_facade"), "ProjectPublishEntryCache", "project_publish_entry_cache");

fn ptrOrVal(comptime T: type, value: anytype) T {
    return if (comptime @typeInfo(T) == .pointer and @typeInfo(T).pointer.size == .one) value else value.*;
}

pub fn run(project: *Project, root: usize) std.mem.Allocator.Error!Analysis.Result {
    const unit = &project.units[root];
    var program = project.entry_program.?;
    program.types = project.types.view();
    program.exports = unit.exports;
    program.constant_exports = unit.constants;
    program.native_modules = project.native_modules.view();
    program.functions = project.functions.view();

    var result: Analysis.Result = .{
        .arena = project.arena.*,
        .value = .{ .ir = program },
        .nominal_types = project.nominal_origins.items.view(),
        .modules = project.modules.items,
        .store_initializers = project.store_initializers.items,
    };

    const prog = &result.value.ir;
    const Publication = zx.facade.DerefOne(@FieldType(Input, "publication"));
    const Original = zx.facade.DerefOne(@FieldType(Publication, "original"));
    var scratch = std.heap.ArenaAllocator.init(project.scratch());

    defer scratch.deinit();

    const functions = try zx.columns.viewAlloc(zx.facade.DerefOne(@FieldType(Publication, "functions")), scratch.allocator(), &prog.functions, true);
    const calls = zx.columns.view(zx.facade.DerefOne(@FieldType(Original, "call_rows")), prog.expressions);

    const original_view: Original = .{
        .file = prog.file_name,
        .type_only = prog.type_only,
        .own = if (unit.function) |id| @backingInt(id) else null,
        .input_type = @backingInt(prog.input_type),
        .output_type = @backingInt(prog.output_type),
        .symbols = zx.columns.pointer(@FieldType(Original, "symbols"), @as(*const zx.ir.SymbolTable, &prog.symbols)),
        .call_rows = ptrOrVal(@FieldType(Original, "call_rows"), &calls),
    };

    const pub_view: Publication = .{
        .functions = ptrOrVal(@FieldType(Publication, "functions"), &functions),
        .linked_count = prog.functions.count(),
        .original = ptrOrVal(@FieldType(Publication, "original"), &original_view),
    };

    const published = Rule.executeCanonical(project.allocator, .{
        .publication = ptrOrVal(@FieldType(Input, "publication"), &pub_view),
        .verified = project.verified.functions,
    }) catch |err| return switch (@as(anyerror, err)) {
        error.OutOfMemory, error.IntegerOverflow, error.Overflow => error.OutOfMemory,
        else => unreachable,
    };

    if (published.update) |update| {
        try @import("../../function_body.zig").publishEntry(project.allocator, prog, update);
        if (update.recursive) |id| result.entry_function = @fromBackingInt(id);
    }

    prog.functions = prog.functions.prefix(@intCast(published.visible_count));
    project.verified.functions = @intCast(published.verified_count);

    if (try Validate.validateProjectPrefix(project.scratch(), prog.*, project.verified)) |issue|
        return .{ .arena = project.arena.*, .value = .{ .diagnostic = issue } };

    if (project.cache_records.items.len != 0) try publishCache(project, &result);

    result.arena = project.arena.*;

    return result;
}

fn publishCache(project: *Project, result: *Analysis.Result) std.mem.Allocator.Error!void {
    const cache = project.semantic_cache.?;
    var buffer: [512]u8 = undefined;
    var arena = std.heap.ArenaAllocator.init(project.scratch());

    defer arena.deinit();

    var origin_arena = std.heap.ArenaAllocator.init(project.scratch());

    defer origin_arena.deinit();

    const origin_index = try Artifact.buildOriginIndex(origin_arena.allocator(), result);

    for (project.cache_records.items) |row| {
        if (!arena.reset(.retain_capacity)) return error.OutOfMemory;

        var temporary = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());
        const digest = if (project.cache_root == row) project.cache_context.root else project.cache_context.dependency;

        const artifact = Artifact.extractWithOriginIndex(cache.allocator, result, result.modules[row], project.cacheContextDigest(digest), origin_index) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.MissingNominalOrigin => {
                cache.uncacheable += 1;

                continue;
            },
            error.InvalidAnalysis, error.InvalidModule, error.InvalidIr => {
                result.* = .{ .arena = project.arena.*, .value = .{ .diagnostic = cache_publication.invalid } };

                return;
            },
        };

        var pending: cache_entries.Pending = .{ .allocator = cache.allocator, .entries = &cache.entries, .value = .{ .result = artifact, .context_digest = digest } };

        errdefer {
            pending.cancel();
            if (pending.value) |*value| value.result.deinit();
        }

        const slot_input = pending.installView(CacheRule.ValueInput, artifact.value.path);

        const plan = CacheRule.executeCanonical(temporary.allocator(), slot_input) catch |err| return switch (@as(anyerror, err)) {
            error.OutOfMemory, error.IntegerOverflow, error.Overflow => error.OutOfMemory,
            else => unreachable,
        };

        if (plan.replacement == null) try pending.stage(plan.bucket);

        pending.commit(plan.replacement);
    }
}
