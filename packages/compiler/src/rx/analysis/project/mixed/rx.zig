const std = @import("std");
const frontend = @import("frontend");
const ir = @import("zx").ir;
const State = @import("state.zig");
const Loading = @import("../prepare.zig");
const Inputs = @import("../prepare.zig").CallInputs;
const Signature = @import("../signatures.zig").Signature;
const Compilation = @import("../../module_compile.zig");
const Source = frontend.project.artifact.source_link;
const Body = @import("../mixed.zig").Body;
const generated = @import("rx_options").generated_graph;
const outside_functions = "resolved function is outside the shared function table";

/// A module ready for lowering: the functions its calls bind, which the shared tables already hold, and the extent of
/// the tables it is lowered against.
pub const Prepared = struct {
    index: usize,
    module: Loading.Module,
    signature: Signature,
    base: ir.FunctionTable,
    ids: []const ir.FunctionId,
    arguments: Inputs.Module,
    functions: usize,
    types: usize,
    native_modules: usize,
    initializers: usize,
};

pub fn compile(state: *State, cache: *frontend.project.ParseCache, sources: []const frontend.project.Source, index: usize, module: Loading.Module, signature: Signature, arguments: Inputs.Module) State.Error!?*Compilation.Metadata {
    state.owner = index;
    var buffer: [std.heap.page_size_min / 8]u8 = undefined;
    var temporary = std.heap.BufferFirstAllocator.init(&buffer, state.scratch.child_allocator);

    var work: Serial = .{
        .state = state,
        .cache = cache,
        .sources = sources,
        .index = index,
        .module = module,
        .signature = signature,
        .arguments = arguments,
        .temporary = temporary.allocator(),
    };

    defer if (work.ids) |ids| work.temporary.free(ids);

    if (comptime generated) {
        const rule = @import("generated_rx_compile_mixed_rx");
        const Store = Body.effect(rule);
        var snapshot = Body.snapshot(Store);
        var store: Store = &snapshot;

        const Host = struct {
            work: *Serial,
            store_0: *Store,
            snapshot: *std.meta.Child(Store),
            pub fn commit(host: *@This(), pending: anytype) State.Error!void {
                const effect = pending.store_0 orelse return;
                const serial = host.work;

                switch (effect.step) {
                    .BindRX => try serial.bind(),
                    .LowerRX => {
                        host.snapshot.* = effect.*;
                        host.snapshot.ready = try serial.run(effect.entry.?);
                    },
                    .ReportRX => return serial.report(),
                    .LinkRX => try serial.finish(),
                    else => unreachable,
                }
            }
        };

        var host: Host = .{ .work = &work, .store_0 = &store, .snapshot = &snapshot };

        try Body.run(rule, state.scratch.child_allocator, &.{ .index = index, .entry = state.graph.entry }, &host);
    } else {
        try work.bind();
        if (!try work.run(index == state.graph.entry)) return work.report();
        try work.finish();
    }

    return work.metadata;
}

const Serial = struct {
    state: *State,
    cache: *frontend.project.ParseCache,
    sources: []const frontend.project.Source,
    index: usize,
    module: Loading.Module,
    signature: Signature,
    arguments: Inputs.Module,
    temporary: std.mem.Allocator,
    ids: ?[]const ir.FunctionId = null,
    prepared: Prepared = undefined,
    result: Compilation.Value = undefined,
    metadata: ?*Compilation.Metadata = null,
    fn bind(self: *Serial) State.Error!void {
        self.ids = try Callees.load(self.state, self.temporary, self.cache, self.sources, self.module);
    }
    fn run(self: *Serial, entry: bool) State.Error!bool {
        const state = self.state;

        if (!entry) _ = state.scratch.reset(.retain_capacity);

        const allocator = if (entry) state.allocator else state.scratch.allocator();

        self.prepared = try prepare(state, self.index, self.module, self.signature, self.ids.?, self.arguments, state.functions.view());
        self.result = try lower(state, allocator, self.prepared);

        return self.result == .body;
    }

    fn report(self: *Serial) State.Error {
        const copied = try @import("../../call/target.zig").failure(self.state.allocator, self.result.diagnostic);

        self.state.issue = copied.diagnostic;

        return error.InvalidSourceGraph;
    }

    fn finish(self: *Serial) State.Error!void {
        self.metadata = try link(self.state, self.prepared, self.result.body);
    }
};

/// Binds the calls of `module` to the functions `ids` names, over the shared tables as they stand.
pub fn prepare(state: *State, index: usize, module: Loading.Module, signature: Signature, ids: []const ir.FunctionId, arguments: Inputs.Module, base: ir.FunctionTable) State.Error!Prepared {
    if (comptime !generated) {
        for (ids) |id| {
            if (@backingInt(id) >= base.count()) return state.fail(.{ .offset = 0, .line = 1, .column = 1 }, outside_functions);
        }
    }

    return .{ .index = index, .module = module, .signature = signature, .base = base, .ids = ids, .arguments = arguments, .functions = base.count(), .types = state.types.items.count(), .native_modules = state.native_modules.count(), .initializers = state.initializers.items.len };
}

/// Lowers a prepared module against the shared tables, which it only reads, so modules that depend on none of each
/// other may lower at once.
pub fn lower(state: *const State, allocator: std.mem.Allocator, prepared: Prepared) std.mem.Allocator.Error!Compilation.Value {
    return Compilation.compile(allocator, state.scratch.child_allocator, .{
        .entry = prepared.index == state.graph.entry,
        .aliases = prepared.module.value_imports,
        .module = prepared.module.source,
        .calls = prepared.module.calls,
        .ids = prepared.ids,
        .arguments = prepared.arguments,
        .plan = prepared.module.plan,
        .bindings = prepared.signature.bindings,
        .tasks = prepared.signature.tasks,
        .types = state.types.items.view(),
        .nominal_types = state.types.origins.items.view(),
        .native_modules = state.native_modules.view(),
        .shared_functions = prepared.base,
        .verified_functions = state.verifiedFunctions(),
        .store_initializers = state.initializers.items,
        .input_type = prepared.signature.input_type,
        .output_type = prepared.signature.output_type,
    });
}

/// Whether a module lowered earlier can still be linked as it is: the tables it read may only have gained types, and
/// functions when it adds none of its own.
pub fn current(state: *const State, prepared: Prepared, body: Compilation.Body) bool {
    const count = body.lowered.program.functions.count() + body.lowered.function_suffix.count();

    return @import("../mixed.zig").Body.accept(state, prepared.native_modules, prepared.initializers, prepared.functions, count);
}

/// Links a lowered module. The tables may have grown, and moved, since it was lowered, but the rows it read are
/// unchanged, so the module refers to them where they are now.
pub fn link(state: *State, prepared: Prepared, body: Compilation.Body) State.Error!?*Compilation.Metadata {
    const input: Source.Input = .{
        .program = body.lowered.program,
        .function_suffix = if (body.lowered.function_suffix.count() != 0) body.lowered.function_suffix else null,
        .nominal_types = body.nominal_types,
        .store_initializers = body.lowered.store_initializers,
    };

    try Body.link(
        state,
        &input,
        .{ .functions = prepared.functions, .types = prepared.types },
        prepared.module.source.node.location,
        state.finished.destination(prepared.index),
    );

    return body.metadata;
}

pub const Callees = struct {
    const rx = @import("rx");
    const zx = @import("zx");
    const result_name = @import("../../call.zig").result_name;
    const missing_rx = "RX call target has not been lowered";
    const missing_zx = "source call target has not been analyzed in its required context";
    const not_executable_rx = "Call.module requires an executable source module";
    const not_executable_zx = "Call requires an executable source module";

    pub fn load(state: *State, allocator: std.mem.Allocator, cache: *frontend.project.ParseCache, sources: []const frontend.project.Source, module: Loading.Module) State.Error![]const ir.FunctionId {
        if (module.calls.len == 0) return &.{};

        if (comptime !generated) {
            const ids = try allocator.alloc(ir.FunctionId, module.calls.len);

            errdefer allocator.free(ids);

            return try loadSeed(state, cache, sources, module.calls, ids);
        }

        const rule = @import("generated_rx_mixed_callees");
        const Input = std.meta.Child(rule.Input);
        const graph = &state.graph;
        const kinds = module.calls.items(.target_kind);
        const targets = module.calls.items(.target);
        const wide = @sizeOf(usize) == @sizeOf(u64) and @alignOf(usize) >= @alignOf(u64);

        const native_rows: zx.memory.ReadColumn = .{
            .bytes = std.mem.sliceAsBytes(targets),
            .count = targets.len,
            .offset = 0,
            .stride = @sizeOf(usize),
        };

        const names = module.calls.items(.name_source);
        const references = zx.memory.borrowReferencedTextColumn("value", names);
        const members = @import("../../call.zig").named.MemberColumns.borrow(&.{"members"}, state.finished.surfaces);
        const Published = std.meta.Child(@FieldType(Input, "published"));
        const binding: Binding = .{ .state = state, .cache = cache, .sources = sources, .calls = module.calls, .owner = state.owner };

        var request: Input = .{
            .calls = &.{
                .kinds = kinds,
                .rows = if (wide) @ptrCast(targets) else &.{},
                .native_rows = if (wide) null else @ptrCast(&native_rows),
                .references = @ptrCast(&references),
            },
            .published = &.{ .present = state.finished.present, .functions = state.finished.functions, .members = &members.view(std.meta.Child(@FieldType(Published, "members"))) },
            .zx_count = graph.sources.zx_count,
            .rx_end = graph.sources.rx_end,
            .position = 0,
            .function_count = state.functions.count(),
            .required_functions = 0,
            .reply = null,
        };

        var scratch = std.heap.ArenaAllocator.init(state.scratch.child_allocator);

        defer scratch.deinit();

        const Reply = std.meta.Child(std.meta.Child(@FieldType(Input, "reply")));
        const Imported = std.meta.Child(std.meta.Child(@FieldType(Reply, "library")));
        var reply: Reply = undefined;
        var imported: Imported = undefined;
        const ids = try allocator.alloc(ir.FunctionId, module.calls.len);

        errdefer allocator.free(ids);

        var written: usize = 0;

        while (true) {
            const next = rule.executeIn(scratch.allocator(), &request) catch |err| switch (@as(anyerror, err)) {
                error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
                else => unreachable,
            };

            @memcpy(ids[written..][0..next.ids.len], @as([]const ir.FunctionId, @ptrCast(next.ids)));

            written += next.ids.len;

            const effect = next.effect;
            request.position = effect.position;
            request.required_functions = next.required_functions;

            reply = switch (effect.kind) {
                .Done => {
                    std.debug.assert(written == ids.len);

                    return ids;
                },
                .ImportLibrary => block: {
                    imported = try binding.openLibrary(Imported, @intCast(effect.position), @intCast(effect.target.?));

                    break :block .{ .library = &imported, .setter = null };
                },
                .CompileSetter => .{ .library = null, .setter = try binding.compile(@intCast(effect.position), @intCast(effect.target.?)) },
                .Reject => return binding.reject(@intCast(effect.position), effect.name orelse false, effect.message.?),
                .OutsideFunctions => return state.fail(.{ .offset = 0, .line = 1, .column = 1 }, outside_functions),
            };

            request.reply = &reply;
            request.function_count = state.functions.count();
        }
    }

    const Binding = struct {
        state: *State,
        cache: *frontend.project.ParseCache,
        sources: []const frontend.project.Source,
        calls: Loading.Calls.Slice,
        owner: usize,
        fn openLibrary(binding: *const Binding, comptime Imported: type, position: usize, edge: usize) State.Error!Imported {
            const location = binding.calls.items(.node)[position].location;
            const loaded = try importLibrary(binding.state, binding.owner, edge, location);
            const index = if (loaded) |id| @backingInt(id) else null;
            const functions = &binding.state.functions;

            return .{
                .function_id = index,
                .setter = binding.calls.items(.setter)[position] != null,
                .has_stores = if (index) |id| functions.stores.items[id].count() != 0 else false,
                .orchestration = if (index) |id| functions.store_modes.items[id] == .orchestration else false,
            };
        }
        fn compile(binding: *const Binding, row: usize, target: usize) State.Error!?u32 {
            const setter = binding.calls.items(.setter)[row].?;
            const id = try compileAuthorized(binding.state, binding.cache, binding.sources, target, setter);

            binding.state.owner = binding.owner;

            return id;
        }
        fn reject(binding: *const Binding, position: usize, name: bool, message: []const u8) State.Error {
            const location = if (name) binding.calls.items(.name_source)[position].value_location else binding.calls.items(.node)[position].location;

            return binding.state.fail(location, message);
        }
    };
    fn importLibrary(state: *State, owner: usize, edge: usize, location: rx.ast.Location) State.Error!?ir.FunctionId {
        const target = state.graph.modules.items(.dependencies)[owner][edge].target.compiled;
        const exported = try state.loadLibrary(target, location, "");

        return exported.function;
    }
    fn loadLibrary(state: *State, owner: usize, edge: usize, location: rx.ast.Location, setter: bool) State.Error!ir.FunctionId {
        const function = try importLibrary(state, owner, edge, location);

        return switch (@import("../../call/library_bindings.zig").check(function, &state.functions, setter)) {
            .Ready => function.?,
            .MissingFunction => state.fail(location, "Call.module requires an executable public module"),
            .Setter, .Transaction => state.fail(location, "compiled Store transactions require an explicit authorized RX module"),
            else => unreachable,
        };
    }
    fn compileSetter(state: *State, cache: *frontend.project.ParseCache, sources: []const frontend.project.Source, owner: usize, index: usize, setter: @import("../../call/target.zig").Setter, location: rx.ast.Location) State.Error!ir.FunctionId {
        const function = try compileAuthorized(state, cache, sources, index, setter);

        state.owner = owner;

        return if (function) |id| @fromBackingInt(id) else state.fail(location, not_executable_zx);
    }
    fn compileAuthorized(state: *State, cache: *frontend.project.ParseCache, sources: []const frontend.project.Source, index: usize, setter: @import("../../call/target.zig").Setter) State.Error!?u32 {
        var loaded: frontend.project.artifact.source_link.Loaded = undefined;

        try @import("zx.zig").compile(state, cache, sources, index, setter, .{ .value = loaded.destination() });

        return loaded.function;
    }
    fn loadSeed(state: *State, cache: *frontend.project.ParseCache, sources: []const frontend.project.Source, calls: Loading.Calls.Slice, ids: []ir.FunctionId) State.Error![]const ir.FunctionId {
        const owner = state.owner;

        for (calls.items(.target_kind), calls.items(.target), calls.items(.node), calls.items(.setter), calls.items(.name_source), ids) |kind, target, node, setter, name, *id| {
            const location = node.location;

            if (kind == .Compiled) {
                id.* = try loadLibrary(state, owner, target, location, setter != null);

                continue;
            }

            const is_rx = state.graph.sources.at(target) == .rx;

            if (kind == .AuthorizedSource and !is_rx) {
                id.* = try compileSetter(state, cache, sources, owner, target, setter.?, location);

                continue;
            }

            if (!state.finished.present[target]) return state.fail(location, if (is_rx) missing_rx else missing_zx);

            if (kind == .NamedSource) {
                id.* = state.finished.namedFunction(target, result_name.resolveCall(name.*).name) orelse return state.fail(name.value_location, "selected ZX export was not linked");

                continue;
            }

            id.* = state.finished.function(target) orelse return state.fail(location, if (is_rx) not_executable_rx else not_executable_zx);
        }

        return ids;
    }
};
