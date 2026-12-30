//! Analyzes the ZX bodies and lowers the RX modules of one run of the dependency order on all cores before the run is
//! linked. Modules of one depth depend on none of each other, so each reads the shared tables as the run found them,
//! and linking still follows the order: the type merge maps a type a module made to the same type an earlier module of
//! the run added. A module this skips, whose analysis fails, or whose tables changed in ways the link cannot account
//! for is analyzed at its turn.
const std = @import("std");
const frontend = @import("frontend");
const rx = @import("rx");
const zx = @import("zx");
const State = @import("state.zig");
const Reuse = @import("reuse.zig");
const Zx = @import("zx.zig");
const Body = @import("../mixed.zig").Body;
const Callees = @import("zx.zig").Callees;
const Compilation = @import("../../module_compile.zig");
const History = @import("../history.zig");
const Frame = History.Frame;
const Inputs = @import("../prepare.zig").CallInputs;
const Self = @This();
const Diagnostic = @import("../../call/target.zig").Diagnostic;
const capability_enum_member = "#capability";
const capability_method_prefix = "__zx_cap_";
const capability_tag_prefix = "#__zx_cap_";
pub const Window = struct { first: usize, end: usize };

arena_backing: SyncedAllocator = undefined,
arenas: []zx.Arena = &.{},
zx_scratches: []zx.Arena = &.{},
check_scratches: []zx.Arena = &.{},
peak_arenas: usize = 0,
peak_zx_scratches: usize = 0,
top_zx_bytes: usize = 0,
top_zx_path: []const u8 = "",

peak_check_scratches: usize = 0,
peak_bindings: usize = 0,
/// Holds the prepared bindings of the current run.
bindings: std.heap.ArenaAllocator,
collect_scratch: std.heap.ArenaAllocator,
cache: ?*frontend.project.ParseCache = null,
items: std.MultiArrayList(Item) = .empty,
const Item = struct {
    position: u64,
    result: Result,
};

const PreparedZX = struct {
    prepared: Zx.Prepared,
    outcome: ?Zx.Outcome = null,
    fn release(self: *PreparedZX) void {
        self.outcome = null;
    }
};

const Result = union(enum) {
    zx: PreparedZX,
    rx: struct { options: Compilation.Options, type_epoch: usize, value: ?Compilation.Value = null },
};

const SyncedAllocator = struct {
    child: std.mem.Allocator,
    lock: std.atomic.Value(bool) = .init(false),
    fn acquire(self: *@This()) void {
        while (self.lock.cmpxchgWeak(false, true, .acquire, .monotonic) != null) std.atomic.spinLoopHint();
    }

    fn release(self: *@This()) void {
        self.lock.store(false, .release);
    }

    const vtable = std.mem.Allocator.VTable{ .alloc = alloc, .resize = resize, .remap = remap, .free = free };

    fn allocator(self: *@This()) std.mem.Allocator {
        return .{ .ptr = self, .vtable = &vtable };
    }
    fn alloc(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, addr: usize) ?[*]u8 {
        const self: *@This() = @ptrCast(@alignCast(ctx));

        self.acquire();
        defer self.release();

        return self.child.rawAlloc(len, alignment, addr);
    }
    fn resize(ctx: *anyopaque, buf: []u8, alignment: std.mem.Alignment, len: usize, addr: usize) bool {
        const self: *@This() = @ptrCast(@alignCast(ctx));

        self.acquire();
        defer self.release();

        return self.child.rawResize(buf, alignment, len, addr);
    }
    fn remap(ctx: *anyopaque, buf: []u8, alignment: std.mem.Alignment, len: usize, addr: usize) ?[*]u8 {
        const self: *@This() = @ptrCast(@alignCast(ctx));

        self.acquire();
        defer self.release();

        return self.child.rawRemap(buf, alignment, len, addr);
    }
    fn free(ctx: *anyopaque, buf: []u8, alignment: std.mem.Alignment, addr: usize) void {
        const self: *@This() = @ptrCast(@alignCast(ctx));

        self.acquire();
        defer self.release();
        self.child.rawFree(buf, alignment, addr);
    }
};

fn initArenas(self: *Self, allocator: std.mem.Allocator, workers: usize, backing: std.mem.Allocator) std.mem.Allocator.Error!void {
    if (self.arenas.len != 0) return;

    const arenas = try allocator.alloc(zx.Arena, workers);
    const zx_scratches = try allocator.alloc(zx.Arena, workers);
    const check_scratches = try allocator.alloc(zx.Arena, workers);
    const use_direct = backing.vtable == std.heap.smp_allocator.vtable or backing.vtable == std.heap.page_allocator.vtable;

    if (!use_direct) self.arena_backing = .{ .child = backing };

    const arena_alloc = if (use_direct) backing else self.arena_backing.allocator();

    for (arenas, zx_scratches, check_scratches) |*arena, *zx_scratch, *check_scratch| {
        arena.* = zx.Arena.init(arena_alloc);
        zx_scratch.* = zx.Arena.init(std.heap.page_allocator);
        check_scratch.* = zx.Arena.init(std.heap.page_allocator);
    }

    self.arenas = arenas;
    self.zx_scratches = zx_scratches;
    self.check_scratches = check_scratches;
}

pub fn deinit(self: *Self) void {
    self.clearResults();
    self.items.deinit(self.bindings.child_allocator);

    for (self.arenas) |*arena| arena.deinit();
    for (self.zx_scratches) |*scratch| scratch.deinit();
    for (self.check_scratches) |*scratch| scratch.deinit();

    self.bindings.deinit();
    self.collect_scratch.deinit();
}

pub fn samplePeaks(self: *Self) void {
    var arenas: usize = 0;

    for (self.arenas) |*arena| arenas += arena.queryCapacity();

    self.peak_arenas = @max(self.peak_arenas, arenas);
    self.peak_bindings = @max(self.peak_bindings, self.bindings.queryCapacity());
}

pub fn releaseWindow(self: *Self) void {
    self.clearResults();

    if (zx.profile.isEnabled()) self.samplePeaks();
    for (self.arenas) |*arena| arena.reset(0);
    for (self.check_scratches) |*scratch| scratch.reset(0);
    for (self.zx_scratches) |*scratch| scratch.reset(0);

    _ = self.bindings.reset(.free_all);
    _ = self.collect_scratch.reset(.free_all);
}

fn clearResults(self: *Self) void {
    for (self.items.items(.result)) |*result| {
        if (result.* == .zx) result.zx.release();
    }

    self.items.clearRetainingCapacity();
}

fn resetBindings(self: *Self) void {
    _ = self.bindings.reset(.{ .retain_with_limit = 256 << 10 });
}

/// Analyzes a bounded prefix of the run and returns its module count. Runs below the parallel minimum are left to
/// their turn; only successfully prepared modules consume the batch's parallel slots.
pub fn analyze(self: *Self, state: *State, cache: *frontend.project.ParseCache, sources: []const frontend.project.Source, derived: Frame, reuse: *const Reuse, window: Window, arguments: *const Inputs) @import("rx").HostError!usize {
    const owner = state.owner;

    defer state.owner = owner;
    self.cache = cache;

    var frame: Preparation = .{ .ahead = self, .state = state, .cache = cache, .sources = sources, .derived = derived, .arguments = arguments };

    return executeWindow(&frame, reuse, window);
}

fn execute(self: *Self, state: *const State, participants: usize) void {
    var work = Work{ .state = state, .results = self.items.items(.result), .arenas = self.arenas, .zx_scratches = self.zx_scratches, .check_scratches = self.check_scratches };

    if (!zx.profile.isEnabled()) return zx.parallel.spread(Work, &work, Work.run, participants);

    var pzx: [64]usize = @splat(0);
    var pchk: [64]usize = @splat(0);
    var paths: [64][]const u8 = undefined;
    work.top_path = paths[0..participants];
    work.peak_zx = pzx[0..participants];
    work.peak_check = pchk[0..participants];

    zx.parallel.spread(Work, &work, Work.run, participants);

    var zx_total: usize = 0;
    var check_total: usize = 0;

    for (work.peak_zx, work.peak_check, 0..) |peak, check, i| {
        zx_total += peak;
        check_total += check;

        if (peak > self.top_zx_bytes) {
            self.top_zx_bytes, self.top_zx_path = .{ peak, work.top_path[i] };
        }
    }

    self.peak_zx_scratches = @max(self.peak_zx_scratches, zx_total);
    self.peak_check_scratches = @max(self.peak_check_scratches, check_total);
}

const Work = struct {
    state: *const State,
    results: []Result,
    arenas: []zx.Arena,
    zx_scratches: []zx.Arena,
    check_scratches: []zx.Arena,
    top_path: [][]const u8 = &.{},
    peak_zx: []usize = &.{},
    peak_check: []usize = &.{},
    next: std.atomic.Value(usize) = .init(0),
    fn run(work: *Work, participant: usize) void {
        const arena = work.arenas[participant].allocator();
        const zx_scratch = &work.zx_scratches[participant];
        const check_scratch = &work.check_scratches[participant];

        while (true) {
            const position = work.next.fetchAdd(1, .monotonic);

            if (position >= work.results.len) return;

            switch (work.results[position]) {
                .zx => |*item| {
                    defer zx_scratch.reset(128 << 10);
                    defer check_scratch.reset(64 << 10);

                    if (Zx.Imports.hasStateHooks(item.prepared.bindings)) {
                        item.outcome = null;
                    } else {
                        item.outcome = Zx.analyze(work.state, arena, check_scratch.allocator(), zx_scratch, false, item.prepared, &.{}) catch null;
                    }

                    if (work.peak_zx.len != 0) {
                        const cap = zx_scratch.queryCapacity();

                        if (cap > work.peak_zx[participant]) work.top_path[participant] = work.state.graph.modules.items(.path)[item.prepared.index];

                        work.peak_zx[participant] = @max(work.peak_zx[participant], cap);
                        work.peak_check[participant] = @max(work.peak_check[participant], check_scratch.queryCapacity());
                    }
                },
                .rx => |*item| item.value = if (item.options.has_context_or_provider) null else (lowerFlow(work.state, arena, item.options) catch null),
            }
        }
    }
};

pub const Preparation = struct {
    ahead: *Self,
    state: *State,
    cache: *frontend.project.ParseCache,
    sources: []const frontend.project.Source,
    derived: Frame,
    arguments: *const Inputs,
    issue: ?Diagnostic = null,
    fn prepareCandidate(self: *Preparation, index: usize, position: u64, is_zx: bool) State.Error!void {
        self.issue = self.state.issue;
        self.state.owner = index;

        const result: Result = if (is_zx)
            .{ .zx = .{ .prepared = try Zx.prepare(self.state, self.ahead.bindings.allocator(), self.cache, self.sources, index, false) } }

        else
            .{ .rx = .{ .options = try self.prepareFlow(index, self.ahead.bindings.allocator(), true), .type_epoch = self.state.type_epoch } };

        try self.ahead.items.append(self.ahead.bindings.child_allocator, .{ .position = position, .result = result });
    }
    pub fn mapFacadeError(err: anyerror) rx.HostError {
        return switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            error.IntegerOverflow, error.Overflow, error.TableFull => error.InternalOverflow,
            else => unreachable,
        };
    }

    pub fn packPlanViews(a: std.mem.Allocator, plan: anytype, comptime ScanUnit: type) std.mem.Allocator.Error!struct { tasks: []ScanUnit, groups: []ScanUnit, sel_starts: []u32, sel_counts: []u32, cases: []ScanUnit } {
        const tasks, const groups = .{ try a.alloc(ScanUnit, plan.tasks.len), try a.alloc(ScanUnit, plan.groups.len) };
        const sel_starts, const sel_counts = .{ try a.alloc(u32, plan.selections.len), try a.alloc(u32, plan.selections.len) };

        for (plan.tasks, tasks) |task, *dst| dst.* = .{ .first = task.body.first, .count = task.body.count };
        for (plan.groups, groups) |group, *dst| dst.* = .{ .first = group.first, .count = group.count };

        var cases: std.ArrayList(ScanUnit) = .empty;

        for (plan.selections, sel_starts, sel_counts) |sel, *s_start, *s_count| {
            s_start.*, s_count.* = .{ @intCast(cases.items.len), @intCast(sel.cases.len) };

            for (sel.cases) |branch| try cases.append(a, .{ .first = branch.body.first, .count = branch.body.count });
        }

        return .{ .tasks = tasks, .groups = groups, .sel_starts = sel_starts, .sel_counts = sel_counts, .cases = cases.items };
    }
    fn findPctxType(state: *const State, fn_id: u32) ?u32 {
        const stores = state.functions.stores.items[fn_id];

        for (stores.paths, stores.types) |path, tid| {
            if (std.mem.eql(u8, path, zx.ir.StoreTable.pctx_self_path)) return tid;
        }

        return null;
    }
    pub fn buildCapDecls(state: *const State, a: std.mem.Allocator, module: @import("../prepare.zig").Module, comptime Decl: type, comptime Member: type) std.mem.Allocator.Error!struct { rewritable: []bool, scopes: []u8, decls: []Decl } {
        const rewritable = try a.alloc(bool, module.calls.len);
        const scopes = try a.alloc(u8, module.calls.len);
        var decls: std.ArrayList(Decl) = .empty;

        for (0..module.calls.len) |c| {
            const disp = module.calls.items(.dispatch)[c];

            rewritable[c] = disp == null and module.calls.items(.setter)[c] == null;
            scopes[c] = if (disp) |d| @intFromEnum(d.provider_scope) else 0;

            if (disp) |d| if (d.provider_capability) |cap| {
                const with_src = d.provider_with_source.?;
                const surface = state.finished.get(with_src).?;
                const ms = surface.members;
                const out_m = try a.alloc(Member, ms.len);

                for (ms, out_m) |m, *dst| dst.* = .{
                    .name = m.name,
                    .fn_id = if (m.id) |fid| @backingInt(fid) else null,
                    .input_type = if (m.input_type) |t| @backingInt(t) else 0,
                    .output_type = if (m.output_type) |t| @backingInt(t) else 0,
                    .context_type = if (m.id) |fid| findPctxType(state, @backingInt(fid)) else null,
                };

                const default_member: ?Member = if (state.finished.function(with_src)) |fid| .{
                    .name = "default",
                    .fn_id = @backingInt(fid),
                    .input_type = @backingInt(surface.input_type),
                    .output_type = @backingInt(surface.output_type),
                    .context_type = findPctxType(state, @backingInt(fid)),
                } else null;

                try decls.append(a, .{
                    .call_idx = @intCast(c),
                    .capability = cap,
                    .members = out_m,
                    .default_member = default_member,
                    .has_args = d.provider_args != null,
                    .args_text = if (d.provider_args) |pa| pa.value else "",
                    .raw_arg = null,
                    .const_arg = null,
                    .pctx_path = null,
                });
            };
        }

        return .{ .rewritable = rewritable, .scopes = scopes, .decls = decls.items };
    }
    pub fn collectKnownCapabilities(state: *const State, a: std.mem.Allocator, sources: []const frontend.project.Source, cache: ?*frontend.project.ParseCache) rx.HostError!struct { caps: []const []const u8, methods: []const []const u8, native_sources: []const []const u8, conflict: ?[]const u8 } {
        var native_sources: std.ArrayList([]const u8) = .empty;
        var registry: CapabilityRegistry = .{};

        defer registry.seen.deinit(a);
        defer registry.seen_methods.deinit(a);
        defer registry.buffer.deinit(a);

        for (0..state.finished.present.len) |i| {
            if (state.finished.get(i)) |surface| {
                for (surface.exports) |exp| {
                    if (isCapabilityType(&state.types.items, exp.type_id)) try registry.addUniqueCap(a, .declaration, exp.name);
                }
            }
        }

        for (0..state.native_modules.count()) |m| {
            for (state.native_modules.type_names.items[m], state.native_modules.type_ids.items[m]) |name, tid| {
                if (isCapabilityType(&state.types.items, @fromBackingInt(tid))) try registry.addUniqueCap(a, .declaration, name);
            }
        }

        for (state.functions.externals.items) |ext_opt| {
            const ext_idx = ext_opt orelse continue;
            const exp = state.functions.external.exports.items[ext_idx] orelse continue;

            if (std.mem.startsWith(u8, exp, capability_method_prefix)) {
                if (std.mem.indexOfPos(u8, exp, capability_method_prefix.len, "__")) |sep| {
                    if (sep > capability_method_prefix.len) {
                        const cap = exp[capability_method_prefix.len..sep];

                        try registry.addUniqueCap(a, .tag, cap);
                        if (sep + 2 < exp.len) try registry.addMethod(a, cap, exp[sep + 2 ..]);
                    }
                }
            }
        }

        for (state.functions.files.items) |file| {
            if (std.mem.indexOf(u8, file, capability_tag_prefix)) |pos| {
                const start = pos + capability_tag_prefix.len;

                if (std.mem.indexOfPos(u8, file, start, "__")) |sep| {
                    if (sep > start) {
                        const cap = file[start..sep];

                        try registry.addUniqueCap(a, .tag, cap);

                        const method_start = sep + 2;

                        if (method_start < file.len) {
                            const end = std.mem.indexOfAnyPos(u8, file, method_start, "@#:") orelse file.len;

                            if (end > method_start) try registry.addMethod(a, cap, file[method_start..end]);
                        }
                    }
                }
            }
        }

        for (frontend.project.standard) |iface| if (std.mem.indexOf(u8, iface.source, "capability") != null) try native_sources.append(a, iface.source);
        for (state.options.native_interfaces) |iface| if (std.mem.indexOf(u8, iface.source, "capability") != null) try native_sources.append(a, iface.source);
        for (state.options.internal_modules) |iface| if (std.mem.indexOf(u8, iface.source, "capability") != null) try native_sources.append(a, iface.source);

        for (sources, 0..) |src, idx| {
            if (std.mem.endsWith(u8, src.path, ".d.zx")) {
                if (std.mem.indexOf(u8, src.source, "capability") != null) try native_sources.append(a, src.source);
            } else if (std.mem.endsWith(u8, src.path, ".zx") and (std.mem.indexOf(u8, src.source, "export capability") != null or std.mem.indexOf(u8, src.source, "declare capability") != null)) {
                const already_finished = idx < state.finished.present.len and state.finished.present[idx];

                const parsed_ptr: ?*const frontend.ModuleResult = if (cache) |parse_cache|
                    try parse_cache.getModule(src.source, if (idx < state.graph.modules.len) state.graph.modules.items(.path)[idx] else src.path)

                else
                    null;

                var owned_parsed: ?frontend.ModuleResult = if (parsed_ptr == null) try frontend.parseAnalysisModule(a, src.source, src.path) else null;

                defer if (owned_parsed) |*p| p.deinit();

                const parsed = parsed_ptr orelse &owned_parsed.?;

                if (parsed.diagnostic() == null) {
                    const prog = parsed.programOutput();

                    for (prog.declarations) |decl| {
                        if (decl.capability) {
                            const cap_name = src.source[decl.name.start..decl.name.end];

                            if (!already_finished) try registry.addUniqueCap(a, .declaration, cap_name);

                            for (prog.members[decl.first .. decl.first + decl.count]) |m_span| {
                                try registry.addMethod(a, cap_name, src.source[m_span.start..m_span.end]);
                            }
                        }
                    }
                }
            }
        }

        return .{ .caps = registry.caps.items, .methods = registry.methods.items, .native_sources = native_sources.items, .conflict = registry.conflict };
    }
    pub fn collectCallEdges(state: *const State, a: std.mem.Allocator) std.mem.Allocator.Error!struct { starts: []u32, counts: []u32, ids: []u32 } {
        const fn_count = state.functions.count();
        const starts, const counts = .{ try a.alloc(u32, fn_count), try a.alloc(u32, fn_count) };
        var ids: std.ArrayList(u32) = .empty;

        for (0..fn_count) |f| {
            starts[f] = @intCast(ids.items.len);

            const exprs = state.functions.expressions.items[f];

            for (exprs.kinds, exprs.lhs) |k, l| {
                if (k == .Call) try ids.append(a, exprs.extra[l]);
            }

            counts[f] = @intCast(ids.items.len - starts[f]);
        }

        return .{ .starts = starts, .counts = counts, .ids = ids.items };
    }
    pub fn collectStoreSlots(state: *const State, a: std.mem.Allocator) std.mem.Allocator.Error!struct { starts: []u32, counts: []u32, paths: [][]const u8, handles: [][]const u8 } {
        const fn_count = state.functions.count();
        const starts, const counts = .{ try a.alloc(u32, fn_count), try a.alloc(u32, fn_count) };
        var paths: std.ArrayList([]const u8), var handles: std.ArrayList([]const u8) = .{ .empty, .empty };

        for (0..fn_count) |f| {
            const st = state.functions.stores.items[f];
            starts[f], counts[f] = .{ @intCast(paths.items.len), @intCast(st.paths.len) };

            try paths.appendSlice(a, st.paths);
            try handles.appendSlice(a, st.handles);
        }

        return .{ .starts = starts, .counts = counts, .paths = paths.items, .handles = handles.items };
    }
    pub fn packRootInputs(state: *const State, a: std.mem.Allocator, module: @import("../prepare.zig").Module, comptime Decl: type, comptime Prov: type) std.mem.Allocator.Error!struct { flags: []bool, scopes: []u8, g_starts: []u32, g_counts: []u32, g_paths: [][]const u8, provs: []Prov, roots: []Decl } {
        const flags, const scopes, const gs_start, const gs_count = .{ try a.alloc(bool, module.calls.len), try a.alloc(u8, module.calls.len), try a.alloc(u32, module.calls.len), try a.alloc(u32, module.calls.len) };
        var paths: std.ArrayList([]const u8), var provs: std.ArrayList(Prov), var roots: std.ArrayList(Decl) = .{ .empty, .empty, .empty };

        for (0..module.calls.len) |c| {
            const disp = module.calls.items(.dispatch)[c];

            flags[c] = if (disp) |d| (d.provider_context != null or d.provider_capability != null or d.provider_state_root != null or d.provider_ref != null or d.provider_scope != .none) else false;
            scopes[c] = if (disp) |d| @intFromEnum(d.provider_scope) else 0;

            if (disp) |d| if (d.provider_state_root) |rid| try provs.append(a, .{ .call_idx = @intCast(c), .root_identity = rid });

            const gs = module.calls.items(.getters)[c];

            gs_start[c], gs_count[c] = .{ @intCast(paths.items.len), @intCast(gs.len) };

            for (gs) |g| try paths.append(a, g.path);
        }

        for (state.definitions) |d| for (d.roots) |rt| try roots.append(a, .{ .identity = rt.identity, .slice_identities = rt.slice_identities });

        return .{ .flags = flags, .scopes = scopes, .g_starts = gs_start, .g_counts = gs_count, .g_paths = paths.items, .provs = provs.items, .roots = roots.items };
    }
    fn prepareFlow(self: *const Preparation, index: usize, allocator: std.mem.Allocator, is_ahead: bool) State.Error!Compilation.Options {
        const source = self.state.graph.sources.at(index).rx;
        const module = self.derived.loaded.modules[source];
        const ids = try Callees.load(self.state, allocator, self.cache, self.sources, module);
        const resolved = self.derived.resolved.at(source);
        var any_ctx_provider, var any_cap_provider, var any_state_provider, var any_ref_provider, var any_scope_provider = .{ false, false, false, false, false };

        for (module.calls.items(.dispatch)) |disp_opt| if (disp_opt) |disp| {
            if (disp.provider_context != null) any_ctx_provider = true;
            if (disp.provider_capability != null) any_cap_provider = true;
            if (disp.provider_state_root != null) any_state_provider = true;
            if (disp.provider_ref != null) any_ref_provider = true;
            if (disp.provider_scope != .none) any_scope_provider = true;
        };

        const any_defined_root = for (self.state.definitions) |d| {
            if (d.roots.len != 0) break true;
        } else false;

        const any_scoped_ref = for (self.state.definitions) |d| {
            const hit = for (d.refs) |rf| {
                if (!rf.has_global_init) break true;
            } else false;

            if (hit) break true;
        } else false;

        const is_export_root = for (self.derived.export_roots) |root_idx| {
            if (root_idx == index) break true;
        } else false;

        const is_root = (index == self.state.graph.entry) or is_export_root;
        const any_root_rewrite = any_state_provider or any_defined_root;

        if (is_ahead and (any_cap_provider or any_ref_provider or (is_root and any_scoped_ref) or any_root_rewrite or any_scope_provider)) {
            return self.state.flowOptions(module, resolved, ids, self.arguments.module(source), resolved.input_type, resolved.input_type, &.{}, &.{}, &.{}, true);
        }

        const mod_args = self.arguments.module(source);

        const pctx_providers: []const Compilation.PctxProvider = if (!is_ahead and (any_cap_provider or any_ref_provider or (is_root and any_scoped_ref)))
            try @import("cap_rewrite.zig").apply(self.state, allocator, module, ids, mod_args, self.sources, self.cache, is_root)
        else
            &.{};

        if (!is_ahead and any_root_rewrite) try @import("root_rewrite.zig").apply(self.state, allocator, module, ids, is_root);

        if (self.state.fn_contexts.count() == 0 and !any_ctx_provider and !any_scope_provider and pctx_providers.len == 0) {
            return self.state.flowOptions(module, resolved, ids, mod_args, resolved.input_type, resolved.input_type, &.{}, &.{}, &.{}, any_cap_provider or any_ref_provider or (is_root and any_scoped_ref) or any_root_rewrite or any_scope_provider);
        }

        var wrapped_input = resolved.input_type;
        var req_contexts: []const State.ContextReq = &.{};
        var def_contexts: []const Compilation.DefaultContextBinding = &.{};
        const scan_rule = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxScanFlowContexts", "rx_scan_flow_contexts");
        var scan_arena = std.heap.ArenaAllocator.init(allocator);

        defer scan_arena.deinit();

        const a = scan_arena.allocator();
        const call_count = module.calls.len;
        const call_providers = try a.alloc([]const u8, call_count);
        const call_provider_scopes = try a.alloc(u8, call_count);
        const call_req_starts, const call_req_counts = .{ try a.alloc(u32, call_count), try a.alloc(u32, call_count) };
        var call_req_ids: std.ArrayList(u32) = .empty;
        var req_pool: std.ArrayList(State.ContextReq) = .empty;
        var req_identities: std.ArrayList([]const u8) = .empty;
        var req_has_default: std.ArrayList(bool) = .empty;
        var req_value_types: std.ArrayList(u32) = .empty;

        for (0..call_count) |c| {
            const disp_opt = module.calls.items(.dispatch)[c];

            call_providers[c] = if (disp_opt) |d| (d.provider_context orelse "") else "";
            call_provider_scopes[c] = if (disp_opt) |d| @intFromEnum(d.provider_scope) else 0;
            call_req_starts[c] = @intCast(call_req_ids.items.len);
            call_req_counts[c] = 0;

            if (call_providers[c].len == 0 and call_provider_scopes[c] == 0) if (self.state.fn_contexts.get(@backingInt(ids[c]))) |ctxs| {
                call_req_counts[c] = @intCast(ctxs.len);

                for (ctxs) |req| {
                    try call_req_ids.append(a, @intCast(req_pool.items.len));
                    try req_pool.append(a, req);
                    try req_identities.append(a, req.identity);
                    try req_has_default.append(a, req.default_program != null);
                    try req_value_types.append(a, @backingInt(req.value_type));
                }
            };
        }

        for (pctx_providers) |pp| call_providers[pp.call_idx] = pp.identity;

        const views = try packPlanViews(a, module.plan, std.meta.Elem(@FieldType(scan_rule.ValueInput, "task_bodies")));
        const orig_void = @backingInt(resolved.input_type) == @backingInt(frontend.types.scalarId(.void));

        const scan_res = scan_rule.executeCanonical(a, .{
            .root = .{ .first = module.plan.root.first, .count = module.plan.root.count },
            .kinds = module.plan.kinds,
            .items = module.plan.items,
            .task_bodies = views.tasks,
            .group_bodies = views.groups,
            .selection_case_starts = views.sel_starts,
            .selection_case_counts = views.sel_counts,
            .case_bodies = views.cases,
            .call_providers = call_providers,
            .call_provider_scopes = call_provider_scopes,
            .call_req_starts = call_req_starts,
            .call_req_counts = call_req_counts,
            .call_req_ids = call_req_ids.items,
            .req_identities = req_identities.items,
            .is_root = is_root,
            .orig_input_type = @backingInt(resolved.input_type),
            .orig_input_void = orig_void,
            .any_cap_or_root_rewrite = any_cap_provider or any_root_rewrite or any_scope_provider,
            .req_has_default = req_has_default.items,
            .req_value_types = req_value_types.items,
        }) catch |err| return mapFacadeError(@as(anyerror, err));

        if (scan_res.missing_default_message) |msg| {
            const first_loc = module.calls.items(.node)[scan_res.first_call_idx].location;

            self.state.issue = .{ .path = self.state.graph.modules.items(.path)[index], .location = first_loc, .code = "capability", .message = try self.state.allocator.dupe(u8, msg) };

            return error.InvalidSourceGraph;
        }

        if (scan_res.unsatisfied_req_indices.len != 0) {
            const unsatisfied = scan_res.unsatisfied_req_indices;

            if (is_root) {
                const defs = try self.state.allocator.alloc(Compilation.DefaultContextBinding, unsatisfied.len);

                for (unsatisfied, defs) |req_idx, *slot| {
                    const req = req_pool.items[req_idx];
                    slot.* = .{ .identity = req.identity, .value_type = req.value_type, .fn_id = try self.state.ensureContextDefaultFn(req) };
                }

                def_contexts = defs;
            } else {
                if (scan_res.direct_wrapped_type) |dt| {
                    wrapped_input = @fromBackingInt(dt);
                } else {
                    const elems = try allocator.alloc(zx.ir.TypeId, scan_res.tuple_elem_types.len);

                    defer allocator.free(elems);

                    for (scan_res.tuple_elem_types, elems) |raw_t, *dst| dst.* = @fromBackingInt(raw_t);

                    var reporter: zx.Reporter = .{};
                    var types_builder: frontend.types = .{ .allocator = self.state.allocator, .reporter = &reporter, .declarations = &.{}, .items = self.state.types.items };
                    const prev_count = self.state.types.items.count();

                    wrapped_input = types_builder.tuple(elems) catch |err| switch (@as(anyerror, err)) {
                        error.OutOfMemory => return error.OutOfMemory,
                        error.InternalOverflow => return error.InternalOverflow,
                        else => return error.InvalidSourceGraph,
                    };

                    self.state.types.items = types_builder.items;

                    if (self.state.types.items.count() > prev_count) self.state.noteTypesAppended();
                }

                const duped = try self.state.allocator.alloc(State.ContextReq, unsatisfied.len);

                for (unsatisfied, duped) |req_idx, *dst| dst.* = req_pool.items[req_idx];

                req_contexts = duped;
            }
        }

        return self.state.flowOptions(module, resolved, ids, mod_args, wrapped_input, resolved.input_type, req_contexts, def_contexts, pctx_providers, scan_res.any_special);
    }
    pub fn compileFlow(self: *const Preparation, index: usize) State.Error!?*Compilation.Metadata {
        const state = self.state;
        var buffer: [std.heap.page_size_min / 8]u8 = undefined;
        var local = std.heap.BufferFirstAllocator.init(&buffer, state.scratch.child_allocator);
        const temp = local.allocator();
        const options = try self.prepareFlow(index, temp, false);

        defer temp.free(options.ids);

        const retain_entry = options.entry and Compilation.retain_entry_metadata;

        defer if (!retain_entry) {
            _ = state.scratch.reset(.{ .retain_with_limit = 64 << 10 });
        };

        if (!retain_entry) _ = state.scratch.reset(.{ .retain_with_limit = 256 << 10 });

        const value = try lowerFlow(state, if (retain_entry) state.allocator else state.scratch.allocator(), options);

        if (value == .body) return Body.publishFlow(state, index, &options, value.body);

        state.issue = (try @import("../../call/target.zig").failure(state.allocator, value.diagnostic)).diagnostic;

        return error.InvalidSourceGraph;
    }
};

fn executeWindow(frame: *Preparation, reuse: *const Reuse, window: Window) @import("rx").HostError!usize {
    const collect_plan = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxMixedCollect", "rx_mixed_collect");
    const Input = collect_plan.ValueInput;
    const SelectionField = @FieldType(Input, "selection");
    const Selection = zx.facade.DerefOne(SelectionField);
    const ContinuationOptChild = @typeInfo(@FieldType(Input, "continuation")).optional.child;
    const Continuation = zx.facade.DerefOne(ContinuationOptChild);
    const state = frame.state;
    const ahead = frame.ahead;
    _ = state.scratch.reset(.{ .retain_with_limit = 64 << 10 });

    if (ahead.items.len != 0) {
        ahead.clearResults();

        if (zx.profile.isEnabled()) ahead.samplePeaks();
        for (ahead.arenas) |*arena| arena.reset(128 << 10);
        for (ahead.zx_scratches) |*scratch| scratch.reset(128 << 10);
        for (ahead.check_scratches) |*scratch| scratch.reset(64 << 10);

        ahead.resetBindings();
    }

    const length = window.end - window.first;

    if (length < 2) return length;

    const graph = &state.graph;

    // The analysis scheduler omits windows below four. Prefetch only their ZX bodies.
    if (length < 4) {
        if (!frame.cache.bulk_syntax) return length;

        var sources: [3]frontend.project.Source = undefined;
        var paths: [3][]const u8 = undefined;
        var count: usize = 0;

        for (graph.order[window.first..window.end]) |index| {
            if (index >= state.signature_indices.len or state.signature_indices[index] <= 0) continue;
            if (graph.modules.items(.compiled_dependency)[index]) continue;

            const source_tag = graph.sources.at(index);

            if (source_tag != .zx) continue;

            sources[count] = frame.sources[source_tag.zx];
            paths[count] = graph.modules.items(.path)[index];
            count += 1;
        }

        if (count >= 2 and zx.parallel.width() > 1) try frame.cache.prefetchSlice(sources[0..count], paths[0..count]);

        return length;
    }

    if (state.types.items.count() >= 64 and (state.types.base_index.hashes.items.len != state.types.items.count() or state.types.items.count() >= state.types.base_index.buckets.items.len / 2)) return 1;

    const workers = if (ahead.arenas.len == 0) zx.parallel.width() else ahead.arenas.len;

    if (workers <= 1) return length;

    const order = zx.memory.borrowReadColumn(usize, "value", std.mem.bytesAsSlice(History.Word, std.mem.sliceAsBytes(graph.order)));
    const previous = if (reuse.aligned) reuse.prefix else null;

    const selection: Selection = .{
        .order = zx.columns.pointer(@FieldType(Selection, "order"), &order),
        .start = window.first,
        .end = window.end,
        .entry = graph.entry,
        .signatures = state.signature_indices,
        .local_calls = frame.derived.loaded.local_calls,
        .compiled_dependencies = graph.modules.items(.compiled_dependency),
        .history = if (previous) |prefix| prefix.history else null,
    };

    defer _ = ahead.collect_scratch.reset(.{ .retain_with_limit = 256 << 10 });
    var buffer: [2048]u8 = undefined;
    var temporary = std.heap.BufferFirstAllocator.init(&buffer, ahead.collect_scratch.allocator());
    var continuation: Continuation = undefined;
    var input: Input = .{ .selection = selection, .workers = workers, .continuation = null };

    while (true) {
        const step = collect_plan.executeCanonical(temporary.allocator(), input) catch |err| return Preparation.mapFacadeError(@as(anyerror, err));
        const recorded = ahead.items.len;

        if (frame.cache.bulk_syntax) {
            var zx_count: usize = 0;

            for (step.candidates) |candidate| {
                if (candidate.zx) zx_count += 1;
            }

            if (zx_count >= 2) {
                const temp_alloc = temporary.allocator();
                const sub_sources = try temp_alloc.alloc(frontend.project.Source, zx_count);
                const sub_paths = try temp_alloc.alloc([]const u8, zx_count);
                var cursor: usize = 0;

                for (step.candidates) |candidate| {
                    if (!candidate.zx) continue;

                    const idx: usize = @intCast(candidate.index);
                    sub_sources[cursor] = frame.sources[graph.sources.at(idx).zx];
                    sub_paths[cursor] = graph.modules.items(.path)[idx];
                    cursor += 1;
                }

                try frame.cache.prefetchSlice(sub_sources, sub_paths);
            }
        }

        for (step.candidates) |candidate| {
            frame.prepareCandidate(@intCast(candidate.index), candidate.position, candidate.zx) catch |err| switch (err) {
                error.OutOfMemory, error.InternalOverflow => return @errorCast(err),
                error.InvalidSourceGraph => frame.state.issue = frame.issue,
            };
        }

        if (ahead.items.len - recorded != step.candidates.len) {
            continuation = .{ .next = selection.start + step.consumed, .recorded = ahead.items.len };
            input.continuation = continuation;

            continue;
        }

        if (step.participants != 0) {
            try ahead.initArenas(state.allocator, workers, state.scratch.child_allocator);

            ahead.execute(state, @intCast(step.participants));
        } else if (input.continuation != null) {
            ahead.clearResults();
            ahead.resetBindings();
        }

        return @intCast(step.consumed);
    }
}

fn lowerFlow(state: *const State, allocator: std.mem.Allocator, prepared: Compilation.Options) @import("rx").HostError!Compilation.Value {
    var live = prepared;

    live.types = state.types.items.view();
    live.nominal_types = state.types.origins.items.view();
    live.native_modules = state.native_modules.view();
    live.verified_functions = state.verifiedFunctions();
    live.store_initializers = state.initializers.items;

    return Compilation.compile(allocator, state.scratch.child_allocator, live);
}

pub fn publishZX(self: *Self, state: *State, selected: ?usize, index: usize) State.Error!bool {
    const row = selected orelse return false;
    const result = &self.items.items(.result)[row];

    if (result.* != .zx) return false;

    const item = &result.zx;

    defer item.release();

    if (state.finished.present[index]) return true;

    const outcome = item.outcome orelse return false;

    if (outcome != .analyzed or !Zx.current(state, outcome.analyzed)) return false;

    _ = state.scratch.reset(.{ .retain_with_limit = 256 << 10 });

    try Zx.link(state, outcome.analyzed, state.finished.destination(index));
    if (self.cache) |cache| Zx.releaseSyntax(state, cache, index);

    return true;
}

pub fn acceptedRX(self: *const Self, state: *const State, selected: ?usize) ?usize {
    const row = selected orelse return null;
    const item = &self.items.items(.result)[row];

    if (item.* != .rx) return null;
    if (item.rx.type_epoch != state.type_epoch) return null;

    const value = if (item.rx.value) |*value| value else return null;

    if (value.* != .body) return null;

    const options = &item.rx.options;
    const lowered = &value.body.lowered;
    const count = lowered.program.functions.count() + lowered.function_suffix.count();

    return if (Body.accept(state, options.native_modules.count(), options.store_initializers.len, options.shared_functions.count(), count)) row else null;
}

pub fn linkRX(self: *Self, state: *State, row: usize, index: usize) State.Error!?*Compilation.Metadata {
    const item = &self.items.items(.result)[row].rx;
    _ = state.scratch.reset(.{ .retain_with_limit = 256 << 10 });

    return Body.publishFlow(state, index, &item.options, item.value.?.body);
}

fn isCapabilityType(types: anytype, id: zx.ir.TypeId) bool {
    const idx = @backingInt(id);

    if (idx >= types.kinds.items.len) return false;
    if (types.kinds.items[idx] != @backingInt(zx.ir.TypeTable.Rows.Kind.enumeration)) return false;
    if (types.second.items[idx] != 1) return false;

    const first = types.first.items[idx];

    return first < types.names.items.len and std.mem.eql(u8, types.names.items[first], capability_enum_member);
}

const CapabilityRegistry = struct {
    caps: std.ArrayList([]const u8) = .empty,
    seen: std.StringHashMapUnmanaged([]const u8) = .empty,
    methods: std.ArrayList([]const u8) = .empty,
    seen_methods: std.StringHashMapUnmanaged(void) = .empty,
    buffer: std.ArrayList(u8) = .empty,
    conflict: ?[]const u8 = null,
    fn addMethod(self: *CapabilityRegistry, a: std.mem.Allocator, cap_name: []const u8, method_name: []const u8) std.mem.Allocator.Error!void {
        if (cap_name.len == 0 or method_name.len == 0) return;

        const key = try self.canonicalName(a, cap_name);
        const full = try std.fmt.allocPrint(a, "{s}.{s}", .{ key, method_name });
        const entry = try self.seen_methods.getOrPut(a, full);

        if (!entry.found_existing) try self.methods.append(a, full);
    }
    fn addUniqueCap(self: *CapabilityRegistry, a: std.mem.Allocator, origin: enum { declaration, tag }, name: []const u8) std.mem.Allocator.Error!void {
        if (name.len == 0 or self.conflict != null) return;

        const key = try self.canonicalName(a, name);
        const entry = try self.seen.getOrPut(a, key);

        if (!entry.found_existing) {
            entry.key_ptr.* = try a.dupe(u8, key);
            entry.value_ptr.* = "";

            try self.caps.append(a, entry.key_ptr.*);
        }

        // A method tag can precede its declaration and never claims a spelling.
        if (origin == .tag) return;

        const first = entry.value_ptr.*;

        if (first.len == 0) {
            entry.value_ptr.* = name;
        } else if (!std.mem.eql(u8, first, name)) {
            self.conflict = try std.fmt.allocPrint(a, "conflicting capability declarations '{s}' and '{s}' both normalize to '{s}'", .{ first, name, key });
        }
    }

    // Match effects/pascal_to_snake.zx, including consecutive capitals.
    fn canonicalName(self: *CapabilityRegistry, a: std.mem.Allocator, name: []const u8) std.mem.Allocator.Error![]const u8 {
        if (std.mem.eql(u8, name, "Logger") or std.mem.eql(u8, name, "logger")) return "log";

        self.buffer.clearRetainingCapacity();

        for (name, 0..) |byte, i| {
            if (std.ascii.isUpper(byte) and i > 0 and name[i - 1] != '_') try self.buffer.append(a, '_');
            try self.buffer.append(a, std.ascii.toLower(byte));
        }

        return self.buffer.items;
    }
};
