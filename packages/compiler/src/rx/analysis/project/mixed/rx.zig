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
        const targets = zx.memory.borrowReadColumn(usize, "value", std.mem.bytesAsSlice(@import("../history.zig").Word, std.mem.sliceAsBytes(module.calls.items(.target))));
        const references = zx.memory.borrowReferencedTextColumn("value", module.calls.items(.name_source));
        const members = @import("../../call.zig").named.MemberColumns.borrow(&.{"members"}, state.finished.surfaces);
        const Published = std.meta.Child(@FieldType(Input, "published"));

        const input: Input = .{
            .calls = &.{ .kinds = module.calls.items(.target_kind), .rows = @ptrCast(&targets), .references = @ptrCast(&references) },
            .published = &.{ .present = state.finished.present, .functions = state.finished.functions, .members = &members.view(std.meta.Child(@FieldType(Published, "members"))) },
            .zx_count = graph.sources.zx_count,
            .rx_end = graph.sources.rx_end,
            .function_count = state.functions.count(),
        };

        var scratch = std.heap.ArenaAllocator.init(state.scratch.child_allocator);

        defer scratch.deinit();

        var host: Delivery = .{ .state = state, .cache = cache, .sources = sources, .calls = module.calls, .owner = state.owner };
        host.store_0 = &host.library;
        host.store_1 = &host.setter;

        const ids = rule.executeIn(scratch.allocator(), &input, &host) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
            error.InvalidSourceGraph => return error.InvalidSourceGraph,
            else => unreachable,
        };

        return allocator.dupe(ir.FunctionId, @ptrCast(ids));
    }
    const Delivery = struct {
        const Rule = @import("generated_rx_mixed_callees");
        const Library = std.meta.Child(@FieldType(Rule.zx_pending, "store_0"));
        const Setter = std.meta.Child(@FieldType(Rule.zx_pending, "store_1"));
        const Imported = std.meta.Child(std.meta.Child(@FieldType(std.meta.Child(Library), "value")));
        const Member = std.meta.Child(std.meta.Child(@FieldType(Imported, "member")));
        const Bindings = @import("../../call/library_bindings.zig");

        state: *State,
        cache: *frontend.project.ParseCache,
        sources: []const frontend.project.Source,
        calls: Loading.Calls.Slice,
        owner: usize,
        library: Library = &.{ .position = 0, .target = null, .value = null, .function_count = 0 },
        setter: Setter = &.{ .position = 0, .target = null, .value = null, .function_count = 0 },
        store_0: *Library = undefined,
        store_1: *Setter = undefined,
        library_reply: std.meta.Child(Library) = undefined,
        setter_reply: std.meta.Child(Setter) = undefined,
        imported: Imported = undefined,
        member: Member = undefined,
        pub fn commit(self: *Delivery, pending: Rule.zx_pending) State.Error!void {
            const state = self.state;

            if (pending.store_0) |request| {
                const row: usize = @intCast(request.position);
                const edge = state.graph.modules.items(.dependencies)[self.owner][@intCast(request.target.?)].target.compiled;
                const export_ = try state.loadLibrary(edge, self.calls.items(.node)[row].location, "");
                const index = if (export_.function) |id| @backingInt(id) else null;

                if (export_.function) |id| self.member = Bindings.bindMember(Member, id, &state.functions);

                self.imported = .{
                    .function_id = index,
                    .setter = self.calls.items(.setter)[row] != null,
                    .member = if (index != null) &self.member else null,
                };

                self.library_reply = request.*;
                self.library_reply.value = &self.imported;
                self.library_reply.function_count = state.functions.count();
                self.library = &self.library_reply;
            }

            if (pending.store_1) |request| {
                const setter = self.calls.items(.setter)[@intCast(request.position)].?;
                const id = try compileAuthorized(state, self.cache, self.sources, @intCast(request.target.?), setter);

                state.owner = self.owner;
                self.setter_reply = request.*;
                self.setter_reply.value = id;
                self.setter_reply.function_count = state.functions.count();
                self.setter = &self.setter_reply;
            }

            if (pending.store_2) |request| {
                const row: usize = @intCast(request.position orelse return state.fail(.{ .offset = 0, .line = 1, .column = 1 }, outside_functions));
                const location = if (request.name) self.calls.items(.name_source)[row].value_location else self.calls.items(.node)[row].location;

                return state.fail(location, request.message.?);
            }
        }
    };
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
