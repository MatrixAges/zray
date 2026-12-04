const std = @import("std");
const frontend = @import("frontend");
const zx = @import("zx");
const State = @import("state.zig");
const Finished = @import("state.zig").Finished;
const target = @import("../../call/target.zig");
const Source = frontend.project.artifact.source_link;
const Body = @import("../mixed.zig").Body;
const Signature = frontend.project.signature_project.Module;
const Parse = frontend.project.ParseCache.ModuleResult;
const Selection = frontend.project.import_binding;
const Binding = std.meta.Child(@FieldType(frontend.ResolvedImports, "imports"));

/// A module ready for analysis: its parse and the functions its imports bind, which the shared tables already hold.
pub const Prepared = struct {
    index: usize,
    source: []const u8,
    parsed: *const Parse,
    type_imports: @FieldType(frontend.ResolvedImports, "aliases"),
    constant_imports: []const zx.ir.Constant,
    imports: []const Binding,
    exports: []const zx.ir.Export,
    constant_exports: []const zx.ir.Constant,
    members: []const Binding,
    checked: bool,
};

/// A body analyzed against the shared tables as they stood, with the lengths of the tables then.
pub const Analyzed = struct {
    result: frontend.ResolvedResult,
    functions: usize,
    types: usize,
    native_modules: usize,
    initializers: usize,
    exports: []const zx.ir.Export,
    constant_exports: []const zx.ir.Constant,
    members: []const Binding,
};

pub const Outcome = union(enum) { analyzed: Analyzed, diagnostic: zx.Diagnostic };

pub fn compile(state: *State, cache: *frontend.project.ParseCache, sources: []const frontend.project.Source, index: usize, setter: ?target.Setter, destination: Finished.Destination) State.Error!void {
    state.owner = index;
    _ = state.scratch.reset(.retain_capacity);
    const temporary = state.scratch.allocator();
    var scratch = zx.Arena.init(temporary);

    defer scratch.deinit();

    const sig = state.signature(index) orelse return state.fail(.{ .offset = 0, .line = 1, .column = 1 }, "source module signature is missing");
    const prepared = try prepare(state, temporary, cache, sources, index, true);

    const stores: @FieldType(frontend.Context, "stores") = if (setter) |grant|
        try temporary.dupe(std.meta.Child(@FieldType(frontend.Context, "stores")), &.{.{ .handle = "$store", .path = grant.name, .type_id = grant.type_id, .readable = false }})

    else
        &.{};

    var outcome = try analyze(state, temporary, &scratch, prepared, stores);

    if (outcome == .diagnostic) return diagnostic(state, prepared.source, outcome.diagnostic);

    if (setter) |grant| {
        const rule = zx.facade.OperationWith(@import("generated_execution_rx_facade"), "RxCompileMixedZx", "rx_compile_mixed_zx", .{ .wrap_out = true });
        var buffer: [512]u8 = undefined;
        var buffered = std.heap.FixedBufferAllocator.init(&buffer);

        if (rule.executeIn(buffered.allocator(), &.{ .declared = sig.signature.has_store, .slots = outcome.analyzed.result.value.ir.stores.count() }) catch unreachable) |text| {
            return state.fail(.{ .offset = 0, .line = 1, .column = 1 }, text);
        }

        const program = &outcome.analyzed.result.value.ir;
        const paths = try temporary.dupe([]const u8, program.stores.paths);
        paths[0] = try temporary.dupe(u8, grant.path);
        program.stores.paths = paths;
    }

    try link(state, outcome.analyzed, destination);
}

/// Reads the parse of `index` and binds its imports; the shared tables must hold every module it depends on.
pub fn prepare(state: *State, bindings: std.mem.Allocator, cache: *frontend.project.ParseCache, sources: []const frontend.project.Source, index: usize, checking: bool) State.Error!Prepared {
    const path = state.graph.modules.items(.path)[index];
    const source = sources[state.graph.sources.at(index).zx].source;
    const sig = state.signature(index) orelse return state.fail(.{ .offset = 0, .line = 1, .column = 1 }, "source module signature is missing");
    const parsed = try cache.getModule(source, path);

    if (checking) if (try parsed.check(bindings)) |issue| return diagnostic(state, source, issue);

    const collected = try collectImports(state, bindings, parsed, index, &sig, source);

    return .{
        .index = index, .source = source, .parsed = parsed,
        .type_imports = sig.type_imports, .constant_imports = sig.constant_imports,
        .imports = collected.functions, .exports = sig.signature.exports,
        .constant_exports = sig.signature.constant_exports, .members = collected.published,
        .checked = checking,
    };
}

/// Analyzes a prepared body against the shared tables, which it only reads, so bodies that depend on none of each other may run at once.
pub fn analyze(state: *const State, temporary: std.mem.Allocator, scratch: *zx.Arena, prepared: Prepared, stores: @FieldType(frontend.Context, "stores")) std.mem.Allocator.Error!Outcome {
    if (!prepared.checked) if (try prepared.parsed.check(temporary)) |issue| return .{ .diagnostic = issue };

    const base = state.functions.view();

    const result = try frontend.analyzeSharedBody(temporary, prepared.parsed, .{
        .types = state.types.items.view(), .nominal_types = state.types.origins.items.view(), .native_modules = state.native_modules.view(), .stores = stores,
    }, .{
        .aliases = prepared.type_imports, .constant_imports = prepared.constant_imports, .imports = prepared.imports,
        .functions = base, .verified_functions = state.verifiedFunctions(), .store_initializers = state.initializers.items,
    }, scratch);

    if (result.value == .diagnostic) return .{ .diagnostic = result.value.diagnostic };

    return .{ .analyzed = .{
        .result = result, .functions = base.count(), .types = state.types.items.count(),
        .native_modules = state.native_modules.count(), .initializers = state.initializers.items.len,
        .exports = prepared.exports, .constant_exports = prepared.constant_exports, .members = prepared.members,
    } };
}

pub fn current(state: *const State, analyzed: Analyzed) bool {
    return Body.accept(state, analyzed.native_modules, analyzed.initializers, analyzed.functions, null);
}

pub fn link(state: *State, analyzed: Analyzed, destination: Finished.Destination) State.Error!void {
    var program = analyzed.result.value.ir;

    program.native_modules = state.native_modules.view();
    program.exports = analyzed.exports;
    program.constant_exports = analyzed.constant_exports;

    const body: Source.Input = .{
        .program = program,
        .function_suffix = if (analyzed.result.function_suffix) |tail| tail.* else null,
        .nominal_types = analyzed.result.nominal_types,
        .members = analyzed.members,
        .owned_declarations = true,
        .type_suffix = analyzed.result.type_suffix,
    };

    try Body.link(state, &body, .{ .functions = analyzed.functions, .types = analyzed.types }, null, destination);
}

pub fn diagnostic(state: *State, source: []const u8, issue: zx.Diagnostic) State.Error {
    const location = zx.source.locate(source, issue.span.start);

    state.issue = .{
        .path = state.graph.modules.items(.path)[state.owner],
        .location = .{ .offset = issue.span.start, .line = location.line, .column = location.column },
        .code = @tagName(issue.code),
        .message = try state.allocator.dupe(u8, issue.message),
    };

    return error.InvalidSourceGraph;
}

fn collectImports(state: *State, allocator: std.mem.Allocator, parsed: *const Parse, index: usize, sig: *const Signature, source_text: []const u8) State.Error!struct { functions: []const Binding, published: []const Binding } {
    const rule = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxMixedImportBindings", "rx_mixed_import_bindings");
    const Input = std.meta.Child(rule.Input);
    const EntryPtr = std.meta.Elem(@FieldType(Input, "entries"));
    const Entry = std.meta.Child(EntryPtr);
    const Rows = std.meta.Child(@FieldType(Entry, "rows"));
    const PublishedMembers = std.meta.Child(@FieldType(Rows, "members"));
    const edges = state.graph.modules.items(.dependencies)[index];

    const count = switch (parsed.*) {
        .native => |p| (zx.syntax.header.Native{ .program = p.value.parsed.ast }).importCount(),
        .indexed => |*i| i.header().importCount(),
    };

    if (edges.len == count and count == 0) return .{ .functions = sig.function_imports, .published = sig.reexport_functions };

    defer _ = state.import_scratch.reset(.{ .retain_with_limit = 256 << 10 });
    const temp = state.import_scratch.allocator();

    const Slot = struct {
        default_member: ?Binding = null,
        members: Selection.Members = undefined,
        request: Selection.Request.Storage = undefined,
        rows: Rows = undefined,
        readable: Binding.Readable = undefined,
        namespaces: std.meta.Child(@FieldType(Rows, "namespaces")) = undefined,
        fallback: std.meta.Child(std.meta.Child(@FieldType(PublishedMembers, "fallback"))) = undefined,
        published_members: PublishedMembers = undefined,
        named: std.meta.Child(@FieldType(PublishedMembers, "named")) = undefined,
        entry: Entry = undefined,
    };

    var entry_slice: []const EntryPtr = &.{};

    if (edges.len == count) {
        const slots = try temp.alloc(Slot, count);
        const entries = try temp.alloc(EntryPtr, count);

        const entry_count = switch (parsed.*) {
            .native => |p| try fillImportEntries(state, slots, entries, zx.syntax.header.Native{ .program = p.value.parsed.ast }, edges, source_text),
            .indexed => |*i| try fillImportEntries(state, slots, entries, i.header(), edges, source_text),
        };

        entry_slice = entries[0..entry_count];
    }

    const outcome = rule.executeIn(temp, &.{ .edge_count = edges.len, .import_count = count, .entries = entry_slice }) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.Overflow => return error.OutOfMemory,
        else => unreachable,
    };

    if (outcome.message) |message| {
        const loc = if (outcome.failed_row) |r| edges[@intCast(r)].locate(source_text) else @import("rx").ast.Location{ .offset = 0, .line = 1, .column = 1 };

        return state.fail(loc, message);
    }

    return .{ .functions = try retainBindings(allocator, sig.function_imports, outcome.functions), .published = try retainBindings(allocator, sig.reexport_functions, outcome.published) };
}

fn fillImportEntries(state: *State, slots: anytype, entries: anytype, header: anytype, edges: anytype, source_text: []const u8) State.Error!usize {
    const Entry = std.meta.Child(std.meta.Elem(@TypeOf(entries)));
    var entry_count: usize = 0;

    for (edges, 0..) |edge, row| {
        const item = frontend.project.import_view.get(header, row);

        if (item.kind == .type_only) continue;

        const function, const types, const constants, const members = switch (edge.target) {
            .native => continue,
            .source => |src| blk: {
                const loaded = state.finished.get(src) orelse return state.fail(edge.locate(source_text), "source function dependency has not been analyzed in its required context");

                break :blk .{ state.finished.function(src), loaded.exports, loaded.constant_exports, loaded.members };
            },
            .compiled => |tgt| blk: {
                const loaded = try state.loadLibrary(tgt, edge.location, source_text);

                break :blk .{ loaded.function, loaded.types, loaded.constants, loaded.members };
            },
        };

        const s = &slots[entry_count];

        s.default_member = if (function) |id| .{ .name = "", .id = id, .input_type = @fromBackingInt(state.functions.input_types.items[@backingInt(id)]), .output_type = @fromBackingInt(state.functions.output_types.items[@backingInt(id)]) } else null;
        s.members = .{ .default = if (s.default_member) |*v| v else null, .named = members };
        const symbols: Selection.Symbols = .{ .target = if (edge.target == .source) .source else .compiled, .types = state.types.items.view(), .exports = types, .constants = constants, .functions = s.members.names() };

        _ = s.request.init(item, &symbols);
        s.readable = Binding.Readable.borrowRows(s.members.named);
        s.namespaces = zx.columns.view(@TypeOf(s.namespaces), zx.memory.borrowReadColumn(?[]const u8, "namespace", s.members.named));
        s.named = s.readable.view(@TypeOf(s.named));
        s.published_members = .{ .named = &s.named, .fallback = if (s.members.default) |m| blk: { s.fallback = m.borrow(@TypeOf(s.fallback)); break :blk &s.fallback; } else null };
        s.rows = .{ .members = &s.published_members, .namespaces = &s.namespaces, .exported = item.exported };

        const symbols_input: *const @TypeOf(s.request.input) = &s.request.input;
        s.entry = .{ .row = row, .rows = &s.rows, .symbols = zx.columns.pointer(@FieldType(Entry, "symbols"), symbols_input) };
        entries[entry_count] = &s.entry;
        entry_count += 1;
    }

    return entry_count;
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
