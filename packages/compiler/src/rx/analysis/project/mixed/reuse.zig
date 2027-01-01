//! Reuses the modules of an earlier analysis (see `../history.zig`). While every module so far appended the same
//! rows as before, the tables stay aligned with the earlier ones, and a module whose source is unchanged and whose
//! dependencies were all reused copies its earlier rows. Once a module diverges, early-cutoff digests and linear
//! relocation reuse later unchanged modules whose dependency interfaces stayed identical.
const std = @import("std");
const rx = @import("rx");
const zx = @import("zx");
const ir = zx.ir;
const State = @import("state.zig");
const history = @import("../history.zig");
const project = @import("frontend").project;
const Self = @This();
pub const Prefix = HistoryReplay.Borrowed;

const no_map: u32 = std.math.maxInt(u32);

record: ?*history.History,
previous: ?*const history.Retained = null,
derived: history.Frame,
aligned: bool = false,
prefix: ?*const Prefix = null,
/// Modules whose rows or link differ from the earlier ones, or that depend on such a module.
redone: []bool = &.{},
digests: history.SourceDigests = .{},
boundaries: []history.Checkpoint = &.{},
cutoff_enabled: bool = false,
interface_digests: [][32]u8 = &.{},
interface_changed: []bool = &.{},
local_to_global_type: []u32 = &.{},
local_to_global_func: []u32 = &.{},
pub fn begin(state: *State, cache: *const project.ParseCache, record: ?*history.History, derived: history.Frame, sources: []const project.Source, prefix: *Prefix) @import("rx").HostError!Self {
    const owner = record orelse return .{ .record = null, .derived = derived };
    const count = state.graph.modules.len;
    const previous = if (owner.previous) |*value| value else null;

    var self = Self{
        .record = record,
        .previous = previous,
        .derived = derived,
        .redone = try state.allocator.alloc(bool, count),
        .digests = try history.DigestPublication.collect(state.allocator, cache, &state.graph, sources, owner.rx_digests, if (owner.bodies_only) previous else null),
        .boundaries = try state.allocator.alloc(history.Checkpoint, state.graph.order.len + 1),
        .interface_digests = try state.allocator.alloc([32]u8, count),
        .interface_changed = try state.allocator.alloc(bool, count),
    };

    @memset(self.redone, false);
    @memset(self.interface_changed, true);

    self.aligned = try self.boundaries[0].start(state, previous, &owner.shape);

    if (self.aligned) {
        for (previous.?.finished.generator_modules) |gm| {
            if (gm != null) {
                self.aligned = false;

                break;
            }
        }
    }

    if (self.aligned) {
        prefix.init(state, &derived, previous.?, self.digests, self.redone);

        self.prefix = prefix;

        if (previous.?.interface_digests.len == count) {
            self.cutoff_enabled = true;
            self.local_to_global_type = try state.allocator.alloc(u32, previous.?.types.count());
            self.local_to_global_func = try state.allocator.alloc(u32, previous.?.functions.count());

            @memset(self.local_to_global_type, no_map);
            @memset(self.local_to_global_func, no_map);

            for (0..@min(self.boundaries[0].words[0], self.local_to_global_type.len)) |t| self.local_to_global_type[t] = @intCast(t);
            for (0..@min(self.boundaries[0].words[history.Checkpoint.function_slot], self.local_to_global_func.len)) |f| self.local_to_global_func[f] = @intCast(f);
        }
    }

    return self;
}

/// Restores the reusable prefix of the current window and returns the next position to analyze.
pub fn reuse(self: *Self, state: *State, first: usize, limit: usize) @import("rx").HostError!usize {
    const previous = self.previous orelse return first;

    if (first >= limit) return first;

    if (self.aligned) {
        const end = try self.prefix.?.replay(state, previous, self.boundaries, first, limit, &self.record.?.reused);

        if (self.cutoff_enabled and end > first) {
            for (self.boundaries[first].words[0]..self.boundaries[end].words[0]) |t| self.local_to_global_type[t] = @intCast(t);
            for (self.boundaries[first].words[history.Checkpoint.function_slot]..self.boundaries[end].words[history.Checkpoint.function_slot]) |f| self.local_to_global_func[f] = @intCast(f);

            for (state.graph.order[first..end]) |idx| {
                self.interface_digests[idx] = previous.interface_digests[idx];
                self.interface_changed[idx] = false;
            }
        }

        return end;
    }

    return if (self.cutoff_enabled) self.relocateWindow(state, first, limit) else first;
}

/// Records the new module, alignment, and early-cutoff digest in a single RX workflow call.
pub fn analyzed(self: *Self, state: *State, index: usize, position: usize) @import("rx").HostError!void {
    const owner = self.record orelse return;
    const rule = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxMixedHistoryRecord", "rx_mixed_history_record");
    const Input = rule.ValueInput;
    const CaptureField = @FieldType(Input, "capture");
    const Capture = zx.facade.DerefOne(CaptureField);
    const TargetField = @FieldType(Input, "target");
    const AnalysisOptChild = @typeInfo(@FieldType(Input, "analysis")).optional.child;
    const Analysis = zx.facade.DerefOne(AnalysisOptChild);
    const SurfacesOptChild = @typeInfo(@FieldType(Analysis, "surfaces")).optional.child;
    const Surfaces = zx.facade.DerefOne(SurfacesOptChild);
    const CutoffField = @FieldType(Input, "cutoff");
    const Cutoff = zx.facade.DerefOne(CutoffField);
    const PrevOptChild = @typeInfo(@FieldType(Cutoff, "previous")).optional.child;
    const PrevAbi = zx.facade.DerefOne(PrevOptChild);
    const SurfOptChild = @typeInfo(@FieldType(Cutoff, "surface")).optional.child;
    const SurfAbi = zx.facade.DerefOne(SurfOptChild);
    const TypeField = @FieldType(Cutoff, "types");
    const TypeAbi = zx.facade.DerefOne(TypeField);
    const Checkpoint = history.Checkpoint;
    const CaptureTablesField = @FieldType(Capture, "tables");
    const CaptureExtentField = @FieldType(Capture, "extent");
    const Columns = Checkpoint.Tables(zx.facade.DerefOne(CaptureTablesField));
    const live = Columns.init(state.types.items.view(), state.types.origins.items.view());
    const live_view = live.view();
    const extent_val = Checkpoint.extent(zx.facade.DerefOne(CaptureExtentField), state);
    const saved = if (self.aligned) self.previous else null;
    const retained = if (saved) |previous| Columns.init(previous.types, previous.origins) else undefined;
    const retained_view = if (saved != null) retained.view() else undefined;
    const capture: Capture = .{ .tables = live_view, .extent = extent_val };
    const prefix = self.prefix;
    var sides: [2]zx.facade.DerefOne(@FieldType(Surfaces, "left")) = undefined;
    const surface = if (saved) |previous| State.historySurfaces(Surfaces, &state.finished, &previous.finished, index, &sides) else null;
    const cur_types, const fns, const prev = .{ ir.TypeTable.borrow(TypeAbi, state.types.items.view()), state.functions.view(), if (self.cutoff_enabled) self.previous else null };
    const cur_surf: SurfAbi = if (state.finished.present[index]) .{ .bytes = std.mem.asBytes(&state.finished.surfaces[index]), .function = state.finished.functions[index] } else undefined;
    const prev_types = if (prev) |p| ir.TypeTable.borrow(TypeAbi, p.types) else undefined;
    const prev_surf: SurfAbi = if (prev) |p| (if (p.finished.present[index]) .{ .bytes = std.mem.asBytes(&p.finished.surfaces[index]), .function = p.finished.functions[index] } else undefined) else undefined;
    const prev_arg: PrevAbi = if (prev) |p| .{ .digest = &p.interface_digests[index], .present = p.finished.present[index], .surface = if (p.finished.present[index]) prev_surf else null, .types = prev_types, .type_map_len = self.local_to_global_type.len, .func_map_len = self.local_to_global_func.len, .type_map = self.local_to_global_type } else undefined;
    var local = std.heap.ArenaAllocator.init(state.scratch.child_allocator);

    defer local.deinit();

    var buffer: [1024]u8 = undefined;
    var scratch = std.heap.BufferFirstAllocator.init(&buffer, local.allocator());
    const target_val: zx.facade.DerefOne(TargetField) = .{ .analyzed = owner.analyzed, .aligned = self.aligned };
    const AnalysisEarlierField = @FieldType(Analysis, "earlier");
    const AnalysisEarlier = zx.facade.DerefOne(AnalysisEarlierField);
    const AnalysisDepsField = @FieldType(Analysis, "dependencies");
    const AnalysisFnsField = @FieldType(Analysis, "functions");
    const analysis_earlier: AnalysisEarlier = if (saved != null) .{ .tables = retained_view, .words = zx.columns.pointer(@FieldType(AnalysisEarlier, "words"), @as(*const zx.memory.ReadColumn, &prefix.?.checkpoint_words)), .stride = prefix.?.boundaries.stride } else undefined;
    const analysis_deps: zx.facade.DerefOne(AnalysisDepsField) = if (saved != null) .{ .dependencies = prefix.?.dependencies.targets, .redone = self.redone, .first = prefix.?.dependencies.starts[index], .end = prefix.?.dependencies.ends[index] } else undefined;
    const analysis_fns = if (saved) |previous| @import("frontend").compare_ir.range(zx.facade.DerefOne(AnalysisFnsField), &previous.functions, &state.functions, 0, 0) else undefined;

    const analysis_val: Analysis = if (saved != null) .{
        .earlier = analysis_earlier,
        .dependencies = analysis_deps,
        .compiled_dependency = state.graph.modules.items(.compiled_dependency)[index],
        .store = state.graph.sources.at(index) == .store,
        .functions = analysis_fns,
        .surfaces = surface,
    } else undefined;

    const CutoffFnsField = @FieldType(Cutoff, "functions");
    const cutoff_fns: zx.facade.DerefOne(CutoffFnsField) = .{ .files = fns.files, .input_types = fns.input_types, .output_types = fns.output_types, .ownership = std.mem.sliceAsBytes(fns.ownership), .store_modes = std.mem.sliceAsBytes(fns.store_modes), .externals = fns.externals, .external_modules = fns.external.modules, .external_exports = fns.external.exports };

    const cutoff_val: Cutoff = .{
        .present = state.finished.present[index],
        .surface = if (state.finished.present[index]) cur_surf else null,
        .layout = State.surfaceLayout(@FieldType(Cutoff, "layout")),
        .initializers = State.initializerLayout(@FieldType(Cutoff, "initializers")),
        .types = cur_types,
        .functions = cutoff_fns,
        .previous = if (prev != null) prev_arg else null,
    };

    const result = rule.executeCanonical(scratch.allocator(), .{
        .capture = capture,
        .target = target_val,
        .position = position,
        .first = self.boundaries[position].words[Checkpoint.function_slot],
        .analysis = if (saved != null) analysis_val else null,
        .cutoff = cutoff_val,
    }) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Overflow => return error.InternalOverflow,
        else => unreachable,
    };

    self.boundaries[position + 1].publish(result.checkpoint);

    owner.analyzed = @intCast(result.recorded.analyzed);
    self.redone[index] = result.recorded.redone;
    self.aligned = result.recorded.aligned;

    @memcpy(&self.interface_digests[index], result.cutoff.digest[0..32]);

    self.interface_changed[index] = result.cutoff.changed;

    for (result.cutoff.type_pairs) |p| self.local_to_global_type[p.old_id] = p.new_id;
    for (result.cutoff.func_pairs) |p| self.local_to_global_func[p.old_id] = p.new_id;
}

fn relocateWindow(self: *Self, state: *State, first: usize, limit: usize) @import("rx").HostError!usize {
    const prev, const prefix = .{ self.previous orelse return first, self.prefix orelse return first };
    const rule = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxMixedRelocatePlan", "rx_mixed_relocate_plan");
    const Input = rule.ValueInput;
    const BodyField = @FieldType(Input, "body_layout");
    const BodyAbi = zx.facade.DerefOne(BodyField);
    const PrevTypesField = @FieldType(Input, "prev_types");
    const ExtentsField = @FieldType(Input, "extents");
    const prev_types = ir.TypeTable.borrow(zx.facade.DerefOne(PrevTypesField), prev.types);
    const order = zx.memory.borrowReadColumn(usize, "value", std.mem.bytesAsSlice(history.Word, std.mem.sliceAsBytes(state.graph.order)));
    const alloc = state.allocator;
    const edges, const ps = .{ prefix.dependencies, prev.derived.dependencies.sources };

    const body_layout_val = comptime BodyAbi{
        .pointer_size = @sizeOf(*const ir.SymbolTable),
        .symbol_size = @sizeOf(ir.SymbolTable),
        .symbol_types = @offsetOf(ir.SymbolTable, "types"),
        .expr_size = @sizeOf(ir.ExpressionTable),
        .expr_kinds = @offsetOf(ir.ExpressionTable, "kinds"),
        .expr_lhs = @offsetOf(ir.ExpressionTable, "lhs"),
        .expr_types = @offsetOf(ir.ExpressionTable, "types"),
        .expr_extra = @offsetOf(ir.ExpressionTable, "extra"),
        .call_kind = @backingInt(@as(std.meta.Elem(@FieldType(ir.ExpressionTable, "kinds")), .Call)),
        .contract_size = @sizeOf(ir.ContractTable),
        .contract_symbols = @offsetOf(ir.ContractTable, "symbols"),
        .contract_expressions = @offsetOf(ir.ContractTable, "expressions"),
        .store_size = @sizeOf(ir.StoreTable),
        .store_types = @offsetOf(ir.StoreTable, "types"),
        .fn_symbols = @offsetOf(ir.FunctionTable, "symbols"),
        .fn_expressions = @offsetOf(ir.FunctionTable, "expressions"),
        .fn_contracts = @offsetOf(ir.FunctionTable, "contracts"),
        .fn_stores = @offsetOf(ir.FunctionTable, "stores"),
        .little_endian = @import("builtin").target.cpu.arch.endian() == .little,
    };

    const extents_val: zx.facade.DerefOne(ExtentsField) = .{ .types_count = @intCast(state.types.items.count()), .children_count = @intCast(state.types.items.children.items.len), .fields_count = @intCast(state.types.items.field_types.items.len), .names_count = @intCast(state.types.items.names.items.len), .functions_count = @intCast(state.functions.count()), .origins_count = state.types.origins.items.ids.items.len, .verified = state.verified, .native_modules_count = state.native_modules.count(), .initializers_count = state.initializers.items.len, .libraries_count = state.libraries.count() };

    const plan = rule.executeCanonical(alloc, .{
        .first = first,
        .limit = limit,
        .order = zx.columns.pointer(@FieldType(Input, "order"), &order),
        .entry = state.graph.entry,
        .compiled_dependencies = state.graph.modules.items(.compiled_dependency),
        .zx_count = state.graph.sources.zx_count,
        .rx_end = state.graph.sources.rx_end,
        .prev_zx_count = ps.zx_count,
        .prev_rx_end = ps.rx_end,
        .has_signatures = prefix.history.signatures != null,
        .dep_targets = edges.targets,
        .dep_starts = edges.starts,
        .dep_ends = edges.ends,
        .interface_changed = self.interface_changed,
        .prev_finished_present = prev.finished.present,
        .prev_digest_present = prev.digests.present,
        .curr_digest_present = self.digests.present,
        .prev_digest_data = prev.digests.data,
        .curr_digest_data = self.digests.data,
        .boundary_words = zx.columns.pointer(@FieldType(Input, "boundary_words"), @as(*const zx.memory.ReadColumn, &prefix.checkpoint_words)),
        .boundary_stride = history.Checkpoint.stride,
        .origin_offset = history.Checkpoint.type_count,
        .func_offset = history.Checkpoint.function_slot,
        .extents = extents_val,
        .type_map = self.local_to_global_type,
        .func_map = self.local_to_global_func,
        .prev_types = prev_types,
        .prev_origin_ids = prev.origins.ids,
        .prev_fn_bytes = std.mem.asBytes(&prev.functions),
        .prev_fn_input_types = prev.functions.input_types,
        .prev_fn_output_types = prev.functions.output_types,
        .prev_fn_externals = prev.functions.externals,
        .prev_fn_external_modules = prev.functions.external.modules,
        .prev_surfaces_bytes = std.mem.sliceAsBytes(prev.finished.surfaces),
        .prev_surface_stride = @sizeOf(@TypeOf(prev.finished.surfaces[0])),
        .prev_finished_functions = prev.finished.functions,
        .surface_layout = State.surfaceLayout(@FieldType(Input, "surface_layout")),
        .initializer_layout = State.initializerLayout(@FieldType(Input, "initializer_layout")),
        .body_layout = body_layout_val,
    }) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Overflow => return error.InternalOverflow,
        else => unreachable,
    };

    const prev_type_count = state.types.items.count();

    for (plan.items) |item| {
        const pos: usize, const idx: usize = .{ @intCast(item.pos), @intCast(item.index) };
        const t0: usize, const t1: usize, const o0: usize, const o1: usize, const f0: usize, const f1: usize = .{ @intCast(item.t0), @intCast(item.t1), @intCast(item.o0), @intCast(item.o1), @intCast(item.f0), @intCast(item.f1) };

        @memcpy(self.local_to_global_type[t0..t1], item.type_ids);
        @memcpy(self.local_to_global_func[f0..f1], item.function_ids);
        inline for (@typeInfo(ir.TypeStorage).@"struct".field_names) |name| try @field(state.types.items, name).appendSlice(alloc, @field(item.types, name));

        try state.types.origins.items.ids.appendSlice(alloc, item.origin_ids);

        inline for (.{ "kinds", "owners", "members", "names" }) |name| try @field(state.types.origins.items, name).appendSlice(alloc, @field(prev.origins, name)[o0..o1]);

        for (f0..f1, item.functions) |fid, rf| {
            var f = prev.functions.at(fid);
            f.input_type, f.output_type, f.symbols.types, f.expressions.types, f.expressions.extra, f.stores.types = .{ @fromBackingInt(rf.input_type), @fromBackingInt(rf.output_type), rf.symbol_types, rf.expr_types, rf.expr_extra, rf.store_types };
            const syms, const exprs = .{ try alloc.alloc(ir.SymbolTable, rf.contracts.len), try alloc.alloc(ir.ExpressionTable, rf.contracts.len) };

            for (f.contracts.symbols, f.contracts.expressions, rf.contracts, syms, exprs) |cs, ce, rc, *ds, *de| {
                ds.* = cs;
                ds.types = rc.symbol_types;
                de.* = ce;
                de.types = rc.expr_types;
                de.extra = rc.expr_extra;
            }

            f.contracts.symbols, f.contracts.expressions = .{ syms, exprs };

            try state.functions.append(alloc, f);
            if (std.mem.indexOfScalar(u32, prev.effect_fn_ids, @intCast(fid)) != null) try state.effect_fn_ids.append(alloc, @intCast(state.functions.count() - 1));
        }

        var s = prev.finished.surfaces[idx];
        const rs = item.surface;
        s.input_type, s.output_type = .{ @fromBackingInt(rs.input_type), @fromBackingInt(rs.output_type) };

        const ex = try alloc.dupe(ir.Export, s.exports);

        for (ex, rs.export_types) |*e, t| e.type_id = @fromBackingInt(t);

        const ce = try alloc.dupe(ir.Constant, s.constant_exports);

        for (ce, rs.constant_types) |*c, t| c.type_id = @fromBackingInt(t);

        const si = try alloc.dupe(@TypeOf(s.store_initializers[0]), s.store_initializers);

        for (si, rs.initializer_fns) |*x, fn_id| x.function = @fromBackingInt(fn_id);

        const mb = try alloc.dupe(@TypeOf(s.members[0]), s.members);

        for (mb, rs.members) |*m, rm| {
            m.id = if (rm.id) |v| @fromBackingInt(v) else null;
            m.input_type = if (rm.input_type) |v| @fromBackingInt(v) else null;
            m.output_type = if (rm.output_type) |v| @fromBackingInt(v) else null;
        }

        s.exports, s.constant_exports, s.store_initializers, s.members = .{ ex, ce, si, mb };
        state.finished.surfaces[idx], state.finished.functions[idx], state.finished.present[idx], self.interface_digests[idx], self.interface_changed[idx] = .{ s, item.finished_function, true, prev.interface_digests[idx], false };

        self.boundaries[pos + 1].publish(item.checkpoint);
    }

    if (state.types.items.count() > prev_type_count) state.noteTypesAppended();

    state.verified = @intCast(plan.verified);
    self.record.?.reused += plan.items.len;

    return @intCast(plan.end_pos);
}

/// Leaves this analysis for the next one.
pub fn finish(self: *const Self, state: *const State, selected: []const @import("rx").ModuleSource, sources: []const project.Source) void {
    const owner = self.record orelse return;

    owner.next = .{ .frame = owner.frame, .shape = owner.shape, .modules = selected, .sources = sources, .derived = self.derived, .digests = self.digests, .boundaries = self.boundaries, .finished = state.finished, .interface_digests = self.interface_digests, .types = state.types.items.view(), .origins = state.types.origins.items.view(), .functions = state.functions.view(), .effect_fn_ids = state.effect_fn_ids.items };
}

const HistoryReplay = struct {
    const Module = @import("rx").ModuleSource;
    const Transfer = zx.memory.column_transfer;
    const Checkpoint = history.Checkpoint;
    const rule = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxMixedHistoryReplay", "rx_mixed_history_replay");
    const WindowField = @FieldType(rule.ValueInput, "window");
    const Window = zx.facade.DerefOne(WindowField);
    const HistoryField = @FieldType(Window, "history");
    pub const ScanHistory = zx.facade.DerefOne(HistoryField);
    const function_count = ir.FunctionStorage.hot_fields.len;
    const StoresOptChild = @typeInfo(@FieldType(ScanHistory, "stores")).optional.child;
    const Stores = zx.facade.DerefOne(StoresOptChild);
    const SigOptChild = @typeInfo(@FieldType(ScanHistory, "signatures")).optional.child;
    const SignaturePair = zx.facade.DerefOne(SigOptChild);
    const SignatureView = zx.facade.DerefOne(@FieldType(SignaturePair, "earlier"));

    pub const Borrowed = struct {
        dependencies: zx.facade.DerefOne(@FieldType(ScanHistory, "dependencies")),
        earlier: zx.facade.DerefOne(@FieldType(ScanHistory, "earlier")),
        current: zx.facade.DerefOne(@FieldType(ScanHistory, "current")),
        boundaries: zx.facade.DerefOne(@FieldType(ScanHistory, "boundaries")),
        checkpoint_words: zx.memory.ReadColumn,
        previous_sources: zx.facade.DerefOne(@FieldType(ScanHistory, "previous_sources")),
        earlier_view: SignatureView,
        current_view: SignatureView,
        signatures: SignaturePair,
        stores: Stores,
        history: ScanHistory,
        pub fn init(self: *Borrowed, state: *State, current: *const history.Frame, previous: *const history.Retained, digests: history.SourceDigests, redone: []const bool) void {
            const graph, const edges, const earlier = .{ &state.graph, state.graph.source_dependencies.?, &previous.derived };

            self.* = .{
                .dependencies = .{ .compiled = graph.modules.items(.compiled_dependency), .starts = edges.starts, .ends = edges.ends, .targets = edges.targets, .redone = redone },
                .earlier = .{ .data = previous.digests.data, .present = previous.digests.present },
                .current = .{ .data = digests.data, .present = digests.present },
                .checkpoint_words = zx.memory.borrowReadColumn(usize, "value", std.mem.bytesAsSlice(history.Word, std.mem.sliceAsBytes(previous.boundaries))),
                .boundaries = undefined,
                .previous_sources = .{ .zx_count = earlier.dependencies.sources.zx_count, .rx_end = earlier.dependencies.sources.rx_end },
                .earlier_view = undefined,
                .current_view = undefined,
                .signatures = undefined,
                .stores = undefined,
                .history = undefined,
            };

            self.boundaries = .{ .words = zx.columns.pointer(@FieldType(@TypeOf(self.boundaries), "words"), @as(*const zx.memory.ReadColumn, &self.checkpoint_words)), .stride = Checkpoint.stride, .functions_offset = Checkpoint.function_slot };

            const shared = self.previous_sources.zx_count == graph.sources.zx_count and earlier.resolved.inputs.ptr == current.resolved.inputs.ptr and earlier.resolved.inputs.len == current.resolved.inputs.len;

            if (!shared) {
                self.earlier_view = signatureColumns(&earlier.resolved);
                self.current_view = signatureColumns(&current.resolved);
                self.signatures = .{ .earlier = self.earlier_view, .current = self.current_view };
            }

            const shared_stores = self.previous_sources.rx_end == graph.sources.rx_end and earlier.stores.ptr == current.stores.ptr and earlier.stores.len == current.stores.len;

            if (!shared_stores) {
                const StoreLayoutField = @FieldType(Stores, "layout");
                const store_layout = comptime rx.astLayout(zx.facade.DerefOne(StoreLayoutField));

                self.stores = .{ .earlier = std.mem.sliceAsBytes(earlier.stores), .current = std.mem.sliceAsBytes(current.stores), .width = @sizeOf(Module), .node_offset = @offsetOf(Module, "node"), .layout = store_layout };
            }

            self.history = .{
                .previous_sources = self.previous_sources,
                .signatures = if (shared) null else self.signatures,
                .stores = if (shared_stores) null else self.stores,
                .dependencies = self.dependencies,
                .earlier = self.earlier,
                .current = self.current,
                .boundaries = self.boundaries,
            };
        }
        pub fn replay(prefix: *const Borrowed, state: *State, previous: *const history.Retained, boundaries: []Checkpoint, first: usize, end: usize, reused: *usize) @import("rx").HostError!usize {
            const graph = &state.graph;
            const order = zx.memory.borrowReadColumn(usize, "value", std.mem.bytesAsSlice(history.Word, std.mem.sliceAsBytes(graph.order)));
            var arena = std.heap.ArenaAllocator.init(state.scratch.child_allocator);

            defer arena.deinit();

            var buffer: [2048]u8 = undefined;
            var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());
            const SourcesField = @FieldType(Window, "sources");
            const PubField = @FieldType(rule.ValueInput, "publication");
            const sources_val: zx.facade.DerefOne(SourcesField) = .{ .zx_count = graph.sources.zx_count, .rx_end = graph.sources.rx_end };
            const window_val: Window = .{ .order = zx.columns.pointer(@FieldType(Window, "order"), &order), .first = first, .end = end, .entry = graph.entry, .sources = sources_val, .history = prefix.history };
            const pub_val: zx.facade.DerefOne(PubField) = .{ .available = previous.finished.present, .reused_before = reused.* };

            const result = rule.executeCanonical(scratch.allocator(), .{
                .window = window_val,
                .origin_offset = Checkpoint.type_count,
                .function_columns = function_count,
                .publication = pub_val,
            }) catch |err| switch (@as(anyerror, err)) {
                error.OutOfMemory => return error.OutOfMemory,
                error.Overflow => return error.InternalOverflow,
                else => unreachable,
            };

            if (result.publication) |publication| {
                var transfers: [Checkpoint.function_slot + function_count]Transfer.Column = undefined;
                const selected = transfers[0..result.ranges.len];

                for (result.ranges, selected) |range, *column| {
                    column.* = switch (range.table) {
                        .Types => bindColumn(&state.types.items, previous.types, range.column),
                        .Origins => bindColumn(&state.types.origins.items, previous.origins, range.column),
                        .Functions => bindColumn(&state.functions, previous.functions, range.column),
                    };

                    _ = try column.reserve(state.allocator, @intCast(range.count));
                }

                const prev_types = state.types.items.count();
                const prev_fn_count = state.functions.count();

                for (result.ranges, selected) |range, column| column.appendBorrowed(@intCast(range.first), @intCast(range.count));
                if (state.types.items.count() > prev_types) state.noteTypesAppended();

                for (state.functions.externals.items[prev_fn_count..]) |*slot| {
                    if (slot.*) |old_ext| {
                        slot.* = try state.functions.external.append(state.allocator, previous.functions.external.at(old_ext));
                    }
                }

                const new_fn_count = state.functions.count();

                for (previous.effect_fn_ids) |eid| {
                    if (eid >= prev_fn_count and eid < new_fn_count) try state.effect_fn_ids.append(state.allocator, eid);
                }

                for (publication.modules) |module| {
                    copySpan(state.finished.present, previous.finished.present, module.present);

                    if (module.surfaces) |span| copySpan(state.finished.surfaces, previous.finished.surfaces, span);
                    if (module.functions) |span| copySpan(state.finished.functions, previous.finished.functions, span);
                }

                copySpan(boundaries, previous.boundaries, publication.checkpoints);

                state.verified = @intCast(publication.counters.verified);
                reused.* = @intCast(publication.counters.reused);
            }

            return @intCast(result.position);
        }
    };
    fn bindColumn(target: anytype, source: anytype, column: u64) Transfer.Column {
        const Target = std.meta.Child(@TypeOf(target));

        if (comptime Target == ir.FunctionStorage) {
            return switch (column) {
                inline 0...ir.FunctionStorage.hot_fields.len - 1 => |i| Transfer.bind(&@field(target, ir.FunctionStorage.hot_fields[i]), @field(source, ir.FunctionStorage.hot_fields[i]), false, true),
                else => unreachable,
            };
        }

        const names = @typeInfo(Target).@"struct".field_names;

        return switch (column) {
            inline 0...names.len - 1 => |i| Transfer.bind(&@field(target, names[i]), @field(source, names[i]), false, true),
            else => unreachable,
        };
    }

    fn signatureColumns(table: *const @import("../signatures.zig").Table) SignatureView {
        return .{ .inputs = table.inputs, .outputs = table.outputs, .binding_ends = table.binding_ends, .task_ends = table.task_ends, .names = table.names, .bindings = std.mem.sliceAsBytes(table.binding_types), .tasks = std.mem.sliceAsBytes(table.task_types) };
    }
    fn copySpan(current: anytype, earlier: anytype, span: anytype) void {
        @memmove(current[@intCast(span.first)..@intCast(span.end)], earlier[@intCast(span.first)..@intCast(span.end)]);
    }
};
