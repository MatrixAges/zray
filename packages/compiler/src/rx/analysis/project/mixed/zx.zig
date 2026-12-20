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

    if (checking) if (try parsed.check(bindings)) |issue| return diagnostic(state, source, issue);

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
        .native_modules = state.native_modules.count(),
        .initializers = state.initializers.items.len,
        .signature = prepared.signature,
        .members = prepared.bindings.published,
    } };
}

pub fn current(state: *const State, analyzed: Analyzed) bool {
    return Body.accept(state, analyzed.native_modules, analyzed.initializers, analyzed.functions, null);
}

pub fn link(state: *State, analyzed: Analyzed, destination: Finished.Destination) State.Error!void {
    var program = analyzed.result.value.ir;
    program.native_modules = state.native_modules.view();
    program.exports, program.constant_exports = .{ analyzed.signature.signature.exports, analyzed.signature.signature.constant_exports };

    const first_function = state.functions.count();

    const body: Source.Input = .{
        .program = program,
        .function_suffix = if (analyzed.result.function_suffix) |tail| tail.* else null,
        .nominal_types = analyzed.result.nominal_types,
        .members = analyzed.members,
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

        for (methods[surface.members.len..]) |*method| {
            for (signature.members) |member| {
                if (!std.mem.eql(u8, method.name, member.name)) continue;

                const real = table.get(method.output_type.?).tuple;
                const declared = table.get(member.ports.output_type).tuple;

                for (0..2) |i| try Cursor.remap(state.allocator, table, &state.functions, first_type, first_function, real.values[i], declared.values[i]);
                try Cursor.remap(state.allocator, table, &state.functions, first_type, first_function, @backingInt(method.input_type.?), @backingInt(member.ports.input_type));
                try Cursor.remap(state.allocator, table, &state.functions, first_type, first_function, @backingInt(method.output_type.?), @backingInt(member.ports.output_type));

                method.input_type = member.ports.input_type;
                method.output_type = member.ports.output_type;

                break;
            }
        }

        for (methods[0..surface.members.len]) |*member| {
            if (member.output_type == surface.output_type) member.output_type = signature.ports.output_type;
        }

        surface.members = methods;
        surface.output_type = signature.ports.output_type;

        state.types.base_index.invalidate();
    };

    if (isGenerator(analyzed.parsed)) try registerGenModule(state, analyzed, program, first_function);
    try publishSourceCapabilitiesAndHooks(state, analyzed, surface);
}

fn findBindingByName(items: []const Binding, name: []const u8) ?Binding {
    for (items) |item| {
        if (std.mem.eql(u8, item.name, name)) return item;
    }

    return null;
}

fn findExportTypeByName(items: []const zx.ir.Export, name: []const u8) ?zx.ir.TypeId {
    for (items) |item| {
        if (std.mem.eql(u8, item.name, name)) return item.type_id;
    }

    return null;
}

fn toSpan(raw: anytype) zx.Span {
    return .{ .start = @intCast(raw.start), .end = @intCast(raw.end) };
}

fn publishSourceCapabilitiesAndHooks(state: *State, analyzed: Analyzed, surface: anytype) State.Error!void {
    return switch (analyzed.parsed.*) {
        .native => |r| publishSourceCapabilitiesAndHooksParsed(state, analyzed, surface, r.value.parsed.source, r.value.parsed.output),
        .indexed => |*r| publishSourceCapabilitiesAndHooksParsed(state, analyzed, surface, r.source, r.output),
    };
}

fn publishSourceCapabilitiesAndHooksParsed(state: *State, analyzed: Analyzed, surface: anytype, source: []const u8, output: anytype) State.Error!void {
    var has_any = false;

    for (output.declarations) |decl| {
        if (decl.capability or decl.hook) {
            has_any = true;

            break;
        }
    }

    if (!has_any) return;

    const allocator = state.allocator;
    const temp = state.scratch.allocator();
    var members: std.ArrayList(Binding) = .empty;

    try members.appendSlice(allocator, surface.members);

    const cap_marker = "#__zx_cap_";

    for (output.declarations) |decl| {
        if (decl.capability) {
            const cap_name = source[@intCast(decl.name.start)..@intCast(decl.name.end)];
            var seen: std.ArrayList([]const u8) = .empty;

            defer seen.deinit(temp);

            const pair_count: usize = @intCast(decl.count);
            const first: usize = @intCast(decl.first);

            for (0..pair_count) |i| {
                const mem_span = output.members[first + 2 * i];
                const tgt_span = output.members[first + 2 * i + 1];
                const mem_name = source[@intCast(mem_span.start)..@intCast(mem_span.end)];
                const tgt_name = source[@intCast(tgt_span.start)..@intCast(tgt_span.end)];

                for (seen.items) |prev| {
                    if (std.mem.eql(u8, prev, mem_name)) {
                        return diagnostic(state, source, .{ .code = .name, .span = toSpan(mem_span), .message = "duplicate capability member" });
                    }
                }

                try seen.append(temp, mem_name);

                const imp = findBindingByName(analyzed.bindings.functions, tgt_name) orelse
                    findBindingByName(analyzed.bindings.published, tgt_name) orelse

                    return diagnostic(state, source, .{ .code = .capability, .span = toSpan(tgt_span), .message = "capability member target function is missing" });

                const fn_id = imp.id orelse
                    return diagnostic(state, source, .{ .code = .capability, .span = toSpan(tgt_span), .message = "capability member must reference a concrete function" });

                if (imp.intrinsic != null) {
                    return diagnostic(state, source, .{ .code = .capability, .span = toSpan(tgt_span), .message = "capability member cannot reference an intrinsic" });
                }

                const tag = try std.fmt.allocPrint(allocator, "__zx_cap_{s}__{s}", .{ cap_name, mem_name });

                try members.append(allocator, .{
                    .name = tag,
                    .id = fn_id,
                    .input_type = imp.input_type,
                    .output_type = imp.output_type,
                    .intrinsic = null,
                });

                const fn_idx: usize = @backingInt(fn_id);
                const existing = state.functions.files.items[fn_idx];

                if (std.mem.indexOf(u8, existing, cap_marker)) |sep| {
                    const existing_tag = existing[sep + 1 ..];

                    if (!std.mem.eql(u8, existing_tag, tag)) {
                        return diagnostic(state, source, .{ .code = .capability, .span = toSpan(tgt_span), .message = "function cannot belong to multiple capability methods" });
                    }
                } else {
                    state.functions.files.items[fn_idx] = try std.fmt.allocPrint(allocator, "{s}#{s}", .{ existing, tag });
                }
            }
        } else if (decl.hook) {
            const hook_name = source[@intCast(decl.name.start)..@intCast(decl.name.end)];

            if (!std.mem.startsWith(u8, hook_name, "use") or hook_name.len <= 3) {
                return diagnostic(state, source, .{ .code = .contract, .span = toSpan(decl.name), .message = "export hook name must start with 'use'" });
            }

            const ret_node = output.types.nodes[@intCast(decl.value)];

            if (ret_node.kind != .Named) {
                return diagnostic(state, source, .{ .code = .contract, .span = toSpan(decl.name), .message = "export hook must return a capability type" });
            }

            const ret_name = source[@intCast(ret_node.name.start)..@intCast(ret_node.name.end)];

            const cap_type_id = findExportTypeByName(surface.exports, ret_name) orelse
                findExportTypeByName(analyzed.signature.type_imports, ret_name) orelse

                return diagnostic(state, source, .{ .code = .contract, .span = toSpan(decl.name), .message = "export hook must return a capability type" });

            const tv = state.types.items.view().get(cap_type_id);

            if (tv != .enumeration or tv.enumeration.members.len != 1 or !std.mem.eql(u8, tv.enumeration.members[0], "capability")) {
                return diagnostic(state, source, .{ .code = .contract, .span = toSpan(decl.name), .message = "export hook must return a capability type" });
            }

            try members.append(allocator, .{
                .name = try allocator.dupe(u8, hook_name),
                .id = null,
                .input_type = null,
                .output_type = cap_type_id,
                .intrinsic = .capabilityHook,
            });
        }
    }

    surface.members = members.items;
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
    pub fn execute(temp: std.mem.Allocator, state: *const State, edge_count: usize, entries: []const EntryPtr, declarations: Declarations) State.Error!MixRule.ValueOutput {
        return MixRule.executeCanonical(temp, .{
            .edge_count = edge_count,
            .entries = entries,
            .declarations = declarations,
            .type_kinds = state.types.items.kinds.items,
            .inputs = state.functions.input_types.items,
            .outputs = state.functions.output_types.items,
        }) catch |err| return @import("ahead.zig").Preparation.mapFacadeError(err);
    }
};

fn collectImports(state: *State, allocator: std.mem.Allocator, parsed: *const Parse, index: usize, sig: *const Signature, source_text: []const u8) State.Error!Imports {
    const Declarations = MixBatch.Declarations;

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
    var gen_imports: std.ArrayList(frontend.project.GeneratorImport) = .empty;
    var state_imports: std.ArrayList(StateImport) = .empty;
    var selector_imports: std.ArrayList(SelectorImport) = .empty;
    var action_imports: std.ArrayList(ActionImport) = .empty;
    var context_imports: std.ArrayList(ContextImport) = .empty;
    var ref_imports: std.ArrayList(RefImport) = .empty;
    var hook_names: HookNameLists = .{};

    for (sig.function_imports) |imp| _ = try hook_names.record(allocator, imp.intrinsic, imp.name);

    var cursor_imports: std.ArrayList(Binding) = .empty;

    if (edges.len == decls.imports.len) {
        const slots = try temp.alloc(MixBatch.Slot, decls.imports.len);

        for (edges, decls.imports, slots, 0..) |edge, declaration, *slot, row| {
            if (declaration.kind == .TypeOnly or edge.target == .native) continue;

            if (edge.target == .source and edge.target.source >= state.graph.sources.rx_end) {
                const def_idx = edge.target.source - state.graph.sources.rx_end;
                const loc = edge.locate(source_text);
                const invalid = "cannot import .store.rx directly from ZX; use .state.zx";

                if (def_idx >= state.definitions.len) return state.fail(loc, invalid);

                const def = &state.definitions[def_idx];

                if (def.slices.len == 0 and def.selectors.len == 0 and def.actions.len == 0 and
                    def.contexts.len == 0 and def.refs.len == 0 and def.listeners.len == 0) return state.fail(loc, invalid);

                if (declaration.exported) return state.fail(loc, "re-exporting a state slice is not supported");
                if (declaration.wildcard) return state.fail(loc, "namespace import of a state module is not supported");
                try bindDefImportPub(state, allocator, source, loc, declaration, decls.names, decls.originals, def, &state_imports, &selector_imports, &action_imports, &context_imports, &ref_imports);

                continue;
            }

            const generator = if (edge.target == .source) state.finished.generatorModule(edge.target.source) else null;

            if (generator) |gen_idx| {
                const first: usize = @intCast(declaration.first);
                const count: usize = @intCast(declaration.count);

                const reexports_default = for (decls.originals[first..][0..count]) |sp| {
                    if (std.mem.eql(u8, source[sp.start..sp.end], "default")) break true;
                } else false;

                if (declaration.exported and (declaration.kind == .Function or reexports_default))
                    return state.fail(edge.locate(source_text), "re-exporting a generator function is not supported");

                if (declaration.kind == .Function) {
                    if (declaration.wildcard) return state.fail(edge.locate(source_text), "namespace import of a generator module is not supported");
                    if (count != 1) return state.fail(edge.locate(source_text), "default generator import requires one binding");

                    const tok = decls.names[first];

                    try gen_imports.append(allocator, .{ .name = try allocator.dupe(u8, source[tok.start..tok.end]), .module_idx = gen_idx });

                    continue;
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

            if (declaration.kind == .Function and !declaration.exported and !declaration.wildcard) {
                if (function) |id| try Cursor.importMethods(allocator, &cursor_imports, state.types.items.view(), @fromBackingInt(state.functions.output_types.items[@backingInt(id)]), members);
            }

            try entries.append(temp, slot.populate(row, edge.target == .source, function, types, constants, members));
        }
    }

    const outcome = try MixBatch.execute(temp, state, edges.len, entries.items, decls);

    if (outcome.message) |message| {
        const loc = if (outcome.failed_row) |r| edges[@intCast(r)].locate(source_text) else @import("rx").ast.Location{ .offset = 0, .line = 1, .column = 1 };

        return state.fail(loc, message);
    }

    const declared = try retainBindings(allocator, sig.function_imports, outcome.functions);
    const functions = if (cursor_imports.items.len == 0) declared else try std.mem.concat(allocator, Binding, &.{ declared, cursor_imports.items });

    var out: Imports = .{
        .functions = functions,
        .published = try retainBindings(allocator, sig.reexport_functions, outcome.published),
        .generator_imports = try gen_imports.toOwnedSlice(allocator),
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

pub const HookNameLists = struct {
    const fields = .{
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

pub fn bindDefImportPub(
    state: *State,
    allocator: std.mem.Allocator,
    source: []const u8,
    loc: rx.ast.Location,
    declaration: anytype,
    names_slice: anytype,
    originals_slice: anytype,
    def: *const @import("../../store.zig").Definition,
    state_imports: *std.ArrayList(StateImport),
    selector_imports: *std.ArrayList(SelectorImport),
    action_imports: *std.ArrayList(ActionImport),
    context_imports: *std.ArrayList(ContextImport),
    ref_imports: *std.ArrayList(RefImport),
) State.Error!void {
    var arena = std.heap.ArenaAllocator.init(state.scratch.child_allocator);

    defer arena.deinit();

    const temp = arena.allocator();
    const first: usize = @intCast(declaration.first);
    const count: usize = @intCast(declaration.count);
    const is_default = declaration.kind == .Function;

    const res = (try @import("listeners.zig").execOp(temp, "ResolveDefImport", .{
        .is_default = is_default,
        .orig_names = if (is_default) &.{} else try importNames(temp, source, originals_slice[first..][0..count]),
        .local_names = try importNames(temp, source, names_slice[first..][0..count]),
        .default_slice = def.default_slice,
        .slice_exports = try column(temp, def.slices, "export_name"),
        .selector_names = try column(temp, def.selectors, "name"),
        .action_names = try column(temp, def.actions, "name"),
        .context_exports = try column(temp, def.contexts, "export_name"),
        .context_defaults = try column(temp, def.contexts, "is_default"),
        .ref_exports = try column(temp, def.refs, "export_name"),
        .ref_defaults = try column(temp, def.refs, "is_default"),
    })).ResolveDefImport;

    if (!res.ok) return state.fail(loc, try allocator.dupe(u8, res.error_message));

    for (res.matches) |m| {
        const name = try allocator.dupe(u8, m.local_name);
        const i: usize = @intCast(m.index);
        const member = m.kind;

        switch (member) {
            .Slice => try state_imports.append(allocator, .{ .local_name = name, .slice = &def.slices[i], .location = loc }),
            .Selector => try selector_imports.append(allocator, .{ .local_name = name, .selector = &def.selectors[i], .slice = &def.slices[def.selectors[i].slice_index], .location = loc }),
            .Action => try action_imports.append(allocator, .{ .local_name = name, .action = &def.actions[i], .location = loc }),
            .Context => try context_imports.append(allocator, .{ .local_name = name, .context = &def.contexts[i], .location = loc }),
            .Ref => try ref_imports.append(allocator, .{ .local_name = name, .ref = &def.refs[i], .location = loc }),
        }
    }
}

fn importNames(temp: std.mem.Allocator, source: []const u8, tokens: anytype) ![]const []const u8 {
    const names = try temp.alloc([]const u8, tokens.len);

    for (tokens, names) |tok, *name| name.* = source[@intCast(tok.start)..@intCast(tok.end)];

    return names;
}

fn column(temp: std.mem.Allocator, rows: anytype, comptime field: []const u8) ![]const @FieldType(std.meta.Elem(@TypeOf(rows)), field) {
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

        var request: Input = .{
            .calls = call_rows,
            .published = published,
            .functions = undefined,
            .zx_count = state.graph.sources.zx_count,
            .rx_end = state.graph.sources.rx_end,
            .function_count = undefined,
            .cursor = null,
            .reply = null,
        };

        var reply: Reply = undefined;

        while (true) {
            const table = state.functions.view();
            const stores = zx.columns.slice(@FieldType(Functions, "stores"), table.stores);
            live = .{ .inputs = table.input_types, .outputs = table.output_types, .stores = stores, .modes = zx.columns.slice(@FieldType(Functions, "modes"), table.store_modes) };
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
                    const Preparation = @import("ahead.zig").Preparation;
                    const a = arena.allocator();
                    const edges, const fs = .{ try Preparation.collectCallEdges(state, a), try Preparation.collectStoreSlots(state, a) };
                    const ext_flags = try a.alloc(bool, state.functions.count());

                    for (state.functions.externals.items, ext_flags) |ext, *flag| flag.* = ext != null;

                    for (0..calls.len) |call_row| {
                        if (calls.items(.setter)[call_row] != null or calls.items(.dispatch)[call_row] != null) continue;

                        const tk = calls.items(.target_kind)[call_row];

                        if (tk != .Source and tk != .NamedSource) continue;
                        if (calls.items(.target)[call_row] >= state.graph.sources.rx_end) continue;

                        if (calls.items(.target)[call_row] < state.graph.sources.zx_count) {
                            const fn_stores = state.functions.stores.items[@backingInt(bound_ids[call_row])];

                            const authorized = (try @import("listeners.zig").execOp(a, "CheckCalleeStores", .{
                                .store_paths = fn_stores.paths,
                                .store_handles = fn_stores.handles,
                                .allowed = module.state_identities,
                            })).CheckCalleeStores;

                            if (!authorized) return state.reject(calls.items(.node)[call_row].location, "capability", "State slice used by callee is not declared by <State> in this module");
                        }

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

                    if (state.local_states.items.len > 0) {
                        const ls = state.local_states.items[state.local_states.items.len - 1];
                        const alloc = state.allocator;

                        for (0..calls.len) |call_row| {
                            const disp = calls.items(.dispatch)[call_row] orelse continue;

                            if (disp.tx_op == .none) continue;

                            const fn_idx: usize = @backingInt(out_ids[call_row]);

                            if (state.functions.stores.items[fn_idx].paths.len != 0) continue;

                            const handle: []const u8 = if (disp.tx_op == .begin) "__zx_tx_begin" else "__zx_tx_commit";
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

                    return out_ids;
                },
                .ImportLibrary => {
                    const edge = state.graph.modules.items(.dependencies)[owner][@intCast(effect.target.?)];
                    const exported = try state.loadLibrary(edge.target.compiled, calls.items(.node)[row].location, "");

                    reply = .{ .function_id = if (exported.function) |id| @backingInt(id) else null, .library = true, .setter = calls.items(.setter)[row] != null };
                },
                .CompileSetter => {
                    var loaded: Source.Loaded = undefined;

                    try compile(state, cache, sources, @intCast(effect.target.?), calls.items(.setter)[row].?, .{ .value = loaded.destination() });

                    state.owner = owner;
                    reply = .{ .function_id = loaded.function, .library = false, .setter = false };
                },
                .CompileDispatch => {
                    const dispatch = calls.items(.dispatch)[row].?;
                    const fn_id = try compileDispatch(state, dispatch);

                    reply = .{ .function_id = fn_id, .library = false, .setter = false };
                },
                .Reject, .OutsideFunctions => {
                    const location = if (kind == .OutsideFunctions) @import("rx").ast.Location{ .offset = 0, .line = 1, .column = 1 } else if (effect.name orelse false) calls.items(.name_source)[row].value_location else calls.items(.node)[row].location;

                    return state.fail(location, effect.message.?);
                },
            }

            request.cursor = next.cursor;
            request.reply = reply;
        }
    }

    const op_rule = zx.facade.Operation(@import("generated_rx_analysis_facade"), "RxListenerOp", "rx_listener_op");
    const SimpleFnRequest = @FieldType(op_rule.ValueInput, "BuildSimpleFnIr");

    pub fn unitNoop(void_type: zx.ir.TypeId) SimpleFnRequest {
        return .{
            .kind = .UnitNoop,
            .void_type = @backingInt(void_type),
            .input_type = @backingInt(void_type),
            .slice_type = 0,
            .reducer_fn_id = 0,
            .reducer_input_type = 0,
            .has_payload = false,
        };
    }

    pub fn linkSimpleFn(
        temp: std.mem.Allocator,
        state: *State,
        file_name: []const u8,
        input_type: zx.ir.TypeId,
        output_type: zx.ir.TypeId,
        store_mode: zx.ir.StoreMode,
        stores: zx.ir.StoreTable,
        simple_req: SimpleFnRequest,
    ) State.Error!u32 {
        const ir = (try @import("listeners.zig").execOp(temp, "BuildSimpleFnIr", simple_req)).BuildSimpleFnIr;
        var loaded: frontend.project.artifact.source_link.Loaded = undefined;

        try @import("effect_hooks.zig").linkSyntheticProgramPub(temp, state, file_name, input_type, output_type, store_mode, stores, &.{}, &.{}, ir, .{ .value = loaded.destination() });

        return loaded.function.?;
    }
    fn compileDispatch(state: *State, dispatch: Loading.DispatchTarget) State.Error!u32 {
        const alloc = state.allocator;
        const temp = state.scratch.allocator();
        const void_type = frontend.types.scalarId(.void);
        const void_id = @backingInt(void_type);

        if (dispatch.provider_type) |ptype| {
            const type_key = @backingInt(ptype);

            if (state.provider_identity_fns.get(type_key)) |cached| return cached;

            const fn_name = try std.fmt.allocPrint(alloc, "__zx_provider_id_{d}", .{state.functions.count()});

            const fn_id = try linkSimpleFn(temp, state, fn_name, ptype, ptype, .transaction, .{}, .{
                .kind = .ProviderIdentity,
                .void_type = void_id,
                .input_type = type_key,
                .slice_type = 0,
                .reducer_fn_id = 0,
                .reducer_input_type = 0,
                .has_payload = false,
            });

            try state.provider_identity_fns.put(alloc, type_key, fn_id);

            return fn_id;
        }

        const noop = unitNoop(void_type);

        if (dispatch.tx_op != .none) {
            const has_store = dispatch.slice_identity.len > 0;
            const handle: []const u8 = if (dispatch.tx_op == .begin) "__zx_tx_begin" else "__zx_tx_commit";
            const fn_name = try std.fmt.allocPrint(alloc, "{s}_{d}", .{ handle, state.functions.count() });

            const store_table: zx.ir.StoreTable = if (has_store) .{
                .paths = &.{dispatch.slice_identity},
                .handles = &.{handle},
                .types = &.{@backingInt(dispatch.slice_type)},
                .readable = &.{false},
                .writable = &.{true},
            } else .{};

            return linkSimpleFn(
                temp,
                state,
                fn_name,
                void_type,
                void_type,
                if (has_store) .transaction else .orchestration,
                store_table,
                noop,
            );
        }

        if (dispatch.emit_event) |ev_name| {
            const key = try std.fmt.allocPrint(temp, "event::{s}", .{ev_name});

            if (state.listener_dispatchers.get(key)) |disp| {
                return @backingInt(disp.defer_fn_id);
            }

            if (state.context_default_fns.get("__zx_emit_noop")) |cached| return cached;

            const fn_name = try std.fmt.allocPrint(alloc, "__zx_emit_noop_{d}", .{state.functions.count()});
            const fn_id = try linkSimpleFn(temp, state, fn_name, void_type, void_type, .transaction, .{}, noop);

            try state.context_default_fns.put(alloc, "__zx_emit_noop", fn_id);

            return fn_id;
        }

        const reducer = dispatch.reducer.?;
        const red = reducer.program;
        const red_id = state.functions.count();
        var red_fn = frontend.functionFromProgram(red);

        red_fn.file_name = try std.fmt.allocPrint(alloc, "{s}::{s}::reducer", .{ red.file_name, reducer.name });

        try state.functions.append(alloc, red_fn);

        const wrapper_in_type = reducer.payload_type orelse void_type;

        const store_table: zx.ir.StoreTable = .{
            .paths = &.{dispatch.slice_identity},
            .handles = &.{"__zx_apply_dispatch"},
            .types = &.{@backingInt(dispatch.slice_type)},
            .readable = &.{true},
            .writable = &.{true},
        };

        const fn_name = try std.fmt.allocPrint(alloc, "{s}::{s}", .{ red.file_name, reducer.name });

        const inner_id = try linkSimpleFn(temp, state, fn_name, wrapper_in_type, void_type, .transaction, store_table, .{
            .kind = .ReducerDispatch,
            .void_type = void_id,
            .input_type = @backingInt(wrapper_in_type),
            .slice_type = @backingInt(dispatch.slice_type),
            .reducer_fn_id = @intCast(red_id),
            .reducer_input_type = @backingInt(red.input_type),
            .has_payload = reducer.payload_type != null,
        });

        const act_key = try std.fmt.allocPrint(temp, "action::{s}::{s}", .{ dispatch.slice_identity, reducer.name });

        if (state.listener_dispatchers.get(act_key)) |disp| {
            return compileDispatchWithListener(alloc, temp, state, inner_id, wrapper_in_type, store_table, disp, fn_name);
        }

        return inner_id;
    }
    fn compileDispatchWithListener(
        alloc: std.mem.Allocator,
        temp: std.mem.Allocator,
        state: *State,
        inner_id: u32,
        wrapper_in_type: zx.ir.TypeId,
        inner_stores: zx.ir.StoreTable,
        disp: State.ListenerDispatcher,
        fn_name: []const u8,
    ) State.Error!u32 {
        const void_type = frontend.types.scalarId(.void);
        const union_stores = try @import("effect_hooks.zig").buildUnionStoresPub(alloc, inner_stores, disp.stores);
        const slots = try std.mem.concat(temp, u32, &.{ union_stores.a_slots, union_stores.b_slots });

        const ir_res = (try @import("listeners.zig").execOp(temp, "BuildDispatchIr", .{
            .input_type = @backingInt(wrapper_in_type),
            .input_void = @backingInt(wrapper_in_type) == @backingInt(void_type),
            .callee_fn_ids = &.{ inner_id, @backingInt(disp.defer_fn_id) },
            .callee_takes_payload = &.{ @backingInt(wrapper_in_type) != @backingInt(void_type), disp.payload_type != null },
            .slot_first = &.{ 0, @intCast(union_stores.a_slots.len) },
            .slot_count = &.{ @intCast(union_stores.a_slots.len), @intCast(union_stores.b_slots.len) },
            .slot_indices = slots,
        })).BuildDispatchIr;

        const name = try std.fmt.allocPrint(alloc, "{s}::__zx_lst_wrap", .{fn_name});
        var loaded: frontend.project.artifact.source_link.Loaded = undefined;

        try @import("effect_hooks.zig").linkSyntheticProgramPub(temp, state, name, wrapper_in_type, void_type, .orchestration, union_stores.stores, &.{}, &.{}, ir_res, .{ .value = loaded.destination() });

        return loaded.function.?;
    }
};
