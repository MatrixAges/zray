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

fn ptrOrVal(comptime T: type, value: anytype) T {
    return if (comptime @typeInfo(T) == .pointer and @typeInfo(T).pointer.size == .one) value else value.*;
}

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
    const Input = entry.ValueInput;
    const Cache = zx.facade.DerefOne(@typeInfo(@FieldType(Input, "cache")).optional.child);
    const Entries = zx.facade.DerefOne(@FieldType(Cache, "entries"));
    const Buckets = zx.facade.DerefOne(@FieldType(Entries, "buckets"));
    const Column = zx.facade.DerefOne(@FieldType(Entries, "contexts"));
    const InstallInput = zx.facade.DerefOne(@typeInfo(@FieldType(Input, "installation")).optional.child);
    const Rows = zx.facade.DerefOne(@FieldType(InstallInput, "records"));
    const record_rows = capacity(Rows, project.modules);
    const cache_rows = capacity(Rows, project.cache_records);
    var context: SemanticCache.ContextView(zx.facade.DerefOne(@FieldType(Cache, "context"))) = undefined;

    if (cache) |store| {
        const index = &store.entries;
        const contexts = zx.memory.borrowReferenceColumnAs(Column, "context_digest", index.values.items);
        var sources = contexts;

        sources.offset = @offsetOf(CacheEntry, "result") + @offsetOf(@FieldType(CacheEntry, "result"), "value") +
            @offsetOf(@FieldType(@FieldType(CacheEntry, "result"), "value"), "source_digest");

        context.bind(if (is_entry) project.options.context else .{});

        const buckets_view: Buckets = .{ .values = index.buckets };

        const entries_view: Entries = .{
            .keys = index.keys.items,
            .buckets = ptrOrVal(@FieldType(Entries, "buckets"), &buckets_view),
            .capacity = index.buckets.len,
            .contexts = ptrOrVal(@FieldType(Entries, "contexts"), &contexts),
            .sources = ptrOrVal(@FieldType(Entries, "sources"), &sources),
        };

        const cache_view: Cache = .{
            .root = is_entry,
            .context = ptrOrVal(@FieldType(Cache, "context"), &context.input),
            .dependency = if (project.cache_context.dependency_ready) &project.cache_context.dependency else null,
            .entries = ptrOrVal(@FieldType(Cache, "entries"), &entries_view),
            .path = unit.path,
            .source = &frame.parsed.digest,
        };

        const probe = entry.executeCanonical(scratch.allocator(), .{
            .cache = ptrOrVal(@typeInfo(@FieldType(Input, "cache")).optional.child, &cache_view),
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
    const Facts = zx.facade.DerefOne(@typeInfo(@FieldType(Input, "facts")).optional.child);
    const OptionsInput = zx.facade.DerefOne(@typeInfo(@FieldType(Input, "options")).optional.child);
    const Merge = zx.facade.DerefOne(@typeInfo(@FieldType(Input, "merge")).optional.child);
    const MergeTypes = zx.facade.DerefOne(@FieldType(Merge, "types"));
    const MergeConsts = zx.facade.DerefOne(@FieldType(Merge, "constants"));
    const MergeExports = zx.facade.DerefOne(@FieldType(MergeTypes, "own"));
    const MergeConstants = zx.facade.DerefOne(@FieldType(MergeConsts, "own"));
    const calls = zx.columns.view(zx.facade.DerefOne(@FieldType(Facts, "call_rows")), program.expressions);
    const own_exports = ir.Export.borrowNames(program.exports);
    const fwd_exports = ir.Export.borrowNames(frame.export_aliases.items);
    const own_constants = ConstantRows.borrow(program.constant_exports);
    const fwd_constants = ConstantRows.borrow(frame.export_constants.items);
    const fwd_members = project_api.FunctionImport.borrowColumns(frame.export_functions.items);

    const facts_view: Facts = .{
        .type_only = program.type_only,
        .restored = restored != null,
        .restored_function = if (restored_function) |id| @backingInt(id) else null,
        .linked_count = project.functions.count(),
        .call_rows = ptrOrVal(@FieldType(Facts, "call_rows"), &calls),
    };

    const options_view: OptionsInput = .{ .entry = is_entry, .declared = declared, .cache = cache != null };

    const install_view: InstallInput = .{
        .records = ptrOrVal(@FieldType(InstallInput, "records"), &record_rows),
        .cache = ptrOrVal(@FieldType(InstallInput, "cache"), &cache_rows),
    };

    const own_exp_view = ir.Export.viewNames(MergeExports, &own_exports);
    const fwd_exp_view = ir.Export.viewNames(MergeExports, &fwd_exports);

    const types_view: MergeTypes = .{
        .own = ptrOrVal(@FieldType(MergeTypes, "own"), &own_exp_view),
        .forwarded = ptrOrVal(@FieldType(MergeTypes, "forwarded"), &fwd_exp_view),
    };

    const own_const_view = own_constants.view(MergeConstants);
    const fwd_const_view = fwd_constants.view(MergeConstants);

    const consts_view: MergeConsts = .{
        .own = ptrOrVal(@FieldType(MergeConsts, "own"), &own_const_view),
        .forwarded = ptrOrVal(@FieldType(MergeConsts, "forwarded"), &fwd_const_view),
    };

    const fwd_members_view = fwd_members.bind(zx.facade.DerefOne(@FieldType(Merge, "forwarded_members")));

    const merge_view: Merge = .{
        .types = ptrOrVal(@FieldType(Merge, "types"), &types_view),
        .constants = ptrOrVal(@FieldType(Merge, "constants"), &consts_view),
        .forwarded_members = ptrOrVal(@FieldType(Merge, "forwarded_members"), &fwd_members_view),
        .input_type = @backingInt(program.input_type),
        .output_type = @backingInt(program.output_type),
    };

    const outcome = entry.executeCanonical(project.allocator, .{
        .cache = null,
        .facts = ptrOrVal(@typeInfo(@FieldType(Input, "facts")).optional.child, &facts_view),
        .options = ptrOrVal(@typeInfo(@FieldType(Input, "options")).optional.child, &options_view),
        .exports = null,
        .installation = ptrOrVal(@typeInfo(@FieldType(Input, "installation")).optional.child, &install_view),
        .merge = ptrOrVal(@typeInfo(@FieldType(Input, "merge")).optional.child, &merge_view),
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
