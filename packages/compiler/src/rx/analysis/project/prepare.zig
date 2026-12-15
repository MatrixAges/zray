const std = @import("std");
const frontend = @import("frontend");
const rx = @import("rx");
const target = @import("../call/target.zig");
const Libraries = @import("../call/library_bindings.zig");
const Inputs = CallInputs;
const Store = @import("../store.zig");
const Flow = @import("flow.zig");
const zx = @import("zx");
const Graph = @import("source_graph/model.zig");
const Signatures = @import("signatures.zig").SignatureIndex;
pub const Callee = union(enum) { module: usize, signature: frontend.project.signature_project.Ports };
const CalleeInput = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxMixedCallees", "rx_mixed_callees").ValueInput;
const CalleeTargets = zx.facade.DerefOne(@FieldType(CalleeInput, "calls"));
pub const CalleeKind = std.meta.Elem(@FieldType(CalleeTargets, "kinds"));
pub const TxOp = enum { none, begin, commit };

pub const DispatchTarget = struct {
    reducer: ?*const @import("../app_state.zig").SliceReducer = null,
    slice_identity: []const u8 = "",
    slice_type: zx.ir.TypeId = @fromBackingInt(@intCast(0)),
    tx_op: TxOp = .none,
    provider_context: ?[]const u8 = null,
    provider_type: ?zx.ir.TypeId = null,
    provider_capability: ?[]const u8 = null,
    provider_with_source: ?usize = null,
    provider_state_root: ?[]const u8 = null,
    emit_event: ?[]const u8 = null,
};

pub const Call = struct {
    setter: ?target.Setter = null,
    getters: []const Store.Binding = &.{},
    node: rx.ast.Node,
    input: ?*const rx.ast.Attribute,
    name_source: *const rx.ast.Attribute,
    loop_condition: ?*const rx.ast.Attribute = null,
    target_kind: CalleeKind,
    target: usize,
    callee: Callee,
    dispatch: ?DispatchTarget = null,
};

pub const Calls = std.MultiArrayList(Call);

pub fn loadError(err: anyerror) Loader.Error {
    return switch (err) {
        error.OutOfMemory, error.WriteFailed => error.OutOfMemory,
        error.Overflow, error.IntegerOverflow, error.TableFull => error.InternalOverflow,
        error.InvalidFlow => error.InvalidFlow,
        else => unreachable,
    };
}

pub const Module = struct {
    source: rx.ModuleSource,
    deferred_shortcut: bool = false,
    calls: Calls.Slice,
    plan: Flow.Plan,
    type_imports: []const zx.ir.Export = &.{},
    value_imports: frontend.expressions.BindingColumns = .{},
    state_identities: []const []const u8 = &.{},
};

pub const Loaded = struct { modules: []Module, local_calls: []const bool, project: frontend.project.Options };
pub const Value = union(enum) { loaded: Loaded, diagnostic: target.Diagnostic };

pub fn loadSignatures(allocator: std.mem.Allocator, backing: std.mem.Allocator, modules: []const rx.ModuleSource, registered: []const []const Graph.Edge, initial_project: frontend.project.Options, definitions: []const Store.Definition, signatures: Signatures, inputs: *Inputs) rx.HostError!Value {
    const plans = try allocator.alloc(Module, modules.len);
    const local_calls = try allocator.alloc(bool, modules.len);

    var loader = Loader{
        .allocator = allocator,
        .backing = backing,
        .project = initial_project,
        .definitions = definitions,
        .signatures = signatures,
        .inputs = inputs,
        .libraries = .{ .allocator = allocator, .scratch = std.heap.ArenaAllocator.init(backing) },
    };

    defer loader.libraries.scratch.deinit();

    var state: ModulePreparation = .{
        .loader = &loader,
        .modules = modules,
        .registered = registered,
        .definitions = definitions,
        .plans = plans,
        .local_calls = local_calls,
    };

    state.load() catch |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;

        return .{ .diagnostic = state.loader.issue.? };
    };

    return .{ .loaded = .{ .modules = plans, .local_calls = local_calls, .project = loader.project } };
}

pub const Loader = struct {
    allocator: std.mem.Allocator,
    backing: std.mem.Allocator,
    project: frontend.project.Options,
    definitions: []const Store.Definition = &.{},
    signatures: Signatures,
    libraries: Libraries,
    inputs: *Inputs,
    arguments: std.ArrayList(?*const frontend.ExpressionInput.Result) = .empty,
    references: Graph.References = .{},
    owner: []const u8 = "",
    stores: Store.ReferenceScope = .{ .names = &.{}, .paths = &.{}, .types = &.{} },
    module_node: ?rx.ast.Node = null,
    calls: Calls = .empty,
    local_calls: bool = true,
    deferred_shortcut: bool = false,
    issue: ?target.Diagnostic = null,
    pub const Error = rx.HostError || error{InvalidFlow};
    fn shortcut(self: *Loader, node: rx.ast.Node) Error!Flow.Plan {
        const shorthand = @import("flow.zig").Shorthand;
        const invocation = shorthand.call(node);
        const index = try self.call(invocation);

        std.debug.assert(index == shorthand.call_index);

        const callee = self.calls.items(.callee)[index];

        const ports = switch (callee) {
            .signature => |signature| signature,
            .module => {
                self.deferred_shortcut = true;

                return .{};
            },
        };

        const plan = try shorthand.lower(self.allocator, invocation, ports.input_type, ports.output_type);

        self.calls.items(.node)[index] = plan.node;
        self.calls.items(.input)[index] = plan.input;

        return plan.flow;
    }
    pub fn moduleBody(self: *Loader, source: rx.ModuleSource) Error!Flow.Plan {
        const node = source.node;

        if (rx.findAttribute(node, "fn") != null) return self.shortcut(node);

        return InvocationPreparation.prepareBody(self, &source);
    }

    pub const call = InvocationPreparation.bind;

    pub fn recordArgument(self: *Loader, index: usize, parsed: *const frontend.ExpressionInput.Result) std.mem.Allocator.Error!void {
        const first = self.arguments.items.len;

        if (index >= first) {
            try self.arguments.resize(self.inputs.arena.allocator(), index + 1);

            @memset(self.arguments.items[first..index], null);
        }

        self.arguments.items[index] = parsed;
    }

    pub fn fail(self: *Loader, location: rx.ast.Location, code: []const u8, message: []const u8) Error {
        const result = try target.failure(self.allocator, .{ .path = self.owner, .location = location, .code = code, .message = message });

        return self.reject(result.diagnostic);
    }

    pub fn reject(self: *Loader, issue: target.Diagnostic) Error {
        self.issue = issue;

        return error.InvalidFlow;
    }
};

/// Prepared Call arguments are shared by inference and lowering.
pub const CallInputs = struct {
    const Self = @This();
    const Parsed = frontend.ExpressionInput.Result;
    pub const Module = struct { calls: []const ?*const Parsed = &.{} };

    arena: std.heap.ArenaAllocator,
    modules: []Self.Module = &.{},
    pub fn parse(self: *Self, attribute: rx.ast.Attribute, owner: []const u8) rx.HostError!*const Parsed {
        const allocator = self.arena.allocator();
        const result = try allocator.create(Parsed);
        result.* = try @import("../expression.zig").Attribute.parseBorrowed(allocator, attribute, owner);

        return result;
    }
    pub fn publish(self: *Self, count: usize, index: usize, inputs: []const ?*const Parsed) std.mem.Allocator.Error!void {
        const alloc = self.arena.allocator();

        if (self.modules.len == 0) {
            self.modules = try alloc.alloc(Self.Module, count);

            @memset(self.modules, .{});
        }

        self.modules[index] = .{ .calls = inputs };
    }

    pub fn module(self: *const Self, index: usize) Self.Module {
        return if (index < self.modules.len) self.modules[index] else .{};
    }

    pub fn input(inputs: Self.Module, index: usize) ?*const Parsed {
        return if (index < inputs.calls.len) inputs.calls[index] else null;
    }
};

const ModulePreparation = struct {
    const Self = @This();
    const Error = Loader.Error;
    loader: *Loader,
    modules: []const rx.ModuleSource,
    registered: []const []const Graph.Edge,
    definitions: []const Store.Definition,
    plans: []Module,
    local_calls: []bool,
    pub fn load(self: *Self) Error!void {
        const loader = self.loader;

        for (0..self.modules.len) |row| {
            loader.owner = self.modules[row].path;
            loader.references = .{ .edges = self.registered[row] };
            loader.calls = .empty;
            loader.stores = .{ .names = &.{}, .paths = &.{}, .types = &.{} };
            loader.module_node = self.modules[row].node;
            loader.local_calls = true;
            loader.arguments = .empty;
            loader.deferred_shortcut = false;

            if (self.definitions.len != 0 and loader.references.edges.len != 0) {
                loader.stores = try Declarations.collect(self.modules[row].node, .Store, .{
                    .allocator = loader.allocator,
                    .references = loader.references,
                    .sources = loader.signatures.graph.sources,
                    .definitions = self.definitions,
                    .loader = loader,
                });
            }

            const plan = &self.plans[row];

            plan.plan = try loader.moduleBody(self.modules[row]);
            const imports = try TypeImports.collect(loader.allocator, loader.allocator, self.modules[row], loader.references.edges, loader.signatures, loader.project.context.types.kinds, &loader.issue);
            plan.type_imports = imports.types;
            plan.value_imports = imports.values;

            var state_ids: std.ArrayList([]const u8) = .empty;

            for (loader.stores.names, loader.stores.paths) |name, path| {
                if (std.mem.startsWith(u8, name, "$state.")) try state_ids.append(loader.allocator, path);
            }

            for (loader.references.edges) |edge| if (edge.reference == .store and edge.target == .source and edge.target.source >= loader.signatures.graph.sources.rx_end) {
                const state_def = self.definitions[edge.target.source - loader.signatures.graph.sources.rx_end];

                for (state_def.roots) |rt| try state_ids.appendSlice(loader.allocator, rt.slice_identities);
                for (state_def.refs) |rf| try state_ids.append(loader.allocator, rf.identity);
            };

            plan.state_identities = state_ids.items;

            try loader.inputs.publish(self.modules.len, row, loader.arguments.items);

            plan.source = self.modules[row];
            plan.deferred_shortcut = loader.deferred_shortcut;
            plan.calls = loader.calls.slice();
            self.local_calls[row] = loader.local_calls;
        }
    }
};

const InvocationPreparation = struct {
    const void_type = @import("zx").ir.Scalar.void;
    const Error = Loader.Error;
    const memory = @import("zx").memory;
    const entry = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxPrepareFlow", "rx_prepare_flow");

    const Opt = struct {
        fn child(comptime T: type, comptime field: []const u8) type {
            return zx.facade.DerefOne(@typeInfo(@FieldType(T, field)).optional.child);
        }
        fn ptr(comptime T: type, comptime field: []const u8) type {
            return zx.facade.DerefOne(@FieldType(T, field));
        }
    };

    const FlowRun = entry.ValueInput;
    const Start = Opt.ptr(FlowRun, "Start");
    const IndexedFlow = Opt.child(Start, "indexed");
    const FlowInput = Opt.ptr(IndexedFlow, "body");
    const FlowLayout = Opt.ptr(Opt.ptr(FlowInput, "tree"), "layout");
    const Capacity = Opt.ptr(IndexedFlow, "capacity");
    const CheckCall = Opt.ptr(FlowRun, "CheckCall");
    const StoreScope = Opt.ptr(CheckCall, "store_scope");
    const StoreExpression = Opt.child(CheckCall, "argument");
    const Admission = Opt.ptr(CheckCall, "admission");
    const SignatureView = Opt.ptr(CheckCall, "signatures");
    const CompiledView = Opt.ptr(Opt.ptr(FlowRun, "VerifyCompiled"), "compiled");
    const CompiledMembers = Opt.ptr(CompiledView, "members");
    const CompiledAdmission = Opt.ptr(CompiledView, "admission");
    const CompiledMember = Opt.child(CompiledAdmission, "member");
    const Publication = Opt.child(Opt.ptr(entry.ValueOutput, "Checked"), "publication");
    const Route = @FieldType(Publication, "route");
    const CalleeRoute = @FieldType(Publication, "callee");
    const Member = std.meta.Elem(@FieldType(@FieldType(frontend.project.signature_project.Module, "signature"), "members"));
    const member_fields = .{ .names = "name", .kinds = "kind", .stores = "has_store" };

    pub const Invocation = struct {
        loader: *Loader,
        node: rx.ast.Node = undefined,
        loop_condition: ?*const rx.ast.Attribute = null,
        attributes: Attributes = undefined,
        parsed: ?*const frontend.ExpressionInput.Result = null,
        getters: []const Store.Binding = &.{},
        setter: ?target.Setter = null,
        setter_input: ?frontend.ExpressionInput.Result = null,
        store_scope: StoreScope = undefined,
        reference: Opt.child(Opt.ptr(Opt.ptr(FlowRun, "OpenCall"), "edges"), "references") = undefined,
        edges: Opt.ptr(Opt.ptr(FlowRun, "OpenCall"), "edges") = undefined,
        edge_locations: memory.ReadColumn = undefined,
        admission: Admission = undefined,
        compiled: Libraries.Target = undefined,
        compiled_view: CompiledView = undefined,
        compiled_resolution: Opt.ptr(CheckCall, "resolution") = undefined,
        compiled_catalog: Opt.ptr(Opt.ptr(CheckCall, "resolution"), "instances") = undefined,
        catalog_instances: memory.TextColumn = undefined,
        catalog_artifacts: memory.TextColumn = undefined,
        compiled_members: CompiledMembers = undefined,
        compiled_admission: CompiledAdmission = .{ .member = null, .setter = false },
        compiled_member: CompiledMember = undefined,
        compiled_check: Opt.ptr(CompiledView, "check") = undefined,
        compiled_names: memory.TextColumn = undefined,
        signature_view: SignatureView = undefined,
        sources: Opt.ptr(SignatureView, "sources") = undefined,
        type_only: memory.ReadColumn = undefined,
        members: Opt.ptr(SignatureView, "members") = undefined,
        member_columns: memory.ListFields(member_fields) = undefined,
        pub fn initViews(self: *Invocation) void {
            self.reference = self.loader.references.view(@TypeOf(self.reference), .call);
            self.edges = .{ .references = self.reference, .edge = self.loader.references.position };
            self.edge_locations = memory.borrowReadColumn(rx.ast.Location, "location", self.loader.references.edges);
            const signatures = self.loader.signatures;

            self.sources = .{ .zx_count = signatures.graph.sources.zx_count, .rx_end = signatures.graph.sources.rx_end };
            self.type_only = memory.borrowNestedColumn(bool, &.{ "signature", "type_only" }, signatures.modules);
            self.member_columns = memory.borrowListFields(&.{ "signature", "members" }, member_fields, signatures.modules);

            self.member_columns.fill(&self.members);

            self.members.callable = @backingInt(Member.Kind.callable);

            self.signature_view = .{
                .indices = @ptrCast(signatures.indices),
                .sources = self.sources,
                .forwards = signatures.forwards,
                .type_only = zx.columns.pointer(@FieldType(SignatureView, "type_only"), @as(*const @TypeOf(self.type_only), &self.type_only)),
                .members = self.members,
            };

            const catalog = self.loader.project.compiled_libraries;

            self.catalog_instances = memory.borrowTextColumn("instance", catalog);
            self.catalog_artifacts = memory.borrowTextColumn("artifact", catalog);
            self.compiled_catalog = .{ .items = zx.columns.pointer(@FieldType(@TypeOf(self.compiled_catalog), "items"), @as(*const @TypeOf(self.catalog_instances), &self.catalog_instances)), .length = catalog.len };
            self.compiled_resolution = .{ .instances = self.compiled_catalog, .artifacts = zx.columns.pointer(@FieldType(@TypeOf(self.compiled_resolution), "artifacts"), @as(*const @TypeOf(self.catalog_artifacts), &self.catalog_artifacts)), .root = self.loader.project.root_dir, .instance = "", .requested = "" };

            self.syncCompiledView();

            self.store_scope = zx.columns.view(StoreScope, self.loader.stores);
        }
        fn syncCompiledView(self: *Invocation) void {
            self.compiled_view = .{
                .resolution = self.compiled_resolution,
                .members = self.compiled_members,
                .admission = self.compiled_admission,
                .check = self.compiled_check,
            };
        }

        fn readStoreExpression(expression: *StoreExpression, parsed: *const frontend.ExpressionInput.Result) @FieldType(CheckCall, "argument") {
            switch (parsed.*) {
                .native => return null,
                .indexed => |indexed| {
                    expression.* = .{ .source = indexed.source, .tree = zx.columns.pointer(@FieldType(StoreExpression, "tree"), indexed.output.expressions), .root = indexed.output.result };

                    return expression.*;
                },
            }
        }
        fn publishGetters(self: *Invocation, rows: anytype) std.mem.Allocator.Error!void {
            const bindings = try self.loader.allocator.alloc(Store.Binding, rows.len);

            for (rows, bindings) |row, *item| {
                item.* = .{ .name = row.name, .path = row.path, .type_id = @fromBackingInt(row.type_id) };
            }

            self.getters = bindings;
        }

        fn closeSetter(self: *Invocation) void {
            if (self.setter_input) |*parsed| parsed.deinit();

            self.setter_input = null;
        }
    };

    fn runStep(allocator: std.mem.Allocator, comptime tag: []const u8, value: @FieldType(FlowRun, tag)) Loader.Error!entry.ValueOutput {
        return entry.executeCanonical(allocator, @unionInit(FlowRun, tag, value)) catch |err| return loadError(err);
    }
    fn failIssue(loader: *Loader, issue: anytype) Loader.Error {
        return loader.fail(Flow.borrow(rx.ast.Location, issue.location).*, issue.code, issue.message);
    }
    fn failLibrary(state: *const Invocation, issue: anytype) Loader.Error {
        return state.loader.fail(state.attributes.module.?.value_location, issue.code, issue.message);
    }
    fn prepareCall(loader: *Loader, scratch: std.mem.Allocator, layout: *const FlowLayout, node: []const u8, previous: @FieldType(Opt.ptr(entry.ValueOutput, "PendingCall"), "previous")) Loader.Error!bool {
        const raw_node = Flow.borrow(rx.ast.Node, node).*;

        if (std.mem.eql(u8, raw_node.name, "Dispatch")) {
            return prepareDispatch(loader, scratch, raw_node);
        }

        if (std.mem.eql(u8, raw_node.name, "Emit")) {
            return prepareEmit(loader, scratch, raw_node);
        }

        if (std.mem.eql(u8, raw_node.name, "Provider")) {
            return prepareProvider(loader, scratch, raw_node);
        }

        var state: Invocation = .{ .loader = loader };

        state.initViews();
        defer state.closeSetter();

        const opened = (try runStep(scratch, "OpenCall", .{ .source = .{ .node = node, .layout = layout.* }, .edges = state.edges })).Opened;

        state.node = Flow.borrow(rx.ast.Node, opened.source.node).*;
        state.loop_condition = if (opened.source.predicate) |b| Declarations.attribute(b) else null;

        state.attributes = .{
            .argument = if (opened.source.argument) |b| Declarations.attribute(b) else null,
            .function = if (opened.source.target) |b| Declarations.attribute(b) else null,
            .module = if (opened.source.module) |b| Declarations.attribute(b) else null,
            .setter = if (opened.source.setter) |b| Declarations.attribute(b) else null,
        };

        if (state.attributes.argument) |attribute| {
            const parsed = try loader.inputs.parse(attribute.*, loader.owner);

            if (parsed.diagnostic()) |issue| return loader.fail(rx.attributeLocation(attribute.*, issue.span.start) orelse attribute.value_location, @tagName(issue.code), issue.message);

            state.parsed = parsed;
        }

        if (state.attributes.setter) |attribute| {
            state.setter_input = try @import("../expression.zig").Attribute.parseBorrowed(loader.backing, attribute.*, loader.owner);

            if (state.setter_input.?.diagnostic()) |issue| return loader.fail(rx.attributeLocation(attribute.*, issue.span.start) orelse attribute.value_location, @tagName(issue.code), issue.message);
        }

        const edge = &loader.references.edges[@intCast(opened.edge.?)];

        state.admission = .{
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
            .ambient_store = loader.project.context.stores.len != 0,
        };

        if (edge.target == .compiled) {
            state.compiled_resolution.instance = edge.target.compiled.instance;
            state.compiled_resolution.requested = edge.target.compiled.artifact;
        }

        var arg_expr: StoreExpression, var setter_expr: StoreExpression = .{ undefined, undefined };
        const locations = zx.columns.pointer(@FieldType(CheckCall, "edge_locations"), @as(*const @TypeOf(state.edge_locations), &state.edge_locations));

        const checked = (try runStep(scratch, "CheckCall", .{
            .source = opened.source,
            .layout = layout.*,
            .edge_locations = locations,
            .edge = opened.edge,
            .argument = if (state.parsed) |parsed| Invocation.readStoreExpression(&arg_expr, parsed) else null,
            .setter = if (state.setter_input) |*parsed| Invocation.readStoreExpression(&setter_expr, parsed) else null,
            .store_scope = state.store_scope,
            .admission = state.admission,
            .signatures = state.signature_view,
            .resolution = state.compiled_resolution,
        })).Checked;

        if (checked.getters) |getters| try state.publishGetters(getters);

        if (checked.setter) |selected| {
            if (selected.binding) |binding| {
                state.setter = .{ .name = binding.name, .path = binding.path, .type_id = @fromBackingInt(binding.type_id) };
                state.admission.setter = true;
            } else {
                const attribute = state.attributes.setter.?;

                return loader.fail(rx.attributeLocation(attribute.*, @intCast(selected.offset)) orelse attribute.value_location, "capability", selected.message.?);
            }
        }

        state.closeSetter();

        if (checked.library_issue) |issue| return failLibrary(&state, issue);
        if (checked.flow_issue) |issue| return failIssue(loader, issue);

        const publication = if (checked.compiled_row) |row| compiled: {
            state.compiled.binding = loader.libraries.bound.get(@intCast(row)) orelse (loader.libraries.link(&loader.project, @intCast(row)) catch |err| switch (@as(anyerror, err)) {
                error.OutOfMemory => return error.OutOfMemory,
                else => return failLibrary(&state, .{ .code = "module", .message = "compiled library cannot be linked to the shared type table" }),
            });

            state.compiled_names = memory.borrowTextColumn("name", loader.project.compiled_libraries[@intCast(row)].exports);
            state.compiled_members = state.compiled.binding.exports.borrow(CompiledMembers, &state.compiled_names, loader.references.edges[@intCast(opened.edge.?)].target.compiled.name);

            const selected = (try runStep(scratch, "SelectCompiled", state.compiled_members)).SelectedCompiled;

            if (selected.library_issue) |issue| return failLibrary(&state, issue);

            selectLibraryMember(&state, row, selected.member_row.?);
            state.syncCompiledView();

            const verified = (try runStep(scratch, "VerifyCompiled", .{
                .edge = opened.edge,
                .route = checked.route,
                .admission = state.admission,
                .signatures = state.signature_view,
                .compiled = state.compiled_view,
                .source = opened.source,
                .layout = layout.*,
                .edge_locations = locations,
            })).Verified;

            if (verified.library_issue) |issue| return failLibrary(&state, issue);
            if (verified.verification) |check| try validateLibraryWords(&state, check.verified_prefix, check.index, check.word, check.first);
            if (verified.flow_issue) |issue| return failIssue(loader, issue);

            break :compiled verified.publication.?;
        } else checked.publication.?;

        const port_type = try publishCall(&state, publication.edge.?, publication.route, publication.callee, publication.module, publication.signature, publication.member, publication.ports);

        if (opened.source.argument == null and port_type != @backingInt(void_type)) if (previous) |prev| {
            var prev_attr: ?[]const u8 = null;
            var prev_type: ?u32 = null;

            if (prev.call) |row| {
                const prior = loader.calls.get(row);

                if (prior.dispatch == null or (prior.dispatch.?.provider_context == null and prior.dispatch.?.provider_capability == null and prior.dispatch.?.provider_state_root == null and prior.dispatch.?.emit_event == null)) {
                    prev_attr = std.mem.asBytes(prior.name_source);
                    prev_type = if (prior.callee == .signature) @backingInt(prior.callee.signature.output_type) else null;
                }
            }

            const prev_out = try runStep(scratch, "PreviousCall", .{ .previous = prev, .layout = layout.*, .previous_attribute = prev_attr, .port_type = prev_type });

            if (prev_out.PreviousName) |name| try installPrevious(loader, loader.calls.len - 1, try loader.allocator.dupe(u8, name));
        };

        return publication.local;
    }

    fn hasTx(node: rx.ast.Node) bool {
        if (std.mem.eql(u8, node.name, "Transaction")) return true;
        for (node.children) |c| if (hasTx(c)) return true;

        return false;
    }
    fn rewriteTx(a: std.mem.Allocator, nodes: []const rx.ast.Node) std.mem.Allocator.Error![]const rx.ast.Node {
        var out: std.ArrayList(rx.ast.Node) = .empty;

        for (nodes) |n| {
            if (!std.mem.eql(u8, n.name, "Transaction")) {
                try out.append(a, .{ .name = n.name, .location = n.location, .attributes = n.attributes, .children = try rewriteTx(a, n.children), .text = n.text });

                continue;
            }

            for ([2][]const u8{ "begin", "commit" }, 0..) |tag, pass| {
                const attrs = try a.dupe(rx.ast.Attribute, &.{.{ .name = "__tx", .value = tag, .kind = .string, .location = n.location, .value_location = n.location }});

                try out.append(a, .{ .name = "Dispatch", .location = n.location, .attributes = attrs });
                if (pass == 0) for (n.children) |c| try out.append(a, .{ .name = c.name, .location = c.location, .attributes = c.attributes, .children = try rewriteTx(a, c.children), .text = c.text });
            }
        }

        return out.items;
    }
    fn prepareDispatch(loader: *Loader, scratch: std.mem.Allocator, raw_node: rx.ast.Node) Loader.Error!bool {
        if (rx.findAttribute(raw_node, "__tx")) |tx_attr| {
            const index = loader.calls.len;
            const name_attr = try loader.allocator.create(rx.ast.Attribute);
            name_attr.* = .{ .name = "fn", .value = try std.fmt.allocPrint(loader.allocator, "__dispatch_{d}", .{index}), .kind = .string, .location = tx_attr.location, .value_location = tx_attr.value_location };

            const id: []const u8, const st: zx.ir.TypeId = if (loader.stores.paths.len > 0) .{ loader.stores.paths[0], @fromBackingInt(loader.stores.types[0]) } else blk: {
                for (loader.definitions) |*def| if (def.slices.len > 0) break :blk .{ def.slices[0].identity, def.slices[0].state_type };

                break :blk .{ "", @fromBackingInt(@intCast(0)) };
            };

            try loader.calls.append(loader.allocator, .{ .node = raw_node, .input = null, .name_source = name_attr, .target_kind = .Dispatch, .target = index, .callee = .{ .signature = .{ .input_type = frontend.types.scalarId(.void), .output_type = frontend.types.scalarId(.void) } }, .dispatch = .{ .slice_identity = id, .slice_type = st, .tx_op = if (std.mem.eql(u8, tx_attr.value, "begin")) .begin else .commit } });

            return false;
        }

        const action_attr = rx.findAttribute(raw_node, "action") orelse return loader.fail(raw_node.location, "missing_attribute", "Dispatch requires an action attribute");
        const payload_attr = rx.findAttribute(raw_node, "payload");
        const dot = std.mem.lastIndexOfScalar(u8, action_attr.value, '.') orelse return loader.fail(action_attr.value_location, "contract", "Dispatch action must use '<alias>.<reducer>' or '<alias>.<slice>.<reducer>'");
        const prefix = action_attr.value[0..dot];
        const reducer_name = action_attr.value[dot + 1 ..];

        if (prefix.len == 0 or reducer_name.len == 0) {
            return loader.fail(action_attr.value_location, "contract", "Dispatch action must use '<alias>.<reducer>' or '<alias>.<slice>.<reducer>'");
        }

        const binding_name = try std.fmt.allocPrint(loader.allocator, "$state.{s}", .{prefix});
        var matched_slot: ?usize = null;

        for (loader.stores.names, 0..) |name, idx| {
            if (std.mem.eql(u8, name, binding_name)) {
                matched_slot = idx;

                break;
            }
        }

        const slot = matched_slot orelse return loader.fail(action_attr.value_location, "capability", "Dispatch action target is not declared by <State> in this module");
        const identity = loader.stores.paths[slot];
        const state_type: zx.ir.TypeId = @fromBackingInt(loader.stores.types[slot]);
        const AppState = @import("../app_state.zig");
        var found_reducer: ?*const AppState.SliceReducer = null;

        outer: for (loader.definitions) |*def| {
            for (def.slices) |*slice| {
                if (!std.mem.eql(u8, slice.identity, identity)) continue;

                for (slice.reducers) |*red| {
                    if (!red.is_extra and std.mem.eql(u8, red.name, reducer_name)) {
                        found_reducer = red;

                        break :outer;
                    }
                }
            }
        }

        const reducer = found_reducer orelse return loader.fail(action_attr.value_location, "name", "unknown state reducer action");

        if (reducer.payload_type != null and payload_attr == null) {
            return loader.fail(raw_node.location, "missing_attribute", "Dispatch action requires a payload attribute");
        }

        if (reducer.payload_type == null and payload_attr != null) {
            return loader.fail(payload_attr.?.value_location, "contract", "Dispatch action does not accept a payload");
        }

        const synth_attr: ?*rx.ast.Attribute = if (payload_attr) |attr| try quoteAttrValue(loader, scratch, attr) else null;
        const index = loader.calls.len;
        const name_attr = try loader.allocator.create(rx.ast.Attribute);

        name_attr.* = .{
            .name = "fn",
            .value = try std.fmt.allocPrint(loader.allocator, "__dispatch_{d}", .{index}),
            .kind = .string,
            .location = action_attr.location,
            .value_location = action_attr.value_location,
        };

        try loader.calls.append(loader.allocator, .{
            .node = raw_node,
            .setter = .{ .name = binding_name, .path = identity, .type_id = state_type },
            .getters = &.{},
            .input = synth_attr,
            .name_source = name_attr,
            .target_kind = .Dispatch,
            .target = index,
            .callee = .{ .signature = .{ .input_type = reducer.payload_type orelse frontend.types.scalarId(.void), .output_type = frontend.types.scalarId(.void) } },
            .dispatch = .{ .reducer = reducer, .slice_identity = identity, .slice_type = state_type },
        });

        if (synth_attr) |attr| {
            const parsed = try loader.inputs.parse(attr.*, loader.owner);

            if (parsed.diagnostic()) |issue| {
                return loader.fail(attr.value_location, @tagName(issue.code), issue.message);
            }

            try loader.recordArgument(index, parsed);
        }

        return false;
    }
    fn quoteAttrValue(loader: *Loader, scratch: std.mem.Allocator, attr: *const rx.ast.Attribute) std.mem.Allocator.Error!*rx.ast.Attribute {
        const expr_text = if (attr.kind == .string) sblk: {
            var out: std.ArrayList(u8) = .empty;

            defer out.deinit(scratch);

            try out.appendSlice(scratch, "\"");

            for (attr.value) |ch| switch (ch) {
                '\\' => try out.appendSlice(scratch, "\\\\"),
                '"' => try out.appendSlice(scratch, "\\\""),
                '\n' => try out.appendSlice(scratch, "\\n"),
                '\r' => try out.appendSlice(scratch, "\\r"),
                '\t' => try out.appendSlice(scratch, "\\t"),
                else => try out.append(scratch, ch),
            };

            try out.appendSlice(scratch, "\"");

            break :sblk try loader.allocator.dupe(u8, out.items);
        } else try loader.allocator.dupe(u8, attr.value);

        const built = try loader.allocator.create(rx.ast.Attribute);

        built.* = .{
            .name = "in",
            .value = expr_text,
            .kind = .expression,
            .location = attr.value_location,
            .value_location = attr.value_location,
        };

        return built;
    }

    fn extractStoreGetters(loader: *Loader, scratch: std.mem.Allocator, attr: *const rx.ast.Attribute, parsed: anytype) Loader.Error![]const Store.Binding {
        if (attr.kind != .expression or loader.stores.names.len == 0 or std.mem.indexOfScalar(u8, attr.value, '$') == null) {
            return &.{};
        }

        var names_buf: [2][]const u8 = undefined;
        var types_buf: [2]u32 = undefined;

        const query_names, const query_types = if (loader.stores.names.len == 1) blk: {
            names_buf = .{ loader.stores.names[0], "__zx_unused_getter" };
            types_buf = .{ loader.stores.types[0], loader.stores.types[0] };

            break :blk .{ names_buf[0..], types_buf[0..] };
        } else .{ loader.stores.names, loader.stores.types };

        const typed_types = try scratch.alloc(zx.ir.TypeId, query_types.len);

        for (query_types, typed_types) |raw_tp, *dst| dst.* = @fromBackingInt(raw_tp);

        const selected = try @import("../expression.zig").Scope.select(scratch, parsed, .{ .names = query_names, .types = typed_types }, &.{});
        var list: std.ArrayList(Store.Binding) = .empty;

        for (selected.bindings.names) |s_name| for (loader.stores.names, loader.stores.paths, loader.stores.types) |nm, pth, tp| if (std.mem.eql(u8, nm, s_name)) {
            try list.append(loader.allocator, .{ .name = nm, .path = pth, .type_id = @fromBackingInt(tp) });

            break;
        };

        return list.items;
    }
    fn prepareEmit(loader: *Loader, scratch: std.mem.Allocator, raw_node: rx.ast.Node) Loader.Error!bool {
        const event_attr = rx.findAttribute(raw_node, "event") orelse return loader.fail(raw_node.location, "missing_attribute", "Emit requires an event attribute");
        const value_attr = rx.findAttribute(raw_node, "value") orelse return loader.fail(raw_node.location, "missing_attribute", "Emit requires a value attribute");

        if (event_attr.value.len == 0) {
            return loader.fail(event_attr.value_location, "contract", "Emit event name cannot be empty");
        }

        const void_scalar = frontend.types.scalarId(.void);
        const void_id = @backingInt(void_scalar);
        var payload_type: ?zx.ir.TypeId = null;

        for (loader.definitions) |*def| {
            for (def.listeners) |*lst| {
                const matches = (lst.target_kind == .event_name and std.mem.eql(u8, lst.target_root, event_attr.value));

                if (!matches) continue;

                const pt = lst.payload_type orelse continue;

                if (@backingInt(pt) == void_id) continue;

                if (payload_type) |prev_pt| {
                    if (@backingInt(prev_pt) != @backingInt(pt)) {
                        return loader.fail(event_attr.value_location, "contract", "conflicting payload types on listeners for event");
                    }
                } else {
                    payload_type = pt;
                }
            }
        }

        const synth_attr = try quoteAttrValue(loader, scratch, value_attr);
        const parsed = try loader.inputs.parse(synth_attr.*, loader.owner);

        if (parsed.diagnostic()) |issue| {
            return loader.fail(value_attr.value_location, @tagName(issue.code), issue.message);
        }

        const index = loader.calls.len;
        const name_attr = try loader.allocator.create(rx.ast.Attribute);

        name_attr.* = .{
            .name = "fn",
            .value = try std.fmt.allocPrint(loader.allocator, "__emit_{d}", .{index}),
            .kind = .string,
            .location = event_attr.location,
            .value_location = event_attr.value_location,
        };

        const owned_event = try loader.allocator.dupe(u8, event_attr.value);

        if (payload_type) |pt| {
            const getters = try extractStoreGetters(loader, scratch, value_attr, parsed);

            try loader.calls.append(loader.allocator, .{
                .node = raw_node,
                .getters = getters,
                .input = synth_attr,
                .name_source = name_attr,
                .target_kind = .Dispatch,
                .target = index,
                .callee = .{ .signature = .{ .input_type = pt, .output_type = void_scalar } },
                .dispatch = .{ .emit_event = owned_event },
            });

            try loader.recordArgument(index, parsed);
        } else {
            try loader.calls.append(loader.allocator, .{
                .node = raw_node,
                .getters = &.{},
                .input = null,
                .name_source = name_attr,
                .target_kind = .Dispatch,
                .target = index,
                .callee = .{ .signature = .{ .input_type = void_scalar, .output_type = void_scalar } },
                .dispatch = .{ .emit_event = owned_event },
            });
        }

        return false;
    }
    fn appendProviderCall(
        loader: *Loader,
        raw_node: rx.ast.Node,
        name_loc: rx.ast.Location,
        getters: []const Store.Binding,
        input: ?*const rx.ast.Attribute,
        in_type: zx.ir.TypeId,
        out_type: zx.ir.TypeId,
        dispatch: DispatchTarget,
    ) Loader.Error!usize {
        const index = loader.calls.len;
        const name_attr = try loader.allocator.create(rx.ast.Attribute);

        name_attr.* = .{
            .name = "fn",
            .value = try std.fmt.allocPrint(loader.allocator, "__provider_{d}", .{index}),
            .kind = .string,
            .location = name_loc,
            .value_location = name_loc,
        };

        try loader.calls.append(loader.allocator, .{
            .node = raw_node,
            .getters = getters,
            .input = input,
            .name_source = name_attr,
            .target_kind = .Dispatch,
            .target = index,
            .callee = .{ .signature = .{ .input_type = in_type, .output_type = out_type } },
            .dispatch = dispatch,
        });

        return index;
    }
    fn collectProviderScope(
        loader: *const Loader,
        a: std.mem.Allocator,
        comptime DefInfo: type,
        comptime DeclInfo: type,
        comptime ItemInfo: type,
        comptime kind: enum { contexts, roots },
    ) std.mem.Allocator.Error!struct { defs: []DefInfo, items: []ItemInfo, decls: []DeclInfo } {
        const defs = try a.alloc(DefInfo, loader.definitions.len);
        var items: std.ArrayList(ItemInfo) = .empty;
        var decls: std.ArrayList(DeclInfo) = .empty;

        for (loader.definitions, defs, 0..) |def, *dst, def_idx| {
            dst.* = .{ .name = def.name, .source_path = def.source_path, .non_empty = def.contexts.len != 0 or def.slices.len != 0 or def.roots.len != 0 or def.refs.len != 0 };

            switch (kind) {
                .contexts => for (def.contexts) |ctx| try items.append(a, .{ .def_idx = def_idx, .identity = ctx.identity, .export_name = ctx.export_name, .is_default = ctx.is_default, .value_type = @backingInt(ctx.value_type) }),
                .roots => for (def.roots) |rt| try items.append(a, .{ .def_idx = def_idx, .identity = rt.identity, .export_name = rt.export_name, .is_default = rt.is_default }),
            }
        }

        if (loader.module_node) |mod_node| {
            for (mod_node.children) |child| {
                if (!std.mem.eql(u8, child.name, "State")) continue;

                const from_attr = rx.findAttribute(child, "from") orelse continue;

                try decls.append(a, .{ .from = from_attr.value, .as_name = if (rx.findAttribute(child, "as")) |attr| attr.value else "" });
            }
        }

        return .{ .defs = defs, .items = items.items, .decls = decls.items };
    }
    fn prepareProvider(loader: *Loader, scratch: std.mem.Allocator, raw_node: rx.ast.Node) Loader.Error!bool {
        const ctx_attr, const val_attr = .{ rx.findAttribute(raw_node, "context"), rx.findAttribute(raw_node, "value") };
        const cap_attr, const with_attr, const state_attr = .{ rx.findAttribute(raw_node, "capability"), rx.findAttribute(raw_node, "with"), rx.findAttribute(raw_node, "state") };
        const mode_count: u8 = @as(u8, @intFromBool(ctx_attr != null or val_attr != null)) + @intFromBool(cap_attr != null or with_attr != null) + @intFromBool(state_attr != null);

        if (mode_count > 1) {
            return loader.fail(raw_node.location, "contract", if (state_attr != null) "Provider cannot mix context/value, capability/with, and state attributes" else "Provider cannot mix context/value and capability/with attributes");
        }

        if (state_attr) |st_attr| return prepareStateProvider(loader, scratch, raw_node, st_attr);
        if (cap_attr != null or with_attr != null) return prepareCapabilityProvider(loader, raw_node, cap_attr, with_attr);

        const ctx_ref = ctx_attr orelse return loader.fail(raw_node.location, "missing_attribute", "Provider requires a context or capability attribute");
        const val_ref = val_attr orelse return loader.fail(raw_node.location, "missing_attribute", "Provider requires a value attribute");
        const rule = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxResolveProvider", "rx_resolve_provider");
        var arena = std.heap.ArenaAllocator.init(scratch);

        defer arena.deinit();

        const scope = try collectProviderScope(loader, arena.allocator(), std.meta.Elem(@FieldType(rule.ValueInput, "defs")), std.meta.Elem(@FieldType(rule.ValueInput, "state_decls")), std.meta.Elem(@FieldType(rule.ValueInput, "contexts")), .contexts);

        const res = rule.executeCanonical(arena.allocator(), .{
            .owner = loader.owner,
            .context_ref = ctx_ref.value,
            .defs = scope.defs,
            .contexts = scope.items,
            .state_decls = scope.decls,
        }) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory => return error.OutOfMemory,
            error.IntegerOverflow, error.Overflow, error.TableFull => return error.InternalOverflow,
            else => unreachable,
        };

        if (!res.ok) return loader.fail(ctx_ref.value_location, try loader.allocator.dupe(u8, res.error_code), try loader.allocator.dupe(u8, res.error_message));

        const ctx_value_type: zx.ir.TypeId = @fromBackingInt(res.value_type);
        const synth_attr = try loader.allocator.create(rx.ast.Attribute);
        synth_attr.* = val_ref.*;
        synth_attr.name = "in";
        const parsed = try loader.inputs.parse(synth_attr.*, loader.owner);

        if (parsed.diagnostic()) |issue| return loader.fail(val_ref.value_location, @tagName(issue.code), issue.message);

        const getters = try extractStoreGetters(loader, scratch, val_ref, parsed);
        const index = try appendProviderCall(loader, raw_node, ctx_ref.value_location, getters, synth_attr, ctx_value_type, ctx_value_type, .{ .provider_context = try loader.allocator.dupe(u8, res.identity), .provider_type = ctx_value_type });

        try loader.recordArgument(index, parsed);

        return false;
    }
    fn prepareCapabilityProvider(loader: *Loader, raw_node: rx.ast.Node, cap_attr: ?*const rx.ast.Attribute, with_attr: ?*const rx.ast.Attribute) Loader.Error!bool {
        const cap = cap_attr orelse return loader.fail(raw_node.location, "missing_attribute", "Provider requires a capability attribute");
        const with_ref = with_attr orelse return loader.fail(raw_node.location, "missing_attribute", "Provider requires a with attribute");

        const matched_edge = for (loader.references.edges) |edge| {
            if (edge.reference != .dependency) continue;

            const off = edge.location.offset;

            if (off == with_ref.location.offset or off == with_ref.value_location.offset or off == raw_node.location.offset) break edge;
        } else return loader.fail(with_ref.value_location, "capability", "Provider 'with' module reference was not resolved");

        if (matched_edge.target != .source or matched_edge.target.source >= loader.signatures.graph.sources.zx_count) return loader.fail(with_ref.value_location, "capability", "Provider 'with' must resolve to a ZX module");

        const void_id = frontend.types.scalarId(.void);

        _ = try appendProviderCall(loader, raw_node, cap.value_location, &.{}, null, void_id, void_id, .{ .provider_capability = try loader.allocator.dupe(u8, cap.value), .provider_with_source = matched_edge.target.source, .provider_type = void_id });

        return false;
    }
    fn prepareStateProvider(loader: *Loader, scratch: std.mem.Allocator, raw_node: rx.ast.Node, state_attr: *const rx.ast.Attribute) Loader.Error!bool {
        const rule = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxResolveStateProvider", "rx_resolve_state_provider");
        var arena = std.heap.ArenaAllocator.init(scratch);

        defer arena.deinit();

        const scope = try collectProviderScope(loader, arena.allocator(), std.meta.Elem(@FieldType(rule.ValueInput, "defs")), std.meta.Elem(@FieldType(rule.ValueInput, "state_decls")), std.meta.Elem(@FieldType(rule.ValueInput, "roots")), .roots);

        const res = rule.executeCanonical(arena.allocator(), .{ .owner = loader.owner, .state_ref = state_attr.value, .defs = scope.defs, .roots = scope.items, .state_decls = scope.decls }) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory => return error.OutOfMemory,
            error.IntegerOverflow, error.Overflow, error.TableFull => return error.InternalOverflow,
            else => unreachable,
        };

        if (!res.ok) return loader.fail(state_attr.value_location, try loader.allocator.dupe(u8, res.error_code), try loader.allocator.dupe(u8, res.error_message));

        const void_id = frontend.types.scalarId(.void);
        _ = try appendProviderCall(loader, raw_node, state_attr.value_location, &.{}, null, void_id, void_id, .{ .provider_state_root = try loader.allocator.dupe(u8, res.identity), .provider_type = void_id });

        return false;
    }
    pub fn bind(loader: *Loader, source: rx.ast.Node) Error!usize {
        const index = loader.calls.len;
        var scratch = std.heap.ArenaAllocator.init(loader.backing);

        defer scratch.deinit();

        const layout = comptime rx.astLayout(FlowLayout);
        loader.local_calls = try prepareCall(loader, scratch.allocator(), &layout, std.mem.asBytes(&source), null);

        return index;
    }
    fn selectLibraryMember(state: *Invocation, index: u64, row: u64) void {
        const exported = &state.loader.project.compiled_libraries[@intCast(index)].exports[@intCast(row)];
        state.compiled.export_row = exported;
        const binding = state.compiled.binding;

        const member = if (exported.function) |id| selected: {
            state.compiled_member = Libraries.bindMember(CompiledMember, id, &binding.functions);

            break :selected state.compiled_member;
        } else null;

        state.compiled_admission = .{ .member = member, .setter = state.setter != null };

        state.compiled_check = .{
            .words = binding.checked,
            .function = if (exported.function) |id| @backingInt(id) else 0,
        };
    }
    fn validateLibraryWords(state: *Invocation, verified_prefix: bool, index: u64, word: u64, first: ?u64) Error!void {
        const loader = state.loader;
        const location = state.attributes.module.?.value_location;

        if (try state.compiled.validate(loader.libraries.scratch.child_allocator, &loader.project.context, location.offset, verified_prefix)) |issue| {
            return loader.fail(location, @tagName(issue.code), issue.message);
        }

        const words = state.compiled.binding.checked;

        words[@intCast(index)] = word;

        if (first) |value| words[0] = value;
    }
    fn publishCall(state: *Invocation, row: u64, route: Route, kind: CalleeRoute, module_row: ?u64, signature: ?u64, member: ?u64, ports: @FieldType(Publication, "ports")) Error!?u32 {
        const loader = state.loader;
        const index = loader.calls.len;
        const attributes = state.attributes;
        const selected = loader.references.take(@intCast(row));
        const edge = selected.edge;

        const callee: Callee = switch (route) {
            .Source, .AuthorizedSource, .NamedSource => switch (kind) {
                .Module => .{ .module = @intCast(module_row.?) },
                .Function => .{ .signature = loader.signatures.modules[@intCast(signature.?)].signature.ports },
                .NamedFunction => .{ .signature = loader.signatures.modules[@intCast(signature.?)].signature.members[@intCast(member.?)].ports },
                else => unreachable,
            },
            .Compiled => .{ .signature = .{ .input_type = @fromBackingInt(ports.?.input_type), .output_type = @fromBackingInt(ports.?.output_type) } },
            else => unreachable,
        };

        try loader.calls.append(loader.allocator, .{
            .node = state.node,
            .setter = state.setter,
            .getters = state.getters,
            .input = attributes.argument,
            .loop_condition = state.loop_condition,
            .name_source = attributes.function orelse attributes.module.?,
            .target_kind = switch (route) {
                inline .Source, .NamedSource, .AuthorizedSource => |target_kind| @field(CalleeKind, @tagName(target_kind)),
                .Compiled => .Compiled,
                else => unreachable,
            },
            .target = if (edge.target == .source) edge.target.source else selected.row,
            .callee = callee,
        });

        if (state.parsed) |parsed| try loader.recordArgument(index, parsed);

        return if (callee == .signature) @backingInt(callee.signature.input_type) else null;
    }
    fn installPrevious(loader: *Loader, index: usize, value: []const u8) rx.HostError!void {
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
    };
    fn prepareBody(loader: *Loader, source: *const rx.ModuleSource) Loader.Error!Flow.Plan {
        const rewritten = hasTx(source.node);
        const root_node = if (rewritten) (try rewriteTx(loader.allocator, &.{source.node}))[0] else source.node;

        if (root_node.children.len == 0) return .{};

        const layout = comptime rx.astLayout(FlowLayout);
        var start: Start = .{ .indexed = null, .source = .{ .root = std.mem.asBytes(&root_node), .layout = layout } };

        if (if (rewritten) null else source.indexedFlow()) |flow_layout| {
            var capacity: Capacity = undefined;

            inline for (@typeInfo(Capacity).@"struct".field_names) |name| {
                @field(capacity, name) = @field(flow_layout.capacity, name);
            }

            start.indexed = .{
                .body = .{
                    .index = .{
                        .facts = @ptrCast(flow_layout.facts),
                        .events = @ptrCast(flow_layout.events),
                        .unit_firsts = flow_layout.unit_firsts,
                        .unit_counts = flow_layout.unit_counts,
                        .step_rows = flow_layout.step_rows,
                        .parallel_tasks = flow_layout.parallel_tasks,
                    },
                    .tree = .{ .nodes = std.mem.sliceAsBytes(flow_layout.base[0..flow_layout.facts.len]), .borrowed = null, .layout = layout },
                },
                .capacity = capacity,
            };
        }

        var scratch = std.heap.ArenaAllocator.init(loader.backing);

        defer scratch.deinit();

        const alloc = scratch.allocator();
        const opened = (try runStep(alloc, "Start", start)).Started;

        try loader.calls.setCapacity(
            loader.allocator,
            std.math.cast(u32, opened.capacity_calls) orelse return error.OutOfMemory,
        );

        var out = try runStep(alloc, "Step", opened.cursor);

        while (true) {
            switch (out) {
                .Issue => |issue| return failIssue(loader, issue),
                .Plan => |plan| {
                    loader.local_calls = plan.local;

                    return Flow.retain(loader.allocator, plan);
                },
                .PendingCall => |pending| {
                    const local = try prepareCall(loader, alloc, &layout, pending.node, pending.previous);

                    out = try runStep(alloc, "ResumeCall", .{
                        .cursor = pending.cursor,
                        .payload = pending.payload,
                        .event = pending.event,
                        .local = local,
                    });
                },
                else => unreachable,
            }
        }
    }
};

pub const Declarations = struct {
    const entry = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxVisitDeclarations", "rx_visit_declarations");
    const Input = entry.ValueInput;
    pub const Kind = @FieldType(Input, "kind");
    pub const Error = rx.HostError || error{InvalidFlow};

    fn collect(source: rx.ast.Node, comptime kind: Kind, work: anytype) Error!(if (kind == .Store) Store.ReferenceScope else TypeImports.Imports) {
        if (source.children.len == 0) return if (kind == .Store) .{ .names = &.{}, .paths = &.{}, .types = &.{} } else .{};

        const Tree = zx.facade.DerefOne(@FieldType(Input, "tree"));
        const Layout = zx.facade.DerefOne(@FieldType(Tree, "layout"));
        const References = zx.facade.DerefOptional(@FieldType(Input, "references"));
        const Targets = zx.facade.DerefOne(@FieldType(Input, "targets"));
        const Exports = zx.facade.DerefOptional(@FieldType(Input, "exports"));
        const TargetKind = std.meta.Elem(@FieldType(Targets, "kinds"));
        const edges = work.references.edges;
        const StoreColumns = zx.facade.DerefOptional(@FieldType(Input, "stores"));
        const SigsPayload = zx.facade.DerefOptional(@FieldType(Input, "signatures"));
        const StoreObject = if (kind == .Store) @import("../store.zig").Object else void;
        const store_names = if (kind == .Store) zx.memory.borrowTextColumn("name", work.definitions) else {};
        const store_objects = if (kind == .Store) zx.memory.borrowSliceColumn(&.{"objects"}, work.definitions) else {};
        const store_defaults = if (kind == .Store) zx.memory.borrowReadColumn(bool, "default_slice", work.definitions) else {};
        const import_path = &.{ "signature", "exports" };
        const export_names = if (kind == .TypeImport) zx.memory.borrowListPath([]const u8, import_path, &.{"name"}, work.signatures.modules) else {};
        const export_ids = if (kind == .TypeImport) zx.memory.borrowListPath(zx.ir.TypeId, import_path, &.{"type_id"}, work.signatures.modules) else {};
        const export_columns: Exports = if (kind == .TypeImport) .{ .names = zx.columns.pointer(@FieldType(Exports, "names"), &export_names), .ids = zx.columns.pointer(@FieldType(Exports, "ids"), &export_ids), .kinds = work.kinds } else undefined;
        var buffer: [2048]u8 = undefined;
        var local = std.heap.BufferFirstAllocator.init(&buffer, work.allocator);
        var scratch = std.heap.ArenaAllocator.init(local.allocator());

        defer scratch.deinit();

        const allocator = scratch.allocator();
        const owners = try allocator.alloc(u64, edges.len);
        const kinds = try allocator.alloc(TargetKind, edges.len);

        for (edges, owners, kinds) |edge, *owner, *target_kind| {
            owner.* = if (edge.target == .source) edge.target.source else 0;

            target_kind.* = switch (edge.target) {
                .source => .Source,
                .compiled => .Compiled,
                .native => .Native,
            };
        }

        const store_layout: zx.facade.DerefOne(@FieldType(StoreColumns, "layout")) = if (kind == .Store) .{
            .name = @offsetOf(StoreObject, "name"),
            .identity = @offsetOf(StoreObject, "identity"),
            .type_id = @offsetOf(StoreObject, "initial") + @offsetOf(zx.ir.Program, "output_type"),
        } else undefined;

        const sigs_val: SigsPayload = if (kind == .TypeImport) .{
            .indices = @ptrCast(work.signatures.indices),
            .sources = .{ .zx_count = work.signatures.graph.sources.zx_count, .rx_end = work.signatures.graph.sources.rx_end },
        } else undefined;

        const plan = entry.executeCanonical(work.allocator, .{
            .kind = kind,
            .tree = .{ .nodes = std.mem.sliceAsBytes(source.children), .borrowed = null, .layout = comptime rx.astLayout(Layout) },
            .references = work.references.view(References, if (kind == .Store) .store else .type_import),
            .targets = .{ .owners = owners, .kinds = kinds },
            .stores = if (kind == .Store) .{
                .names = zx.columns.pointer(@FieldType(StoreColumns, "names"), &store_names),
                .first = work.sources.rx_end,
                .objects = zx.columns.pointer(@FieldType(StoreColumns, "objects"), &store_objects),
                .default_slices = zx.columns.pointer(@FieldType(StoreColumns, "default_slices"), &store_defaults),
                .layout = store_layout,
            } else null,
            .exports = if (kind == .TypeImport) export_columns else null,
            .signatures = if (kind == .TypeImport) sigs_val else null,
        }) catch |err| switch (@as(anyerror, err)) {
            error.Overflow, error.IntegerOverflow, error.TableFull => return error.InternalOverflow,
            error.OutOfMemory => return error.OutOfMemory,
            else => unreachable,
        };

        if (plan.failure) |issue| {
            const location = attribute(issue.at).value_location;

            if (comptime kind == .Store) return work.loader.fail(location, "capability", issue.message);

            work.issue.* = .{
                .path = try work.allocator.dupe(u8, work.owner),
                .location = location,
                .code = "module",
                .message = issue.message,
            };

            return error.InvalidFlow;
        }

        if (comptime kind == .Store) return plan.stores.?;

        const result = plan.imports.?;
        const types = std.mem.bytesAsSlice(zx.ir.TypeId, std.mem.sliceAsBytes(result.types));

        return .{
            .types = try zx.columns.bridge([]const zx.ir.Export, work.allocator, result.exports),
            .values = .{ .names = try work.value_allocator.dupe([]const u8, result.names), .types = try work.value_allocator.dupe(zx.ir.TypeId, types) },
        };
    }
    pub inline fn attribute(bytes: []const u8) *const rx.ast.Attribute {
        return Flow.borrow(rx.ast.Attribute, bytes);
    }
};

pub const TypeImports = struct {
    const SignatureIndex = @import("signatures.zig").SignatureIndex;
    const expressions = @import("frontend").expressions;

    pub const Imports = struct {
        types: []const zx.ir.Export = &.{},
        values: expressions.BindingColumns = .{},
    };
    pub fn values(allocator: std.mem.Allocator, types: zx.ir.TypeTable, imports: []const zx.ir.Export) rx.HostError!expressions.BindingColumns {
        if (imports.len == 0) return .{};

        const rows = memory.borrowNamedRows("type_id", imports);

        const result = entry.executeCanonical(allocator, .{
            .rows = zx.columns.pointer(@typeInfo(@FieldType(entry.ValueInput, "rows")).optional.child, &rows),
            .length = rows.count,
            .kinds = types.kinds,
            .group = null,
            .alias = null,
        }) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Overflow => return error.InternalOverflow,
            else => unreachable,
        };

        return .{ .names = result.names, .types = @ptrCast(result.types) };
    }
    pub fn collect(allocator: std.mem.Allocator, value_allocator: std.mem.Allocator, source: rx.ModuleSource, edges: []const Graph.Edge, signatures: SignatureIndex, kinds: []const u8, issue: *?target.Diagnostic) Declarations.Error!Imports {
        return Declarations.collect(source.node, .TypeImport, .{
            .allocator = allocator,
            .value_allocator = value_allocator,
            .owner = source.path,
            .references = Graph.References{ .edges = edges },
            .signatures = signatures,
            .kinds = kinds,
            .issue = issue,
        });
    }

    const memory = zx.memory;
    const entry = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxPublishTypeImports", "rx_publish_type_imports");
};
