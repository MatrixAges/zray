const std = @import("std");
const frontend = @import("frontend");
const rx = @import("rx");
const target = @import("../call/target.zig");
const Libraries = @import("../call/library_bindings.zig");
const Inputs = CallInputs;
const Store = @import("../store.zig");
const StoreReferences = @import("../store/references.zig");
const Flow = @import("flow.zig");
const zx = @import("zx");
const Graph = @import("source_graph/model.zig");
const Signatures = @import("signatures.zig").SignatureIndex;
pub const Callee = union(enum) { module: usize, signature: frontend.project.signature_project.Ports };
const CalleeInput = std.meta.Child(zx.facade.Operation(@import("generated_execution_rx_facade"), "RxMixedCallees", "rx_mixed_callees").Input);
const CalleeTargets = std.meta.Child(@FieldType(CalleeInput, "calls"));
pub const CalleeKind = std.meta.Child(@FieldType(CalleeTargets, "kinds"));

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
};

pub const Calls = std.MultiArrayList(Call);

pub fn loadError(err: anyerror) Loader.Error {
    return switch (err) {
        error.OutOfMemory, error.Overflow, error.IntegerOverflow, error.WriteFailed => error.OutOfMemory,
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
};

pub const Loaded = struct { modules: []Module, local_calls: []const bool, project: frontend.project.Options };
pub const Value = union(enum) { loaded: Loaded, diagnostic: target.Diagnostic };

pub fn loadSignatures(allocator: std.mem.Allocator, backing: std.mem.Allocator, modules: []const rx.ModuleSource, registered: []const []const Graph.Edge, initial_project: frontend.project.Options, definitions: []const Store.Definition, signatures: Signatures, inputs: *Inputs) std.mem.Allocator.Error!Value {
    const plans = try allocator.alloc(Module, modules.len);
    const local_calls = try allocator.alloc(bool, modules.len);

    var loader = Loader{
        .allocator = allocator,
        .backing = backing,
        .project = initial_project,
        .signatures = signatures,
        .inputs = inputs,
        .libraries = .{ .allocator = allocator, .scratch = std.heap.ArenaAllocator.init(backing) },
    };

    defer loader.libraries.scratch.deinit();

    var store_memory = std.heap.ArenaAllocator.init(backing);

    defer store_memory.deinit();

    var state: ModulePreparation = .{
        .loader = &loader,
        .store_memory = &store_memory,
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
    signatures: Signatures,
    libraries: Libraries,
    inputs: *Inputs,
    arguments: std.ArrayList(?*const frontend.ExpressionInput.Result) = .empty,
    references: Graph.References = .{},
    owner: []const u8 = "",
    stores: StoreReferences.Scope = .{},
    calls: Calls = .empty,
    local_calls: bool = true,
    plan: Flow.Builder = .{},
    deferred_shortcut: bool = false,
    issue: ?target.Diagnostic = null,
    pub const Error = std.mem.Allocator.Error || error{InvalidFlow};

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

        if (target.optionalAttribute(node, "fn") != null) return self.shortcut(node);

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

/// Single-pass per-module cache of parsed RX `{...}` attributes shared across prepare, inference, and lowering.
pub const ParsedRxAttrs = struct {
    const Parsed = frontend.ExpressionInput.Result;

    const Key = struct {
        offset: usize,
        kind: @FieldType(rx.ast.Attribute, "kind"),
        value: []const u8,
        const Context = struct {
            pub fn hash(_: Context, k: Key) u64 {
                var h = std.hash.Wyhash.init(@as(u64, k.offset) ^ (@as(u64, @intFromEnum(k.kind)) << 63));

                h.update(k.value);

                return h.final();
            }
            pub fn eql(_: Context, a: Key, b: Key) bool {
                return a.offset == b.offset and a.kind == b.kind and std.mem.eql(u8, a.value, b.value);
            }
        };
    };
    arena: *std.heap.ArenaAllocator,
    entries: std.HashMapUnmanaged(Key, *const Parsed, Key.Context, 80) = .empty,
    pub fn get(self: *const ParsedRxAttrs, attribute: rx.ast.Attribute) ?*const Parsed {
        return self.entries.get(.{ .offset = attribute.value_location.offset, .kind = attribute.kind, .value = attribute.value });
    }
    pub fn getOrParse(self: *ParsedRxAttrs, attribute: rx.ast.Attribute, owner: []const u8) std.mem.Allocator.Error!*const Parsed {
        const key: Key = .{ .offset = attribute.value_location.offset, .kind = attribute.kind, .value = attribute.value };

        if (self.entries.get(key)) |cached| return cached;

        const alloc = self.arena.allocator();
        const result = try alloc.create(Parsed);
        result.* = try @import("../expression.zig").Attribute.parseBorrowed(alloc, attribute, owner);

        try self.entries.put(alloc, key, result);

        return result;
    }
};

/// Prepared Call arguments and cached RX attributes are shared by inference and lowering.
pub const CallInputs = struct {
    const Self = @This();
    const Parsed = frontend.ExpressionInput.Result;

    pub const Module = struct {
        calls: []const ?*const Parsed = &.{},
        cache: ?*ParsedRxAttrs = null,
        pub fn get(self: @This(), attribute: rx.ast.Attribute) ?*const Parsed {
            return if (self.cache) |cache| cache.get(attribute) else null;
        }
    };
    arena: std.heap.ArenaAllocator,
    modules: []Self.Module = &.{},
    pub fn parse(self: *Self, attribute: rx.ast.Attribute, owner: []const u8) std.mem.Allocator.Error!*const Parsed {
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

        const cache = try alloc.create(ParsedRxAttrs);

        cache.* = .{ .arena = &self.arena };
        self.modules[index] = .{ .calls = inputs, .cache = cache };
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
    store_memory: *std.heap.ArenaAllocator,
    modules: []const rx.ModuleSource,
    registered: []const []const Graph.Edge,
    definitions: []const Store.Definition,
    plans: []Module,
    local_calls: []bool,
    pub fn load(self: *Self) Error!void {
        for (0..self.modules.len) |row| {
            self.beginPreparedModule(row);

            if (self.definitions.len != 0) try self.prepareModuleStores(row);
            try self.prepareModuleFlow(row);
            try self.prepareModuleImports(row);
            try self.publishPreparedModule(row);
        }
    }
    fn beginPreparedModule(self: *const Self, index: usize) void {
        const loader = self.loader;

        loader.owner = self.modules[index].path;
        loader.references = .{ .edges = self.registered[index] };
        loader.calls = .empty;
        loader.stores = .{};
        loader.local_calls = true;
        loader.arguments = .empty;
        loader.plan = .{};
        loader.deferred_shortcut = false;
    }

    fn prepareModuleStores(self: *const Self, index: usize) Error!void {
        const loader = self.loader;

        if (!self.store_memory.reset(.retain_capacity)) return error.OutOfMemory;

        loader.stores = try StoreReferences.resolve(loader.allocator, self.store_memory.allocator(), self.modules[index], loader.references.edges, loader.signatures.graph.sources, self.definitions, &loader.issue);
    }

    fn prepareModuleFlow(self: *const Self, index: usize) Error!void {
        self.plans[index].plan = try self.loader.moduleBody(self.modules[index]);
    }

    fn prepareModuleImports(self: *const Self, index: usize) Error!void {
        const loader = self.loader;
        const types = loader.project.context.types;
        const imports = try TypeImports.collect(loader.allocator, loader.allocator, self.modules[index], loader.references.edges, loader.signatures, types.kinds, &loader.issue);
        const plan = &self.plans[index];
        plan.type_imports = imports.types;
        plan.value_imports = imports.values;
    }
    fn publishPreparedModule(self: *const Self, index: usize) std.mem.Allocator.Error!void {
        const loader = self.loader;

        try loader.inputs.publish(self.modules.len, index, loader.arguments.items);

        const plan = &self.plans[index];
        plan.source = self.modules[index];
        plan.deferred_shortcut = loader.deferred_shortcut;
        plan.calls = loader.calls.slice();
        self.local_calls[index] = loader.local_calls;
    }
};

const InvocationPreparation = struct {
    const void_type = @import("zx").ir.Scalar.void;
    const Error = Loader.Error;
    const memory = @import("zx").memory;
    const entry = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxPrepareFlow", "rx_prepare_flow");

    const Opt = struct {
        fn child(comptime T: type, comptime field: []const u8) type {
            return std.meta.Child(@typeInfo(@FieldType(T, field)).optional.child);
        }
        fn ptr(comptime T: type, comptime field: []const u8) type {
            return std.meta.Child(@FieldType(T, field));
        }
    };

    const FlowRun = std.meta.Child(entry.Input);
    const Start = Opt.child(FlowRun, "start");
    const IndexedFlow = Opt.child(Start, "indexed");
    const FlowInput = Opt.ptr(IndexedFlow, "body");
    const FlowLayout = Opt.ptr(Opt.ptr(FlowInput, "tree"), "layout");
    const Capacity = Opt.ptr(IndexedFlow, "capacity");
    const CheckCall = Opt.child(FlowRun, "check_call");
    const StoreScope = Opt.ptr(CheckCall, "store_scope");
    const StoreExpression = Opt.child(CheckCall, "argument");
    const Admission = Opt.ptr(CheckCall, "admission");
    const SignatureView = Opt.ptr(CheckCall, "signatures");
    const CompiledView = Opt.ptr(Opt.child(FlowRun, "verify_compiled"), "compiled");
    const CompiledMembers = Opt.ptr(CompiledView, "members");
    const CompiledAdmission = Opt.ptr(CompiledView, "admission");
    const CompiledMember = Opt.child(CompiledAdmission, "member");
    const Publication = Opt.child(Opt.child(std.meta.Child(entry.Output), "checked"), "publication");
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
        reference: Opt.child(Opt.ptr(Opt.child(FlowRun, "open_call"), "edges"), "references") = undefined,
        edges: Opt.ptr(Opt.child(FlowRun, "open_call"), "edges") = undefined,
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
            self.edges = .{ .references = &self.reference, .edge = self.loader.references.position };
            self.edge_locations = memory.borrowReadColumn(rx.ast.Location, "location", self.loader.references.edges);
            const signatures = self.loader.signatures;

            self.sources = .{ .zx_count = signatures.graph.sources.zx_count, .rx_end = signatures.graph.sources.rx_end };
            self.type_only = memory.borrowNestedColumn(bool, &.{ "signature", "type_only" }, signatures.modules);
            self.member_columns = memory.borrowListFields(&.{ "signature", "members" }, member_fields, signatures.modules);

            self.member_columns.fill(&self.members);

            self.members.callable = @backingInt(Member.Kind.callable);
            self.signature_view = .{ .indices = @ptrCast(signatures.indices), .sources = &self.sources, .forwards = signatures.forwards, .type_only = @ptrCast(&self.type_only), .members = &self.members };

            const catalog = self.loader.project.compiled_libraries;

            self.catalog_instances = memory.borrowTextColumn("instance", catalog);
            self.catalog_artifacts = memory.borrowTextColumn("artifact", catalog);
            self.compiled_catalog = .{ .items = @ptrCast(&self.catalog_instances), .length = catalog.len };
            self.compiled_resolution = .{ .instances = &self.compiled_catalog, .artifacts = @ptrCast(&self.catalog_artifacts), .root = self.loader.project.root_dir, .instance = "", .requested = "" };
            self.compiled_view = .{ .resolution = &self.compiled_resolution, .members = &self.compiled_members, .admission = &self.compiled_admission, .check = &self.compiled_check };
            self.store_scope = zx.columns.view(StoreScope, self.loader.stores);
        }

        fn readStoreExpression(expression: *StoreExpression, parsed: *const frontend.ExpressionInput.Result) ?*const StoreExpression {
            switch (parsed.*) {
                .native => return null,
                .indexed => |indexed| {
                    expression.* = .{ .source = indexed.source, .tree = zx.columns.pointer(@FieldType(StoreExpression, "tree"), indexed.output.expressions), .root = indexed.output.result };

                    return expression;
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
        fn parseSetter(self: *Invocation) Error!void {
            const loader = self.loader;
            const attribute = self.attributes.setter.?;
            self.setter_input = try @import("../expression.zig").Attribute.parseBorrowed(loader.backing, attribute.*, loader.owner);

            if (self.setter_input.?.diagnostic()) |issue| {
                return loader.fail(rx.attributeLocation(attribute.*, issue.span.start) orelse attribute.value_location, @tagName(issue.code), issue.message);
            }
        }

        fn closeSetter(self: *Invocation) void {
            if (self.setter_input) |*parsed| parsed.deinit();

            self.setter_input = null;
        }
        fn rejectSetter(self: *Invocation, offset: usize, message: []const u8) Error {
            const attribute = self.attributes.setter.?;

            return self.loader.fail(rx.attributeLocation(attribute.*, offset) orelse attribute.value_location, "capability", message);
        }
        fn open(self: *Invocation, node: rx.ast.Node, predicate: ?*const rx.ast.Attribute, attributes: Attributes) void {
            self.node = node;
            self.loop_condition = predicate;
            self.attributes = attributes;
            self.parsed = null;
            self.getters = &.{};
            self.setter = null;
        }
    };

    fn runStep(allocator: std.mem.Allocator, comptime field: []const u8, value: @FieldType(FlowRun, field)) Loader.Error!entry.Output {
        var request: FlowRun = undefined;

        inline for (@typeInfo(FlowRun).@"struct".field_names) |name| @field(request, name) = null;
        @field(request, field) = value;

        return entry.executeIn(allocator, &request) catch |err| return loadError(err);
    }
    fn failIssue(loader: *Loader, issue: anytype) Loader.Error {
        return loader.fail(Flow.borrow(rx.ast.Location, issue.location).*, issue.code, issue.message);
    }
    fn failLibrary(state: *const Invocation, issue: anytype) Loader.Error {
        return state.loader.fail(state.attributes.module.?.value_location, issue.code, issue.message);
    }
    fn prepareCall(loader: *Loader, scratch: std.mem.Allocator, layout: *const FlowLayout, node: []const u8, previous: @FieldType(Opt.child(std.meta.Child(entry.Output), "pending_call"), "previous")) Loader.Error!bool {
        var state: Invocation = .{ .loader = loader };

        state.initViews();
        defer state.closeSetter();

        const opened = (try runStep(scratch, "open_call", &.{ .source = &.{ .node = node, .layout = layout }, .edges = &state.edges })).opened.?;

        state.open(Flow.borrow(rx.ast.Node, opened.source.node).*, attributeAt(opened.source.predicate), .{
            .argument = attributeAt(opened.source.argument),
            .function = attributeAt(opened.source.target),
            .module = attributeAt(opened.source.module),
            .setter = attributeAt(opened.source.setter),
        });

        try readArgument(&state);

        if (state.attributes.setter != null) try state.parseSetter();

        const edge = &loader.references.edges[@intCast(opened.edge.?)];

        state.admission = admission(&state, edge);

        if (edge.target == .compiled) {
            state.compiled_resolution.instance = edge.target.compiled.instance;
            state.compiled_resolution.requested = edge.target.compiled.artifact;
        }

        var arg_expr: StoreExpression = undefined;
        var setter_expr: StoreExpression = undefined;
        const locations = zx.columns.pointer(@FieldType(CheckCall, "edge_locations"), @as(*const @TypeOf(state.edge_locations), &state.edge_locations));

        const checked = (try runStep(scratch, "check_call", &.{
            .source = opened.source,
            .layout = layout,
            .edge_locations = locations,
            .edge = opened.edge,
            .argument = if (state.parsed) |parsed| Invocation.readStoreExpression(&arg_expr, parsed) else null,
            .setter = if (state.setter_input) |*parsed| Invocation.readStoreExpression(&setter_expr, parsed) else null,
            .store_scope = &state.store_scope,
            .admission = &state.admission,
            .signatures = &state.signature_view,
            .resolution = &state.compiled_resolution,
        })).checked.?;

        if (checked.getters) |getters| try state.publishGetters(getters);

        if (checked.setter) |selected| {
            if (selected.binding) |binding| {
                state.setter = .{ .name = binding.name, .path = binding.path, .type_id = @fromBackingInt(binding.type_id) };
                state.admission.setter = true;
            } else return state.rejectSetter(@intCast(selected.offset), selected.message.?);
        }

        state.closeSetter();

        if (checked.library_issue) |issue| return failLibrary(&state, issue);
        if (checked.flow_issue) |issue| return failIssue(loader, issue);

        const publication = if (checked.compiled_row) |row| compiled: {
            if (!findLibrary(&state, row) and !try linkLibrary(&state, row)) return failLibrary(&state, .{ .code = "module", .message = "compiled library cannot be linked to the shared type table" });

            readLibraryMembers(&state, row, opened.edge.?);

            const selected = (try runStep(scratch, "select_compiled", &state.compiled_members)).selected_compiled.?;

            if (selected.library_issue) |issue| return failLibrary(&state, issue);

            selectLibraryMember(&state, row, selected.member_row.?);

            const verified = (try runStep(scratch, "verify_compiled", &.{
                .edge = opened.edge,
                .route = checked.route,
                .admission = &state.admission,
                .signatures = &state.signature_view,
                .compiled = &state.compiled_view,
                .source = opened.source,
                .layout = layout,
                .edge_locations = locations,
            })).verified.?;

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

                prev_attr = std.mem.asBytes(prior.name_source);
                prev_type = if (prior.callee == .signature) @backingInt(prior.callee.signature.output_type) else null;
            }

            const prev_out = try runStep(scratch, "previous_call", &.{ .previous = prev, .layout = layout, .previous_attribute = prev_attr, .port_type = prev_type });

            if (prev_out.previous_name) |name| try installPrevious(loader, loader.calls.len - 1, try loader.allocator.dupe(u8, name));
        };

        return publication.local;
    }
    pub fn bind(loader: *Loader, source: rx.ast.Node) Error!usize {
        const index = loader.calls.len;

        {
            var scratch = std.heap.ArenaAllocator.init(loader.backing);

            defer scratch.deinit();

            const layout = comptime rx.astLayout(FlowLayout);
            loader.local_calls = try prepareCall(loader, scratch.allocator(), &layout, std.mem.asBytes(&source), null);
        }

        return index;
    }
    fn attributeAt(row: ?[]const u8) ?*const rx.ast.Attribute {
        return if (row) |bytes| Declarations.attribute(bytes) else null;
    }
    fn readArgument(state: *Invocation) Error!void {
        const loader = state.loader;
        const attribute = state.attributes.argument orelse return;
        const parsed = try loader.inputs.parse(attribute.*, loader.owner);

        if (parsed.diagnostic()) |issue| return loader.fail(rx.attributeLocation(attribute.*, issue.span.start) orelse attribute.value_location, @tagName(issue.code), issue.message);

        state.parsed = parsed;
    }

    fn findLibrary(state: *Invocation, index: u64) bool {
        state.compiled.binding = state.loader.libraries.bound.get(@intCast(index)) orelse return false;

        return true;
    }
    fn linkLibrary(state: *Invocation, index: u64) Error!bool {
        const loader = state.loader;

        state.compiled.binding = loader.libraries.link(&loader.project, @intCast(index)) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return false,
        };

        return true;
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
        const binding = state.compiled.binding;

        const member = if (exported.function) |id| selected: {
            state.compiled_member = Libraries.bindMember(CompiledMember, id, &binding.functions);

            break :selected &state.compiled_member;
        } else null;

        state.compiled_admission = .{ .member = member, .setter = state.setter != null };

        state.compiled_check = .{
            .words = binding.checked,
            .function = if (exported.function) |id| @backingInt(id) else 0,
        };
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
    fn publishCall(state: *Invocation, row: u64, route: Route, kind: CalleeRoute, module_row: ?u64, signature: ?u64, member: ?u64, ports: @FieldType(Publication, "ports")) Error!?u32 {
        const loader = state.loader;
        const index = loader.calls.len;
        const attributes = state.attributes;
        const selected = loader.references.take(@intCast(row));
        const edge = selected.edge;

        const callee: Callee = switch (route) {
            .Source, .AuthorizedSource, .NamedSource => try loadSource(state, kind, module_row, signature, member),
            .Compiled => .{ .signature = .{
                .input_type = @fromBackingInt(ports.?.input_type),
                .output_type = @fromBackingInt(ports.?.output_type),
            } },
            .NamedSetter => unreachable,
            .NamedTarget => unreachable,
            .Native => unreachable,
            .Denied => unreachable,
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
    fn loadSource(state: *const Invocation, kind: CalleeRoute, module: ?u64, signature: ?u64, member: ?u64) Error!Callee {
        const loader = state.loader;

        return switch (kind) {
            .Module => .{ .module = @intCast(module.?) },
            .Function => .{ .signature = loader.signatures.modules[@intCast(signature.?)].signature.ports },
            .NamedFunction => .{ .signature = loader.signatures.modules[@intCast(signature.?)].signature.members[@intCast(member.?)].ports },
            .MissingModule => unreachable,
            .InvalidNamedTarget => unreachable,
            .NamedStore => unreachable,
            .MissingNamedFunction => unreachable,
            .MissingSignature => unreachable,
            .MissingForward => unreachable,
            .SetterOnForward => unreachable,
            .TypeOnly => unreachable,
            .MissingStore => unreachable,
            .Unused => unreachable,
        };
    }
    fn installPrevious(loader: *Loader, index: usize, value: []const u8) std.mem.Allocator.Error!void {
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
        if (source.node.children.len == 0) return .{};

        var block: FlowInput = undefined;
        var index: Opt.ptr(FlowInput, "index") = undefined;
        var tree: Opt.ptr(FlowInput, "tree") = undefined;
        var capacity: Capacity = undefined;
        var indexed: IndexedFlow = undefined;
        const layout = comptime rx.astLayout(FlowLayout);
        const raw: Opt.ptr(Start, "source") = .{ .root = std.mem.asBytes(&source.node), .layout = &layout };
        var start: Start = .{ .indexed = null, .source = &raw };

        if (source.indexedFlow()) |flow_layout| {
            index = .{
                .facts = @ptrCast(flow_layout.facts),
                .events = @ptrCast(flow_layout.events),
                .unit_firsts = flow_layout.unit_firsts,
                .unit_counts = flow_layout.unit_counts,
                .step_rows = flow_layout.step_rows,
                .parallel_tasks = flow_layout.parallel_tasks,
            };

            tree = .{ .nodes = std.mem.sliceAsBytes(flow_layout.base[0..flow_layout.facts.len]), .borrowed = null, .layout = &layout };

            inline for (@typeInfo(Capacity).@"struct".field_names) |name| {
                @field(capacity, name) = @field(flow_layout.capacity, name);
            }

            block = .{ .index = &index, .tree = &tree };
            indexed = .{ .body = &block, .capacity = &capacity };
            start.indexed = &indexed;
        }

        var scratch = std.heap.ArenaAllocator.init(loader.backing);

        defer scratch.deinit();

        const alloc = scratch.allocator();
        const opened = try runStep(alloc, "start", &start);

        try loader.calls.setCapacity(
            loader.allocator,
            std.math.cast(u32, opened.capacity_calls.?) orelse return error.OutOfMemory,
        );

        var out = try runStep(alloc, "step", opened.cursor.?);

        while (true) {
            if (out.issue) |issue| return failIssue(loader, issue);

            if (out.plan) |plan| {
                loader.local_calls = plan.local;

                return Flow.retain(loader.allocator, plan);
            }

            const pending = out.pending_call.?;
            const local = try prepareCall(loader, alloc, &layout, pending.node, pending.previous);

            out = try runStep(alloc, "resume_call", &.{
                .cursor = pending.cursor,
                .payload = pending.payload,
                .event = pending.event,
                .local = local,
            });
        }
    }
};

pub const Declarations = struct {
    const entry = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxVisitDeclarations", "rx_visit_declarations");
    const Input = std.meta.Child(entry.Input);
    pub const Kind = @FieldType(Input, "kind");
    pub const Error = std.mem.Allocator.Error || error{InvalidFlow};

    pub const Attributes = struct {
        first: *const rx.ast.Attribute,
        second: ?*const rx.ast.Attribute,
    };
    pub fn walk(source: rx.ast.Node, comptime kind: Kind, work: anytype) Error!void {
        if (source.children.len == 0) return;

        return visit(source, kind, work);
    }
    fn visit(source: rx.ast.Node, comptime kind: Kind, work: anytype) Error!void {
        const Tree = std.meta.Child(@FieldType(Input, "tree"));
        const Layout = std.meta.Child(@FieldType(Tree, "layout"));
        const References = std.meta.Child(std.meta.Child(@FieldType(Input, "references")));
        const Targets = std.meta.Child(@FieldType(Input, "targets"));
        const Exports = std.meta.Child(std.meta.Child(@FieldType(Input, "exports")));
        const TargetKind = std.meta.Child(@FieldType(Targets, "kinds"));
        const edges: []const Graph.Edge = if (kind == .Arguments) &.{} else work.references.edges;
        const StoreColumns = std.meta.Child(std.meta.Child(@FieldType(Input, "stores")));
        const StoreObject = if (kind == .Store) @import("../store.zig").Object else void;
        const store_names = if (kind == .Store) zx.memory.borrowTextColumn("name", work.definitions) else {};
        const store_objects = if (kind == .Store) zx.memory.borrowSliceColumn(&.{"objects"}, work.definitions) else {};
        const import_path = &.{ "signature", "exports" };
        const export_names = if (kind == .TypeImport) zx.memory.borrowListPath([]const u8, import_path, &.{"name"}, work.signatures.modules) else {};
        const export_ids = if (kind == .TypeImport) zx.memory.borrowListPath(zx.ir.TypeId, import_path, &.{"type_id"}, work.signatures.modules) else {};
        const export_columns: Exports = if (kind == .TypeImport) .{ .names = @ptrCast(&export_names), .ids = @ptrCast(&export_ids), .kinds = work.kinds } else undefined;
        var buffer: [2048]u8 = undefined;
        const backing = if (kind == .Arguments) work.source.allocator else work.allocator;
        var local = std.heap.BufferFirstAllocator.init(&buffer, backing);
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

        const plan = entry.executeIn(allocator, &.{
            .kind = kind,
            .tree = &.{ .nodes = std.mem.sliceAsBytes(source.children), .borrowed = null, .layout = &comptime rx.astLayout(Layout) },
            .references = if (kind == .Arguments) null else &work.references.view(References, if (kind == .Store) .store else .type_import),
            .targets = &.{ .owners = owners, .kinds = kinds },
            .stores = if (kind == .Store) &.{
                .names = zx.columns.pointer(@FieldType(StoreColumns, "names"), &store_names),
                .first = work.sources.rx_end,
                .objects = zx.columns.pointer(@FieldType(StoreColumns, "objects"), &store_objects),
                .layout = &.{
                    .name = @offsetOf(StoreObject, "name"),
                    .identity = @offsetOf(StoreObject, "identity"),
                    .type_id = @offsetOf(StoreObject, "initial") + @offsetOf(zx.ir.Program, "output_type"),
                },
            } else null,
            .exports = if (kind == .TypeImport) &export_columns else null,
            .signatures = if (kind == .TypeImport) &.{
                .indices = @ptrCast(work.signatures.indices),
                .sources = &.{ .zx_count = work.signatures.graph.sources.zx_count, .rx_end = work.signatures.graph.sources.rx_end },
            } else null,
        }) catch |err| switch (@as(anyerror, err)) {
            error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
            error.OutOfMemory => return error.OutOfMemory,
            else => unreachable,
        };

        if (comptime kind == .Store) {
            if (plan.failure) |issue| return work.fail(attribute(issue.at).value_location, issue.message);
            try work.publishPlanned(plan.entries);

            return;
        }

        for (plan.entries) |row| {
            switch (kind) {
                .Arguments => try work.append(@ptrCast(@alignCast(row.node.ptr)), .{
                    .first = attribute(row.first),
                    .second = attribute(row.second.?),
                }),
                .TypeImport => try work.publishPlanned(row.imports.?),
                .Store, .Field => unreachable,
            }
        }

        if (plan.failure) |failure| {
            const at = attribute(failure.at);

            switch (kind) {
                .TypeImport => return work.fail(at, failure.message),
                .Arguments, .Store, .Field => unreachable,
            }
        }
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
    pub fn values(allocator: std.mem.Allocator, types: zx.ir.TypeTable, imports: []const zx.ir.Export) std.mem.Allocator.Error!expressions.BindingColumns {
        return generatedValues(allocator, imports, types.kinds);
    }
    pub fn collect(allocator: std.mem.Allocator, value_allocator: std.mem.Allocator, source: rx.ModuleSource, edges: []const Graph.Edge, signatures: SignatureIndex, kinds: []const u8, issue: *?target.Diagnostic) Declarations.Error!Imports {
        var types: std.ArrayList(zx.ir.Export) = .empty;
        var visible: expressions.BindingStorage = .empty;

        var work: Work = .{
            .allocator = allocator,
            .value_allocator = value_allocator,
            .owner = source.path,
            .references = .{ .edges = edges },
            .signatures = signatures,
            .kinds = kinds,
            .issue = issue,
            .types = &types,
            .visible = &visible,
        };

        try Declarations.walk(source.node, .TypeImport, &work);

        return .{ .types = types.items, .values = expressions.BindingColumns.view(visible.slice()) };
    }
    const Work = struct {
        allocator: std.mem.Allocator,
        value_allocator: std.mem.Allocator,
        owner: []const u8,
        references: Graph.References,
        signatures: SignatureIndex,
        kinds: []const u8,
        issue: *?target.Diagnostic,
        types: *std.ArrayList(zx.ir.Export),
        visible: *expressions.BindingStorage,
        pub fn append(self: *Work, attributes: Declarations.Attributes) Declarations.Error!void {
            const from = attributes.first;
            const alias = attributes.second orelse return self.fail(from, "Type requires an explicit as attribute");
            const edge = self.references.next(.type_import).edge;

            const owner = switch (edge.target) {
                .source => |row| row,
                .compiled => return self.fail(from, "Type requires a ZX source module"),
                .native => return self.fail(from, "native and standard imports must use the interface registry"),
            };

            if (self.signatures.graph.sources.at(owner) != .zx) return self.fail(from, "Type requires a ZX source module");

            const index = SignatureIndex.indexAt(self.signatures.indices, owner) orelse return self.fail(from, "Type source signature is missing from the analyzed input set");

            try self.publish(index, alias);
        }
        pub fn publish(self: *Work, index: usize, alias: *const rx.ast.Attribute) std.mem.Allocator.Error!void {
            const exports = self.signatures.modules[index].signature.exports;

            try self.types.ensureUnusedCapacity(self.allocator, exports.len);

            for (exports) |exported| {
                const row = @backingInt(exported.type_id);
                const name = try std.fmt.allocPrint(self.allocator, "{s}.{s}", .{ alias.value, exported.name });

                self.types.appendAssumeCapacity(.{ .name = name, .type_id = exported.type_id });

                if (row < self.kinds.len and valueKind(self.kinds[row])) {
                    try self.visible.append(self.value_allocator, .{ .name = name, .type_id = exported.type_id });
                }
            }
        }
        pub fn publishPlanned(self: *Work, result: anytype) std.mem.Allocator.Error!void {
            try self.types.ensureUnusedCapacity(self.allocator, result.qualified.len);

            for (result.qualified) |row| {
                const name = try self.allocator.dupe(u8, row.name);
                const type_id: zx.ir.TypeId = @fromBackingInt(row.id);

                self.types.appendAssumeCapacity(.{ .name = name, .type_id = type_id });

                if (row.visible) try self.visible.append(self.value_allocator, .{ .name = name, .type_id = type_id });
            }
        }

        pub fn fail(self: *Work, from: *const rx.ast.Attribute, message: []const u8) Declarations.Error {
            self.issue.* = .{
                .path = try self.allocator.dupe(u8, self.owner),
                .location = from.value_location,
                .code = "module",
                .message = message,
            };

            return error.InvalidFlow;
        }
    };
    fn valueKind(kind: u8) bool {
        return kind == @backingInt(std.meta.Tag(zx.ir.Type).enumeration);
    }

    const memory = zx.memory;
    const entry = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxPublishTypeImports", "rx_publish_type_imports");
    const Export = zx.ir.Export;

    fn generatedValues(allocator: std.mem.Allocator, exports: []const Export, kinds: []const u8) std.mem.Allocator.Error!expressions.BindingColumns {
        if (exports.len == 0) return .{};

        const rows = memory.borrowNamedRows("type_id", exports);

        const result = entry.executeIn(allocator, &.{
            .rows = @ptrCast(&rows),
            .length = rows.count,
            .kinds = kinds,
            .group = null,
            .alias = null,
        }) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.Overflow => return error.OutOfMemory,
            else => unreachable,
        };

        return .{ .names = result.names, .types = @ptrCast(result.types) };
    }
};
