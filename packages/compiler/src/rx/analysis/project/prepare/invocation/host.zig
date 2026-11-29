const std = @import("std");
const rx = @import("rx");
const frontend = @import("frontend");
const prepare = @import("../../prepare.zig");
const target = @import("../../../call/target.zig");
const Store = @import("../../../store.zig");
const StoreCall = @import("../../../store/call.zig");
const availability = @import("../../../call.zig").SeedAdmission;
const Libraries = @import("../../../call/library_bindings.zig");
const wrapper = @import("../../../call/library_bindings.zig");
const Graph = @import("../../source_graph/model.zig");
const result_names = @import("../../../call.zig").result_name;
const void_type = @import("zx").ir.Scalar.void;
const flow = @import("../../flow.zig");
const Error = prepare.Loader.Error;
const generated = @import("rx_options").generated_graph;
const memory = @import("zx").memory;
const entry = if (generated) @import("generated_rx_prepare_flow") else void;
const Input = if (generated) std.meta.Child(@FieldType(std.meta.Child(entry.Input), "invocation")) else void;
const AttributeView = if (generated) std.meta.Child(@FieldType(Input, "attributes")) else void;
const EdgeView = if (generated) std.meta.Child(@FieldType(Input, "edges")) else void;
const Reference = if (generated) std.meta.Child(std.meta.Child(@FieldType(EdgeView, "references"))) else void;
const StoreState = if (generated) std.meta.Child(@FieldType(entry.zx_pending, "store_0")) else void;
const Effect = if (generated) std.meta.Child(StoreState) else void;
const Publication = if (generated) std.meta.Child(std.meta.Child(@FieldType(Effect, "publication"))) else void;
const Admission = if (generated) std.meta.Child(@FieldType(Input, "admission")) else availability.Input;
const Route = if (generated) @FieldType(Publication, "route") else availability.Route;
const Callee = if (generated) @FieldType(Publication, "callee") else availability.Callee;
const CompiledView = if (generated) std.meta.Child(@FieldType(Input, "compiled")) else void;
const CompiledMembers = if (generated) std.meta.Child(@FieldType(CompiledView, "members")) else void;
const CompiledAdmission = if (generated) std.meta.Child(@FieldType(CompiledView, "admission")) else void;
const CompiledCheck = if (generated) std.meta.Child(@FieldType(CompiledView, "check")) else void;
const SignatureView = if (generated) std.meta.Child(@FieldType(Input, "signatures")) else void;
const SourceRanges = if (generated) std.meta.Child(@FieldType(SignatureView, "sources")) else void;
const MembersView = if (generated) std.meta.Child(@FieldType(SignatureView, "members")) else void;
const Member = std.meta.Elem(@FieldType(@FieldType(frontend.project.signature_project.Module, "signature"), "members"));
const MemberColumns = struct { names: memory.ListColumn, kinds: memory.ListColumn, stores: memory.ListColumn };

pub const Invocation = struct {
    loader: *prepare.Loader,
    cursors: flow.Cursors = @splat(0),
    node: rx.ast.Node = undefined,
    loop_condition: ?*const rx.ast.Attribute = null,
    attributes: Attributes = undefined,
    parsed: ?*const frontend.ExpressionInput.Result = null,
    getters: []const Store.Binding = &.{},
    setter: ?target.Setter = null,
    input: Input = undefined,
    reference: Reference = undefined,
    edges: EdgeView = undefined,
    attribute_view: AttributeView = undefined,
    names: if (generated) memory.TextColumn else void = undefined,
    admission: Admission = undefined,
    compiled: Libraries.Target = undefined,
    compiled_view: CompiledView = undefined,
    compiled_members: CompiledMembers = undefined,
    compiled_admission: CompiledAdmission = undefined,
    compiled_check: CompiledCheck = undefined,
    compiled_names: if (generated) memory.TextColumn else void = undefined,
    signature_view: SignatureView = undefined,
    sources: SourceRanges = undefined,
    type_only: if (generated) memory.ReadColumn else void = undefined,
    members: MembersView = undefined,
    member_columns: if (generated) MemberColumns else void = undefined,
    snapshot: Effect = if (generated) .{
        .step = .ReadCall,
        .begin = null,
        .issue = null,
        .call_issue = null,
        .slots = null,
        .edge = null,
        .index = null,
        .member = null,
        .library_issue = null,
        .verification = null,
        .publication = null,
        .previous = null,
        .previous_type = null,
        .name = null,
        .flag = null,
    } else {},
    store: StoreState = undefined,
    store_0: if (generated) *StoreState else void = undefined,
    pub fn commit(state: *Invocation, pending: anytype) Error!void {
        const effect = pending.store_0 orelse return;

        switch (effect.step) {
            .Begin => {
                const begin = effect.begin.?;

                try beginCall(state, begin.header, begin.implicit_header, begin.payload, begin.previous_end);
            },
            .RejectFlow => {
                const issue = effect.issue.?;

                return rejectFlow(state, issue.node, issue.at_output, issue.code, issue.message);
            },
            .ReadCall => {
                const slots = effect.slots.?;

                readCall(state, slots.argument, slots.function, slots.module, slots.setter);
            },
            .ReadArgument => try readArgument(state),
            .ReadGetters => try readGetters(state),
            .AuthorizeSetter => try authorizeSetter(state),
            .ReadTarget => state.admission = admission(state, &state.loader.references.edges[@intCast(effect.edge.?)]),
            .RejectCall => {
                const issue = effect.call_issue.?;
                const selected = state.loader.references.take(@intCast(effect.edge.?));

                const location = switch (issue.site) {
                    .Call => state.node.location,
                    .Function => state.attributes.function.?.value_location,
                    .Edge => selected.edge.location,
                };

                return state.loader.fail(location, issue.code, issue.message);
            },
            .ResolveLibrary => {
                state.snapshot = effect.*;
                state.snapshot.index = try resolveLibrary(state, effect.edge.?);
            },
            .FindLibrary => {
                state.snapshot = effect.*;
                state.snapshot.flag = findLibrary(state, effect.index.?);
            },
            .LinkLibrary => try linkLibrary(state, effect.index.?),
            .ReadMembers => readLibraryMembers(state, effect.index.?, effect.edge.?),
            .SelectMember => selectLibraryMember(state, effect.index.?, effect.member.?),
            .RejectLibrary => {
                const issue = effect.library_issue.?;

                return state.loader.fail(state.attributes.module.?.value_location, issue.code, issue.message);
            },
            .ValidateLibrary => {
                const check = effect.verification.?;

                try validateLibraryWords(state, check.verified_prefix, check.index, check.word, check.first);
            },
            .Publish => {
                const call = effect.publication.?;
                state.snapshot = effect.*;
                state.snapshot.flag = try publishCall(state, call.edge.?, call.route, call.callee, call.module, call.signature, call.member, call.local);
            },
            .ReadPrevious => {
                const source = effect.previous.?;
                state.snapshot = effect.*;

                const prior = previousResult(state.loader, source.row, source.task);
                state.snapshot.name = prior.name;
                state.snapshot.previous_type = prior.output_type;
            },
            .PublishPrevious => try publishPrevious(state, effect.name.?),
        }
    }

    pub fn view(self: *Invocation) *const Input {
        self.store = &self.snapshot;
        self.store_0 = &self.store;
        self.reference = self.loader.references.view(Reference, .call);
        self.edges = .{ .references = &self.reference, .edge = 0 };
        self.attribute_view = .{ .names = @ptrCast(&self.names), .count = 0 };

        const signatures = self.loader.signatures;

        self.sources = .{ .zx_count = signatures.graph.sources.zx_count, .rx_end = signatures.graph.sources.rx_end };
        self.type_only = memory.borrowNestedColumn(bool, &.{ "signature", "type_only" }, signatures.modules);

        const member_path = &.{ "signature", "members" };

        self.member_columns = .{
            .names = memory.borrowListPath([]const u8, member_path, &.{"name"}, signatures.modules),
            .kinds = memory.borrowListPath(Member.Kind, member_path, &.{"kind"}, signatures.modules),
            .stores = memory.borrowListPath(bool, member_path, &.{"has_store"}, signatures.modules),
        };

        self.members = .{
            .names = @ptrCast(&self.member_columns.names),
            .kinds = @ptrCast(&self.member_columns.kinds),
            .stores = @ptrCast(&self.member_columns.stores),
            .callable = @backingInt(Member.Kind.callable),
        };

        self.signature_view = .{
            .indices = @ptrCast(signatures.indices),
            .sources = &self.sources,
            .forwards = signatures.forwards,
            .type_only = @ptrCast(&self.type_only),
            .members = &self.members,
        };

        self.compiled_view = .{ .members = &self.compiled_members, .admission = &self.compiled_admission, .check = &self.compiled_check };

        self.input = .{
            .attributes = &self.attribute_view,
            .has_store_reads = self.loader.stores.names.len != 0,
            .edges = &self.edges,
            .admission = &self.admission,
            .compiled = &self.compiled_view,
            .signatures = &self.signature_view,
            .previous_end = 0,
            .previous_kind = null,
        };

        return &self.input;
    }

    pub fn open(self: *Invocation, source: rx.ast.Node, previous_end: u32) void {
        const loop = std.mem.eql(u8, source.name, "Loop");

        self.node = if (loop) source.children[0] else source;
        self.loop_condition = if (loop) target.borrowAttribute(source, "on") else null;
        self.parsed = null;
        self.getters = &.{};
        self.setter = null;

        if (comptime generated) {
            self.names = memory.borrowTextColumn("name", self.node.attributes);
            self.attribute_view.count = self.names.count;
            self.edges.edge = self.loader.references.position;
            self.input.previous_end = previous_end;
            self.input.previous_kind = if (previous_end != 0) self.loader.plan.rows.items(.kind)[previous_end - 1] else null;
        }
    }
};

pub fn bind(loader: *prepare.Loader, source: rx.ast.Node, previous_end: u32) Error!usize {
    const index = loader.calls.len;
    var state: Invocation = .{ .loader = loader };
    const view = if (comptime generated) state.view() else {};

    state.open(source, previous_end);

    if (comptime generated) {
        var scratch = std.heap.ArenaAllocator.init(loader.backing);

        defer scratch.deinit();
        entry.executeIn(scratch.allocator(), &.{ .invocation = view, .body = null, .remaining = 0 }, &state) catch |err| return prepare.loadError(err);
    } else {
        state.attributes = Attributes.seed(state.node.attributes);

        try readArgument(&state);
        if (state.parsed != null and loader.stores.names.len != 0) try readGetters(&state);
        if (state.attributes.setter != null) try authorizeSetter(&state);

        const row = loader.references.seedRow(.call);
        const facts = admission(&state, &loader.references.edges[row]);
        const route = availability.seed(facts);

        if (route == .Compiled) try prepareLibrarySeed(&state, row);

        const name = if (route == .NamedSource) @import("../../../call.zig").result_name.resolveCall(state.attributes.function.?.*).name else "";
        const callee = availability.seedCallee(loader.signatures, route, facts, name);
        const accepts_previous = try publishCall(&state, row, route, callee.callee, callee.module, callee.signature, callee.member, route == .Source or route == .NamedSource);

        if (previous_end != 0 and accepts_previous) {
            try seedPrevious(loader, index, previous_end - 1);
        }
    }

    return index;
}

fn beginCall(state: *Invocation, header: anytype, implicit_header: anytype, payload: anytype, previous_end: u32) std.mem.Allocator.Error!void {
    try flow.install(&state.loader.plan, &state.cursors, header, implicit_header, payload, state.loader.allocator);

    if (payload.node) |bytes| {
        std.debug.assert(state.loader.calls.len == header.item);
        state.open(borrowNode(bytes).*, previous_end);
    }
}

fn rejectFlow(state: *Invocation, bytes: []const u8, at_output: bool, code: []const u8, message: []const u8) Error!void {
    const node = borrowNode(bytes);
    const location = if (at_output) target.attribute(node.*, "out").value_location else node.location;

    return state.loader.fail(location, code, message);
}

fn borrowNode(bytes: []const u8) *const rx.ast.Node {
    return @ptrCast(@alignCast(bytes.ptr));
}

fn readCall(state: *Invocation, argument: ?u64, function: ?u64, module: ?u64, setter: ?u64) void {
    const nodes = state.node.attributes;
    state.attributes = .{ .argument = at(nodes, argument), .function = at(nodes, function), .module = at(nodes, module), .setter = at(nodes, setter) };
}

fn at(nodes: []const rx.ast.Attribute, slot: ?u64) ?*const rx.ast.Attribute {
    return if (slot) |row| &nodes[@intCast(row)] else null;
}

fn readArgument(state: *Invocation) Error!void {
    const loader = state.loader;
    const attribute = state.attributes.argument orelse return;
    const parsed = try loader.inputs.parse(attribute.*, loader.owner);

    if (parsed.diagnostic()) |issue| return loader.fail(rx.attributeLocation(attribute.*, issue.span.start) orelse attribute.value_location, @tagName(issue.code), issue.message);

    state.parsed = parsed;
}

fn readGetters(state: *Invocation) Error!void {
    const loader = state.loader;
    state.getters = try StoreCall.reads(loader.allocator, loader.backing, state.parsed.?, loader.stores);
}

fn authorizeSetter(state: *Invocation) Error!void {
    const loader = state.loader;
    const attribute = state.attributes.setter.?;
    var parsed = try @import("../../../expression.zig").Attribute.parseBorrowed(loader.backing, attribute.*, loader.owner);

    defer parsed.deinit();

    if (parsed.diagnostic()) |issue| return loader.fail(rx.attributeLocation(attribute.*, issue.span.start) orelse attribute.value_location, @tagName(issue.code), issue.message);

    switch (try StoreCall.setter(loader.backing, &parsed, loader.stores)) {
        .setter => |setter| state.setter = setter,
        .invalid => |issue| return loader.fail(rx.attributeLocation(attribute.*, issue.offset) orelse attribute.value_location, "capability", issue.message),
    }
}

fn resolveLibrary(state: *Invocation, row: u64) Error!u64 {
    const loader = state.loader;
    const edge = &loader.references.edges[@intCast(row)];

    return switch (try frontend.project.compiled.resolve.library(loader.backing, loader.project.compiled_libraries, loader.project.root_dir, edge.target.compiled)) {
        .found => |index| index,
        .missing => libraryError(state, .Missing),
        .conflict => libraryError(state, .Conflict),
    };
}

fn findLibrary(state: *Invocation, index: u64) bool {
    state.compiled.binding = state.loader.libraries.bound.get(@intCast(index)) orelse return false;

    return true;
}

fn linkLibrary(state: *Invocation, index: u64) Error!void {
    const loader = state.loader;

    state.compiled.binding = loader.libraries.link(&loader.project, @intCast(index)) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return libraryError(state, .Unlinked),
    };
}

fn readLibraryMembers(state: *Invocation, index: u64, row: u64) void {
    const loader = state.loader;
    const name = loader.references.edges[@intCast(row)].target.compiled.name;
    const exports = loader.project.compiled_libraries[@intCast(index)].exports;
    state.compiled_names = memory.borrowTextColumn("name", exports);
    state.compiled_members = state.compiled.binding.exports.borrow(CompiledMembers, &state.compiled_names, name);
}

fn selectLibraryMember(state: *Invocation, index: u64, row: u64) void {
    const exported = &state.loader.project.compiled_libraries[@intCast(index)].exports[@intCast(row)];

    state.compiled.export_row = exported;

    if (comptime generated) {
        const binding = state.compiled.binding;

        state.compiled_admission = wrapper.facts(CompiledAdmission, exported.function, &binding.functions, state.setter != null);

        state.compiled_check = .{
            .words = binding.checked,
            .function = if (exported.function) |function| @backingInt(function) else 0,
        };
    }
}

fn libraryError(state: *const Invocation, status: wrapper.Status) Error {
    const issue = wrapper.rejection(status);

    return state.loader.fail(state.attributes.module.?.value_location, issue.code, issue.message);
}

fn validateLibraryWords(state: *Invocation, verified_prefix: bool, index: u64, word: u64, first: ?u64) Error!void {
    try validateLibrary(state, verified_prefix);

    const words = state.compiled.binding.checked;

    words[@intCast(index)] = word;

    if (first) |value| words[0] = value;
}

fn validateLibrary(state: *const Invocation, verified_prefix: bool) Error!void {
    const loader = state.loader;
    const location = state.attributes.module.?.value_location;

    if (try state.compiled.validate(loader.libraries.scratch.child_allocator, &loader.project.context, location.offset, verified_prefix)) |issue| {
        return loader.fail(location, @tagName(issue.code), issue.message);
    }
}

fn prepareLibrarySeed(state: *Invocation, row: u64) Error!void {
    const index = try resolveLibrary(state, row);

    if (!findLibrary(state, index)) try linkLibrary(state, index);

    const loader = state.loader;
    const name = loader.references.edges[@intCast(row)].target.compiled.name;
    const exports = loader.project.compiled_libraries[@intCast(index)].exports;
    const member = state.compiled.binding.exports.find(exports, name) orelse return libraryError(state, .MissingExport);

    selectLibraryMember(state, index, member);

    const selected = state.compiled;

    if (wrapper.reject(selected.export_row.function, &selected.binding.functions, state.setter != null)) |issue| {
        return state.loader.fail(state.attributes.module.?.value_location, issue.code, issue.message);
    }

    const words = selected.binding.checked;
    const bit = @as(u64, @backingInt(selected.export_row.function.?)) + 1;
    const word = bit / @bitSizeOf(u64);
    const mask = @as(u64, 1) << @as(u6, @truncate(bit));

    if (words[word] & mask != 0) return;

    try validateLibrary(state, words[0] & 1 != 0);

    words[word] |= mask;
    words[0] |= 1;
}

fn admission(state: *const Invocation, edge: *const Graph.Edge) Admission {
    return .{
        .target = switch (edge.target) {
            .source => .Source,
            .compiled => .Compiled,
            .native => .Native,
        },
        .owner = if (edge.target == .source) edge.target.source else 0,
        .reference = if (state.attributes.function) |attribute| attribute.value else "",
        .named = edge.named,
        .declared_setter = state.attributes.setter != null,
        .setter = state.setter != null,
        .ambient_store = state.loader.project.context.stores.len != 0,
    };
}

fn publishCall(state: *Invocation, row: u64, route: Route, kind: Callee, module_row: ?u64, signature: ?u64, member: ?u64, local: bool) Error!bool {
    const loader = state.loader;
    const index = loader.calls.len;
    const attributes = state.attributes;
    const selected = loader.references.take(@intCast(row));
    const edge = selected.edge;

    const callee: prepare.Callee = switch (route) {
        .Source, .AuthorizedSource, .NamedSource => try loadSource(state, edge.location, route == .NamedSource, kind, module_row, signature, member),
        .Compiled => .{ .signature = state.compiled.ports() },
        .NamedSetter => if (comptime generated) unreachable else return loader.fail(attributes.function.?.value_location, "capability", "a named Call cannot grant a Store setter"),
        .NamedTarget => if (comptime generated) unreachable else return loader.fail(attributes.function.?.value_location, "module", "a qualified Call.fn requires a ZX source module"),
        .Native => if (comptime generated) unreachable else return loader.fail(edge.location, "module", "native and standard imports must use the interface registry"),
        .Denied => if (comptime generated) unreachable else return loader.fail(state.node.location, "capability", "Store calls require explicit per-call authorization from module declarations"),
    };

    try loader.calls.append(loader.allocator, .{
        .node = state.node,
        .setter = state.setter,
        .getters = state.getters,
        .input = attributes.argument,
        .loop_condition = state.loop_condition,
        .name_source = attributes.function orelse attributes.module.?,
        .target_kind = switch (route) {
            inline .Source, .NamedSource, .AuthorizedSource, .Compiled => |target_kind| @field(prepare.CalleeKind, @tagName(target_kind)),
            else => unreachable,
        },
        .target = if (edge.target == .source) edge.target.source else selected.row,
        .callee = callee,
    });

    loader.local_calls = loader.local_calls and local;

    if (state.parsed) |parsed| try loader.recordArgument(index, parsed);

    return attributes.argument == null and (callee != .signature or @backingInt(callee.signature.input_type) != @backingInt(void_type));
}

fn loadSource(state: *const Invocation, edge: rx.ast.Location, named: bool, kind: Callee, module: ?u64, signature: ?u64, member: ?u64) Error!prepare.Callee {
    const loader = state.loader;
    const location = if (named) state.attributes.function.?.value_location else edge;

    return switch (kind) {
        .Module => .{ .module = @intCast(module.?) },
        .Function => .{ .signature = loader.signatures.modules[@intCast(signature.?)].signature.ports },
        .NamedFunction => .{ .signature = loader.signatures.modules[@intCast(signature.?)].signature.members[@intCast(member.?)].ports },
        .MissingModule => if (comptime generated) unreachable else loader.fail(location, "module", "Call.module target is not registered"),
        .InvalidNamedTarget => if (comptime generated) unreachable else loader.fail(location, "module", "a qualified Call.fn requires a ZX source module"),
        .NamedStore => if (comptime generated) unreachable else loader.fail(location, "capability", "a named Call cannot invoke a Store transaction"),
        .MissingNamedFunction => if (comptime generated) unreachable else loader.fail(location, "module", "ZX source does not export the selected callable function"),
        .MissingSignature => if (comptime generated) unreachable else loader.fail(location, "module", "source function signature is missing from the analyzed input set"),
        .MissingForward => if (comptime generated) unreachable else loader.fail(location, "module", "default re-export target is missing from the RX module collection"),
        .SetterOnForward => if (comptime generated) unreachable else loader.fail(location, "capability", "RX module Store authorization belongs inside the module"),
        .TypeOnly => if (comptime generated) unreachable else loader.fail(location, "module", "Call.fn requires an executable ZX module with a default function"),
        .MissingStore => if (comptime generated) unreachable else loader.fail(location, "capability", "a Call.setter target must declare its second parameter as { $store }"),
        .Unused => unreachable,
    };
}

fn publishPrevious(state: *Invocation, value: []const u8) std.mem.Allocator.Error!void {
    const owned = try state.loader.allocator.dupe(u8, value);

    try installPrevious(state.loader, state.loader.calls.len - 1, owned);
}

fn previousResult(loader: *const prepare.Loader, row: u32, task_output: bool) struct { name: ?[]const u8, output_type: ?u32 = null } {
    const item = loader.plan.rows.items(.item)[row];

    if (task_output) {
        const task = &loader.plan.tasks.items[item];

        return .{ .name = if (task.output != null) result_names.resolve(task.node.*).name else null };
    }

    const producer = loader.calls.items(.callee)[item];

    return .{
        .name = result_names.resolveCall(loader.calls.items(.name_source)[item].*).name,
        .output_type = if (producer == .signature) @backingInt(producer.signature.output_type) else null,
    };
}

fn seedPrevious(loader: *prepare.Loader, index: usize, row: u32) std.mem.Allocator.Error!void {
    const task = switch (loader.plan.rows.items(.kind)[row]) {
        .Call => false,
        .Task => true,
        else => return,
    };

    const prior = previousResult(loader, row, task);

    if (prior.output_type == @backingInt(void_type)) return;

    const name = prior.name orelse return;
    const value = try std.mem.concat(loader.allocator, u8, &.{ if (task) "$ctx.task." else "$ctx.", name });

    try installPrevious(loader, index, value);
}

fn installPrevious(loader: *prepare.Loader, index: usize, value: []const u8) std.mem.Allocator.Error!void {
    const location = loader.calls.items(.node)[index].location;
    const attribute = try loader.allocator.create(rx.ast.Attribute);
    attribute.* = .{ .name = "in", .value = value, .kind = .expression, .location = location, .value_location = location };

    loader.calls.items(.input)[index] = attribute;

    try loader.recordArgument(index, try loader.inputs.parse(attribute.*, loader.owner));
}

const Attributes = struct {
    const Self = @This();

    argument: ?*const rx.ast.Attribute = null,
    function: ?*const rx.ast.Attribute = null,
    module: ?*const rx.ast.Attribute = null,
    setter: ?*const rx.ast.Attribute = null,
    pub fn seed(attributes: []const rx.ast.Attribute) Self {
        var found: Self = .{};

        for (attributes) |*attribute| {
            if (std.mem.eql(u8, attribute.name, "in")) {
                found.argument = found.argument orelse attribute;
            } else if (std.mem.eql(u8, attribute.name, "fn")) {
                found.function = found.function orelse attribute;
            } else if (std.mem.eql(u8, attribute.name, "module")) {
                found.module = found.module orelse attribute;
            } else if (std.mem.eql(u8, attribute.name, "setter")) {
                found.setter = found.setter orelse attribute;
            }
        }

        return found;
    }
};

const FlowInput = std.meta.Child(@typeInfo(@FieldType(std.meta.Child(entry.Input), "body")).optional.child);
const FlowIndex = std.meta.Child(@FieldType(FlowInput, "index"));
const FlowTree = std.meta.Child(@FieldType(FlowInput, "tree"));
const FlowLayout = std.meta.Child(@FieldType(FlowTree, "layout"));
const FlowCapacity = @FieldType(rx.IndexedFlow, "capacity");

pub fn prepareIndexed(loader: *prepare.Loader, layout: rx.IndexedFlow) prepare.Loader.Error!flow.Plan {
    const index: FlowIndex = .{
        .facts = @ptrCast(layout.facts),
        .events = @ptrCast(layout.events),
        .unit_firsts = layout.unit_firsts,
        .unit_counts = layout.unit_counts,
        .step_rows = layout.step_rows,
        .parallel_tasks = layout.parallel_tasks,
    };

    const tree: FlowTree = .{
        .nodes = std.mem.sliceAsBytes(layout.base[0..layout.facts.len]),
        .borrowed = null,
        .layout = &comptime rx.astLayout(FlowLayout),
    };

    return prepareFlow(loader, &index, &tree, layout.capacity);
}

pub fn prepareBorrowed(loader: *prepare.Loader, node: *const rx.ast.Node) prepare.Loader.Error!flow.Plan {
    if (node.children.len == 0) return .{};

    const plan = @import("generated_rx_prepare_raw_flow");
    const Request = std.meta.Child(plan.Input);
    var scratch = std.heap.ArenaAllocator.init(loader.backing);

    defer scratch.deinit();

    const request: Request = .{
        .root = std.mem.asBytes(node),
        .layout = &comptime rx.astLayout(std.meta.Child(@FieldType(Request, "layout"))),
    };

    const result = plan.executeValue(scratch.allocator(), &request) catch |err| return prepare.loadError(err);

    const index: FlowIndex = .{
        .facts = result.facts,
        .events = result.events,
        .unit_firsts = result.unit_firsts,
        .unit_counts = result.unit_counts,
        .step_rows = result.step_rows,
        .parallel_tasks = result.parallel_tasks,
    };

    const tree: FlowTree = .{
        .nodes = &.{},
        .borrowed = &.{ .nodes = result.tree.nodes, .children = result.tree.children },
        .layout = &comptime rx.astLayout(FlowLayout),
    };

    var capacity: FlowCapacity = undefined;

    inline for (@typeInfo(FlowCapacity).@"struct".field_names) |name| {
        @field(capacity, name) = std.math.cast(u32, @field(result.capacity, name)) orelse return error.OutOfMemory;
    }

    return prepareFlow(loader, &index, &tree, capacity);
}

fn prepareFlow(loader: *prepare.Loader, index: *const FlowIndex, tree: *const FlowTree, capacity: FlowCapacity) prepare.Loader.Error!flow.Plan {
    const allocator = loader.allocator;
    loader.plan = try flow.Builder.init(allocator, capacity);

    try loader.calls.setCapacity(allocator, capacity.calls);

    var invocation: Invocation = .{ .loader = loader };
    const view = invocation.view();
    const Rows = std.meta.Child(@FieldType(FlowInput, "rows"));

    const rows: Rows = .{
        .cursors = &invocation.cursors,
        .codes = &.{
            .call = @backingInt(flow.Kind.Call),
            .result = @backingInt(flow.Kind.Result),
            .task = @backingInt(flow.Kind.Task),
            .parallel_task = @backingInt(flow.Kind.ParallelTask),
            .parallel = @backingInt(flow.Kind.Parallel),
            .selection = @backingInt(flow.Kind.Selection),
        },
    };

    var scratch = std.heap.ArenaAllocator.init(loader.backing);

    defer scratch.deinit();

    entry.executeIn(scratch.allocator(), &.{
        .invocation = view,
        .body = &.{
            .index = index,
            .rows = &rows,
            .tree = tree,
            .labels = &.{
                .ordinary = @backingInt(flow.Case.Label.Kind.Case),
                .affirmative = @backingInt(flow.Case.Label.Kind.Affirmative),
                .fallback = @backingInt(flow.Case.Label.Kind.Default),
            },
        },
        .remaining = index.events.len,
    }, &invocation) catch |err| return prepare.loadError(err);

    std.debug.assert(std.mem.eql(u32, &invocation.cursors, &.{
        capacity.calls,
        capacity.results,
        capacity.tasks,
        capacity.groups,
        capacity.selections,
    }));

    return loader.plan.finish(.{ .first = index.unit_firsts[0], .count = index.unit_counts[0] });
}
