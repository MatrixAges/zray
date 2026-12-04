const std = @import("std");
const zx = @import("zx");
const frontend = @import("frontend");
const ir = zx.ir;
const State = @import("state.zig");
const Loading = @import("../prepare.zig");
const Inputs = @import("../prepare.zig").CallInputs;
const Signature = @import("../signatures.zig").Signature;
const Compilation = @import("../../module_compile.zig");
const Source = frontend.project.artifact.source_link;
const Body = @import("../mixed.zig").Body;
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
    const temp = temporary.allocator();
    const ids = try Callees.load(state, temp, cache, sources, module);

    defer temp.free(ids);

    const is_entry = index == state.graph.entry;

    if (!is_entry) _ = state.scratch.reset(.retain_capacity);

    const prepared = try prepare(state, index, module, signature, ids, arguments, state.functions.view());
    const result = try lower(state, if (is_entry) state.allocator else state.scratch.allocator(), prepared);

    if (result != .body) {
        const copied = try @import("../../call/target.zig").failure(state.allocator, result.diagnostic);

        state.issue = copied.diagnostic;

        return error.InvalidSourceGraph;
    }

    return link(state, prepared, result.body);
}

pub fn prepare(state: *State, index: usize, module: Loading.Module, signature: Signature, ids: []const ir.FunctionId, arguments: Inputs.Module, base: ir.FunctionTable) State.Error!Prepared {
    return .{ .index = index, .module = module, .signature = signature, .base = base, .ids = ids, .arguments = arguments, .functions = base.count(), .types = state.types.items.count(), .native_modules = state.native_modules.count(), .initializers = state.initializers.items.len };
}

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

pub fn current(state: *const State, prepared: Prepared, body: Compilation.Body) bool {
    return Body.accept(state, prepared.native_modules, prepared.initializers, prepared.functions, body.lowered.program.functions.count() + body.lowered.function_suffix.count());
}

pub fn link(state: *State, prepared: Prepared, body: Compilation.Body) State.Error!?*Compilation.Metadata {
    const input: Source.Input = .{
        .program = body.lowered.program,
        .function_suffix = if (body.lowered.function_suffix.count() != 0) body.lowered.function_suffix else null,
        .nominal_types = body.nominal_types,
        .store_initializers = body.lowered.store_initializers,
    };

    try Body.link(state, &input, .{ .functions = prepared.functions, .types = prepared.types }, prepared.module.source.node.location, state.finished.destination(prepared.index));

    return body.metadata;
}

pub const Callees = struct {
    pub fn load(state: *State, allocator: std.mem.Allocator, cache: *frontend.project.ParseCache, sources: []const frontend.project.Source, module: Loading.Module) State.Error![]const ir.FunctionId {
        if (module.calls.len == 0) return &.{};

        const rule = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxMixedCallees", "rx_mixed_callees");
        const Input = std.meta.Child(rule.Input);
        const Reply = std.meta.Child(@typeInfo(@FieldType(Input, "reply")).optional.child);
        const Imported = std.meta.Child(@typeInfo(@FieldType(Reply, "library")).optional.child);
        const Member = std.meta.Child(@typeInfo(@FieldType(Imported, "member")).optional.child);
        const Bindings = @import("../../call/library_bindings.zig");
        const targets = zx.memory.borrowReadColumn(usize, "value", std.mem.bytesAsSlice(@import("../history.zig").Word, std.mem.sliceAsBytes(module.calls.items(.target))));
        const references = zx.memory.borrowReferencedTextColumn("value", module.calls.items(.name_source));
        const members = @import("../../call.zig").named.MemberColumns.borrow(&.{"members"}, state.finished.surfaces);
        const Published = std.meta.Child(@FieldType(Input, "published"));
        var arena = std.heap.ArenaAllocator.init(state.scratch.child_allocator);

        defer arena.deinit();

        var buffer: [2048]u8 = undefined;
        var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());
        const owner = state.owner;
        var position: u64 = 0;
        var required_functions: u64 = 0;
        var ids: []const u32 = &.{};
        var reply_val: Reply = undefined;
        var reply: ?*const Reply = null;
        var imported: Imported = undefined;
        var member: Member = undefined;

        while (true) {
            const out = rule.executeIn(scratch.allocator(), &.{
                .calls = &.{ .kinds = module.calls.items(.target_kind), .rows = @ptrCast(&targets), .references = @ptrCast(&references) },
                .published = &.{ .present = state.finished.present, .functions = state.finished.functions, .members = &members.view(std.meta.Child(@FieldType(Published, "members"))) },
                .zx_count = state.graph.sources.zx_count,
                .rx_end = state.graph.sources.rx_end,
                .position = position,
                .function_count = state.functions.count(),
                .required_functions = required_functions,
                .ids = ids,
                .reply = reply,
            }) catch |err| switch (@as(anyerror, err)) {
                error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
                else => unreachable,
            };

            ids, required_functions, position = .{ out.ids, out.required_functions, out.effect.position };

            switch (out.effect.kind) {
                .Done => return allocator.dupe(ir.FunctionId, @ptrCast(ids)),
                .ImportLibrary => {
                    const row: usize = @intCast(position);
                    const edge = state.graph.modules.items(.dependencies)[owner][@intCast(out.effect.target.?)].target.compiled;
                    const export_ = try state.loadLibrary(edge, module.calls.items(.node)[row].location, "");
                    const index = if (export_.function) |id| @backingInt(id) else null;

                    if (export_.function) |id| member = Bindings.bindMember(Member, id, &state.functions);

                    imported = .{ .function_id = index, .setter = module.calls.items(.setter)[row] != null, .member = if (index != null) &member else null };
                    reply_val = .{ .library = &imported, .setter = null };
                    reply = &reply_val;
                },
                .CompileSetter => {
                    var loaded: frontend.project.artifact.source_link.Loaded = undefined;

                    try @import("zx.zig").compile(state, cache, sources, @intCast(out.effect.target.?), module.calls.items(.setter)[@intCast(position)].?, .{ .value = loaded.destination() });

                    state.owner = owner;
                    reply_val = .{ .library = null, .setter = loaded.function };
                    reply = &reply_val;
                },
                .Reject => {
                    const row: usize = @intCast(position);
                    const location = if (out.effect.name orelse false) module.calls.items(.name_source)[row].value_location else module.calls.items(.node)[row].location;

                    return state.fail(location, out.effect.message.?);
                },
                .OutsideFunctions => return state.fail(.{ .offset = 0, .line = 1, .column = 1 }, outside_functions),
            }
        }
    }
};
