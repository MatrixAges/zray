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

pub fn run(project: *Project, root: usize) zx.HostError!Analysis.Result {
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
        .public_functions = unit.named_exports,
    };

    const prog = &result.value.ir;
    const Publication = @FieldType(Input, "publication");
    const Original = @FieldType(Publication, "original");
    const functions = zx.columns.borrow(@FieldType(Publication, "functions"), @as(*const zx.ir.FunctionTable, &prog.functions));
    const calls = zx.columns.view(@FieldType(Original, "call_rows"), prog.expressions);

    const original_view: Original = .{
        .file = prog.file_name,
        .type_only = prog.type_only,
        .own = if (unit.function) |id| @backingInt(id) else null,
        .input_type = @backingInt(prog.input_type),
        .output_type = @backingInt(prog.output_type),
        .symbols = zx.columns.pointer(@FieldType(Original, "symbols"), @as(*const zx.ir.SymbolTable, &prog.symbols)),
        .call_rows = calls,
    };

    const pub_view: Publication = .{
        .functions = functions,
        .linked_count = prog.functions.count(),
        .original = original_view,
    };

    const published = Rule.executeCanonical(project.allocator, .{
        .publication = pub_view,
        .verified = project.verified.functions,
    }) catch |err| return switch (@as(anyerror, err)) {
        error.OutOfMemory => error.OutOfMemory,
        error.IntegerOverflow, error.Overflow, error.TableFull => error.InternalOverflow,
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
    if (result.value == .diagnostic) return result;

    const scratch = project.scratch();

    if (!project.options.preserve_generic_templates) {
        const prev_types: Validate.TypePrefix = .{
            .rows = prog.types.kinds.len,
            .children = prog.types.children.len,
            .fields = prog.types.field_types.len,
            .names = prog.types.names.len,
        };

        const mono = try @import("../../monomorphize.zig").runPureZx(project.allocator, scratch, prog, &result.entry_function, project.store_initializers.items);

        if (mono.diagnostic) |diag|
            return .{ .arena = project.arena.*, .value = .{ .diagnostic = diag } };

        if (mono.changed) {
            if (!prog.type_only) {
                var own_reporter: zx.Reporter = .{};

                prog.output_ownership = @import("../../../ownership/check.zig").analyze(project.allocator, prog.*, &own_reporter) catch |err| switch (err) {
                    error.OutOfMemory => return error.OutOfMemory,
                    else => return .{ .arena = project.arena.*, .value = .{ .diagnostic = own_reporter.diagnostic.? } },
                };
            }

            project.verified = .{
                .functions = mono.unchanged_prefix,
                .types = prev_types,
                .native = true,
            };

            if (try Validate.validateProjectPrefix(scratch, prog.*, project.verified)) |issue|
                return .{ .arena = project.arena.*, .value = .{ .diagnostic = issue } };
        }
    }

    const roots = try scratch.alloc(u32, result.store_initializers.len);

    defer scratch.free(roots);

    for (result.store_initializers, roots) |init, *id| id.* = @backingInt(init.function);

    if (try @import("../../capability_firewall.zig").check(project.allocator, scratch, prog.functions, prog.types, prog.native_modules, prog, roots, project.options.package_scopes)) |violation|
        return .{ .arena = project.arena.*, .value = .{ .diagnostic = .{ .code = .capability, .span = .{ .start = 0, .end = 0 }, .message = violation.message } } };

    result.arena = project.arena.*;

    return result;
}

fn publishCache(project: *Project, result: *Analysis.Result) zx.HostError!void {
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
            error.OutOfMemory, error.InternalOverflow => return @errorCast(err),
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
            error.OutOfMemory => error.OutOfMemory,
            error.IntegerOverflow, error.Overflow, error.TableFull => error.InternalOverflow,
            else => unreachable,
        };

        if (plan.replacement == null) try pending.stage(plan.bucket);

        pending.commit(plan.replacement);
    }
}
