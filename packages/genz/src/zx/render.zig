const std = @import("std");
const zx = @import("zx");
pub const modules = @import("modules.zig");
pub const state_value = @import("state_value/root.zig");
pub const references = @import("references.zig");
pub const names = @import("names.zig");
pub const function_analysis = @import("function_analysis.zig");
pub const Error = std.mem.Allocator.Error || error{InternalOverflow};
pub const FacadeErrorKind = enum { out_of_memory, internal_overflow, internal_error };

pub fn classifyFacadeError(err: anyerror) FacadeErrorKind {
    return switch (err) {
        error.OutOfMemory => .out_of_memory,
        error.IntegerOverflow, error.Overflow, error.TableFull, error.InternalOverflow => .internal_overflow,
        else => .internal_error,
    };
}

pub fn mapFacadeError(err: anyerror) Error {
    return switch (classifyFacadeError(err)) {
        .out_of_memory => error.OutOfMemory,
        .internal_overflow => error.InternalOverflow,
        .internal_error => std.debug.panic("generated facade failed with unexpected internal error: {s}", .{@errorName(err)}),
    };
}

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
        var kept_arenas: [12]std.heap.ArenaAllocator = @splat(.init(std.heap.page_allocator));

        defer for (&kept_arenas) |*a| a.deinit();

        var results: []@TypeOf(single_buf[0]) = &single_buf;
        var ret_aliases: zx.facade.DerefOptionalField(In, "return_aliases") = undefined;

        if (worker_count <= 1 or program.functions.roots.len <= 16) {
            single_buf[0] = exports.loop_copy_analyze(sa.allocator(), zx.facade.ref(Param, &req)) catch |err| return mapFacadeError(err);
        } else {
            var work_arenas: [12]zx.Arena = @splat(zx.Arena.init(std.heap.page_allocator));

            defer for (&work_arenas) |*a| a.deinit();

            const fn_count = program.functions.roots.len;
            const chunk_size = 8;
            const Warnings = @TypeOf(single_buf[0]);
            const Row = @TypeOf(ret_aliases.rows[0]);
            const Alias = std.meta.Elem(Row);

            const Job = struct {
                base: *const In,
                layout: *const @TypeOf(slot_layout),
                results: []Warnings,
                rows: []Row = &.{},
                dirty: []bool = &.{},
                work_arenas: *[12]zx.Arena,
                kept_arenas: *[12]std.heap.ArenaAllocator,
                next: std.atomic.Value(usize) = .init(0),
                errors: [12]?Error = @splat(null),
                fn aliases(self: *@This(), p: usize, pos: usize, prior: []const Row, keep: std.mem.Allocator) Error!Row {
                    defer self.work_arenas[p].reset(128 << 10);

                    const RetParam = @typeInfo(@TypeOf(exports.loop_copy_function_return_aliases)).@"fn".param_types[1].?;
                    const Input = zx.facade.DerefOne(RetParam);
                    const funcs = self.base.functions;

                    const input: Input = .{
                        .rows = prior,
                        .slot_counts = self.base.slot_counts.?,
                        .slot_layout = zx.facade.ref(@FieldType(Input, "slot_layout"), self.layout),
                        .control = zx.facade.ref(@FieldType(Input, "control"), &funcs.control[pos]),
                        .expressions = zx.facade.ref(@FieldType(Input, "expressions"), &funcs.expressions[pos]),
                        .root_block = funcs.roots[pos].?,
                        .symbol_count = self.base.function_symbols[pos].names.len,
                    };

                    const row: Row = exports.loop_copy_function_return_aliases(self.work_arenas[p].allocator(), zx.facade.ref(RetParam, &input)) catch |err| return mapFacadeError(err);

                    if (row.len == 0) return &.{};
                    if (prior.len == 0 or prior[pos].len == 0) return try keep.dupe(Alias, row);

                    var merged: ?[]Alias = null;

                    for (prior[pos], row, 0..) |old, new, i| {
                        if (old == .Direct or new == .None or old == new) continue;
                        if (merged == null) merged = try keep.dupe(Alias, prior[pos]);

                        merged.?[i] = new;
                    }

                    return if (merged) |values| values else &.{};
                }
                fn direct(self: *@This(), p: usize) void {
                    while (true) {
                        const pos = self.next.fetchAdd(1, .monotonic);

                        if (pos >= self.rows.len) return;
                        if (self.base.functions.roots[pos] == null) continue;

                        self.rows[pos] = self.aliases(p, pos, &.{}, self.kept_arenas[p].allocator()) catch |err| return self.fail(p, err);
                        self.dirty[pos] = self.rows[pos].len != 0;
                    }
                }
                fn keepWarnings(self: *@This(), p: usize, start: usize, end: usize) Error!void {
                    defer self.work_arenas[p].reset(128 << 10);

                    var lr = self.base.*;

                    lr.fn_start = start;
                    lr.fn_end = end;
                    lr.include_entry = end == 0;

                    const warnings = exports.loop_copy_analyze(self.work_arenas[p].allocator(), zx.facade.ref(Param, &lr)) catch |err| return mapFacadeError(err);

                    if (warnings.len == 0) return;

                    const arena = self.kept_arenas[p].allocator();
                    const kept = try arena.dupe(std.meta.Elem(Warnings), warnings);

                    for (kept) |*w| {
                        w.target_name = try arena.dupe(u8, w.target_name);

                        if (w.alias_name) |alias| w.alias_name = try arena.dupe(u8, alias);
                    }

                    self.results[end] = kept;
                }
                fn run(self: *@This(), p: usize) void {
                    const roots = self.base.functions.roots;

                    while (true) {
                        const start = self.next.fetchAdd(chunk_size, .monotonic);

                        if (start >= roots.len) return;
                        if (start == 0 and self.base.body_root != null) self.keepWarnings(p, 0, 0) catch |err| return self.fail(p, err);

                        for (start..@min(start + chunk_size, roots.len)) |i| {
                            if (roots[i] == null or self.base.function_plans[i].flags.len == 0) continue;

                            self.keepWarnings(p, i, i + 1) catch |err| return self.fail(p, err);
                        }
                    }
                }
                fn fail(self: *@This(), p: usize, err: Error) void {
                    self.errors[p] = err;

                    self.next.store(self.results.len, .monotonic);
                }
            };

            // Slot zero holds the entry. Each function owns its exclusive end index.
            results = try sa.allocator().alloc(Warnings, fn_count + 1);

            @memset(results, &.{});

            var job: Job = .{ .base = &req, .layout = &slot_layout, .results = results, .work_arenas = &work_arenas, .kept_arenas = &kept_arenas };

            if (include_non_loop) {
                job.rows = try sa.allocator().alloc(Row, fn_count);
                job.dirty = try sa.allocator().alloc(bool, fn_count);

                @memset(job.rows, &.{});
                @memset(job.dirty, false);
                zx.parallel.spread(Job, &job, Job.direct, worker_count);

                for (job.errors) |err| if (err) |e| return e;

                const any = std.mem.indexOfScalar(bool, job.dirty, true) != null;

                if (any) {
                    var next_rows = try sa.allocator().alloc(Row, fn_count);
                    var next_dirty = try sa.allocator().alloc(bool, fn_count);

                    while (true) {
                        @memcpy(next_rows, job.rows);
                        @memset(next_dirty, false);

                        for (program.functions.roots, program.functions.expressions, 0..) |root, *expr, pos| {
                            if (root == null) continue;

                            for (expr.kinds, expr.lhs) |kind, lhs| {
                                if (kind == .Call and expr.extra[lhs] < fn_count and job.dirty[expr.extra[lhs]]) break;
                            } else continue;

                            const merged = try job.aliases(0, pos, job.rows, sa.allocator());

                            next_dirty[pos] = merged.len != 0;

                            if (next_dirty[pos]) next_rows[pos] = merged;
                        }

                        if (std.mem.indexOfScalar(bool, next_dirty, true) == null) break;

                        std.mem.swap([]Row, &job.rows, &next_rows);
                        std.mem.swap([]bool, &job.dirty, &next_dirty);
                    }
                }

                ret_aliases = .{ .any = any, .rows = job.rows };
                req.return_aliases = zx.facade.ref(@FieldType(In, "return_aliases"), &ret_aliases);

                for (&work_arenas) |*a| a.reset(128 << 10);

                job.next.store(0, .monotonic);
            }

            zx.parallel.spread(Job, &job, Job.run, @min(worker_count, (fn_count + chunk_size - 1) / chunk_size));
            for (job.errors) |err| if (err) |e| return e;
        }

        var total: usize = 0;

        for (results) |slice| total += slice.len;

        const out = try allocator.alloc(Warning, total);
        var built: usize = 0;

        errdefer allocator.free(out);
        errdefer freeWarningNames(allocator, out[0..built]);

        for (results) |slice| for (slice) |w| {
            const target_name = try allocator.dupe(u8, w.target_name);

            errdefer allocator.free(target_name);

            out[built] = .{ .kind = @fromBackingInt(@intCast(@backingInt(w.kind))), .reason = @fromBackingInt(@intCast(@backingInt(w.reason))), .in_loop = w.in_loop, .target_name = target_name, .span_start = w.span_start, .span_end = w.span_end, .alias_name = if (w.alias_name) |a| try allocator.dupe(u8, a) else null, .alias_span_start = w.alias_span_start, .function_index = w.function_index };
            built += 1;
        };

        return out;
    }
    fn freeWarningNames(allocator: std.mem.Allocator, warnings: []const Warning) void {
        for (warnings) |w| allocator.free(w.target_name);
        for (warnings) |w| if (w.alias_name) |a| allocator.free(a);
    }

    pub fn deinitWarnings(allocator: std.mem.Allocator, warnings: []const Warning) void {
        freeWarningNames(allocator, warnings);
        allocator.free(warnings);
    }

    pub const LineOffsets = []const u32;
    pub const LineCache = std.StringHashMapUnmanaged(LineOffsets);
    pub const LineOffsetsError = std.mem.Allocator.Error || error{SourceTooLarge};

    fn scanLines(allocator: std.mem.Allocator, source: []const u8, exact: bool) LineOffsetsError!LineOffsets {
        if (source.len == 0) return &.{};
        if (source.len > std.math.maxInt(u32)) return error.SourceTooLarge;

        const Param = @typeInfo(@TypeOf(exports.loop_copy_line_offsets)).@"fn".param_types[1].?;
        const request: zx.facade.DerefOne(Param) = .{ .source = source, .exact = exact };

        return exports.loop_copy_line_offsets(allocator, zx.facade.ref(Param, &request)) catch |err| switch (mapFacadeError(err)) {
            error.OutOfMemory => error.OutOfMemory,
            error.InternalOverflow => error.SourceTooLarge,
        };
    }

    pub fn buildLineOffsets(allocator: std.mem.Allocator, source: []const u8) LineOffsetsError!LineOffsets {
        return scanLines(allocator, source, true);
    }
    pub fn cachedLines(cache: *LineCache, arena: std.mem.Allocator, path: []const u8, source: []const u8) LineOffsetsError!LineOffsets {
        if (cache.get(path)) |offsets| return offsets;

        const offsets = try scanLines(arena, source, false);

        try cache.put(arena, path, offsets);

        return offsets;
    }
    pub fn formatWarningWithLines(writer: *std.Io.Writer, path: []const u8, source: []const u8, w: Warning, line_offsets: LineOffsets) std.Io.Writer.Error!void {
        return formatWithMode(writer, path, source, w, false, line_offsets);
    }
    pub fn formatConflictWithLines(writer: *std.Io.Writer, path: []const u8, source: []const u8, w: Warning, line_offsets: LineOffsets) std.Io.Writer.Error!void {
        return formatWithMode(writer, path, source, w, true, line_offsets);
    }
    pub fn formatWarning(writer: *std.Io.Writer, path: []const u8, source: []const u8, w: Warning) std.Io.Writer.Error!void {
        return formatWithMode(writer, path, source, w, false, null);
    }
    pub fn formatConflict(writer: *std.Io.Writer, path: []const u8, source: []const u8, w: Warning) std.Io.Writer.Error!void {
        return formatWithMode(writer, path, source, w, true, null);
    }
    fn formatWithMode(writer: *std.Io.Writer, path: []const u8, source: []const u8, w: Warning, strict: bool, line_offsets: ?LineOffsets) std.Io.Writer.Error!void {
        var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);

        defer arena.deinit();

        const Param = @typeInfo(@TypeOf(exports.loop_copy_format)).@"fn".param_types[1].?;
        const FmtIn = zx.facade.DerefOne(Param);
        const warn_val: zx.facade.DerefField(FmtIn, "warning") = .{ .kind = @fromBackingInt(@intCast(@backingInt(w.kind))), .reason = @fromBackingInt(@intCast(@backingInt(w.reason))), .in_loop = w.in_loop, .target_name = w.target_name, .span_start = w.span_start, .span_end = w.span_end, .alias_name = w.alias_name, .alias_span_start = w.alias_span_start, .function_index = w.function_index };
        const req: FmtIn = .{ .path = path, .source = source, .line_offsets = line_offsets, .warning = zx.facade.ref(@FieldType(FmtIn, "warning"), &warn_val), .strict = strict };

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
    const planned = plan.executeCanonical(plan_scratch.allocator(), .{ .program = zx.facade.ref(@FieldType(PlanInput, "program"), &source), .plan = null, .window = null }) catch |err| return mapFacadeError(err);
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
            const step = plan.executeCanonical(scratch.allocator(), .{ .program = zx.facade.ref(@FieldType(PlanInput, "program"), src), .plan = iplan, .window = zx.facade.ref(@FieldType(PlanInput, "window"), &win) }) catch |err| return mapFacadeError(err);
            const batch = step.rebuilt orelse return null;

            if (batch.functions.len == 0 and batch.entry == null) return null;

            return publish.executeCanonical(out_alloc, zx.facade.val(batch)) catch |err| return mapFacadeError(err);
        }
        fn collect(out_alloc: std.mem.Allocator, list_alloc: std.mem.Allocator, batch: anytype, list: *std.ArrayList(Rebuilt), entry_out: *@FieldType(BatchOutput, "entry"), comptime copy_first: bool) Error!void {
            const kept = if (copy_first) publish.executeCanonical(out_alloc, zx.facade.val(batch)) catch |err| return mapFacadeError(err) else batch;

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
            failed: std.atomic.Value(u16) = .init(0),
            fn run(self: *@This(), participant: usize) void {
                while (self.failed.load(.acquire) == 0) {
                    const local_w = self.next.fetchAdd(1, .monotonic);

                    if (local_w >= self.num_windows) break;

                    self.window_results[local_w] = Run.stepWindow(&self.worker_scratches[participant], self.worker_kept[participant].allocator(), self.source, self.inline_plan, self.count, @as(u64, self.chunk_start + local_w) * 16) catch |err| {
                        _ = self.failed.cmpxchgStrong(0, @intFromError(err), .release, .acquire);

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

            const fail_code = job.failed.load(.acquire);

            if (fail_code != 0) return mapFacadeError(@errorFromInt(fail_code));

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
    return emitWith(allocator, program, true);
}

pub fn emitWith(allocator: std.mem.Allocator, program: zx.ir.Program, compact: bool) Error![]u8 {
    return (try render(allocator, program, false, false, true, compact)).source;
}

/// `allocator` and its parents must be threadsafe.
pub fn emitConcurrent(allocator: std.mem.Allocator, program: zx.ir.Program) Error![]u8 {
    return emitConcurrentWith(allocator, program, true);
}

pub fn emitConcurrentWith(allocator: std.mem.Allocator, program: zx.ir.Program, compact: bool) Error![]u8 {
    return (try render(allocator, program, true, false, true, compact)).source;
}

pub fn bundle(allocator: std.mem.Allocator, program: zx.ir.Program) Error!Bundle {
    return bundleWith(allocator, program, true);
}

pub fn bundleWith(allocator: std.mem.Allocator, program: zx.ir.Program, compact: bool) Error!Bundle {
    return render(allocator, program, false, true, true, compact);
}

/// `standard_abi.zig` imports every `std:*` module without calling their functions, so ABI generation must keep native namespaces unpruned.
pub fn bundleUnpruned(allocator: std.mem.Allocator, program: zx.ir.Program) Error!Bundle {
    return render(allocator, program, false, true, false, true);
}

/// `allocator` and its parents must be threadsafe.
pub fn bundleConcurrent(allocator: std.mem.Allocator, program: zx.ir.Program) Error!Bundle {
    return bundleConcurrentWith(allocator, program, true);
}

pub fn bundleConcurrentWith(allocator: std.mem.Allocator, program: zx.ir.Program, compact: bool) Error!Bundle {
    return render(allocator, program, true, true, true, compact);
}

const Analysis = @import("function_analysis.zig");

fn render(allocator: std.mem.Allocator, program: zx.ir.Program, comptime concurrent: bool, comptime with_types: bool, comptime prune_types: bool, compact: bool) Error!Bundle {
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const temporary = arena.allocator();
    const prepared_program = try prepareWithWorkspace(temporary, allocator, program);
    const basis = try temporary.create(Analysis.Uniqueness.Basis);
    basis.* = try .create(temporary, allocator, prepared_program, null);

    const facts = if (concurrent)
        try Analysis.analyzeConcurrent(temporary, allocator, prepared_program, &.{}, basis, null)
    else
        try Analysis.analyze(temporary, allocator, prepared_program, &.{}, basis, null);

    const types = if (with_types) blk: {
        if (!prune_types) {
            const all_functions = try temporary.alloc(bool, prepared_program.functions.count());

            @memset(all_functions, true);

            break :blk try modules.TypeBundle.renderPreparedWith(allocator, allocator, prepared_program, null, facts.value.state, compact, all_functions, false);
        }

        const graph = try references.plan(temporary, allocator, prepared_program.functions, &.{&prepared_program}, &.{});

        break :blk try modules.TypeBundle.renderPreparedWith(allocator, allocator, prepared_program, null, facts.value.state, compact, graph.needed, true);
    } else &.{};

    errdefer if (with_types) allocator.free(types);

    const source = modules.lowerEntrySourceWith(allocator, allocator, prepared_program, facts, null, with_types, &.{}, compact) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InternalOverflow => return error.InternalOverflow,
        error.InvalidNames, error.InvalidFunction => unreachable,
    };

    return .{ .source = source, .types = types };
}

pub const Bundle = struct {
    source: []u8,
    types: []u8,
    pub fn deinit(self: Bundle, allocator: std.mem.Allocator) void {
        allocator.free(self.source);
        allocator.free(self.types);
    }
};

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

test "DX-144: classifyFacadeError preserves non-OOM internal errors" {
    try std.testing.expectEqual(FacadeErrorKind.out_of_memory, classifyFacadeError(error.OutOfMemory));
    try std.testing.expectEqual(FacadeErrorKind.internal_overflow, classifyFacadeError(error.TableFull));
    try std.testing.expectEqual(FacadeErrorKind.internal_overflow, classifyFacadeError(error.Overflow));
    try std.testing.expectEqual(FacadeErrorKind.internal_overflow, classifyFacadeError(error.IntegerOverflow));
    try std.testing.expectEqual(FacadeErrorKind.internal_overflow, classifyFacadeError(error.InternalOverflow));
    try std.testing.expectEqual(FacadeErrorKind.internal_error, classifyFacadeError(error.IndexOutOfBounds));
}
