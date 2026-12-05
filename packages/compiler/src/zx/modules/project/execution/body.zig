const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const project_api = @import("../../project.zig");
const ModuleRecord = @import("../../module_record.zig");
const Project = project_api.Project;
const LoadFrame = project_api.LoadFrame;
const restore = @import("../../semantic_cache/restoring/run.zig");
const CacheEntry = @import("../../semantic_cache/entries.zig").Entry;
const SemanticCache = @import("../../semantic_cache.zig");
const errorSet = project_api.executionError;
const surface = @import("../../artifact/surface.zig");
const ConstantRows = @import("../../../analysis/constants/input.zig").Rows;
const entry = zx.facade.Operation(@import("generated_execution_frontend_facade"), "ProjectExecuteBody", "project_execute_body");

pub fn run(project: *Project, frame: *LoadFrame, input: anytype) zx.Error!void {
    const unit = &project.units[frame.index];
    const is_entry = std.mem.eql(u8, unit.path, project.options.entry);
    const first_type = project.types.count();
    const declared = input.header().functionName() != null;
    var restored: ?restore.Result = null;
    var program: ir.Program = undefined;
    var arena = std.heap.ArenaAllocator.init(project.scratch());

    defer arena.deinit();

    var buffer: [512]u8 = undefined;
    var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());
    const cache = project.semantic_cache;
    const Input = std.meta.Child(entry.Input);
    const Cache = std.meta.Child(std.meta.Child(@FieldType(Input, "cache")));
    const Entries = std.meta.Child(@FieldType(Cache, "entries"));
    const Column = std.meta.Child(@FieldType(Entries, "contexts"));
    const InstallInput = std.meta.Child(@typeInfo(@FieldType(Input, "installation")).optional.child);
    const Rows = std.meta.Child(@FieldType(InstallInput, "records"));
    const record_rows = capacity(Rows, project.modules);
    const cache_rows = capacity(Rows, project.cache_records);
    var context: SemanticCache.ContextView(std.meta.Child(@FieldType(Cache, "context"))) = undefined;

    if (cache) |store| {
        const index = &store.entries;
        const contexts = zx.memory.borrowReferenceColumnAs(Column, "context_digest", index.values.items);
        var sources = contexts;

        sources.offset = @offsetOf(CacheEntry, "result") + @offsetOf(@FieldType(CacheEntry, "result"), "value") +
            @offsetOf(@FieldType(@FieldType(CacheEntry, "result"), "value"), "source_digest");

        context.bind(if (is_entry) project.options.context else .{});

        const probe = entry.executeIn(scratch.allocator(), &.{
            .cache = &.{
                .root = is_entry,
                .context = &context.input,
                .dependency = if (project.cache_context.dependency_ready) &project.cache_context.dependency else null,
                .entries = &.{ .keys = index.keys.items, .buckets = &.{ .values = index.buckets }, .capacity = index.buckets.len, .contexts = &contexts, .sources = &sources },
                .path = unit.path,
                .source = &frame.parsed.digest,
            },
            .facts = null,
            .options = null,
            .exports = null,
            .installation = null,
            .merge = null,
        }) catch |err| return if (err == error.IntegerOverflow or err == error.Overflow) error.OutOfMemory else errorSet(err);

        if (probe.fingerprint) |fingerprint| {
            const target = if (fingerprint.root) &project.cache_context.root else &project.cache_context.dependency;

            target.* = fingerprint.bytes[0..target.len].*;

            if (!fingerprint.root) project.cache_context.dependency_ready = true;
        }

        if (probe.cache_row) |row| restored = try restore.run(store.entries.values.items[@intCast(row)], project, frame);

        if (restored) |value| {
            program = value.program;
            store.reused += 1;
        } else {
            store.analyzed += 1;
            program = try analyzeParsed(project, frame, unit.path, is_entry);
        }
    } else program = try analyzeParsed(project, frame, unit.path, is_entry);

    const restored_function = if (restored) |value| value.recursive else null;
    const Facts = std.meta.Child(@typeInfo(@FieldType(Input, "facts")).optional.child);
    const Merge = std.meta.Child(@typeInfo(@FieldType(Input, "merge")).optional.child);
    const MergeExports = std.meta.Child(@FieldType(std.meta.Child(@FieldType(Merge, "types")), "own"));
    const MergeConstants = std.meta.Child(@FieldType(std.meta.Child(@FieldType(Merge, "constants")), "own"));
    const calls = zx.columns.view(std.meta.Child(@FieldType(Facts, "call_rows")), program.expressions);
    const own_exports = ir.Export.borrowNames(program.exports);
    const fwd_exports = ir.Export.borrowNames(frame.export_aliases.items);
    const own_constants = ConstantRows.borrow(program.constant_exports);
    const fwd_constants = ConstantRows.borrow(frame.export_constants.items);
    const fwd_members = project_api.FunctionImport.borrowColumns(frame.export_functions.items);

    const outcome = entry.executeIn(project.allocator, &.{
        .cache = null,
        .facts = &.{ .type_only = program.type_only, .restored = restored != null, .restored_function = if (restored_function) |id| @backingInt(id) else null, .linked_count = project.functions.count(), .call_rows = &calls },
        .options = &.{ .entry = is_entry, .declared = declared, .cache = cache != null },
        .exports = null,
        .installation = &.{ .records = &record_rows, .cache = &cache_rows },
        .merge = &.{
            .types = &.{ .own = &ir.Export.viewNames(MergeExports, &own_exports), .forwarded = &ir.Export.viewNames(MergeExports, &fwd_exports) },
            .constants = &.{ .own = &own_constants.view(MergeConstants), .forwarded = &fwd_constants.view(MergeConstants) },
            .forwarded_members = &fwd_members.bind(std.meta.Child(@FieldType(Merge, "forwarded_members"))),
            .input_type = @backingInt(program.input_type),
            .output_type = @backingInt(program.output_type),
        },
    }) catch |err| return if (err == error.IntegerOverflow or err == error.Overflow) error.OutOfMemory else errorSet(err);

    if (outcome.append) try project.functions.append(project.allocator, @import("../../function_body.zig").value(program));

    if (outcome.reservation) |reserve| {
        if (reserve.cache) |count| try project.cache_records.ensureTotalCapacityPrecise(project.scratch(), @intCast(count));
        if (reserve.records) |count| try project.modules.ensureTotalCapacityPrecise(project.allocator, @intCast(count));
    }

    if (outcome.record) |pending| {
        const merged = outcome.merged.?;
        unit.exports = try surface.Owned.takeTypes(project.allocator, merged.types);
        unit.constants = try surface.Owned.takeConstants(project.allocator, merged.constants);
        unit.members = try project_api.FunctionImport.takePublished(project.allocator, merged.members);
        unit.function = if (pending.entry) |id| @fromBackingInt(id) else null;

        project.modules.appendAssumeCapacity(.{
            .path = unit.path,
            .source_digest = frame.parsed.digest,
            .type_range = .{ .start = first_type, .end = program.types.count() },
            .exports = program.exports,
            .constant_exports = program.constant_exports,
            .reexports = .{ .types = frame.export_aliases.items, .constants = frame.export_constants.items, .functions = frame.export_functions.items },
            .constant_imports = frame.constant_imports.items,
            .imports = frame.dependencies.items,
            .type_imports = frame.aliases.items,
            .function_imports = frame.imports.items,
            .body = switch (pending.publication) {
                .Entry => .entry,
                .Dependency => if (pending.function_id) |id| .{ .function = @fromBackingInt(id) } else .types,
                .Types => .types,
            },
            .own_function = if (pending.recursive) |id| @fromBackingInt(id) else null,
        });

        if (pending.retain_entry) {
            program.types = .{};
            program.functions = .{};
            project.entry_program = program;
        }
    }

    if (outcome.cache_record) |index| project.cache_records.appendAssumeCapacity(@intCast(index));
    if (outcome.duplicate) |issue| return project.reporter.fail(.name, .{ .start = 0, .end = 0 }, issue);
    if (outcome.cache_root) |root| project.cache_root = @intCast(root);
}

fn analyzeParsed(project: *Project, frame: *LoadFrame, path: []const u8, is_entry: bool) zx.Error!ir.Program {
    var analyzer: @import("../../../analysis/analyzer/host/root.zig").Context = .{
        .allocator = project.allocator,
        .scratch_allocator = project.scratch(),
        .reporter = project.reporter,
        .mode = .project,
        .base_types = project.types.view(),
        .base_index = &project.type_index,
        .base_origins = project.nominal_origins.items.view(),
        .native_modules = project.native_modules.view(),
        .types = &project.types,
        .aliases = frame.aliases.items,
        .origins = &project.nominal_origins,
        .origin = .{ .source = path },
        .function_imports = frame.imports.items,
        .constant_imports = frame.constant_imports.items,
        .functions = project.functions.view(),
        .store_bindings = if (is_entry) project.options.context.stores else &.{},
        .store_type_count = project.options.context.types.count(),
    };

    return switch (frame.parsed.result.*) {
        .native => |result| @import("../../../analysis/analyze.zig").analyzeBody(result.value.parsed, &analyzer, path),
        .indexed => |*result| @import("../../../analysis/analyze.zig").analyzeBody(result, &analyzer, path),
    };
}

fn capacity(comptime Rows: type, list: anytype) Rows {
    return .{
        .current = list.capacity,
        .used = list.items.len,
        .additional = 1,
        .limit = std.math.maxInt(usize),
        .base = @max(1, std.atomic.cache_line / @sizeOf(std.meta.Elem(@TypeOf(list.items)))),
    };
}
