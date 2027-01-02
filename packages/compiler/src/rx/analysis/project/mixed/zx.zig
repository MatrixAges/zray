const std = @import("std");
const frontend = @import("frontend");
const rx = @import("rx");
const zx = @import("zx");
const State = @import("state.zig");
const Finished = @import("state.zig").Finished;
const target = @import("../../call/target.zig");
const Source = frontend.project.artifact.source_link;
const Body = @import("../mixed.zig").Body;
const Cursor = frontend.project.signature_project.Cursor;
const source_capabilities = frontend.source_capabilities;
const Signature = frontend.project.signature_project.Module;
const Parse = frontend.project.ParseCache.ModuleResult;
const Binding = std.meta.Child(@FieldType(frontend.ResolvedImports, "imports"));

/// A module ready for analysis: its parse and the functions its imports bind, which the shared tables already hold.
pub const Prepared = struct {
    index: usize,
    source: []const u8,
    parsed: *const Parse,
    signature: Signature,
    bindings: Imports,
    checked: bool,
};

pub const Analyzed = struct {
    index: usize,
    source: []const u8,
    parsed: *const Parse,
    bindings: Imports,
    result: frontend.ResolvedResult,
    functions: usize,
    types: usize,
    type_epoch: usize,
    native_modules: usize,
    initializers: usize,
    signature: Signature,
    members: []const Binding,
};

pub const Outcome = union(enum) { analyzed: Analyzed, diagnostic: zx.Diagnostic };

pub fn compile(state: *State, cache: *frontend.project.ParseCache, sources: []const frontend.project.Source, index: usize, setter: ?target.Setter, destination: Finished.Destination) State.Error!void {
    state.owner = index;
    _ = state.scratch.reset(.{ .retain_with_limit = 256 << 10 });
    const temporary = state.scratch.allocator();
    var scratch = zx.Arena.init(temporary);

    defer scratch.deinit();

    const prepared = try prepare(state, temporary, cache, sources, index, true);

    if (Imports.hasStateHooks(prepared.bindings)) {
        if (setter != null) {
            return state.reject(.{ .offset = 0, .line = 1, .column = 1 }, "contract", "State hooks cannot be combined with legacy state writer");
        }

        return @import("state_hooks.zig").compile(state, cache, index, prepared, destination);
    }

    const stores: @FieldType(frontend.Context, "stores") = if (setter) |grant|
        try temporary.dupe(std.meta.Child(@FieldType(frontend.Context, "stores")), &.{.{ .handle = "$store", .path = grant.name, .type_id = grant.type_id, .readable = false }})

    else
        &.{};

    var outcome = try analyze(state, temporary, temporary, &scratch, true, prepared, stores);

    if (outcome == .diagnostic) return diagnostic(state, prepared.source, outcome.diagnostic);

    if (setter) |grant| {
        const rule = zx.facade.OperationWith(@import("generated_execution_rx_facade"), "RxCompileMixedZx", "rx_compile_mixed_zx", .{ .wrap_out = true });
        var buffer: [512]u8 = undefined;
        var buffered = std.heap.FixedBufferAllocator.init(&buffer);

        if (rule.executeCanonical(buffered.allocator(), .{ .declared = prepared.signature.signature.has_store, .slots = outcome.analyzed.result.value.ir.stores.count() }) catch unreachable) |text| {
            return state.fail(.{ .offset = 0, .line = 1, .column = 1 }, text);
        }

        const program = &outcome.analyzed.result.value.ir;
        const paths = try temporary.dupe([]const u8, program.stores.paths);
        paths[0] = try temporary.dupe(u8, grant.path);
        program.stores.paths = paths;
    }

    try link(state, outcome.analyzed, destination);

    if (setter == null) releaseSyntax(state, cache, index);
}

/// Drops a module's retained AST syntax in one-shot builds once linking has consumed it (excluding State writers, which may be compiled per call site).
pub fn releaseSyntax(state: *const State, cache: *frontend.project.ParseCache, index: usize) void {
    if (state.finished.generatorModule(index) != null) return;

    if (cache.bulk_syntax and state.signature_indices[index] > 0) {
        cache.releaseEntrySyntax(state.graph.modules.items(.path)[index]);
    }
}

/// Reads the parse of `index` and binds its imports; the shared tables must hold every module it depends on.
pub fn prepare(state: *State, bindings: std.mem.Allocator, cache: *frontend.project.ParseCache, sources: []const frontend.project.Source, index: usize, checking: bool) State.Error!Prepared {
    const path = state.graph.modules.items(.path)[index];
    const source = sources[state.graph.sources.at(index).zx].source;
    const sig = state.signature(index) orelse return state.fail(.{ .offset = 0, .line = 1, .column = 1 }, "source module signature is missing");
    const parsed = try cache.getModule(source, path);
    const issue = if (checking) try parsed.check(bindings) else parsed.diagnostic();

    if (issue) |finding| return diagnostic(state, source, finding);

    return .{
        .index = index,
        .source = source,
        .parsed = parsed,
        .signature = sig,
        .checked = checking,
        .bindings = try collectImports(state, bindings, parsed, index, &sig, source),
    };
}

/// Analyzes a prepared body against the shared tables, which it only reads, so bodies that depend on none of each other may run at once.
pub fn analyze(state: *const State, temporary: std.mem.Allocator, check_alloc: std.mem.Allocator, scratch: *zx.Arena, retain_scratch: bool, prepared: Prepared, stores: @FieldType(frontend.Context, "stores")) @import("rx").HostError!Outcome {
    if (!prepared.checked) if (try prepared.parsed.check(check_alloc)) |issue| return .{ .diagnostic = issue };

    const base = state.functions.view();

    const result = try frontend.analyzeSharedBody(temporary, prepared.parsed, .{
        .types = state.types.items.view(),
        .nominal_types = state.types.origins.items.view(),
        .native_modules = state.native_modules.view(),
        .stores = stores,
        .base_index = &state.types.base_index,
    }, .{
        .aliases = prepared.signature.type_imports,
        .constant_imports = prepared.signature.constant_imports,
        .imports = prepared.bindings.functions,
        .functions = base,
        .verified_functions = state.verifiedFunctions(),
        .store_initializers = state.initializers.items,
        .generator_modules = if (prepared.bindings.generator_imports.len != 0) state.generator_modules.items else &.{},
        .generator_imports = prepared.bindings.generator_imports,
    }, scratch, retain_scratch);

    if (result.value == .diagnostic) return .{ .diagnostic = result.value.diagnostic };

    return .{ .analyzed = .{
        .index = prepared.index,
        .source = prepared.source,
        .parsed = prepared.parsed,
        .bindings = prepared.bindings,
        .result = result,
        .functions = base.count(),
        .types = state.types.items.count(),
        .type_epoch = state.type_epoch,
        .native_modules = state.native_modules.count(),
        .initializers = state.initializers.items.len,
        .signature = prepared.signature,
        .members = prepared.bindings.published,
    } };
}

pub fn current(state: *const State, analyzed: Analyzed) bool {
    if (analyzed.type_epoch != state.type_epoch) return false;

    return Body.accept(state, analyzed.native_modules, analyzed.initializers, analyzed.functions, null);
}

pub fn link(state: *State, analyzed: Analyzed, destination: Finished.Destination) State.Error!void {
    var program = analyzed.result.value.ir;
    program.native_modules = state.native_modules.view();
    program.exports, program.constant_exports = .{ analyzed.signature.signature.exports, analyzed.signature.signature.constant_exports };

    const is_gen = isGenerator(analyzed.parsed);
    const gen_input, const gen_output = .{ program.input_type, program.output_type };

    if (is_gen and program.type_only) {
        program.input_type, program.output_type = .{ @fromBackingInt(@as(u32, 0)), @fromBackingInt(@as(u32, 0)) };
    }

    const first_function = state.functions.count();

    const combined_members = if (analyzed.result.named_exports.len != 0) blk: {
        const buf = try state.backing.alloc(Binding, analyzed.members.len + analyzed.result.named_exports.len);

        @memcpy(buf[0..analyzed.members.len], analyzed.members);
        @memcpy(buf[analyzed.members.len..], analyzed.result.named_exports);

        break :blk buf;
    } else analyzed.members;

    defer if (analyzed.result.named_exports.len != 0) state.backing.free(combined_members);

    const body: Source.Input = .{
        .program = program,
        .function_suffix = if (analyzed.result.function_suffix) |tail| tail.* else null,
        .nominal_types = analyzed.result.nominal_types,
        .members = combined_members,
        .owned_declarations = true,
        .type_suffix = analyzed.result.type_suffix,
    };

    const first_type = state.types.items.count();

    try Body.link(state, &body, .{ .functions = analyzed.functions, .types = analyzed.types }, null, destination);

    const surface = destination.value.surface;
    const table = &state.types.items;
    const signature = analyzed.signature.signature;

    if (!signature.type_only) if (Cursor.key(table.view(), surface.output_type)) |key| {
        if (analyzed.index == state.graph.entry) return state.reject(.{ .offset = 0, .line = 1, .column = 1 }, "contract", Cursor.entry_error);

        const methods = try Cursor.membersFor(state.allocator, &state.functions, first_function, key, surface.members);
        const temp = state.scratch.allocator();
        const base_n = surface.members.len;
        const m_slice = methods[base_n..];

        const m_names, const m_ins, const m_outs, const m_t0, const m_t1 = .{
            try temp.alloc([]const u8, m_slice.len), try temp.alloc(?u32, m_slice.len), try temp.alloc(?u32, m_slice.len),
            try temp.alloc(u32, m_slice.len),        try temp.alloc(u32, m_slice.len),
        };

        for (m_slice, m_names, m_ins, m_outs, m_t0, m_t1) |m, *mn, *mi, *mo, *t0, *t1| {
            const pair: [2]u32 = if (m.output_type) |out| switch (table.get(out)) {
                .tuple => |tup| if (tup.values.len >= 2) .{ tup.values[0], tup.values[1] } else .{ 0, 0 },
                else => .{ 0, 0 },
            } else .{ 0, 0 };

            mn.*, mi.*, mo.*, t0.*, t1.* = .{ m.name, if (m.input_type) |t| @backingInt(t) else null, if (m.output_type) |t| @backingInt(t) else null, pair[0], pair[1] };
        }

        const s_slice = signature.members;

        const s_names, const s_ins, const s_outs, const s_t0, const s_t1 = .{
            try temp.alloc([]const u8, s_slice.len), try temp.alloc(u32, s_slice.len), try temp.alloc(u32, s_slice.len),
            try temp.alloc(u32, s_slice.len),        try temp.alloc(u32, s_slice.len),
        };

        for (s_slice, s_names, s_ins, s_outs, s_t0, s_t1) |m, *sn, *si, *so, *t0, *t1| {
            const pair: [2]u32 = switch (table.get(m.ports.output_type)) {
                .tuple => |tup| if (tup.values.len >= 2) .{ tup.values[0], tup.values[1] } else .{ 0, 0 },
                else => .{ 0, 0 },
            };

            sn.*, si.*, so.*, t0.*, t1.* = .{ m.name, @backingInt(m.ports.input_type), @backingInt(m.ports.output_type), pair[0], pair[1] };
        }

        const ex_outs = try temp.alloc(?u32, base_n);

        for (methods[0..base_n], ex_outs) |m, *eo| eo.* = if (m.output_type) |t| @backingInt(t) else null;

        const plan = (try @import("listeners.zig").execOp(temp, "PlanCursorRemap", .{
            .surface_output_type = @backingInt(surface.output_type),
            .sig_output_type = @backingInt(signature.ports.output_type),
            .existing_member_outputs = ex_outs,
            .method_names = m_names,
            .method_inputs = m_ins,
            .method_outputs = m_outs,
            .method_tuple_0 = m_t0,
            .method_tuple_1 = m_t1,
            .sig_names = s_names,
            .sig_inputs = s_ins,
            .sig_outputs = s_outs,
            .sig_tuple_0 = s_t0,
            .sig_tuple_1 = s_t1,
        })).PlanCursorRemap;

        for (plan.remap_from, plan.remap_to) |from, to| try Cursor.remap(state.allocator, table, &state.functions, first_type, first_function, from, to);

        for (m_slice, plan.method_inputs, plan.method_outputs) |*m, mi, mo| {
            m.input_type = if (mi) |t| @fromBackingInt(t) else null;
            m.output_type = if (mo) |t| @fromBackingInt(t) else null;
        }

        for (methods[0..base_n], plan.existing_outputs) |*m, eo| m.output_type = if (eo) |t| @fromBackingInt(t) else null;

        surface.members = methods;
        surface.output_type = signature.ports.output_type;

        state.noteTypesRemapped();
    };

    if (is_gen) {
        program.input_type, program.output_type = .{ gen_input, gen_output };

        try registerGenModule(state, analyzed, program, first_function);
    }

    if (analyzed.bindings.generator_exports.len != 0) {
        const saved = try state.allocator.alloc(frontend.project.GeneratorImport, analyzed.bindings.generator_exports.len);

        for (analyzed.bindings.generator_exports, saved) |g, *slot| {
            slot.* = .{ .name = try state.allocator.dupe(u8, g.name), .module_idx = g.module_idx };
        }

        state.finished.generator_exports[analyzed.index] = saved;
    }

    try publishSourceCapabilitiesAndHooks(state, analyzed, surface);
}

fn publishSourceCapabilitiesAndHooks(state: *State, analyzed: Analyzed, surface: anytype) State.Error!void {
    const path = state.graph.modules.items(.path)[analyzed.index];
    const cap_origin = (try frontend.project.standardOrigin(state.scratch.allocator(), path, false)) orelse path;

    switch (try source_capabilities.publishBindings(state.allocator, state.scratch.allocator(), analyzed.parsed.*, .{ analyzed.bindings.functions, analyzed.bindings.published }, .{ surface.exports, analyzed.signature.type_imports }, &state.types.items, state.functions.files.items, surface.members, cap_origin)) {
        .none => {},
        .ok => |members| surface.members = members,
        .diagnostic => |d| return diagnostic(state, d.source, d.value),
    }

    if (frontend.project.standard_sources.isJsonEntry(path)) {
        surface.members = try Binding.appendJsonMembers(state.allocator, surface.members);
    }
}

fn isGenerator(parsed: *const Parse) bool {
    return switch (parsed.*) {
        .native => |n| n.value.parsed.output.generator,
        .indexed => |*idx| idx.output.generator,
    };
}

fn registerGenModule(state: *State, analyzed: Analyzed, program: zx.ir.Program, first_function: usize) State.Error!void {
    const allocator = state.allocator;
    const priv_count = state.functions.count() - first_function;
    const privs = try allocator.alloc(Binding, priv_count);

    for (first_function..state.functions.count(), 0..) |fn_idx, k| {
        const file = state.functions.files.items[fn_idx];
        const short = if (std.mem.lastIndexOfScalar(u8, file, '#')) |sep| file[sep + 1 ..] else file;

        privs[k] = .{
            .name = try allocator.dupe(u8, short),
            .id = @fromBackingInt(@as(u32, @intCast(fn_idx))),
            .input_type = @fromBackingInt(state.functions.input_types.items[fn_idx]),
            .output_type = @fromBackingInt(state.functions.output_types.items[fn_idx]),
        };
    }

    const type_imports = analyzed.signature.type_imports;
    const exports = analyzed.signature.signature.exports;

    const aliases = if (exports.len == 0) type_imports else if (type_imports.len == 0) exports else blk: {
        const merged = try allocator.alloc(zx.ir.Export, type_imports.len + exports.len);

        @memcpy(merged[0..type_imports.len], type_imports);
        @memcpy(merged[type_imports.len..], exports);

        break :blk merged;
    };

    const raw_consts = analyzed.result.generator_constants;
    const constants = try allocator.alloc(zx.ir.Constant, raw_consts.len);

    for (raw_consts, constants) |c, *slot| {
        slot.* = .{
            .name = try allocator.dupe(u8, c.name),
            .type_id = c.type_id,
            .value = try c.value.clone(allocator),
        };
    }

    const raw_imps = analyzed.bindings.functions;
    const function_imports = try allocator.alloc(Binding, raw_imps.len);

    for (raw_imps, function_imports) |imp, *slot| {
        slot.* = imp;
        slot.name = try allocator.dupe(u8, imp.name);

        if (imp.namespace) |ns| slot.namespace = try allocator.dupe(u8, ns);
    }

    const raw_gens = analyzed.bindings.generator_imports;
    const generator_imports = try allocator.alloc(frontend.project.GeneratorImport, raw_gens.len);

    for (raw_gens, generator_imports) |g, *slot| {
        slot.* = .{ .name = try allocator.dupe(u8, g.name), .module_idx = g.module_idx };
    }

    state.finished.generator_modules[analyzed.index] = @intCast(state.generator_modules.items.len);

    try state.generator_modules.append(allocator, .{
        .path = state.graph.modules.items(.path)[analyzed.index],
        .bytes = analyzed.source,
        .parsed = .{ .result = analyzed.parsed, .digest = @splat(0) },
        .input_type = program.input_type,
        .element_type = program.output_type,
        .aliases = aliases,
        .constants = constants,
        .function_imports = function_imports,
        .privates = privs,
        .generator_imports = generator_imports,
    });
}

pub fn diagnostic(state: *State, source: []const u8, issue: zx.Diagnostic) State.Error {
    const location = zx.source.locate(source, issue.span.start);

    return state.reject(.{ .offset = issue.span.start, .line = location.line, .column = location.column }, @tagName(issue.code), issue.message);
}

pub const StateImport = struct {
    local_name: []const u8,
    slice: *const @import("../../app_state.zig").Slice,
    location: rx.ast.Location,
};

pub const SelectorImport = struct {
    local_name: []const u8,
    selector: *const @import("../../app_state.zig").SliceSelector,
    slice: *const @import("../../app_state.zig").Slice,
    location: rx.ast.Location,
};

pub const ActionImport = struct {
    local_name: []const u8,
    action: *const @import("../../app_state.zig").SliceAction,
    location: rx.ast.Location,
};

pub const ContextImport = struct {
    local_name: []const u8,
    context: *const @import("../../app_state.zig").Context,
    location: rx.ast.Location,
};

pub const RefImport = struct {
    local_name: []const u8,
    ref: *const @import("../../app_state.zig").StateRef,
    location: rx.ast.Location,
};

pub const ContextCalleeImport = struct {
    local_name: []const u8,
    orig_input_void: bool,
    contexts: []const State.ContextReq,
};

pub const Imports = struct {
    functions: []const Binding,
    published: []const Binding,
    generator_imports: []const frontend.project.GeneratorImport = &.{},
    generator_exports: []const frontend.project.GeneratorImport = &.{},
    state_imports: []const StateImport = &.{},
    selector_imports: []const SelectorImport = &.{},
    action_imports: []const ActionImport = &.{},
    context_imports: []const ContextImport = &.{},
    ref_imports: []const RefImport = &.{},
    context_callees: []const ContextCalleeImport = &.{},
    use_state_names: []const []const u8 = &.{},
    use_reducer_names: []const []const u8 = &.{},
    use_memo_names: []const []const u8 = &.{},
    use_effect_names: []const []const u8 = &.{},
    use_emit_names: []const []const u8 = &.{},
    use_selector_names: []const []const u8 = &.{},
    use_dispatch_names: []const []const u8 = &.{},
    use_context_names: []const []const u8 = &.{},
    use_ref_names: []const []const u8 = &.{},
    pub fn hasStateHooks(self: @This()) bool {
        inline for (HookNameLists.hooks) |key| {
            if (@field(self, @field(HookNameLists.fields, key)).len != 0) return true;
        }

        return self.state_imports.len != 0 or self.selector_imports.len != 0 or self.action_imports.len != 0 or
            self.context_imports.len != 0 or self.ref_imports.len != 0 or self.context_callees.len != 0;
    }
};

pub const MixBatch = struct {
    const MixRule = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxMixedImportBindings", "rx_mixed_import_bindings");
    const Input = MixRule.ValueInput;
    pub const EntryPtr = std.meta.Elem(@FieldType(Input, "entries"));
    const Entry = zx.facade.DerefOne(EntryPtr);
    pub const Declarations = zx.facade.DerefOne(@FieldType(Input, "declarations"));

    pub const Slot = struct {
        const MembersField = @FieldType(Entry, "members");
        const Members = zx.facade.DerefOne(MembersField);

        exports: zx.memory.NamedRows,
        constants: zx.memory.TextColumn,
        member_columns: Binding.Columns,
        members: Members,
        entry: Entry,
        pub fn populate(slot: *Slot, row: usize, is_source: bool, function_id: ?zx.ir.FunctionId, exports: []const zx.ir.Export, constants: []const zx.ir.Constant, members: []const Binding) EntryPtr {
            slot.exports = zx.ir.Export.borrowNames(exports);
            slot.constants = zx.memory.borrowTextColumn("name", constants);
            slot.member_columns = Binding.borrowColumns(members);
            slot.members = slot.member_columns.bind(Members);

            slot.entry = .{
                .row = row,
                .target = if (is_source) .Source else .Compiled,
                .function_id = if (function_id) |id| @backingInt(id) else null,
                .exports = zx.columns.pointer(@FieldType(Entry, "exports"), @as(*const zx.memory.NamedRows, &slot.exports)),
                .constants = zx.columns.pointer(@FieldType(Entry, "constants"), @as(*const zx.memory.TextColumn, &slot.constants)),
                .members = if (@typeInfo(MembersField) == .pointer) &slot.members else slot.members,
            };

            return if (@typeInfo(EntryPtr) == .pointer) &slot.entry else slot.entry;
        }
    };
    pub fn execute(temp: std.mem.Allocator, state: *const State, edge_count: usize, entries: []const EntryPtr, declarations: Declarations, special: @FieldType(Input, "special")) State.Error!MixRule.ValueOutput {
        return MixRule.executeCanonical(temp, .{
            .edge_count = edge_count,
            .entries = entries,
            .declarations = declarations,
            .special = special,
            .type_kinds = state.types.items.kinds.items,
            .type_firsts = state.types.items.first.items,
            .inputs = state.functions.input_types.items,
            .outputs = state.functions.output_types.items,
        }) catch |err| return @import("ahead.zig").Preparation.mapFacadeError(err);
    }
};

fn collectImports(state: *State, allocator: std.mem.Allocator, parsed: *const Parse, index: usize, sig: *const Signature, source_text: []const u8) State.Error!Imports {
    const Declarations = MixBatch.Declarations;
    const SpecialBatch = zx.facade.DerefOptionalField(MixBatch.Input, "special");
    const SpecialEntry = std.meta.Elem(@FieldType(SpecialBatch, "entries"));

    const source, const output = switch (parsed.*) {
        .native => |native| .{ native.value.parsed.source, native.value.parsed.output },
        .indexed => |indexed| .{ indexed.source, indexed.output },
    };

    const decls: Declarations = .{
        .source = source,
        .imports = zx.columns.slice(@FieldType(Declarations, "imports"), output.imports),
        .names = zx.columns.slice(@FieldType(Declarations, "names"), output.import_names),
        .originals = zx.columns.slice(@FieldType(Declarations, "originals"), output.import_sources),
    };

    const edges = state.graph.modules.items(.dependencies)[index];

    if (edges.len == 0 and decls.imports.len == 0) return .{ .functions = sig.function_imports, .published = sig.reexport_functions };

    defer _ = state.import_scratch.reset(.{ .retain_with_limit = 256 << 10 });
    const temp = state.import_scratch.allocator();
    var entries: std.ArrayList(MixBatch.EntryPtr) = .empty;
    var specials: std.ArrayList(SpecialEntry) = .empty;
    var has_state_def = false;
    var gen_imports: std.ArrayList(frontend.project.GeneratorImport) = .empty;
    var gen_exports: std.ArrayList(frontend.project.GeneratorImport) = .empty;
    var state_imports: std.ArrayList(StateImport) = .empty;
    var selector_imports: std.ArrayList(SelectorImport) = .empty;
    var action_imports: std.ArrayList(ActionImport) = .empty;
    var context_imports: std.ArrayList(ContextImport) = .empty;
    var ref_imports: std.ArrayList(RefImport) = .empty;
    var hook_names: HookNameLists = .{};

    for (sig.function_imports) |imp| _ = try hook_names.record(allocator, imp.intrinsic, imp.name);

    const edge_functions = try temp.alloc(?zx.ir.FunctionId, decls.imports.len);
    const edge_members = try temp.alloc([]const Binding, decls.imports.len);

    @memset(edge_functions, null);
    @memset(edge_members, &.{});

    if (edges.len == decls.imports.len) {
        const slots = try temp.alloc(MixBatch.Slot, decls.imports.len);

        for (edges, decls.imports, slots, 0..) |edge, declaration, *slot, row| {
            if (declaration.kind == .TypeOnly or edge.target == .native) continue;

            if (edge.target == .source and edge.target.source >= state.graph.sources.rx_end) {
                has_state_def = true;

                try specials.append(temp, .{ .row = row, .is_state_def = true, .target_idx = edge.target.source - state.graph.sources.rx_end, .gen_export_names = &.{}, .gen_export_modules = &.{} });

                continue;
            }

            if (edge.target == .source) {
                if (state.finished.generatorModule(edge.target.source)) |gen_idx| {
                    try specials.append(temp, .{ .row = row, .is_state_def = false, .target_idx = gen_idx, .gen_export_names = &.{}, .gen_export_modules = &.{} });
                    if (declaration.kind == .Function) continue;
                } else {
                    const barrel_gens = state.finished.generatorExports(edge.target.source);

                    if (barrel_gens.len != 0) {
                        const g_names = try temp.alloc([]const u8, barrel_gens.len);
                        const g_mods = try temp.alloc(u64, barrel_gens.len);

                        for (barrel_gens, g_names, g_mods) |g, *gn, *gm| {
                            gn.* = g.name;
                            gm.* = g.module_idx;
                        }

                        try specials.append(temp, .{ .row = row, .is_state_def = false, .target_idx = 0, .gen_export_names = g_names, .gen_export_modules = g_mods });
                    }
                }
            }

            const function, const types, const constants, const members = switch (edge.target) {
                .source => |src| body: {
                    const loaded = state.finished.get(src) orelse return state.fail(edge.locate(source_text), "source function dependency has not been analyzed in its required context");

                    break :body .{ state.finished.function(src), loaded.exports, loaded.constant_exports, loaded.members };
                },
                .compiled => |target_lib| body: {
                    const loaded = try state.loadLibrary(target_lib, edge.location, source_text);

                    break :body .{ loaded.function, loaded.types, loaded.constants, loaded.members };
                },
                .native => unreachable,
            };

            edge_functions[row] = function;
            edge_members[row] = members;

            try entries.append(temp, slot.populate(row, edge.target == .source, function, types, constants, members));
        }
    }

    const special_arg: @FieldType(MixBatch.Input, "special") = if (specials.items.len == 0)
        null

    else
        .{
            .entries = specials.items,
            .state_defs = if (has_state_def) try packStateDefs(temp, state.definitions, std.meta.Elem(@FieldType(SpecialBatch, "state_defs"))) else &.{},
        };

    const outcome = try MixBatch.execute(temp, state, edges.len, entries.items, decls, special_arg);

    if (outcome.message) |message| {
        const loc = if (outcome.failed_row) |r| edges[@intCast(r)].locate(source_text) else @import("rx").ast.Location{ .offset = 0, .line = 1, .column = 1 };

        return state.fail(loc, message);
    }

    for (outcome.gen_imports) |g| try gen_imports.append(allocator, .{ .name = try allocator.dupe(u8, g.name), .module_idx = @intCast(g.module_idx) });
    for (outcome.gen_exports) |g| try gen_exports.append(allocator, .{ .name = try allocator.dupe(u8, g.name), .module_idx = @intCast(g.module_idx) });

    for (outcome.state_matches) |m| {
        const name = try allocator.dupe(u8, m.local_name);
        const def = &state.definitions[@intCast(m.def_idx)];
        const i: usize = @intCast(m.index);
        const loc = edges[@intCast(m.row)].locate(source_text);
        const member = m.kind;

        switch (member) {
            .Slice => try state_imports.append(allocator, .{ .local_name = name, .slice = &def.slices[i], .location = loc }),
            .Selector => try selector_imports.append(allocator, .{ .local_name = name, .selector = &def.selectors[i], .slice = &def.slices[def.selectors[i].slice_index], .location = loc }),
            .Action => try action_imports.append(allocator, .{ .local_name = name, .action = &def.actions[i], .location = loc }),
            .Context => try context_imports.append(allocator, .{ .local_name = name, .context = &def.contexts[i], .location = loc }),
            .Ref => try ref_imports.append(allocator, .{ .local_name = name, .ref = &def.refs[i], .location = loc }),
        }
    }

    const declared = try retainBindings(allocator, sig.function_imports, outcome.functions);
    const functions = try appendCursorCompanions(allocator, declared, outcome.functions, edge_functions, edge_members, state.types.items.view());
    const declared_pub = try retainBindings(allocator, sig.reexport_functions, outcome.published);
    const published = try appendCursorCompanions(allocator, declared_pub, outcome.published, edge_functions, edge_members, state.types.items.view());

    var out: Imports = .{
        .functions = functions,
        .published = published,
        .generator_imports = try gen_imports.toOwnedSlice(allocator),
        .generator_exports = try gen_exports.toOwnedSlice(allocator),
        .state_imports = try state_imports.toOwnedSlice(allocator),
        .selector_imports = try selector_imports.toOwnedSlice(allocator),
        .action_imports = try action_imports.toOwnedSlice(allocator),
        .context_imports = try context_imports.toOwnedSlice(allocator),
        .ref_imports = try ref_imports.toOwnedSlice(allocator),
        .context_callees = try collectContextCallees(allocator, state, functions),
    };

    try hook_names.finish(allocator, &out);

    return out;
}

fn findCursorEdgeMembers(fn_id: u32, edge_functions: []const ?zx.ir.FunctionId, edge_members: []const []const Binding) ?[]const Binding {
    for (edge_functions, edge_members) |edge_fn, members| {
        if (edge_fn) |id| {
            if (@backingInt(id) == fn_id) return members;
        }
    }

    for (edge_members) |members| {
        for (members) |member| {
            if (member.id) |id| {
                if (@backingInt(id) == fn_id) return members;
            }
        }
    }

    return null;
}

fn appendCursorCompanions(allocator: std.mem.Allocator, declared: []const Binding, rows: anytype, edge_functions: []const ?zx.ir.FunctionId, edge_members: []const []const Binding, table: zx.ir.TypeTable) std.mem.Allocator.Error![]const Binding {
    var has_cursor = false;

    for (rows) |row| {
        if (row.namespace != null) continue;

        const out_id = row.output_type orelse continue;

        if (row.id == null) continue;

        if (Cursor.key(table, @fromBackingInt(out_id)) != null) {
            has_cursor = true;

            break;
        }
    }

    if (!has_cursor) return declared;

    var list: std.ArrayList(Binding) = .empty;

    try list.appendSlice(allocator, declared);

    for (rows) |row| {
        if (row.namespace != null) continue;

        const out_id = row.output_type orelse continue;
        const fn_id = row.id orelse continue;

        if (Cursor.key(table, @fromBackingInt(out_id)) == null) continue;

        const members = findCursorEdgeMembers(fn_id, edge_functions, edge_members) orelse continue;

        try Cursor.importMethods(allocator, &list, table, @fromBackingInt(out_id), members);
    }

    return try list.toOwnedSlice(allocator);
}

pub const HookNameLists = struct {
    pub const fields = .{
        .useState = "use_state_names",
        .useReducer = "use_reducer_names",
        .useMemo = "use_memo_names",
        .useEffect = "use_effect_names",
        .useEmit = "use_emit_names",
        .useSelector = "use_selector_names",
        .useDispatch = "use_dispatch_names",
        .useContext = "use_context_names",
        .useRef = "use_ref_names",
    };

    const hooks = @typeInfo(@TypeOf(fields)).@"struct".field_names;

    items: [hooks.len]std.ArrayList([]const u8) = @splat(.empty),
    pub fn record(self: *HookNameLists, alloc: std.mem.Allocator, intr: @FieldType(Binding, "intrinsic"), local_name: []const u8) !?[]const u8 {
        const hook = intr orelse return null;

        inline for (hooks, 0..) |key, i| {
            if (hook == @field(@TypeOf(hook), key)) {
                const name = try alloc.dupe(u8, local_name);

                try self.items[i].append(alloc, name);

                return name;
            }
        }

        return null;
    }

    pub fn finish(self: *HookNameLists, alloc: std.mem.Allocator, out: *Imports) !void {
        inline for (hooks, 0..) |key, i| @field(out, @field(fields, key)) = try self.items[i].toOwnedSlice(alloc);
    }
};

pub fn collectContextCallees(alloc: std.mem.Allocator, state: *const State, funcs: []const Binding) ![]const ContextCalleeImport {
    if (state.fn_contexts.count() == 0) return &.{};

    var callees: std.ArrayList(ContextCalleeImport) = .empty;
    const void_type = frontend.types.scalarId(.void);

    for (funcs) |imp| {
        if (imp.intrinsic != null) continue;

        const key = @backingInt(imp.id orelse continue);
        const contexts = state.fn_contexts.get(key) orelse continue;
        const input = if (state.fn_context_meta.get(key)) |meta| meta.orig_input else imp.input_type;

        try callees.append(alloc, .{
            .local_name = imp.name,
            .orig_input_void = @backingInt(input orelse void_type) == @backingInt(void_type),
            .contexts = contexts,
        });
    }

    return callees.toOwnedSlice(alloc);
}

pub fn packStateDefs(temp: std.mem.Allocator, definitions: []const @import("../../store.zig").Definition, comptime DefRow: type) ![]DefRow {
    const out = try temp.alloc(DefRow, definitions.len);

    for (definitions, out) |def, *dst| {
        dst.* = .{
            .empty = def.slices.len == 0 and def.selectors.len == 0 and def.actions.len == 0 and def.contexts.len == 0 and def.refs.len == 0 and def.listeners.len == 0,
            .default_slice = def.default_slice,
            .slice_names = try column(temp, def.slices, "name"),
            .slice_exports = try column(temp, def.slices, "export_name"),
            .selector_names = try column(temp, def.selectors, "name"),
            .action_names = try column(temp, def.actions, "name"),
            .context_names = try column(temp, def.contexts, "name"),
            .context_exports = try column(temp, def.contexts, "export_name"),
            .context_defaults = try column(temp, def.contexts, "is_default"),
            .ref_names = try column(temp, def.refs, "name"),
            .ref_exports = try column(temp, def.refs, "export_name"),
            .ref_defaults = try column(temp, def.refs, "is_default"),
        };
    }

    return out;
}

pub fn column(temp: std.mem.Allocator, rows: anytype, comptime field: []const u8) ![]const @FieldType(std.meta.Elem(@TypeOf(rows)), field) {
    const values = try temp.alloc(@FieldType(std.meta.Elem(@TypeOf(rows)), field), rows.len);

    for (rows, values) |*row, *value| value.* = @field(row, field);

    return values;
}

fn retainBindings(allocator: std.mem.Allocator, prefix: []const Binding, rows: anytype) std.mem.Allocator.Error![]const Binding {
    if (rows.len == 0) return prefix;

    const result = try allocator.alloc(Binding, std.math.add(usize, prefix.len, rows.len) catch return error.OutOfMemory);

    @memcpy(result[0..prefix.len], prefix);

    for (result[prefix.len..], rows) |*slot, row| {
        slot.* = try zx.columns.bridge(Binding, allocator, row);
        slot.name = try allocator.dupe(u8, row.name);

        if (row.namespace) |ns| slot.namespace = try allocator.dupe(u8, ns);
    }

    return result;
}

pub const Callees = struct {
    const rule = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxMixedCallees", "rx_mixed_callees");
    const Input = rule.ValueInput;
    const CallRowsField = @FieldType(Input, "calls");
    const CallRows = zx.facade.DerefOne(CallRowsField);
    const PublishedField = @FieldType(Input, "published");
    const Published = zx.facade.DerefOne(PublishedField);
    const ReplyOptChild = @typeInfo(@FieldType(Input, "reply")).optional.child;
    const Reply = zx.facade.DerefOne(ReplyOptChild);
    const FunctionsField = @FieldType(Input, "functions");
    const Functions = zx.facade.DerefOne(FunctionsField);
    const Loading = @import("../prepare.zig");
    const LocalSites = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxPlanLocalRefSites", "rx_plan_local_ref_sites");

    fn ensureScoped(a: std.mem.Allocator, list: anytype, site: anytype) !void {
        for (list.items) |item| if (std.mem.eql(u8, item.identity, site.scoped)) return;

        for (list.items) |item| if (std.mem.eql(u8, item.identity, site.orig)) {
            var entry = item;

            entry.identity = try a.dupe(u8, site.scoped);

            return list.append(a, entry);
        };
    }
    fn specializeOne(state: *State, input: LocalSites.ValueInput) State.Error!?u32 {
        var temporary = std.heap.ArenaAllocator.init(state.scratch.child_allocator);

        defer temporary.deinit();

        const res = LocalSites.executeCanonical(temporary.allocator(), input) catch |err| return @import("ahead.zig").Preparation.mapFacadeError(err);

        for (res.scoped) |site| {
            if (site.is_state) try ensureScoped(state.allocator, &state.local_states, site) else try ensureScoped(state.allocator, &state.local_refs, site);
        }

        for (res.clones) |cl| try state.cloneFunctionWithRemap(cl.orig_fn_id, cl.new_fn_id, cl.remap_old, cl.remap_new, cl.store_old, cl.store_new);

        return res.cloned_root_id;
    }
    pub fn load(state: *State, allocator: std.mem.Allocator, cache: *frontend.project.ParseCache, sources: []const frontend.project.Source, module: Loading.Module) State.Error![]zx.ir.FunctionId {
        const calls = module.calls;

        if (calls.len == 0) return &.{};

        const targets = zx.memory.borrowReadColumn(usize, "value", std.mem.bytesAsSlice(@import("../history.zig").Word, std.mem.sliceAsBytes(calls.items(.target))));
        const names = zx.memory.borrowReferencedTextColumn("value", calls.items(.name_source));
        const member_rows = @import("../../call.zig").named.MemberColumns.borrow(&.{"members"}, state.finished.surfaces);
        const MembersField = @FieldType(Published, "members");
        const members = member_rows.view(zx.facade.DerefOne(MembersField));
        const owner = state.owner;
        var arena = std.heap.ArenaAllocator.init(state.scratch.child_allocator);

        defer arena.deinit();

        var buffer: [2048]u8 = undefined;
        var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());
        const published: Published = .{ .present = state.finished.present, .functions = state.finished.functions, .members = members };

        const call_rows: CallRows = .{
            .kinds = calls.items(.target_kind),
            .rows = zx.columns.pointer(@FieldType(CallRows, "rows"), &targets),
            .references = zx.columns.pointer(@FieldType(CallRows, "references"), &names),
        };

        var live: Functions = undefined;
        const a = arena.allocator();
        const has_disp_or_setter = try a.alloc(bool, calls.len);
        const tx_ops = try a.alloc(u8, calls.len);
        var allowed_stores: std.ArrayList([]const u8) = .empty;

        try allowed_stores.appendSlice(a, module.state_identities);
        try allowed_stores.appendSlice(a, state.provided_refs);

        for (state.definitions) |def| {
            for (def.refs) |rf| if (!rf.has_global_init) try allowed_stores.append(a, rf.identity);
        }

        for (0..calls.len) |c| {
            const disp = calls.items(.dispatch)[c];

            has_disp_or_setter[c] = calls.items(.setter)[c] != null or disp != null;
            tx_ops[c] = if (disp) |d| @backingInt(d.tx_op) else 0;
            const src = (disp orelse continue).provider_with_source orelse continue;

            const surface = state.finished.get(src) orelse
                return state.fail(calls.items(.node)[c].location, "Provider dependency has not been analyzed");

            const stores = state.functions.stores.items;

            if (state.finished.function(src)) |fid| try allowed_stores.appendSlice(a, stores[@backingInt(fid)].paths);

            for (surface.members) |m| {
                if (m.id) |fid| try allowed_stores.appendSlice(a, stores[@backingInt(fid)].paths);
            }
        }

        var request: Input = .{
            .calls = call_rows,
            .published = published,
            .functions = undefined,
            .zx_count = state.graph.sources.zx_count,
            .rx_end = state.graph.sources.rx_end,
            .function_count = undefined,
            .cursor = null,
            .reply = null,
            .post = .{
                .has_dispatch_or_setter = has_disp_or_setter,
                .tx_ops = tx_ops,
                .allowed_stores = allowed_stores.items,
                .has_local_state = state.local_states.items.len > 0,
            },
        };

        var reply: Reply = undefined;

        while (true) {
            const table = state.functions.view();
            const stores = zx.columns.slice(@FieldType(Functions, "stores"), table.stores);
            live = .{ .inputs = table.input_types, .outputs = table.output_types, .mut_masks = table.mut_masks, .stores = stores, .modes = zx.columns.slice(@FieldType(Functions, "modes"), table.store_modes) };
            request.functions = live;
            request.function_count = table.count();
            const next = rule.executeCanonical(scratch.allocator(), request) catch |err| return @import("ahead.zig").Preparation.mapFacadeError(err);
            const effect = next.effect;
            const row: usize = @intCast(effect.position);
            const kind = effect.kind;

            switch (kind) {
                .Done => {
                    const bound_ids = std.mem.bytesAsSlice(zx.ir.FunctionId, std.mem.sliceAsBytes(next.cursor.ids));
                    const out_ids = try allocator.dupe(zx.ir.FunctionId, bound_ids);
                    const post = next.post.?;

                    if (post.pctx_row) |bad_row| {
                        return state.reject(calls.items(.node)[@intCast(bad_row)].location, "contract", "function requires Context injected by <Provider capability=... with=... args={...}> and cannot be called directly");
                    }

                    if (post.unauthorized_row) |bad_row| {
                        return state.reject(calls.items(.node)[@intCast(bad_row)].location, "capability", "State slice used by callee is not declared by <State> in this module");
                    }

                    if (post.specialize_rows.len != 0 and (state.local_states.items.len != 0 or state.local_refs.items.len != 0)) {
                        const Preparation = @import("ahead.zig").Preparation;
                        const edges, const fs = .{ try Preparation.collectCallEdges(state, a), try Preparation.collectStoreSlots(state, a) };
                        const ext_flags = try a.alloc(bool, state.functions.count());

                        for (state.functions.externals.items, ext_flags) |ext, *flag| flag.* = ext != null;

                        for (post.specialize_rows) |raw_row| {
                            const call_row: usize = @intCast(raw_row);

                            if (try specializeOne(state, .{
                                .owner = state.graph.modules.items(.path)[owner],
                                .row = call_row,
                                .root_fn_id = @backingInt(bound_ids[call_row]),
                                .next_fn_id = @intCast(state.functions.count()),
                                .fn_count = ext_flags.len,
                                .fn_is_external = ext_flags,
                                .fn_callee_starts = edges.starts,
                                .fn_callee_counts = edges.counts,
                                .fn_callee_ids = edges.ids,
                                .fn_store_starts = fs.starts,
                                .fn_store_counts = fs.counts,
                                .fn_store_paths = fs.paths,
                            })) |cloned| out_ids[call_row] = @fromBackingInt(cloned);
                        }
                    }

                    if (state.local_states.items.len > 0) {
                        const ls = state.local_states.items[state.local_states.items.len - 1];

                        try tagLocalTx(state, state.allocator, ls, post.tx_begin_fns, "__zx_tx_begin");
                        try tagLocalTx(state, state.allocator, ls, post.tx_commit_fns, "__zx_tx_commit");
                    }

                    return out_ids;
                },
                .ImportLibrary => {
                    const edge = state.graph.modules.items(.dependencies)[owner][@intCast(effect.target.?)];
                    const exported = try state.loadLibrary(edge.target.compiled, calls.items(.node)[row].location, "");

                    reply = .{ .function_id = if (exported.function) |id| @backingInt(id) else null, .library = true, .setter = calls.items(.setter)[row] != null, .name = edge.target.compiled.name };
                },
                .CompileSetter => {
                    var loaded: Source.Loaded = undefined;

                    try compile(state, cache, sources, @intCast(effect.target.?), calls.items(.setter)[row].?, .{ .value = loaded.destination() });

                    state.owner = owner;
                    reply = .{ .function_id = loaded.function, .library = false, .setter = false, .name = calls.items(.name_source)[row].value };
                },
                .CompileDispatch => {
                    const dispatch = calls.items(.dispatch)[row].?;
                    const fn_id = try compileDispatch(state, dispatch);

                    reply = .{ .function_id = fn_id, .library = false, .setter = false, .name = null };
                },
                .Reject, .OutsideFunctions => {
                    const location = if (kind == .OutsideFunctions) @import("rx").ast.Location{ .offset = 0, .line = 1, .column = 1 } else if (effect.name orelse false) calls.items(.name_source)[row].value_location else calls.items(.node)[row].location;
                    const message = effect.message.?;

                    if (std.mem.startsWith(u8, message, "RX stage cannot call function")) {
                        return state.reject(location, "contract", message);
                    }

                    return state.fail(location, message);
                },
            }

            request.cursor = next.cursor;
            request.reply = reply;
        }
    }

    fn tagLocalTx(state: *State, alloc: std.mem.Allocator, ls: @import("../../store.zig").Object, fn_ids: []const u32, handle: []const u8) !void {
        for (fn_ids) |raw| {
            const fn_idx: usize = @intCast(raw);

            state.functions.store_modes.items[fn_idx] = .transaction;

            state.functions.stores.items[fn_idx] = .{
                .paths = try alloc.dupe([]const u8, &.{ls.identity}),
                .handles = try alloc.dupe([]const u8, &.{handle}),
                .types = try alloc.dupe(u32, &.{@backingInt(ls.initial.output_type)}),
                .readable = try alloc.dupe(bool, &.{false}),
                .writable = try alloc.dupe(bool, &.{true}),
            };
        }
    }
    pub fn dupeStoreTable(alloc: std.mem.Allocator, paths: []const []const u8, handles: []const []const u8, types: []const u32, readable: []const bool, writable: []const bool) !zx.ir.StoreTable {
        if (paths.len == 0) return .{};

        const dupeStrings = @import("listeners.zig").dupeStrings;

        return .{
            .paths = try dupeStrings(alloc, paths),
            .handles = try dupeStrings(alloc, handles),
            .types = try alloc.dupe(u32, types),
            .readable = try alloc.dupe(bool, readable),
            .writable = try alloc.dupe(bool, writable),
        };
    }

    pub fn linkIr(temp: std.mem.Allocator, state: *State, fn_name: []const u8, input_type: zx.ir.TypeId, output_type: zx.ir.TypeId, store_mode: zx.ir.StoreMode, stores: zx.ir.StoreTable, ir: anytype) State.Error!u32 {
        var loaded: frontend.project.artifact.source_link.Loaded = undefined;

        try @import("effect_hooks.zig").linkSyntheticProgramPub(temp, state, try state.allocator.dupe(u8, fn_name), input_type, output_type, store_mode, stores, &.{}, &.{}, ir, .{ .value = loaded.destination() });

        return loaded.function.?;
    }
    pub fn providerIdentityFn(state: *State, ptype: zx.ir.TypeId) State.Error!u32 {
        const temp = state.scratch.allocator();
        const void_id = @backingInt(frontend.types.scalarId(.void));
        const type_key = @backingInt(ptype);

        if (state.provider_identity_fns.get(type_key)) |cached| return cached;

        const plan = try buildDispatchPlan(temp, .{ .kind = .ProviderIdentity, .fn_count = state.functions.count(), .void_type = void_id, .input_type = type_key });
        const fn_id = try linkIr(temp, state, plan.fn_name, ptype, ptype, .transaction, .{}, plan.ir);

        try state.provider_identity_fns.put(state.backing, type_key, fn_id);

        return fn_id;
    }

    fn buildDispatchPlan(temp: std.mem.Allocator, overrides: anytype) State.Error!@FieldType(@import("listeners.zig").op_output, "BuildDispatchPlan") {
        const PlanIn = @FieldType(@import("listeners.zig").op_input, "BuildDispatchPlan");
        const req = std.mem.zeroInit(PlanIn, overrides);

        return (try @import("listeners.zig").execOp(temp, "BuildDispatchPlan", req)).BuildDispatchPlan;
    }
    fn compileDispatch(state: *State, dispatch: Loading.DispatchTarget) State.Error!u32 {
        const alloc = state.allocator;
        const temp = state.scratch.allocator();
        const void_type = frontend.types.scalarId(.void);
        const void_id = @backingInt(void_type);

        if (dispatch.provider_ref != null) {
            if (dispatch.provider_ref_mode == .args or dispatch.provider_ref_mode == .init) {
                const rf = &state.definitions[dispatch.provider_ref_def.?].refs[dispatch.provider_ref_idx.?];

                return @backingInt(try state.ensureRefInitFn(rf));
            }

            return providerIdentityFn(state, void_type);
        }

        if (dispatch.provider_type) |ptype| {
            return providerIdentityFn(state, ptype);
        }

        if (dispatch.tx_op != .none) {
            const plan = if (dispatch.tx_op == .begin) try buildDispatchPlan(temp, .{
                .kind = .TxBegin,
                .fn_count = state.functions.count(),
                .void_type = void_id,
                .input_type = void_id,
                .slice_identity = dispatch.slice_identity,
                .slice_type = @backingInt(dispatch.slice_type),
            }) else try buildDispatchPlan(temp, .{
                .kind = .TxCommit,
                .fn_count = state.functions.count(),
                .void_type = void_id,
                .input_type = void_id,
                .slice_identity = dispatch.slice_identity,
                .slice_type = @backingInt(dispatch.slice_type),
            });

            const stores = try dupeStoreTable(alloc, plan.store_paths, plan.store_handles, plan.store_types, plan.store_readable, plan.store_writable);

            return linkIr(temp, state, plan.fn_name, void_type, void_type, if (plan.is_transaction) .transaction else .orchestration, stores, plan.ir);
        }

        if (dispatch.emit_event) |ev_name| {
            const key = try std.fmt.allocPrint(temp, "event::{s}", .{ev_name});

            if (state.listener_dispatchers.get(key)) |disp| return @backingInt(disp.defer_fn_id);
            if (state.context_default_fns.get("__zx_emit_noop")) |cached| return cached;

            const plan = try buildDispatchPlan(temp, .{ .kind = .EmitNoop, .fn_count = state.functions.count(), .void_type = void_id, .input_type = void_id });
            const fn_id = try linkIr(temp, state, plan.fn_name, void_type, void_type, .transaction, .{}, plan.ir);

            try state.context_default_fns.put(state.backing, "__zx_emit_noop", fn_id);

            return fn_id;
        }

        const reducer = dispatch.reducer.?;
        const red = reducer.program;
        const red_id = state.functions.count();
        const wrapper_in_type = reducer.payload_type orelse void_type;

        const plan = try buildDispatchPlan(temp, .{
            .kind = .Reducer,
            .fn_count = red_id,
            .void_type = void_id,
            .input_type = @backingInt(wrapper_in_type),
            .slice_identity = dispatch.slice_identity,
            .slice_type = @backingInt(dispatch.slice_type),
            .reducer_file = red.file_name,
            .reducer_name = reducer.name,
            .reducer_fn_id = @as(u32, @intCast(red_id)),
            .reducer_input_type = @backingInt(red.input_type),
            .has_payload = reducer.payload_type != null,
        });

        var red_fn = frontend.functionFromProgram(red);

        red_fn.file_name = try alloc.dupe(u8, plan.reducer_fn_name);

        try state.functions.append(alloc, red_fn);

        const stores = try dupeStoreTable(alloc, plan.store_paths, plan.store_handles, plan.store_types, plan.store_readable, plan.store_writable);
        const inner_id = try linkIr(temp, state, plan.fn_name, wrapper_in_type, void_type, .transaction, stores, plan.ir);

        if (state.listener_dispatchers.get(plan.action_key)) |disp| {
            const wrap = (try @import("listeners.zig").execOp(temp, "BuildListenerWrap", .{
                .fn_name = plan.fn_name,
                .inner_id = inner_id,
                .wrapper_in_type = @backingInt(wrapper_in_type),
                .wrapper_in_void = @backingInt(wrapper_in_type) == void_id,
                .inner_paths = plan.store_paths,
                .inner_types = plan.store_types,
                .inner_readable = plan.store_readable,
                .inner_writable = plan.store_writable,
                .disp_defer_fn_id = @backingInt(disp.defer_fn_id),
                .disp_has_payload = disp.payload_type != null,
                .disp_paths = disp.stores.paths,
                .disp_types = disp.stores.types,
                .disp_readable = disp.stores.readable,
                .disp_writable = disp.stores.writable,
            })).BuildListenerWrap;

            const wrap_stores = try dupeStoreTable(alloc, wrap.stores.paths, wrap.stores.handles, wrap.stores.types, wrap.stores.readable, wrap.stores.writable);

            return linkIr(temp, state, wrap.wrap_name, wrapper_in_type, void_type, .orchestration, wrap_stores, wrap.ir);
        }

        return inner_id;
    }
};
