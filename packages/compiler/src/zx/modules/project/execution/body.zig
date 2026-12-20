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
    var analysis_res: @import("../../../analysis/analyze.zig").BodyAnalysis = undefined;
    var program: ir.Program = undefined;
    var arena = std.heap.ArenaAllocator.init(project.scratch());

    defer arena.deinit();

    var gen_constants: []const ir.Constant = &.{};

    const is_generator = switch (frame.parsed.result.*) {
        .native => |r| r.value.parsed.output.generator,
        .indexed => |*r| r.output.generator,
    };

    var buffer: [512]u8 = undefined;
    var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());
    const cache = project.semantic_cache;
    const Input = entry.ValueInput;
    const Cache = @typeInfo(@FieldType(Input, "cache")).optional.child;
    const Entries = @FieldType(Cache, "entries");
    const Buckets = @FieldType(Entries, "buckets");
    const Column = @FieldType(Entries, "contexts");
    const InstallInput = @typeInfo(@FieldType(Input, "installation")).optional.child;
    const Rows = @FieldType(InstallInput, "records");
    const record_rows = capacity(Rows, project.modules);
    const cache_rows = capacity(Rows, project.cache_records);
    var context: SemanticCache.ContextView(@FieldType(Cache, "context")) = undefined;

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
            .buckets = buckets_view,
            .capacity = index.buckets.len,
            .contexts = contexts,
            .sources = sources,
        };

        const cache_view: Cache = .{
            .root = is_entry,
            .context = context.input,
            .dependency = if (project.cache_context.dependency_ready) &project.cache_context.dependency else null,
            .entries = entries_view,
            .path = unit.path,
            .source = &frame.parsed.digest,
        };

        const probe = entry.executeCanonical(scratch.allocator(), .{
            .cache = cache_view,
            .facts = null,
            .options = null,
            .exports = null,
            .installation = null,
            .merge = null,
        }) catch |err| return errorSet(err);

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
            analysis_res = try analyzeParsed(project, frame, unit.path, is_entry);
            program = analysis_res.program;
            gen_constants = analysis_res.generator_constants;
        }
    } else {
        analysis_res = try analyzeParsed(project, frame, unit.path, is_entry);
        program = analysis_res.program;
        gen_constants = analysis_res.generator_constants;
    }

    const cursor = if (program.type_only) null else Cursor.key(project.types.view(), program.output_type);

    if (is_entry and cursor != null) return project.reporter.fail(.contract, .{ .start = 0, .end = 0 }, Cursor.entry_error);

    const first_function = project.functions.count();
    const has_privates = restored == null and program.functions.count() > 0;

    if (has_privates) {
        for (0..program.functions.count()) |idx| try project.functions.append(project.allocator, program.functions.at(idx));

        program.functions = .{};
    }

    const restored_function = if (restored) |value| value.recursive else null;
    const Facts = @typeInfo(@FieldType(Input, "facts")).optional.child;
    const OptionsInput = @typeInfo(@FieldType(Input, "options")).optional.child;
    const Merge = @typeInfo(@FieldType(Input, "merge")).optional.child;
    const MergeTypes = @FieldType(Merge, "types");
    const MergeConsts = @FieldType(Merge, "constants");
    const MergeExports = @FieldType(MergeTypes, "own");
    const MergeConstants = @FieldType(MergeConsts, "own");
    const calls = zx.columns.view(@FieldType(Facts, "call_rows"), program.expressions);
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
        .call_rows = calls,
    };

    const options_view: OptionsInput = .{ .entry = is_entry, .declared = declared, .cache = cache != null };

    const install_view: InstallInput = .{
        .records = record_rows,
        .cache = cache_rows,
    };

    const own_exp_view = ir.Export.viewNames(MergeExports, &own_exports);
    const fwd_exp_view = ir.Export.viewNames(MergeExports, &fwd_exports);

    const types_view: MergeTypes = .{
        .own = own_exp_view,
        .forwarded = fwd_exp_view,
    };

    const own_const_view = own_constants.view(MergeConstants);
    const fwd_const_view = fwd_constants.view(MergeConstants);

    const consts_view: MergeConsts = .{
        .own = own_const_view,
        .forwarded = fwd_const_view,
    };

    const fwd_members_view = fwd_members.bind(@FieldType(Merge, "forwarded_members"));

    const merge_view: Merge = .{
        .types = types_view,
        .constants = consts_view,
        .forwarded_members = fwd_members_view,
        .input_type = @backingInt(program.input_type),
        .output_type = @backingInt(program.output_type),
    };

    const outcome = entry.executeCanonical(project.allocator, .{
        .cache = null,
        .facts = facts_view,
        .options = options_view,
        .exports = null,
        .installation = install_view,
        .merge = merge_view,
    }) catch |err| return errorSet(err);

    if (outcome.append) try project.functions.append(project.allocator, @import("../../function_body.zig").value(program));

    if (outcome.reservation) |reserve| {
        if (reserve.cache) |count| try project.cache_records.ensureTotalCapacityPrecise(project.scratch(), @intCast(count));
        if (reserve.records) |count| try project.modules.ensureTotalCapacityPrecise(project.allocator, @intCast(count));
    }

    var has_cap_or_hook = false;

    if (outcome.record) |pending| {
        const merged = outcome.merged.?;
        unit.exports = try surface.Owned.takeTypes(project.allocator, merged.types);
        unit.constants = try surface.Owned.takeConstants(project.allocator, merged.constants);
        unit.members = try project_api.FunctionImport.takePublished(project.allocator, merged.members);

        if (cursor) |key| unit.members = try cursorMembers(project.allocator, &project.functions, first_function, key, unit.members);

        has_cap_or_hook = try publishSourceCapabilitiesAndHooks(project, frame, unit);
        unit.function = if (pending.entry) |id| @fromBackingInt(id) else null;

        if (restored == null and is_generator) try registerGenModule(project, frame, unit, program, first_function, gen_constants);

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

    const skip_cache = has_privates or is_generator or frame.generator_imports.items.len != 0 or has_cap_or_hook;

    if (!skip_cache) {
        if (outcome.cache_record) |index| project.cache_records.appendAssumeCapacity(@intCast(index));
    }

    if (outcome.duplicate) |issue| return project.reporter.fail(.name, .{ .start = 0, .end = 0 }, issue);

    if (!skip_cache) {
        if (outcome.cache_root) |root| project.cache_root = @intCast(root);
    }
}

fn analyzeParsed(project: *Project, frame: *LoadFrame, path: []const u8, is_entry: bool) zx.Error!@import("../../../analysis/analyze.zig").BodyAnalysis {
    const has_gens = frame.generator_imports.items.len != 0;

    var analyzer: @import("../../../analysis/analyzer/host/root.zig").Context = .{
        .allocator = project.allocator, .scratch_allocator = project.scratch(), .reporter = project.reporter, .mode = .project,
        .base_types = project.types.view(), .base_index = &project.type_index, .base_origins = project.nominal_origins.items.view(),
        .native_modules = project.native_modules.view(), .types = &project.types, .aliases = frame.aliases.items, .origins = &project.nominal_origins,
        .origin = .{ .source = path }, .function_imports = frame.imports.items, .constant_imports = frame.constant_imports.items,
        .functions = project.functions.view(), .store_bindings = if (is_entry) project.options.context.stores else &.{},
        .store_type_count = project.options.context.types.count(),
        .generator_modules = if (has_gens) project.generator_modules.items else &.{}, .generator_imports = frame.generator_imports.items,
    };

    return switch (frame.parsed.result.*) {
        .native => |result| @import("../../../analysis/analyze.zig").analyzeBodyResult(result.value.parsed, &analyzer, path),
        .indexed => |*result| @import("../../../analysis/analyze.zig").analyzeBodyResult(result, &analyzer, path),
    };
}

fn registerGenModule(project: *Project, frame: *const LoadFrame, unit: *project_api.Unit, program: ir.Program, first_function: usize, constants: []const ir.Constant) std.mem.Allocator.Error!void {
    const allocator = project.allocator;
    const privs = try allocator.alloc(project_api.FunctionImport, project.functions.count() - first_function);

    for (first_function..project.functions.count(), 0..) |fn_idx, k| {
        const file = project.functions.files.items[fn_idx];
        const short = if (std.mem.lastIndexOfScalar(u8, file, '#')) |sep| file[sep + 1 ..] else file;

        privs[k] = .{ .name = try allocator.dupe(u8, short), .id = @fromBackingInt(@as(u32, @intCast(fn_idx))), .input_type = @fromBackingInt(project.functions.input_types.items[fn_idx]), .output_type = @fromBackingInt(project.functions.output_types.items[fn_idx]) };
    }

    const aliases = if (unit.exports.len == 0) frame.aliases.items else if (frame.aliases.items.len == 0) unit.exports else blk: {
        const merged = try allocator.alloc(ir.Export, frame.aliases.items.len + unit.exports.len);

        @memcpy(merged[0..frame.aliases.items.len], frame.aliases.items);
        @memcpy(merged[frame.aliases.items.len..], unit.exports);

        break :blk merged;
    };

    const bytes = switch (frame.parsed.result.*) {
        .native => |r| r.value.parsed.source,
        .indexed => |*r| r.source,
    };

    unit.generator_module = @intCast(project.generator_modules.items.len);

    try project.generator_modules.append(allocator, .{ .path = unit.path, .bytes = bytes, .parsed = frame.parsed, .input_type = program.input_type, .element_type = program.output_type, .aliases = aliases, .constants = constants, .function_imports = frame.imports.items, .privates = privs, .generator_imports = frame.generator_imports.items });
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

const Cursor = @import("../../binding.zig").Cursor;
const Binding = project_api.FunctionImport;

pub fn cursorMembers(allocator: std.mem.Allocator, functions: *const ir.FunctionStorage, first: usize, key: []const u8, existing: []const Binding) ![]Binding {
    var members: std.ArrayList(Binding) = .empty;

    try members.appendSlice(allocator, existing);

    for (functions.files.items[first..], first..) |file, index| {
        if (!std.mem.endsWith(u8, file, key)) continue;

        const prefix = file[0 .. file.len - key.len];
        const name: []const u8 = if (std.mem.endsWith(u8, prefix, "#$cursor_start#")) "start" else if (std.mem.endsWith(u8, prefix, "#$cursor_next#")) "next" else continue;
        const id: ir.FunctionId = @fromBackingInt(@as(u32, @intCast(index)));

        try members.append(allocator, .{ .name = name, .id = id, .input_type = @fromBackingInt(functions.input_types.items[index]), .output_type = @fromBackingInt(functions.output_types.items[index]) });
    }

    return members.items;
}

pub fn remapCursor(allocator: std.mem.Allocator, table: *ir.TypeStorage, functions: *ir.FunctionStorage, first_type: usize, first_fn: usize, from: u32, to: u32) !void {
    if (from == to) return;

    // Field ranges are contiguous. Grow the signature row before copying its variants.
    if (Cursor.key(table.view(), @fromBackingInt(from)) != null) {
        const extra = table.second.items[from] - table.second.items[to];
        const start = table.first.items[to];

        inline for (.{ &table.field_names, &table.field_types }) |column| {
            if (extra != 0) _ = try column.addManyAt(allocator, start, extra);

            @memcpy(column.items[start..][0..table.second.items[from]], column.items[table.first.items[from] + extra ..][0..table.second.items[from]]);
        }

        Cursor.resize(table, to, extra);
    }

    Cursor.patch(table, first_type, from, to);
    std.mem.replaceScalar(u32, functions.input_types.items[first_fn..], from, to);
    std.mem.replaceScalar(u32, functions.output_types.items[first_fn..], from, to);

    for (first_fn..functions.count()) |i| {
        std.mem.replaceScalar(u32, @constCast(functions.symbols.items[i].types), from, to);
        std.mem.replaceScalar(u32, @constCast(functions.expressions.items[i].types), from, to);
    }
}

fn findBindingByName(items: []const Binding, name: []const u8) ?Binding {
    for (items) |item| {
        if (std.mem.eql(u8, item.name, name)) return item;
    }

    return null;
}

fn findExportTypeByName(items: []const ir.Export, name: []const u8) ?ir.TypeId {
    for (items) |item| {
        if (std.mem.eql(u8, item.name, name)) return item.type_id;
    }

    return null;
}

fn toSpan(raw: anytype) zx.Span {
    return .{ .start = @intCast(raw.start), .end = @intCast(raw.end) };
}

fn publishSourceCapabilitiesAndHooks(project: *Project, frame: *const LoadFrame, unit: *project_api.Unit) zx.Error!bool {
    return switch (frame.parsed.result.*) {
        .native => |r| publishSourceCapabilitiesAndHooksParsed(project, frame, unit, r.value.parsed.source, r.value.parsed.output),
        .indexed => |*r| publishSourceCapabilitiesAndHooksParsed(project, frame, unit, r.source, r.output),
    };
}

fn publishSourceCapabilitiesAndHooksParsed(project: *Project, frame: *const LoadFrame, unit: *project_api.Unit, source: []const u8, output: anytype) zx.Error!bool {
    var has_any = false;

    for (output.declarations) |decl| {
        if (decl.capability or decl.hook) {
            has_any = true;

            break;
        }
    }

    if (!has_any) return false;

    var members: std.ArrayList(Binding) = .empty;

    try members.appendSlice(project.allocator, unit.members);

    const cap_marker = "#__zx_cap_";

    for (output.declarations) |decl| {
        if (decl.capability) {
            const cap_name = source[@intCast(decl.name.start)..@intCast(decl.name.end)];
            var seen: std.ArrayList([]const u8) = .empty;

            defer seen.deinit(project.scratch());

            const pair_count: usize = @intCast(decl.count);
            const first: usize = @intCast(decl.first);

            for (0..pair_count) |i| {
                const mem_span = output.members[first + 2 * i];
                const tgt_span = output.members[first + 2 * i + 1];
                const mem_name = source[@intCast(mem_span.start)..@intCast(mem_span.end)];
                const tgt_name = source[@intCast(tgt_span.start)..@intCast(tgt_span.end)];

                for (seen.items) |prev| {
                    if (std.mem.eql(u8, prev, mem_name)) {
                        return project.reporter.fail(.name, toSpan(mem_span), "duplicate capability member");
                    }
                }

                try seen.append(project.scratch(), mem_name);

                const imp = findBindingByName(frame.imports.items, tgt_name) orelse
                    findBindingByName(frame.export_functions.items, tgt_name) orelse

                    return project.reporter.fail(.capability, toSpan(tgt_span), "capability member target function is missing");

                const fn_id = imp.id orelse
                    return project.reporter.fail(.capability, toSpan(tgt_span), "capability member must reference a concrete function");

                if (imp.intrinsic != null) {
                    return project.reporter.fail(.capability, toSpan(tgt_span), "capability member cannot reference an intrinsic");
                }

                const tag = try std.fmt.allocPrint(project.allocator, "__zx_cap_{s}__{s}", .{ cap_name, mem_name });

                try members.append(project.allocator, .{
                    .name = tag,
                    .id = fn_id,
                    .input_type = imp.input_type,
                    .output_type = imp.output_type,
                    .intrinsic = null,
                });

                const fn_idx: usize = @backingInt(fn_id);
                const existing = project.functions.files.items[fn_idx];

                if (std.mem.indexOf(u8, existing, cap_marker)) |sep| {
                    const existing_tag = existing[sep + 1 ..];

                    if (!std.mem.eql(u8, existing_tag, tag)) {
                        return project.reporter.fail(.capability, toSpan(tgt_span), "function cannot belong to multiple capability methods");
                    }
                } else {
                    project.functions.files.items[fn_idx] = try std.fmt.allocPrint(project.allocator, "{s}#{s}", .{ existing, tag });
                }
            }
        } else if (decl.hook) {
            const hook_name = source[@intCast(decl.name.start)..@intCast(decl.name.end)];

            if (!std.mem.startsWith(u8, hook_name, "use") or hook_name.len <= 3) {
                return project.reporter.fail(.contract, toSpan(decl.name), "export hook name must start with 'use'");
            }

            const ret_node = output.types.nodes[@intCast(decl.value)];

            if (ret_node.kind != .Named) {
                return project.reporter.fail(.contract, toSpan(decl.name), "export hook must return a capability type");
            }

            const ret_name = source[@intCast(ret_node.name.start)..@intCast(ret_node.name.end)];

            const cap_type_id = findExportTypeByName(unit.exports, ret_name) orelse
                findExportTypeByName(frame.aliases.items, ret_name) orelse

                return project.reporter.fail(.contract, toSpan(decl.name), "export hook must return a capability type");

            const tv = project.types.view().get(cap_type_id);

            if (tv != .enumeration or tv.enumeration.members.len != 1 or !std.mem.eql(u8, tv.enumeration.members[0], "capability")) {
                return project.reporter.fail(.contract, toSpan(decl.name), "export hook must return a capability type");
            }

            try members.append(project.allocator, .{
                .name = try project.allocator.dupe(u8, hook_name),
                .id = null,
                .input_type = null,
                .output_type = cap_type_id,
                .intrinsic = .capabilityHook,
            });
        }
    }

    unit.members = members.items;

    return true;
}
