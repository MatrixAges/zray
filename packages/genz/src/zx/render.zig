const std = @import("std");
const zx = @import("zx");
const Lower = @import("lower.zig");
pub const modules = @import("modules.zig");
pub const state_value = @import("state_value/root.zig");
pub const references = @import("references.zig");
pub const names = @import("names.zig");
pub const function_analysis = @import("function_analysis.zig");
const Error = Lower.Error;

pub const loop_copy = struct {
    pub const Kind = enum { list_push, list_append, list_concat, list_pop, list_splice, list_update, list_filter, list_map, list_sort, list_reverse, map_set, map_delete, set_add, set_delete, string_append, mutating_call, append_assume_capacity, append_slice_assume_capacity, assume_capacity_slice, aligned_slice_write, aligned_slice_copy_from, aligned_slice_fill };
    pub const Reason = enum { subsequent_ref, alias_binding, loop_capture, borrowed_input, shared_storage, missing_capacity, readonly_constant };
    pub const Warning = struct { kind: Kind, reason: Reason = .shared_storage, in_loop: bool = true, target_name: []const u8, span_start: u64, span_end: u64, alias_name: ?[]const u8 = null, alias_span_start: ?u64 = null, function_index: ?u32 = null };
    const exports = @import("generated_genz_exports");

    pub fn analyze(allocator: std.mem.Allocator, workspace: std.mem.Allocator, program: zx.ir.Program, exported: []const zx.ir.FunctionId) Error![]Warning {
        return analyzeWithMode(allocator, workspace, program, exported, false);
    }
    pub fn analyzeOwnershipConflicts(allocator: std.mem.Allocator, workspace: std.mem.Allocator, program: zx.ir.Program, exported: []const zx.ir.FunctionId) Error![]Warning {
        return analyzeWithMode(allocator, workspace, program, exported, true);
    }

    pub fn analyzeOwnershipConflictsFromAnalysis(allocator: std.mem.Allocator, workspace: std.mem.Allocator, program: zx.ir.Program, analyzed: function_analysis) Error![]Warning {
        return analyzeFromAnalysis(allocator, workspace, program, analyzed, true);
    }
    fn analyzeWithMode(allocator: std.mem.Allocator, workspace: std.mem.Allocator, program: zx.ir.Program, exported: []const zx.ir.FunctionId, include_non_loop: bool) Error![]Warning {
        var analysis = try function_analysis.createRemembered(workspace, program, exported, null);

        defer analysis.deinit();

        return analyzeFromAnalysis(allocator, workspace, program, analysis.value, include_non_loop);
    }
    fn analyzeFromAnalysis(allocator: std.mem.Allocator, workspace: std.mem.Allocator, program: zx.ir.Program, analyzed: function_analysis, include_non_loop: bool) Error![]Warning {
        var sa = std.heap.ArenaAllocator.init(workspace);

        defer sa.deinit();

        const Param = @typeInfo(@TypeOf(exports.loop_copy_analyze)).@"fn".param_types[1].?;
        const In = zx.facade.DerefOne(Param);
        var fns: zx.facade.DerefField(In, "functions") = undefined;
        var fns_ext: zx.facade.DerefOne(@FieldType(@TypeOf(fns), "external")) = undefined;

        zx.ir.FunctionTable.bind(@TypeOf(fns), &fns, &fns_ext, &program.functions);

        const fn_syms = try sa.allocator().alloc(std.meta.Elem(@FieldType(In, "function_symbols")), program.functions.symbols.len);

        for (program.functions.symbols, 0..) |*sym, i| fn_syms[i] = zx.columns.borrow(@TypeOf(fn_syms[i]), sym);

        const fn_plans = try sa.allocator().alloc(std.meta.Elem(@FieldType(In, "function_plans")), analyzed.uniqueness.functions.len);
        for (analyzed.uniqueness.functions, 0..) |p, i| fn_plans[i] = .{ .flags = std.mem.sliceAsBytes(p.flags), .slot_first = p.slot_first, .transfers = p.transfers };

        const ep = analyzed.uniqueness.entry;
        const entry_plan: zx.facade.DerefField(In, "entry_plan") = .{ .flags = std.mem.sliceAsBytes(ep.flags), .slot_first = ep.slot_first, .transfers = ep.transfers };
        const types = zx.ir.TypeTable.borrow(zx.facade.DerefField(In, "types"), program.types);
        const slot_layout: zx.facade.DerefOptionalField(In, "slot_layout") = .{ .offsets = analyzed.basis.slots.offsets, .members = @ptrCast(analyzed.basis.slots.members), .unwrapped = @ptrCast(analyzed.basis.slots.unwrapped) };
        const worker_count: usize = @min(zx.parallel.width(), 12);
        var req: In = .{ .types = zx.facade.ref(@FieldType(In, "types"), &types), .body_symbols = zx.columns.pointer(@FieldType(In, "body_symbols"), &program.symbols), .body_expressions = zx.columns.pointer(@FieldType(In, "body_expressions"), &program.expressions), .body_control = zx.columns.pointer(@FieldType(In, "body_control"), program.body.control), .body_root = if (program.body.root) |r| @backingInt(r) else null, .entry_plan = zx.facade.ref(@FieldType(In, "entry_plan"), &entry_plan), .functions = zx.facade.ref(@FieldType(In, "functions"), &fns), .function_symbols = fn_syms, .function_plans = fn_plans, .written = analyzed.basis.flow.written, .include_non_loop = include_non_loop, .slot_counts = analyzed.basis.slots.counts, .slot_layout = zx.facade.ref(@FieldType(In, "slot_layout"), &slot_layout), .fn_start = null, .fn_end = null, .include_entry = null, .return_aliases = null, .function_files = program.functions.files };
        var single_buf: [1]@typeInfo(@typeInfo(@TypeOf(exports.loop_copy_analyze)).@"fn".return_type.?).error_union.payload = undefined;
        var arenas_buf: [12]std.heap.ArenaAllocator = @splat(.init(std.heap.page_allocator));

        defer for (&arenas_buf) |*a| a.deinit();

        var results: []@TypeOf(single_buf[0]) = &single_buf;
        var ret_aliases: zx.facade.DerefOptionalField(In, "return_aliases") = undefined;

        if (worker_count <= 1 or program.functions.roots.len <= 16) {
            single_buf[0] = exports.loop_copy_analyze(sa.allocator(), zx.facade.ref(Param, &req)) catch |err| return @import("construction/publication.zig").failure(err);
        } else {
            if (include_non_loop) {
                const RetParam = @typeInfo(@TypeOf(exports.loop_copy_return_aliases)).@"fn".param_types[1].?;
                const r = exports.loop_copy_return_aliases(sa.allocator(), zx.facade.ref(RetParam, &zx.facade.DerefOne(RetParam){ .slot_counts = analyzed.basis.slots.counts, .slot_layout = zx.facade.ref(@FieldType(zx.facade.DerefOne(RetParam), "slot_layout"), &slot_layout), .functions = zx.facade.ref(@FieldType(zx.facade.DerefOne(RetParam), "functions"), &fns), .function_symbols = fn_syms })) catch |err| return @import("construction/publication.zig").failure(err);

                ret_aliases = .{ .any = r.any, .rows = r.rows };
                req.return_aliases = zx.facade.ref(@FieldType(In, "return_aliases"), &ret_aliases);
            }

            const chunk_size: usize = @max(16, (program.functions.roots.len + worker_count * 4 - 1) / (worker_count * 4));
            results = try sa.allocator().alloc(@TypeOf(single_buf[0]), (program.functions.roots.len + chunk_size - 1) / chunk_size);

            const Job = struct {
                base: In,
                fn_count: usize,
                chunk_size: usize,
                results: []@TypeOf(single_buf[0]),
                arenas: *[12]std.heap.ArenaAllocator,
                next: std.atomic.Value(usize) = .init(0),
                failed: std.atomic.Value(u8) = .init(0),
                fn run(self: *@This(), p: usize) void {
                    while (self.failed.load(.acquire) == 0) {
                        const c = self.next.fetchAdd(1, .monotonic);

                        if (c >= self.results.len) break;

                        var lr = self.base;

                        lr.fn_start = c * self.chunk_size;
                        lr.fn_end = @min((c + 1) * self.chunk_size, self.fn_count);
                        lr.include_entry = c == 0;

                        self.results[c] = exports.loop_copy_analyze(self.arenas[p].allocator(), zx.facade.ref(Param, &lr)) catch |err| {
                            self.failed.store(if (err == error.InternalOverflow) 2 else 1, .release);

                            return;
                        };
                    }
                }
            };

            var job: Job = .{ .base = req, .fn_count = program.functions.roots.len, .chunk_size = chunk_size, .results = results, .arenas = &arenas_buf };

            zx.parallel.spread(Job, &job, Job.run, @min(worker_count, results.len));

            switch (job.failed.load(.acquire)) {
                0 => {},
                2 => return error.InternalOverflow,
                else => return error.OutOfMemory,
            }
        }

        const total = total: {
            var n: usize = 0;

            for (results) |slice| n += slice.len;

            break :total n;
        };

        const out = try allocator.alloc(Warning, total);
        var built: usize = 0;

        errdefer deinitWarnings(allocator, out[0..built]);

        for (results) |slice| for (slice) |w| {
            out[built] = .{ .kind = @fromBackingInt(@intCast(@backingInt(w.kind))), .reason = @fromBackingInt(@intCast(@backingInt(w.reason))), .in_loop = w.in_loop, .target_name = try allocator.dupe(u8, w.target_name), .span_start = w.span_start, .span_end = w.span_end, .alias_name = if (w.alias_name) |a| try allocator.dupe(u8, a) else null, .alias_span_start = w.alias_span_start, .function_index = w.function_index };
            built += 1;
        };

        return out;
    }
    pub fn deinitWarnings(allocator: std.mem.Allocator, warnings: []const Warning) void {
        for (warnings) |w| allocator.free(w.target_name);
        for (warnings) |w| if (w.alias_name) |a| allocator.free(a);

        allocator.free(warnings);
    }
    pub fn formatWarning(writer: *std.Io.Writer, path: []const u8, source: []const u8, w: Warning) std.Io.Writer.Error!void {
        return formatWithMode(writer, path, source, w, false);
    }
    pub fn formatConflict(writer: *std.Io.Writer, path: []const u8, source: []const u8, w: Warning) std.Io.Writer.Error!void {
        return formatWithMode(writer, path, source, w, true);
    }
    fn formatWithMode(writer: *std.Io.Writer, path: []const u8, source: []const u8, w: Warning, strict: bool) std.Io.Writer.Error!void {
        var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);

        defer arena.deinit();

        const Param = @typeInfo(@TypeOf(exports.loop_copy_format)).@"fn".param_types[1].?;
        const FmtIn = zx.facade.DerefOne(Param);
        const warn_val: zx.facade.DerefField(FmtIn, "warning") = .{ .kind = @fromBackingInt(@intCast(@backingInt(w.kind))), .reason = @fromBackingInt(@intCast(@backingInt(w.reason))), .in_loop = w.in_loop, .target_name = w.target_name, .span_start = w.span_start, .span_end = w.span_end, .alias_name = w.alias_name, .alias_span_start = w.alias_span_start, .function_index = w.function_index };
        const req: FmtIn = .{ .path = path, .source = source, .warning = zx.facade.ref(@FieldType(FmtIn, "warning"), &warn_val), .strict = strict };

        try writer.writeAll(exports.loop_copy_format(arena.allocator(), zx.facade.ref(Param, &req)) catch return);
    }
};

pub const constant_namespace = "zx.constants";

pub fn prepare(allocator: std.mem.Allocator, program: zx.ir.Program) Error!zx.ir.Program {
    return prepareWithWorkspace(allocator, allocator, program);
}

/// Unchanged columns borrow the input program. Replacements belong to the output allocator.
pub fn prepareWithWorkspace(allocator: std.mem.Allocator, workspace: std.mem.Allocator, program: zx.ir.Program) Error!zx.ir.Program {
    const ir = zx.ir;
    const plan = zx.facade.Operation(@import("generated_genz_analysis_facade"), "InlinePrepare", "inline_prepare");
    const publish = zx.facade.Operation(@import("generated_genz_analysis_facade"), "InlinePublish", "inline_publish");
    const PlanInput = zx.facade.DerefOne(plan.Input);
    const Window = zx.facade.DerefOptionalField(PlanInput, "window");
    const BatchOutput = zx.facade.DerefOne(publish.Output);
    const Rebuilt = std.meta.Elem(@FieldType(BatchOutput, "functions"));
    var plan_scratch = zx.Arena.init(workspace);

    defer plan_scratch.deinit();

    var program_view: @import("function_analysis/generated.zig").ProgramView = .{};
    const source = program_view.bind(&program);
    const failure = @import("construction/publication.zig").failure;
    const planned = plan.executeCanonical(plan_scratch.allocator(), .{ .program = zx.facade.ref(@FieldType(PlanInput, "program"), &source), .plan = null, .window = null }) catch |err| return failure(err);
    const inline_plan = planned.plan orelse return program;
    var retained: std.ArrayList(Rebuilt) = .empty;
    var entry_rebuilt: @FieldType(BatchOutput, "entry") = null;
    const count = program.functions.count();
    const num_windows: usize = @intCast((count + 1 + 15) / 16);
    const worker_count: usize = @min(num_windows, zx.parallel.width(), 12);

    const Run = struct {
        fn stepWindow(scratch: *zx.Arena, out_alloc: std.mem.Allocator, src: *const @TypeOf(source), iplan: @TypeOf(inline_plan), total: u64, first: u64) Error!?BatchOutput {
            defer scratch.reset(256 << 10);

            const win: Window = .{ .first = first, .end = @min(first + 16, total + 1) };
            const step = plan.executeCanonical(scratch.allocator(), .{ .program = zx.facade.ref(@FieldType(PlanInput, "program"), src), .plan = iplan, .window = zx.facade.ref(@FieldType(PlanInput, "window"), &win) }) catch |err| return failure(err);
            const batch = step.rebuilt orelse return null;

            if (batch.functions.len == 0 and batch.entry == null) return null;

            return publish.executeCanonical(out_alloc, zx.facade.val(batch)) catch |err| return failure(err);
        }
        fn collect(out_alloc: std.mem.Allocator, list_alloc: std.mem.Allocator, batch: anytype, list: *std.ArrayList(Rebuilt), entry_out: *@FieldType(BatchOutput, "entry"), comptime copy_first: bool) Error!void {
            const kept = if (copy_first) publish.executeCanonical(out_alloc, zx.facade.val(batch)) catch |err| return failure(err) else batch;

            try list.appendSlice(list_alloc, kept.functions);
            if (kept.entry) |entry| entry_out.* = entry;
        }
    };

    if (num_windows > 1 and worker_count > 1) {
        const window_chunk: usize = 64;
        const window_results = try plan_scratch.allocator().alloc(?BatchOutput, @min(num_windows, window_chunk));
        var worker_scratches_buf: [12]zx.Arena = undefined;
        var worker_kept_buf: [12]zx.Arena = undefined;
        const worker_scratches = worker_scratches_buf[0..worker_count];
        const worker_kept = worker_kept_buf[0..worker_count];

        for (worker_scratches, worker_kept) |*scratch, *kept| {
            scratch.* = zx.Arena.init(std.heap.page_allocator);
            kept.* = zx.Arena.init(std.heap.page_allocator);
        }

        defer {
            for (worker_scratches, worker_kept) |*scratch, *kept| {
                scratch.deinit();
                kept.deinit();
            }
        }

        const InlineJob = struct {
            source: *const @TypeOf(source),
            inline_plan: @TypeOf(inline_plan),
            count: u64,
            chunk_start: usize,
            num_windows: usize,
            window_results: []?BatchOutput,
            worker_scratches: []zx.Arena,
            worker_kept: []zx.Arena,
            next: std.atomic.Value(usize) = .init(0),
            failed: std.atomic.Value(u8) = .init(0),
            fn run(self: *@This(), participant: usize) void {
                while (self.failed.load(.acquire) == 0) {
                    const local_w = self.next.fetchAdd(1, .monotonic);

                    if (local_w >= self.num_windows) break;

                    self.window_results[local_w] = Run.stepWindow(&self.worker_scratches[participant], self.worker_kept[participant].allocator(), self.source, self.inline_plan, self.count, @as(u64, self.chunk_start + local_w) * 16) catch |err| {
                        self.failed.store(if (err == error.InternalOverflow) 2 else 1, .release);

                        return;
                    };
                }
            }
        };

        var chunk_start: usize = 0;

        while (chunk_start < num_windows) {
            const chunk_end = @min(chunk_start + window_chunk, num_windows);
            const chunk_len = chunk_end - chunk_start;

            @memset(window_results[0..chunk_len], null);

            var job: InlineJob = .{
                .source = &source,
                .inline_plan = inline_plan,
                .count = count,
                .chunk_start = chunk_start,
                .num_windows = chunk_len,
                .window_results = window_results[0..chunk_len],
                .worker_scratches = worker_scratches,
                .worker_kept = worker_kept,
            };

            zx.parallel.spread(InlineJob, &job, InlineJob.run, @min(chunk_len, worker_count));

            switch (job.failed.load(.acquire)) {
                0 => {},
                2 => return error.InternalOverflow,
                else => return error.OutOfMemory,
            }

            for (window_results[0..chunk_len]) |maybe_batch| {
                const batch = maybe_batch orelse continue;

                try Run.collect(allocator, plan_scratch.allocator(), batch, &retained, &entry_rebuilt, true);
            }

            for (worker_scratches, worker_kept) |*scratch, *kept| {
                scratch.reset(256 << 10);
                kept.reset(256 << 10);
            }

            chunk_start = chunk_end;
        }
    } else {
        var unit_scratch = zx.Arena.init(workspace);

        defer unit_scratch.deinit();

        var first: u64 = 0;

        while (first <= count) : (first += 16) {
            if (try Run.stepWindow(&unit_scratch, allocator, &source, inline_plan, count, first)) |kept| {
                try Run.collect(allocator, plan_scratch.allocator(), kept, &retained, &entry_rebuilt, false);
            }
        }
    }

    if (retained.items.len == 0 and entry_rebuilt == null) return program;

    var result = program;

    if (entry_rebuilt) |entry| {
        if (entry.symbols) |symbols| result.symbols = zx.columns.view(ir.SymbolTable, symbols);

        result.expressions = zx.columns.view(ir.ExpressionTable, entry.expressions);
        const ctrl = try allocator.create(ir.ControlTable);
        ctrl.* = zx.columns.view(ir.ControlTable, entry.control);
        result.body = .{ .control = ctrl, .root = @fromBackingInt(entry.root) };
    }

    if (retained.items.len != 0) {
        const symbols = try allocator.dupe(ir.SymbolTable, program.functions.symbols);
        const expressions = try allocator.dupe(ir.ExpressionTable, program.functions.expressions);
        const control = try allocator.dupe(ir.ControlTable, program.functions.control);
        const roots = try allocator.dupe(?u32, program.functions.roots);

        for (retained.items) |item| {
            const idx: usize = @intCast(item.unit);

            if (item.symbols) |s| symbols[idx] = zx.columns.view(ir.SymbolTable, s);

            expressions[idx] = zx.columns.view(ir.ExpressionTable, item.expressions);
            control[idx] = zx.columns.view(ir.ControlTable, item.control);
            roots[idx] = item.root;
        }

        result.functions.symbols = symbols;
        result.functions.expressions = expressions;
        result.functions.control = control;
        result.functions.roots = roots;
    }

    return result;
}

pub fn emit(allocator: std.mem.Allocator, program: zx.ir.Program) Error![]u8 {
    return (try render(allocator, program, false, false)).source;
}

/// `allocator` and its parents must be threadsafe.
pub fn emitConcurrent(allocator: std.mem.Allocator, program: zx.ir.Program) Error![]u8 {
    return (try render(allocator, program, true, false)).source;
}

pub fn bundle(allocator: std.mem.Allocator, program: zx.ir.Program) Error!Bundle {
    return render(allocator, program, false, true);
}

/// `allocator` and its parents must be threadsafe.
pub fn bundleConcurrent(allocator: std.mem.Allocator, program: zx.ir.Program) Error!Bundle {
    return render(allocator, program, true, true);
}

fn render(allocator: std.mem.Allocator, program: zx.ir.Program, comptime concurrent: bool, comptime with_types: bool) Error!Bundle {
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const temporary = arena.allocator();
    var lower = try initializePreparedWithConcurrency(temporary, allocator, try prepareWithWorkspace(temporary, allocator, program), concurrent);
    const types = if (with_types) try modules.TypeBundle.render(allocator, &lower) else &.{};

    errdefer if (with_types) allocator.free(types);

    lower.shared_types = with_types;

    return .{ .source = try @import("../render.zig").renderStored(allocator, lower.builder.nodes, try lower.declarations()), .types = types };
}

pub const Bundle = struct {
    source: []u8,
    types: []u8,
    pub fn deinit(self: Bundle, allocator: std.mem.Allocator) void {
        allocator.free(self.source);
        allocator.free(self.types);
    }
};

/// Workspace backs short-lived analysis storage that is released before the lowering arena.
pub fn initialize(temporary: std.mem.Allocator, workspace: std.mem.Allocator, source: zx.ir.Program) Error!Lower {
    return initializePreparedWithConcurrency(temporary, workspace, try prepareWithWorkspace(temporary, workspace, source), false);
}

fn initializePreparedWithConcurrency(temporary: std.mem.Allocator, workspace: std.mem.Allocator, program: zx.ir.Program, comptime concurrent: bool) Error!Lower {
    const basis = try temporary.create(Analysis.Uniqueness.Basis);
    basis.* = try .create(temporary, workspace, program, null);

    const facts = if (concurrent)
        try Analysis.analyzeConcurrent(temporary, workspace, program, &.{}, basis, null)
    else
        try Analysis.analyze(temporary, workspace, program, &.{}, basis, null);

    return initializeAnalyzed(temporary, workspace, program, facts, null, !program.type_only or program.c_exports.len != 0);
}

const TypeScratch = @import("types.zig").TypeScratch;
const Analysis = @import("function_analysis.zig");

pub fn initializeAnalyzed(temporary: std.mem.Allocator, workspace: std.mem.Allocator, program: zx.ir.Program, facts: Analysis, scratch: ?*TypeScratch, body: bool) Error!Lower {
    const options = @as(u2, @intFromBool(scratch != null)) << 1 | @intFromBool(body);

    return switch (options) {
        inline else => |form| initializeWorkspace(temporary, workspace, program, facts, scratch, form & 2 != 0, form & 1 != 0),
    };
}

fn initializeWorkspace(temporary: std.mem.Allocator, workspace: std.mem.Allocator, program: zx.ir.Program, facts: Analysis, scratch: ?*TypeScratch, comptime reusable: bool, comptime body: bool) Error!Lower {
    @import("execution_hooks.zig").ensureRegistered();

    const count = program.types.count();
    const borrowed: TypeScratch.Columns = if (reusable) try scratch.?.prepare(count) else .{};
    const builder = try @import("../builder.zig").init(temporary);
    const columns = borrowed;

    const expr_scratch = if (reusable) &scratch.?.expr_scratch else local: {
        const created = try temporary.create(zx.Arena);
        created.* = .init(temporary);

        break :local created;
    };

    var lowering: Lower = .{
        .allocator = temporary,
        .workspace = workspace,
        .expr_scratch = expr_scratch,
        .program = program,
        .entry_flags = facts.entry_flags,
        .builder = builder,
        .types = columns.abi_types,
        .layouts = columns.abi_layouts,
        .type_scratch = if (reusable) scratch else null,
        .state_types = columns.state_types,
        .state_layouts = columns.state_layouts,
        .view_types = columns.views,
        .state_plan = facts.value.state,
        .state_symbols = .{},
        .stack_symbols = .{},
        .cache = .{ .allocator = temporary },
        .layout_types = facts.layout_types,
        .slot_counts = facts.basis.slots.counts,
        .growth_functions = facts.grows,
        .io_functions = facts.io,
        .process_functions = facts.process,
        .task_functions = facts.tasks,
        .function_errors = if (facts.errors.len == program.functions.count()) facts.errors else null,
        .callee_allocates = facts.callee_allocates,
        .opaque_types = facts.opaque_types,
        .value_functions = facts.value.values,
        .pure_functions = facts.value.pure,
        .identity_free_functions = facts.identity_free,
        .local_functions = facts.value.local,
        .fresh_outputs = facts.fresh_outputs,
        .constructed_outputs = facts.constructed_outputs,
        .heap_first = facts.heap_first,
        .heap_flags = facts.heap_flags,
        .plans = facts.uniqueness.functions,
        .plan = facts.uniqueness.entry,
    };

    if (body) try @import("functions/context.zig").reserve(&lowering);

    return lowering;
}

pub const partition = struct {
    pub const Input = struct {
        callees: []const []const u32,
        sizes: []const u64,
        roots: []const u32,
        partitions: u32,
    };
    pub const Plan = struct {
        owners: []const u64,
        members: []const []const u32,
    };
    pub fn plan(allocator: std.mem.Allocator, graph: Input) std.mem.Allocator.Error!Plan {
        const entry = zx.facade.Operation(@import("generated_genz_emit_facade"), "PartitionGroups", "partition_groups");

        const output = zx.columns.invoke(entry.executeValue, allocator, &graph) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => std.debug.panic("partition grouping failed: {s}", .{@errorName(err)}),
        };

        return .{ .owners = output.owners, .members = output.members };
    }
};
