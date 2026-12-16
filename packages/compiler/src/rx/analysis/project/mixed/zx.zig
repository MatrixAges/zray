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
            return state.reject(.{ .offset = 0, .line = 1, .column = 1 }, "contract", "State hooks cannot be combined with legacy Store setter");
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

/// Drops a module's retained AST syntax in one-shot builds once linking has consumed it (excluding Store setters, which may be compiled per call site).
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
            .value = if (c.value == .string) .{ .string = try allocator.dupe(u8, c.value.string) } else c.value,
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
        return self.state_imports.len != 0 or self.selector_imports.len != 0 or self.action_imports.len != 0 or
            self.context_imports.len != 0 or self.ref_imports.len != 0 or self.context_callees.len != 0 or
            self.use_state_names.len != 0 or self.use_reducer_names.len != 0 or self.use_memo_names.len != 0 or
            self.use_effect_names.len != 0 or self.use_emit_names.len != 0 or
            self.use_selector_names.len != 0 or self.use_dispatch_names.len != 0 or
            self.use_context_names.len != 0 or self.use_ref_names.len != 0;
    }
};

fn collectImports(state: *State, allocator: std.mem.Allocator, parsed: *const Parse, index: usize, sig: *const Signature, source_text: []const u8) State.Error!Imports {
    const rule = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxMixedImportBindings", "rx_mixed_import_bindings");
    const Input = rule.ValueInput;
    const EntryPtr = std.meta.Elem(@FieldType(Input, "entries"));
    const Entry = zx.facade.DerefOne(EntryPtr);
    const DeclarationsField = @FieldType(Input, "declarations");
    const Declarations = zx.facade.DerefOne(DeclarationsField);

    const source, const output = switch (parsed.*) {
        .native => |native| .{ native.value.parsed.source, native.value.parsed.output },
        .indexed => |indexed| .{ indexed.source, indexed.output },
    };

    const imports = zx.columns.slice(@FieldType(Declarations, "imports"), output.imports);
    const names_slice = zx.columns.slice(@FieldType(Declarations, "names"), output.import_names);
    const originals_slice = zx.columns.slice(@FieldType(Declarations, "originals"), output.import_sources);
    const edges = state.graph.modules.items(.dependencies)[index];

    if (edges.len == 0 and imports.len == 0) return .{ .functions = sig.function_imports, .published = sig.reexport_functions };

    defer _ = state.import_scratch.reset(.{ .retain_with_limit = 256 << 10 });
    const temp = state.import_scratch.allocator();
    var entries: std.ArrayList(EntryPtr) = .empty;
    var gen_imports: std.ArrayList(frontend.project.GeneratorImport) = .empty;
    var state_imports: std.ArrayList(StateImport) = .empty;
    var selector_imports: std.ArrayList(SelectorImport) = .empty;
    var action_imports: std.ArrayList(ActionImport) = .empty;
    var context_imports: std.ArrayList(ContextImport) = .empty;
    var ref_imports: std.ArrayList(RefImport) = .empty;
    var context_callees: std.ArrayList(ContextCalleeImport) = .empty;
    var use_state_names: std.ArrayList([]const u8) = .empty;
    var use_reducer_names: std.ArrayList([]const u8) = .empty;
    var use_memo_names: std.ArrayList([]const u8) = .empty;
    var use_effect_names: std.ArrayList([]const u8) = .empty;
    var use_emit_names: std.ArrayList([]const u8) = .empty;
    var use_selector_names: std.ArrayList([]const u8) = .empty;
    var use_dispatch_names: std.ArrayList([]const u8) = .empty;
    var use_context_names: std.ArrayList([]const u8) = .empty;
    var use_ref_names: std.ArrayList([]const u8) = .empty;

    for (sig.function_imports) |imp| {
        if (imp.intrinsic == .useState) {
            try use_state_names.append(allocator, try allocator.dupe(u8, imp.name));
        } else if (imp.intrinsic == .useReducer) {
            try use_reducer_names.append(allocator, try allocator.dupe(u8, imp.name));
        } else if (imp.intrinsic == .useMemo) {
            try use_memo_names.append(allocator, try allocator.dupe(u8, imp.name));
        } else if (imp.intrinsic == .useEffect) {
            try use_effect_names.append(allocator, try allocator.dupe(u8, imp.name));
        } else if (imp.intrinsic == .useEmit) {
            try use_emit_names.append(allocator, try allocator.dupe(u8, imp.name));
        } else if (imp.intrinsic == .useSelector) {
            try use_selector_names.append(allocator, try allocator.dupe(u8, imp.name));
        } else if (imp.intrinsic == .useDispatch) {
            try use_dispatch_names.append(allocator, try allocator.dupe(u8, imp.name));
        } else if (imp.intrinsic == .useContext) {
            try use_context_names.append(allocator, try allocator.dupe(u8, imp.name));
        } else if (imp.intrinsic == .useRef) {
            try use_ref_names.append(allocator, try allocator.dupe(u8, imp.name));
        }
    }

    var cursor_imports: std.ArrayList(Binding) = .empty;

    if (edges.len == imports.len) {
        const Slot = struct {
            exports: zx.memory.NamedRows,
            constants: zx.memory.TextColumn,
            member_columns: Binding.Columns,
            members: zx.facade.DerefOne(@FieldType(Entry, "members")),
            entry: Entry,
        };

        const slots = try temp.alloc(Slot, imports.len);

        for (edges, imports, slots, 0..) |edge, declaration, *slot, row| {
            if (declaration.kind == .TypeOnly or edge.target == .native) continue;

            if (edge.target == .source and edge.target.source >= state.graph.sources.rx_end) {
                const def_idx = edge.target.source - state.graph.sources.rx_end;

                if (def_idx >= state.definitions.len or (state.definitions[def_idx].slices.len == 0 and state.definitions[def_idx].selectors.len == 0 and state.definitions[def_idx].actions.len == 0 and state.definitions[def_idx].contexts.len == 0 and state.definitions[def_idx].refs.len == 0 and state.definitions[def_idx].listeners.len == 0)) {
                    return state.fail(edge.locate(source_text), "cannot import .store.rx directly from ZX; use .state.zx");
                }

                if (declaration.exported) {
                    return state.fail(edge.locate(source_text), "re-exporting a state slice is not supported");
                }

                if (declaration.wildcard) {
                    return state.fail(edge.locate(source_text), "namespace import of a state module is not supported");
                }

                try bindDefImportPub(
                    state,
                    allocator,
                    source,
                    edge.locate(source_text),
                    declaration,
                    names_slice,
                    originals_slice,
                    &state.definitions[def_idx],
                    &state_imports,
                    &selector_imports,
                    &action_imports,
                    &context_imports,
                    &ref_imports,
                );

                continue;
            }

            if (edge.target == .source) {
                if (state.finished.generatorModule(edge.target.source)) |gen_idx| {
                    const first: usize = @intCast(declaration.first);
                    const count: usize = @intCast(declaration.count);
                    var reexports_default = false;

                    for (originals_slice[first..][0..count]) |sp| {
                        if (std.mem.eql(u8, source[sp.start..sp.end], "default")) {
                            reexports_default = true;

                            break;
                        }
                    }

                    if (declaration.exported and (declaration.kind == .Function or reexports_default)) {
                        return state.fail(edge.locate(source_text), "re-exporting a generator function is not supported");
                    }

                    if (declaration.kind == .Function) {
                        if (declaration.wildcard) return state.fail(edge.locate(source_text), "namespace import of a generator module is not supported");
                        if (declaration.count != 1) return state.fail(edge.locate(source_text), "default generator import requires one binding");

                        const tok = names_slice[first];

                        try gen_imports.append(allocator, .{ .name = try allocator.dupe(u8, source[tok.start..tok.end]), .module_idx = gen_idx });

                        continue;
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

            if (declaration.kind == .Function and !declaration.exported and !declaration.wildcard) {
                if (function) |id| try Cursor.importMethods(allocator, &cursor_imports, state.types.items.view(), @fromBackingInt(state.functions.output_types.items[@backingInt(id)]), members);
            }

            slot.exports = zx.ir.Export.borrowNames(types);
            slot.constants = zx.memory.borrowTextColumn("name", constants);
            slot.member_columns = Binding.borrowColumns(members);
            slot.members = slot.member_columns.bind(@TypeOf(slot.members));

            slot.entry = .{
                .row = row,
                .target = if (edge.target == .source) .Source else .Compiled,
                .function_id = if (function) |id| @backingInt(id) else null,
                .exports = zx.columns.pointer(@FieldType(Entry, "exports"), @as(*const zx.memory.NamedRows, &slot.exports)),
                .constants = zx.columns.pointer(@FieldType(Entry, "constants"), @as(*const zx.memory.TextColumn, &slot.constants)),
                .members = slot.members,
            };

            try entries.append(temp, slot.entry);
        }
    }

    const decls_val: Declarations = .{
        .source = source,
        .imports = imports,
        .names = names_slice,
        .originals = originals_slice,
    };

    const outcome = rule.executeCanonical(temp, .{
        .edge_count = edges.len,
        .entries = entries.items,
        .declarations = decls_val,
        .type_kinds = state.types.items.kinds.items,
        .inputs = state.functions.input_types.items,
        .outputs = state.functions.output_types.items,
    }) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Overflow => return error.InternalOverflow,
        else => unreachable,
    };

    if (outcome.message) |message| {
        const loc = if (outcome.failed_row) |r| edges[@intCast(r)].locate(source_text) else @import("rx").ast.Location{ .offset = 0, .line = 1, .column = 1 };

        return state.fail(loc, message);
    }

    const declared = try retainBindings(allocator, sig.function_imports, outcome.functions);
    const functions = if (cursor_imports.items.len == 0) declared else try std.mem.concat(allocator, Binding, &.{ declared, cursor_imports.items });
    const void_type_id = @backingInt(frontend.types.scalarId(.void));

    for (functions) |imp| {
        if (imp.intrinsic != null) continue;

        if (imp.id) |fid| {
            const key = @backingInt(fid);

            if (state.fn_contexts.get(key)) |ctxs| {
                const orig_in = if (state.fn_context_meta.get(key)) |meta| meta.orig_input else imp.input_type;
                const orig_input_void = if (orig_in) |oid| @backingInt(oid) == void_type_id else true;

                try context_callees.append(allocator, .{
                    .local_name = imp.name,
                    .orig_input_void = orig_input_void,
                    .contexts = ctxs,
                });
            }
        }
    }

    return .{
        .functions = functions,
        .published = try retainBindings(allocator, sig.reexport_functions, outcome.published),
        .generator_imports = try gen_imports.toOwnedSlice(allocator),
        .state_imports = try state_imports.toOwnedSlice(allocator),
        .selector_imports = try selector_imports.toOwnedSlice(allocator),
        .action_imports = try action_imports.toOwnedSlice(allocator),
        .context_imports = try context_imports.toOwnedSlice(allocator),
        .ref_imports = try ref_imports.toOwnedSlice(allocator),
        .context_callees = try context_callees.toOwnedSlice(allocator),
        .use_state_names = try use_state_names.toOwnedSlice(allocator),
        .use_reducer_names = try use_reducer_names.toOwnedSlice(allocator),
        .use_memo_names = try use_memo_names.toOwnedSlice(allocator),
        .use_effect_names = try use_effect_names.toOwnedSlice(allocator),
        .use_emit_names = try use_emit_names.toOwnedSlice(allocator),
        .use_selector_names = try use_selector_names.toOwnedSlice(allocator),
        .use_dispatch_names = try use_dispatch_names.toOwnedSlice(allocator),
        .use_context_names = try use_context_names.toOwnedSlice(allocator),
        .use_ref_names = try use_ref_names.toOwnedSlice(allocator),
    };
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
    const first: usize = @intCast(declaration.first);
    const count: usize = @intCast(declaration.count);

    if (declaration.kind == .Function) {
        const tok = names_slice[first];
        const local_name = source[@intCast(tok.start)..@intCast(tok.end)];

        if (count == 1) {
            const matched_default_ctx = for (def.contexts) |*ctx| {
                if (ctx.is_default) break ctx;
            } else null;

            if (matched_default_ctx) |dctx| {
                try context_imports.append(allocator, .{ .local_name = try allocator.dupe(u8, local_name), .context = dctx, .location = loc });

                return;
            }

            if (for (def.refs) |*rf| {
                if (rf.is_default) break rf;
            } else null) |drf| {
                try ref_imports.append(allocator, .{ .local_name = try allocator.dupe(u8, local_name), .ref = drf, .location = loc });

                return;
            }
        }

        if (!def.default_slice or count != 1) {
            return state.fail(loc, "state module has no default createState export");
        }

        try state_imports.append(allocator, .{ .local_name = try allocator.dupe(u8, local_name), .slice = &def.slices[0], .location = loc });

        return;
    }

    for (0..count) |k| {
        const orig_tok = originals_slice[first + k];
        const name_tok = names_slice[first + k];
        const orig_name = source[@intCast(orig_tok.start)..@intCast(orig_tok.end)];
        const local_name = source[@intCast(name_tok.start)..@intCast(name_tok.end)];

        const matched_slice = for (def.slices) |*s| {
            if (s.export_name) |en| {
                if (std.mem.eql(u8, en, orig_name)) break s;
            }
        } else null;

        if (matched_slice) |sl| {
            try state_imports.append(allocator, .{ .local_name = try allocator.dupe(u8, local_name), .slice = sl, .location = loc });

            continue;
        }

        const matched_sel = for (def.selectors) |*sel| {
            if (std.mem.eql(u8, sel.name, orig_name)) break sel;
        } else null;

        if (matched_sel) |sel| {
            try selector_imports.append(allocator, .{ .local_name = try allocator.dupe(u8, local_name), .selector = sel, .slice = &def.slices[sel.slice_index], .location = loc });

            continue;
        }

        const matched_act = for (def.actions) |*act| {
            if (std.mem.eql(u8, act.name, orig_name)) break act;
        } else null;

        if (matched_act) |act| {
            try action_imports.append(allocator, .{ .local_name = try allocator.dupe(u8, local_name), .action = act, .location = loc });

            continue;
        }

        const matched_ctx = for (def.contexts) |*ctx| {
            if (ctx.export_name) |en| {
                if (std.mem.eql(u8, en, orig_name)) break ctx;
            }
        } else null;

        if (matched_ctx) |ctx| {
            try context_imports.append(allocator, .{ .local_name = try allocator.dupe(u8, local_name), .context = ctx, .location = loc });

            continue;
        }

        if (for (def.refs) |*rf| {
            if (rf.export_name) |en| {
                if (std.mem.eql(u8, en, orig_name)) break rf;
            }
        } else null) |rf| {
            try ref_imports.append(allocator, .{ .local_name = try allocator.dupe(u8, local_name), .ref = rf, .location = loc });

            continue;
        }

        return state.fail(loc, "unknown exported state member");
    }
}

fn retainBindings(allocator: std.mem.Allocator, prefix: []const Binding, rows: anytype) std.mem.Allocator.Error![]const Binding {
    if (rows.len == 0) return prefix;

    const result = try allocator.alloc(Binding, std.math.add(usize, prefix.len, rows.len) catch return error.OutOfMemory);

    @memcpy(result[0..prefix.len], prefix);

    for (result[prefix.len..], rows) |*slot, row| {
        slot.* = try zx.columns.bridge(Binding, allocator, row);
        slot.name = try allocator.dupe(u8, row.name);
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

        const res = LocalSites.executeCanonical(temporary.allocator(), input) catch |err| return switch (@as(anyerror, err)) {
            error.OutOfMemory => error.OutOfMemory,
            error.IntegerOverflow, error.Overflow, error.TableFull => error.InternalOverflow,
            else => unreachable,
        };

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

            const next = rule.executeCanonical(scratch.allocator(), request) catch |err| switch (@as(anyerror, err)) {
                error.OutOfMemory => return error.OutOfMemory,
                error.IntegerOverflow, error.Overflow, error.TableFull => return error.InternalOverflow,
                else => unreachable,
            };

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
                        if (calls.items(.dispatch)[call_row]) |d| if (d.tx_op != .none) continue;
                        if (calls.items(.target)[call_row] >= state.graph.sources.rx_end) continue;

                        if (calls.items(.target)[call_row] < state.graph.sources.zx_count) {
                            const fn_stores = state.functions.stores.items[@backingInt(bound_ids[call_row])];

                            for (fn_stores.paths, fn_stores.handles) |slice_identity, handle| {
                                if (std.mem.startsWith(u8, slice_identity, "$lref.") or std.mem.startsWith(u8, slice_identity, "$store.$hooks/")) continue;
                                if (std.mem.startsWith(u8, handle, "$__zx_listener_") or std.mem.startsWith(u8, handle, "__zx_listener_") or std.mem.eql(u8, handle, "__zx_eff_defer_lst")) continue;

                                const check_id = if (std.mem.startsWith(u8, slice_identity, "$store.@root("))
                                    if (std.mem.indexOf(u8, slice_identity, ")/")) |m| try std.fmt.allocPrint(allocator, "$store.{s}", .{slice_identity[m + 2 ..]}) else slice_identity
                                else
                                    slice_identity;

                                const authorized = for (module.state_identities) |allowed| {
                                    if (std.mem.eql(u8, allowed, slice_identity) or std.mem.eql(u8, allowed, check_id)) break true;
                                } else false;

                                if (!authorized) {
                                    return state.reject(calls.items(.node)[call_row].location, "capability", "State slice used by callee is not declared by <State> in this module");
                                }
                            }
                        }

                        if (try specializeOne(state, .{
                            .owner = state.graph.modules.items(.path)[owner], .row = call_row, .root_fn_id = @backingInt(bound_ids[call_row]),
                            .next_fn_id = @intCast(state.functions.count()), .fn_count = ext_flags.len, .fn_is_external = ext_flags,
                            .fn_callee_starts = edges.starts, .fn_callee_counts = edges.counts, .fn_callee_ids = edges.ids,
                            .fn_store_starts = fs.starts, .fn_store_counts = fs.counts, .fn_store_paths = fs.paths,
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
    fn compileDispatch(state: *State, dispatch: Loading.DispatchTarget) State.Error!u32 {
        const alloc = state.allocator;
        const void_type = frontend.types.scalarId(.void);

        if (dispatch.provider_type) |ptype| {
            const type_key = @backingInt(ptype);

            if (state.provider_identity_fns.get(type_key)) |cached| return cached;

            var exprs: zx.ir.ExpressionStorage = .{};
            const span: @FieldType(zx.ir.Expression, "span") = .{ .start = 0, .end = 0 };

            const ref_expr: zx.ir.ExprId = @fromBackingInt(try exprs.append(alloc, .{
                .type_id = ptype,
                .span = span,
                .value = .{ .reference = @fromBackingInt(@intCast(0)) },
            }));

            const symbols = try zx.ir.SymbolTable.fromValues(alloc, &.{.{
                .name = "in",
                .type_id = ptype,
                .span = span,
                .ownership = .copy,
            }});

            const fn_id: u32 = @intCast(state.functions.count());
            const fn_name = try std.fmt.allocPrint(alloc, "__zx_provider_id_{d}", .{fn_id});
            const body = try zx.ir.ControlBody.fromValues(alloc, &.{.{ .result = ref_expr }});

            const dummy_prog: zx.ir.Program = .{
                .file_name = fn_name,
                .types = state.types.items.view(),
                .input_type = ptype,
                .output_type = ptype,
                .symbols = symbols,
                .expressions = exprs.view(),
                .body = body,
                .functions = state.functions.view(),
                .native_modules = state.native_modules.view(),
            };

            var reporter: zx.Reporter = .{};

            const ownership = frontend.analyzeOwnership(alloc, dummy_prog, &reporter) catch |err| switch (@as(anyerror, err)) {
                error.OutOfMemory => return error.OutOfMemory,
                else => return error.InvalidSourceGraph,
            };

            try state.functions.append(alloc, .{
                .file_name = fn_name,
                .input_type = ptype,
                .output_type = ptype,
                .output_ownership = ownership,
                .symbols = symbols,
                .expressions = exprs.view(),
                .body = body,
            });

            try state.provider_identity_fns.put(alloc, type_key, fn_id);

            return fn_id;
        }

        if (dispatch.tx_op != .none) {
            const has_store = dispatch.slice_identity.len > 0;
            const handle: []const u8 = if (dispatch.tx_op == .begin) "__zx_tx_begin" else "__zx_tx_commit";
            const fn_id = state.functions.count();
            const fn_name = try std.fmt.allocPrint(alloc, "{s}_{d}", .{ handle, fn_id });
            var exprs: zx.ir.ExpressionStorage = .{};

            const unit_expr: zx.ir.ExprId = @fromBackingInt(try exprs.append(alloc, .{
                .type_id = void_type,
                .span = .{ .start = 0, .end = 0 },
                .value = .unit,
            }));

            const store_table: zx.ir.StoreTable = if (has_store) .{
                .paths = try alloc.dupe([]const u8, &.{dispatch.slice_identity}),
                .handles = try alloc.dupe([]const u8, &.{handle}),
                .types = try alloc.dupe(u32, &.{@backingInt(dispatch.slice_type)}),
                .readable = try alloc.dupe(bool, &.{false}),
                .writable = try alloc.dupe(bool, &.{true}),
            } else .{};

            const symbols = try zx.ir.SymbolTable.fromValues(alloc, &.{.{
                .name = "in",
                .type_id = void_type,
                .span = .{ .start = 0, .end = 0 },
                .ownership = .copy,
            }});

            try state.functions.append(alloc, .{
                .file_name = fn_name,
                .input_type = void_type,
                .output_type = void_type,
                .output_ownership = .copy,
                .store_mode = if (has_store) .transaction else .orchestration,
                .symbols = symbols,
                .expressions = exprs.view(),
                .body = try zx.ir.ControlBody.fromValues(alloc, &.{.{ .result = unit_expr }}),
                .stores = store_table,
            });

            return @intCast(fn_id);
        }

        if (dispatch.emit_event) |ev_name| {
            const temp = state.scratch.allocator();
            const key = try std.fmt.allocPrint(temp, "event::{s}", .{ev_name});

            if (state.listener_dispatchers.get(key)) |disp| {
                return @backingInt(disp.defer_fn_id);
            }

            if (state.context_default_fns.get("__zx_emit_noop")) |cached| return cached;

            var exprs: zx.ir.ExpressionStorage = .{};
            const unit_expr: zx.ir.ExprId = @fromBackingInt(try exprs.append(alloc, .{ .type_id = void_type, .span = .{ .start = 0, .end = 0 }, .value = .unit }));
            const symbols = try zx.ir.SymbolTable.fromValues(alloc, &.{.{ .name = "in", .type_id = void_type, .span = .{ .start = 0, .end = 0 }, .ownership = .copy }});
            const fn_id: u32 = @intCast(state.functions.count());

            try state.functions.append(alloc, .{
                .file_name = try std.fmt.allocPrint(alloc, "__zx_emit_noop_{d}", .{fn_id}),
                .input_type = void_type,
                .output_type = void_type,
                .output_ownership = .copy,
                .symbols = symbols,
                .expressions = exprs.view(),
                .body = try zx.ir.ControlBody.fromValues(alloc, &.{.{ .result = unit_expr }}),
            });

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
        const span: @FieldType(zx.ir.Expression, "span") = .{ .start = 0, .end = 0 };
        var exprs: zx.ir.ExpressionStorage = .{};
        const sg_expr: zx.ir.ExprId = @fromBackingInt(try exprs.append(alloc, .{ .type_id = dispatch.slice_type, .span = span, .value = .{ .store_get = 0 } }));

        const arg_expr: zx.ir.ExprId = if (reducer.payload_type != null) blk: {
            const var_0: zx.ir.ExprId = @fromBackingInt(try exprs.append(alloc, .{ .type_id = wrapper_in_type, .span = span, .value = .{ .reference = @fromBackingInt(@intCast(0)) } }));

            break :blk @fromBackingInt(try exprs.append(alloc, .{ .type_id = red.input_type, .span = span, .value = .{ .tuple = &.{ sg_expr, var_0 } } }));
        } else if (@backingInt(red.input_type) != @backingInt(dispatch.slice_type))
            @fromBackingInt(try exprs.append(alloc, .{ .type_id = red.input_type, .span = span, .value = .{ .tuple = &.{sg_expr} } }))

        else
            sg_expr;

        const call_expr: zx.ir.ExprId = @fromBackingInt(try exprs.append(alloc, .{ .type_id = dispatch.slice_type, .span = span, .value = .{ .call = .{ .function = @fromBackingInt(@as(u32, @intCast(red_id))), .argument = arg_expr } } }));
        const unit_expr: zx.ir.ExprId = @fromBackingInt(try exprs.append(alloc, .{ .type_id = void_type, .span = span, .value = .unit }));
        const symbols = try zx.ir.SymbolTable.fromValues(alloc, &.{.{ .name = "in", .type_id = wrapper_in_type, .span = span, .ownership = .copy }});

        const store_table: zx.ir.StoreTable = .{
            .paths = try alloc.dupe([]const u8, &.{dispatch.slice_identity}),
            .handles = try alloc.dupe([]const u8, &.{"__zx_apply_dispatch"}),
            .types = try alloc.dupe(u32, &.{@backingInt(dispatch.slice_type)}),
            .readable = try alloc.dupe(bool, &.{true}),
            .writable = try alloc.dupe(bool, &.{true}),
        };

        const fn_name = try std.fmt.allocPrint(alloc, "{s}::{s}", .{ red.file_name, reducer.name });
        const fn_id = state.functions.count();

        try state.functions.append(alloc, .{
            .file_name = fn_name,
            .input_type = wrapper_in_type,
            .output_type = void_type,
            .output_ownership = .copy,
            .store_mode = .transaction,
            .symbols = symbols,
            .expressions = exprs.view(),
            .body = try zx.ir.ControlBody.fromValues(alloc, &.{ .{ .store_set = .{ .slot = 0, .value = call_expr } }, .{ .result = unit_expr } }),
            .stores = store_table,
        });

        const inner_id: u32 = @intCast(fn_id);
        const temp = state.scratch.allocator();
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
        const op_rule = zx.facade.Operation(@import("generated_rx_analysis_facade"), "RxListenerOp", "rx_listener_op");
        var slots_flat: std.ArrayList(u32) = .empty;

        try slots_flat.appendSlice(temp, union_stores.inner_slots);
        try slots_flat.appendSlice(temp, union_stores.defer_slots);

        const req: op_rule.ValueInput = .{ .BuildDispatchIr = .{
            .input_type = @backingInt(wrapper_in_type),
            .input_void = @backingInt(wrapper_in_type) == @backingInt(void_type),
            .callee_fn_ids = &.{ inner_id, @backingInt(disp.defer_fn_id) },
            .callee_takes_payload = &.{ @backingInt(wrapper_in_type) != @backingInt(void_type), disp.payload_type != null },
            .slot_first = &.{ 0, @intCast(union_stores.inner_slots.len) },
            .slot_count = &.{ @intCast(union_stores.inner_slots.len), @intCast(union_stores.defer_slots.len) },
            .slot_indices = slots_flat.items,
        } };

        const ir_res = (op_rule.executeCanonical(temp, req) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Overflow, error.IntegerOverflow, error.TableFull => return error.InternalOverflow,
            else => unreachable,
        }).BuildDispatchIr;

        var loaded: frontend.project.artifact.source_link.Loaded = undefined;

        try @import("effect_hooks.zig").linkSyntheticProgramPub(
            temp,
            state,
            try std.fmt.allocPrint(alloc, "{s}::__zx_lst_wrap", .{fn_name}),
            wrapper_in_type,
            void_type,
            .orchestration,
            union_stores.stores,
            &.{},
            &.{},
            ir_res,
            .{ .value = loaded.destination() },
        );

        return loaded.function.?;
    }
};
