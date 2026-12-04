const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const project_api = @import("../../project.zig");
const ModuleRecord = @import("../../module_record.zig");
const Project = project_api.Project;
const LoadFrame = project_api.LoadFrame;
const Unit = project_api.Unit;
const restore = @import("../../semantic_cache/restoring/run.zig");
const CacheEntry = @import("../../semantic_cache/entries.zig").Entry;
const SemanticCache = @import("../../semantic_cache.zig");
const errorSet = project_api.executionError;
const entry = zx.facade.Operation(@import("generated_execution_frontend_facade"), "ProjectExecuteBody", "project_execute_body");

const Body = struct {
    project: *Project,
    frame: *LoadFrame,
    unit: *Unit,
    entry: bool,
    first_type: usize,
    declared: bool,
    restored: ?restore.Result = null,
    program: ir.Program = undefined,
    installation: @import("body.zig").Installation = undefined,
    exports: @import("body.zig").ExportView = undefined,
};

pub fn run(project: *Project, frame: *LoadFrame, input: anytype) zx.Error!void {
    const unit = &project.units[frame.index];

    var body: Body = .{
        .project = project,
        .frame = frame,
        .unit = unit,
        .entry = std.mem.eql(u8, unit.path, project.options.entry),
        .first_type = project.types.count(),
        .declared = input.header().functionName() != null,
    };

    var arena = std.heap.ArenaAllocator.init(project.scratch());

    defer arena.deinit();

    var buffer: [512]u8 = undefined;
    var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());

    body.installation.bind(project);

    const cache = project.semantic_cache;
    const Input = std.meta.Child(entry.Input);
    const Cache = std.meta.Child(std.meta.Child(@FieldType(Input, "cache")));
    const Entries = std.meta.Child(@FieldType(Cache, "entries"));
    const Column = std.meta.Child(@FieldType(Entries, "contexts"));
    var context: SemanticCache.ContextView(std.meta.Child(@FieldType(Cache, "context"))) = undefined;
    var contexts: Column = undefined;
    var sources: Column = undefined;
    var entries: Entries = undefined;
    var buckets: std.meta.Child(@FieldType(Entries, "buckets")) = undefined;

    if (cache) |store| {
        const index = &store.entries;

        contexts = zx.memory.borrowReferenceColumnAs(Column, "context_digest", index.values.items);
        sources = contexts;

        sources.offset = @offsetOf(CacheEntry, "result") + @offsetOf(@FieldType(CacheEntry, "result"), "value") +
            @offsetOf(@FieldType(@FieldType(CacheEntry, "result"), "value"), "source_digest");

        buckets = .{ .values = index.buckets };

        entries = .{
            .keys = index.keys.items,
            .buckets = &buckets,
            .capacity = index.buckets.len,
            .contexts = &contexts,
            .sources = &sources,
        };

        context.bind(if (body.entry) project.options.context else .{});

        const probe_request: Input = .{
            .cache = &.{
                .root = body.entry,
                .context = &context.input,
                .dependency = if (project.cache_context.dependency_ready) &project.cache_context.dependency else null,
                .entries = &entries,
                .path = unit.path,
                .source = &frame.parsed.digest,
            },
            .facts = null,
            .options = null,
            .exports = null,
            .installation = null,
        };

        const probe = entry.executeIn(scratch.allocator(), &probe_request) catch |err| return switch (@as(anyerror, err)) {
            error.IntegerOverflow, error.Overflow => error.OutOfMemory,
            else => errorSet(err),
        };

        if (probe.fingerprint) |fingerprint| {
            const digests = &project.cache_context;
            const target = if (fingerprint.root) &digests.root else &digests.dependency;

            target.* = fingerprint.bytes[0..target.len].*;

            if (!fingerprint.root) digests.dependency_ready = true;
        }

        if (probe.cache_row) |row| {
            const candidate = store.entries.values.items[@intCast(row)];

            body.restored = try restore.run(candidate, project, frame);
        }

        if (body.restored) |value| {
            body.program = value.program;
            store.reused += 1;
        } else {
            store.analyzed += 1;

            try analyzeParsed(&body);
        }
    } else {
        try analyzeParsed(&body);
    }

    body.exports.bind(&body.program, body.frame);

    const restored_function = if (body.restored) |value| value.recursive else null;
    const Facts = std.meta.Child(@typeInfo(@FieldType(Input, "facts")).optional.child);
    const Options = std.meta.Child(@typeInfo(@FieldType(Input, "options")).optional.child);
    const calls = zx.columns.view(std.meta.Child(@FieldType(Facts, "call_rows")), body.program.expressions);

    const facts: Facts = .{
        .type_only = body.program.type_only,
        .restored = body.restored != null,
        .restored_function = if (restored_function) |id| @backingInt(id) else null,
        .linked_count = project.functions.count(),
        .call_rows = &calls,
    };

    const options: Options = .{
        .entry = body.entry,
        .declared = body.declared,
        .cache = cache != null,
    };

    const finalize_request: Input = .{
        .cache = null,
        .facts = &facts,
        .options = &options,
        .exports = &body.exports.input,
        .installation = &body.installation.input,
    };

    const outcome = entry.executeIn(scratch.allocator(), &finalize_request) catch |err| return switch (@as(anyerror, err)) {
        error.IntegerOverflow, error.Overflow => error.OutOfMemory,
        else => errorSet(err),
    };

    if (outcome.append) try project.functions.append(project.allocator, @import("../../function_body.zig").value(body.program));

    if (outcome.reservation) |reserve| {
        if (reserve.cache) |count| try project.cache_records.ensureTotalCapacityPrecise(project.scratch(), @intCast(count));
        if (reserve.records) |count| try project.modules.ensureTotalCapacityPrecise(project.allocator, @intCast(count));
    }

    if (outcome.record) |pending| {
        try publishRecord(&body, pending);
        if (pending.retain_entry) retainEntry(&body);
    }

    if (outcome.cache_record) |index| project.cache_records.appendAssumeCapacity(@intCast(index));
    if (outcome.duplicate) |issue| return project.reporter.fail(.name, .{ .start = 0, .end = 0 }, try project.allocator.dupe(u8, issue));
    if (outcome.cache_root) |root| project.cache_root = @intCast(root);

    return;
}

fn analyzeParsed(body: *Body) zx.Error!void {
    try switch (body.frame.parsed.result.*) {
        .native => |result| analyze(body, result.value.parsed),
        .indexed => |*result| analyze(body, result),
    };
}

fn analyze(body: *Body, input: anytype) zx.Error!void {
    const project = body.project;
    const frame = body.frame;
    const path = body.unit.path;
    const context = @import("../../../analysis/analyzer/host/root.zig").Context;
    const scratch = project.scratch();

    var analyzer: context = .{
        .allocator = project.allocator,
        .scratch_allocator = scratch,
        .reporter = project.reporter,
        .mode = .project,
        .base_types = project.types.view(),
        .base_index = try @import("../../../analysis/types/index_refresh.zig").refresh(&project.type_index, scratch, scratch, project.types.view()),
        .base_origins = project.nominal_origins.items.view(),
        .native_modules = project.native_modules.view(),
        .types = &project.types,
        .aliases = frame.aliases.items,
        .origins = &project.nominal_origins,
        .origin = .{ .source = path },
        .function_imports = frame.imports.items,
        .constant_imports = frame.constant_imports.items,
        .functions = project.functions.view(),
        .store_bindings = if (body.entry) project.options.context.stores else &.{},
        .store_type_count = project.options.context.types.count(),
    };

    body.program = try @import("../../../analysis/analyze.zig").analyzeBody(input, &analyzer, path);
}

fn installExports(body: *Body, function: ?ir.FunctionId) std.mem.Allocator.Error!void {
    const project = body.project;
    const frame = body.frame;
    const program = &body.program;
    const unit = body.unit;
    const surface = @import("../../artifact/surface.zig");
    const ConstantRows = @import("../../../analysis/constants/input.zig").Rows;
    const merge = zx.facade.Operation(@import("generated_frontend_modules_facade"), "ProjectExportMerge", "project_export_merge");
    const MergeInput = std.meta.Child(merge.Input);
    const TypesPair = std.meta.Child(@FieldType(MergeInput, "types"));
    const ConstantsPair = std.meta.Child(@FieldType(MergeInput, "constants"));
    const MembersPair = std.meta.Child(@typeInfo(@FieldType(MergeInput, "members")).optional.child);
    const Exports = std.meta.Child(@FieldType(TypesPair, "own"));
    const Constants = std.meta.Child(@FieldType(ConstantsPair, "own"));
    const MemberSource = std.meta.Child(@FieldType(MembersPair, "forwarded"));
    const OwnMember = std.meta.Child(@typeInfo(@FieldType(MembersPair, "own")).optional.child);
    const own_exports = ir.Export.borrowNames(program.exports);
    const fwd_exports = ir.Export.borrowNames(frame.export_aliases.items);
    const own_constants = ConstantRows.borrow(program.constant_exports);
    const fwd_constants = ConstantRows.borrow(frame.export_constants.items);
    const fwd_members = project_api.FunctionImport.borrowColumns(frame.export_functions.items);
    var own: OwnMember = undefined;

    if (function) |id| own = project_api.FunctionImport.borrow(&.{ .name = "", .id = id, .input_type = program.input_type, .output_type = program.output_type }, OwnMember);

    const merged = merge.executeIn(project.allocator, &.{
        .types = &.{ .own = &ir.Export.viewNames(Exports, &own_exports), .forwarded = &ir.Export.viewNames(Exports, &fwd_exports) },
        .constants = &.{ .own = &own_constants.view(Constants), .forwarded = &fwd_constants.view(Constants) },
        .members = &.{ .own = if (function != null) &own else null, .forwarded = &fwd_members.bind(MemberSource) },
    }) catch |err| return switch (@as(anyerror, err)) {
        error.OutOfMemory, error.IntegerOverflow, error.Overflow => error.OutOfMemory,
        else => unreachable,
    };

    unit.exports = try surface.Owned.takeTypes(project.allocator, merged.types);
    unit.constants = try surface.Owned.takeConstants(project.allocator, merged.constants);
    unit.members = try project_api.FunctionImport.takePublished(project.allocator, merged.members);
}

fn publishRecord(body: *Body, pending: anytype) zx.Error!void {
    try installExports(body, if (pending.function_id) |id| @fromBackingInt(id) else null);

    const unit = body.unit;
    unit.function = if (pending.entry) |id| @fromBackingInt(id) else null;

    const kind: @FieldType(ModuleRecord, "body") = switch (pending.publication) {
        .Entry => .entry,
        .Dependency => if (pending.function_id) |id| .{ .function = @fromBackingInt(id) } else .types,
        .Types => .types,
    };

    const recursive: ?ir.FunctionId = if (pending.recursive) |id| @fromBackingInt(id) else null;

    body.project.modules.appendAssumeCapacity(record(body, kind, recursive));
}

inline fn record(body: *const Body, kind: @FieldType(ModuleRecord, "body"), recursive: ?ir.FunctionId) ModuleRecord {
    const frame = body.frame;
    const program = &body.program;

    return .{
        .path = body.unit.path,
        .source_digest = frame.parsed.digest,
        .type_range = .{ .start = body.first_type, .end = program.types.count() },
        .exports = program.exports,
        .constant_exports = program.constant_exports,
        .reexports = .{ .types = frame.export_aliases.items, .constants = frame.export_constants.items, .functions = frame.export_functions.items },
        .constant_imports = frame.constant_imports.items,
        .imports = frame.dependencies.items,
        .type_imports = frame.aliases.items,
        .function_imports = frame.imports.items,
        .body = kind,
        .own_function = recursive,
    };
}

fn retainEntry(body: *Body) void {
    const program = &body.program;
    program.types = .{};
    program.functions = .{};
    body.project.entry_program = program.*;
}

pub const Installation = struct {
    const Input = std.meta.Child(@typeInfo(@FieldType(std.meta.Child(entry.Input), "installation")).optional.child);
    const Rows = std.meta.Child(@FieldType(Input, "records"));
    const Self = @This();
    record_rows: Rows,
    cache_rows: Rows,
    input: Input,
    pub fn bind(self: *Self, project: *Project) void {
        self.record_rows = capacity(project.modules);
        self.cache_rows = capacity(project.cache_records);

        self.input = .{
            .records = &self.record_rows,
            .cache = &self.cache_rows,
        };
    }
    fn capacity(list: anytype) Rows {
        const Row = std.meta.Elem(@TypeOf(list.items));

        return .{
            .current = list.capacity,
            .used = list.items.len,
            .additional = 1,
            .limit = std.math.maxInt(usize),
            .base = @max(1, std.atomic.cache_line / @sizeOf(Row)),
        };
    }
};

const ExportView = struct {
    const Input = std.meta.Child(@typeInfo(@FieldType(std.meta.Child(entry.Input), "exports")).optional.child);
    const Names = std.meta.Child(@FieldType(Input, "names"));
    const memory = zx.memory;
    columns: [5]memory.TextColumn,
    ids: memory.ReadColumn,
    names: Names,
    input: Input,
    fn bind(self: *ExportView, program: *const ir.Program, frame: *const LoadFrame) void {
        self.columns = .{
            memory.borrowTextColumn("name", program.exports),
            memory.borrowTextColumn("name", frame.export_aliases.items),
            memory.borrowTextColumn("name", program.constant_exports),
            memory.borrowTextColumn("name", frame.export_constants.items),
            memory.borrowTextColumn("name", frame.export_functions.items),
        };

        self.ids = memory.borrowOptionalU32Column("id", frame.export_functions.items);
        self.names = .{ .types = @ptrCast(&self.columns[0]), .type_aliases = @ptrCast(&self.columns[1]), .constants = @ptrCast(&self.columns[2]), .constant_aliases = @ptrCast(&self.columns[3]) };
        self.input = .{ .names = &self.names, .functions = @ptrCast(&self.columns[4]), .ids = @ptrCast(&self.ids), .entry = null };
    }
};
