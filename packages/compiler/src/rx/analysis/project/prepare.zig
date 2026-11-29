const std = @import("std");
const frontend = @import("frontend");
const rx = @import("rx");
const target = @import("../call/target.zig");
const Libraries = @import("../call/library_bindings.zig");
const Inputs = CallInputs;
const Store = @import("../store.zig");
const StoreReferences = @import("../store/references.zig");
const Flow = @import("flow.zig");
const Action = rx.IndexedFlow.Operation;
const zx = @import("zx");
const Graph = @import("source_graph/model.zig");
const Signatures = @import("signatures.zig").SignatureIndex;
const generated = @import("rx_options").generated_graph;
pub const Callee = union(enum) { module: usize, signature: frontend.project.signature_project.Ports };
const CalleeInput = if (generated) std.meta.Child(@import("generated_rx_mixed_callees").Input) else void;
const CalleeTargets = if (generated) std.meta.Child(@FieldType(CalleeInput, "calls")) else void;
pub const CalleeKind = if (generated) std.meta.Child(@FieldType(CalleeTargets, "kinds")) else enum(u8) { Source, AuthorizedSource, Compiled, NamedSource };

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
        error.OutOfMemory, error.Overflow, error.IntegerOverflow => error.OutOfMemory,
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

    var state: ModulePreparation.State = .{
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
    task_count: usize = 0,
    deferred_shortcut: bool = false,
    issue: ?target.Diagnostic = null,
    pub const Error = std.mem.Allocator.Error || error{InvalidFlow};

    fn shortcut(self: *Loader, node: rx.ast.Node) Error!Flow.Plan {
        const shorthand = @import("flow.zig").Shorthand;
        const invocation = shorthand.call(node);
        const index = try self.call(invocation, 0);

        std.debug.assert(index == shorthand.call_index);

        const callee = self.calls.items(.callee)[index];

        const ports = switch (callee) {
            .signature => |signature| signature,
            .module => {
                self.deferred_shortcut = true;

                return .{};
            },
        };

        const plan = try shorthand.lower(self.allocator, invocation, index, ports.input_type, ports.output_type);

        self.calls.items(.node)[index] = plan.node;
        self.calls.items(.input)[index] = plan.input;

        return plan.flow;
    }
    pub fn moduleBody(self: *Loader, source: rx.ModuleSource) Error!Flow.Plan {
        const node = source.node;

        if (target.optionalAttribute(node, "fn") != null) return self.shortcut(node);

        if (comptime generated) {
            return InvocationPreparation.prepareBody(self, &source);
        }

        const root = Flow.Unit{ .first = try self.plan.reserve(self.allocator, node.children.len) };
        const sequence = try self.steps(node.children, root);

        return self.plan.finish(sequence.unit);
    }
    fn unit(self: *Loader, count: usize) Error!Flow.Unit {
        return .{ .first = try self.plan.reserve(self.allocator, count) };
    }
    fn steps(self: *Loader, nodes: []const rx.ast.Node, region: Flow.Unit) Error!Flow.Sequence {
        var sequence: Flow.Sequence = .{ .unit = region };
        var cursor = region.first;

        for (nodes) |*node| {
            const action = seedAction(node.name);

            if (action == .declaration) continue;
            if (sequence.exits.terminates) return self.fail(node.location, "return_path", "steps after a terminating Return, Switch or If are unreachable");

            var exits: Flow.Exits = .{};

            const value: Flow.Operation = switch (action) {
                .result => result: {
                    exits = Flow.Exits.returned;

                    break :result .{ .Result = target.attribute(node.*, "value") };
                },
                .call => .{ .Call = try self.call(node.*, if (cursor > region.first) cursor else 0) },
                .task => task: {
                    const output = target.borrowAttribute(node.*, "out");
                    const body = try self.taskBody(node, output, false);

                    exits = body.exits;

                    break :task .{ .Task = .{ .node = node, .body = body.unit, .output = output } };
                },
                .parallel => .{ .Parallel = try self.parallel(node) },
                .switch_flow, .if_flow => selection: {
                    const subject = target.borrowAttribute(node.*, "on").?;
                    var branches: Flow.BranchExits = .{};
                    const cases = if (action == .switch_flow) try self.switchCases(node.*, &branches) else try self.ifCases(node, subject, &branches);

                    exits = branches.finish();

                    break :selection .{ .Selection = .{ .subject = subject, .cases = cases } };
                },
                else => return self.fail(node.location, "unsupported", "RX execution supports Store declarations, Call, Return, Task, Switch, If and pure Parallel branches; events require host linking"),
            };

            try self.plan.write(self.allocator, cursor, value);

            cursor += 1;

            sequence.exits.advance(exits);
        }

        sequence.unit.count = cursor - region.first;

        return sequence;
    }
    fn switchCases(self: *Loader, node: rx.ast.Node, exits: *Flow.BranchExits) Error![]Flow.Case {
        const cases = try self.allocator.alloc(Flow.Case, node.children.len);

        for (node.children, cases) |*child, *case| {
            const default = rx.execution.admit(child.name, .Any) == .Default;

            const label: Flow.Case.Label = if (default) .{ .kind = .Default } else .{
                .kind = .Case,
                .source = target.borrowAttribute(child.*, "value").?,
            };

            case.* = try self.selectionCase(label, child.children, exits);
        }

        return cases;
    }
    fn ifCases(self: *Loader, node: *const rx.ast.Node, subject: *const rx.ast.Attribute, exits: *Flow.BranchExits) Error![]Flow.Case {
        const last = &node.children[node.children.len - 1];
        const has_else = rx.execution.admit(last.name, .Any) == .Else;
        const body = if (has_else) node.children[0 .. node.children.len - 1] else node.children;
        const cases = try self.allocator.alloc(Flow.Case, if (has_else) 2 else 1);

        cases[0] = try self.selectionCase(.{ .kind = .Affirmative, .source = subject }, body, exits);

        if (has_else) cases[1] = try self.selectionCase(.{ .kind = .Default }, last.children, exits);

        return cases;
    }
    fn selectionCase(self: *Loader, label: Flow.Case.Label, nodes: []const rx.ast.Node, exits: *Flow.BranchExits) Error!Flow.Case {
        const body = try self.steps(nodes, try self.unit(nodes.len));

        exits.add(label.kind == .Default, body.exits);

        return .{ .label = label, .body = body.unit };
    }
    fn parallel(self: *Loader, node: *const rx.ast.Node) Error!Flow.Unit {
        const branches = try self.unit(node.children.len);

        for (node.children, 0..) |*child, position| {
            const row = branches.first + @as(u32, @intCast(position));
            const action = seedAction(child.name);

            if (action == .call) {
                const call_index = try self.call(child.*, 0);

                try self.plan.write(self.allocator, row, .{ .Call = call_index });

                continue;
            }

            const id = try self.nextTaskId();
            const body = try self.taskBody(child, target.borrowAttribute(child.*, "out"), true);

            try self.plan.write(self.allocator, row, .{ .ParallelTask = .{ .id = id, .node = child, .body = body.unit } });
        }

        return .{ .first = branches.first, .count = @intCast(node.children.len) };
    }
    fn nextTaskId(self: *Loader) Error!u32 {
        const id = std.math.cast(u32, self.task_count) orelse return error.OutOfMemory;

        self.task_count += 1;

        return id;
    }
    fn taskBody(self: *Loader, node: *const rx.ast.Node, output: ?*const rx.ast.Attribute, parallel_task: bool) Error!Flow.Sequence {
        const has_implicit_result = parallel_task and output != null;
        const count = node.children.len + @intFromBool(has_implicit_result);
        const region = try self.unit(count);
        var body = try self.steps(node.children, region);
        const attribute = output orelse return body;

        if (body.exits.returns) return self.fail(attribute.value_location, "return_path", "Task.out and Return cannot both define the same task output");

        if (parallel_task) {
            try self.plan.write(self.allocator, body.unit.first + body.unit.count, .{ .Result = attribute.* });

            body.unit.count += 1;

            body.exits.advance(Flow.Exits.returned);
        }

        return body;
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

fn seedAction(name: []const u8) Action {
    return switch (rx.execution.admit(name, .Any)) {
        .Import, .Store, .Type, .Args => .declaration,
        .Return => .result,
        .Call, .Loop => .call,
        .Task => .task,
        .Parallel => .parallel,
        .Switch => .switch_flow,
        .If => .if_flow,
        else => .unsupported,
    };
}

/// Prepared Call arguments are shared by inference and lowering.
pub const CallInputs = struct {
    const Self = @This();
    const Parsed = frontend.ExpressionInput.Result;
    pub const Module = []const ?*const Parsed;

    arena: std.heap.ArenaAllocator,
    modules: []Self.Module = &.{},
    pub fn parse(self: *Self, attribute: rx.ast.Attribute, owner: []const u8) std.mem.Allocator.Error!*const Parsed {
        const allocator = self.arena.allocator();
        const result = try allocator.create(Parsed);
        result.* = try @import("../expression.zig").Attribute.parseBorrowed(allocator, attribute, owner);

        return result;
    }
    pub fn publish(self: *Self, count: usize, index: usize, inputs: Self.Module) std.mem.Allocator.Error!void {
        if (inputs.len == 0) return;

        if (self.modules.len == 0) {
            self.modules = try self.arena.allocator().alloc(Self.Module, count);

            @memset(self.modules, &.{});
        }

        self.modules[index] = inputs;
    }

    pub fn module(self: *const Self, index: usize) Self.Module {
        return if (self.modules.len != 0) self.modules[index] else &.{};
    }

    pub fn input(inputs: Self.Module, index: usize) ?*const Parsed {
        return if (index < inputs.len) inputs[index] else null;
    }
};

const ModulePreparation = struct {
    const Error = Loader.Error;

    pub const State = struct {
        loader: *Loader,
        store_memory: *std.heap.ArenaAllocator,
        modules: []const rx.ModuleSource,
        registered: []const []const Graph.Edge,
        definitions: []const Store.Definition,
        plans: []Module,
        local_calls: []bool,
        pub fn load(self: *const State) Error!void {
            if (comptime generated) {
                const entry = @import("generated_rx_prepare_modules");
                const Command = std.meta.Child(@FieldType(entry.zx_pending, "store_0"));

                const Host = struct {
                    state: *const State,
                    store_0: *Command,
                    pub fn commit(host: *@This(), pending: entry.zx_pending) Error!void {
                        const command = pending.store_0 orelse return;
                        const row: usize = @intCast(command.row);

                        switch (command.step) {
                            .Begin => try beginPreparedModule(host.state, row),
                            .Stores => try prepareModuleStores(host.state, row),
                            .Flow => try prepareModuleFlow(host.state, row),
                            .Imports => try prepareModuleImports(host.state, row),
                            .Publish => try publishPreparedModule(host.state, row),
                        }
                    }
                };

                const initial: std.meta.Child(Command) = .{ .step = .Begin, .row = 0 };
                var command: Command = &initial;
                var host: Host = .{ .state = self, .store_0 = &command };
                var arena = std.heap.ArenaAllocator.init(self.store_memory.child_allocator);

                defer arena.deinit();

                var buffer: [512]u8 = undefined;
                var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());

                return entry.executeIn(scratch.allocator(), &.{
                    .row = 0,
                    .count = self.modules.len,
                }, &host) catch |err| return loadError(err);
            }

            for (0..self.modules.len) |row| {
                try beginPreparedModule(self, row);
                try prepareModuleStores(self, row);
                try prepareModuleFlow(self, row);
                try prepareModuleImports(self, row);
                try publishPreparedModule(self, row);
            }
        }
    };
    fn beginPreparedModule(self: *const State, index: usize) std.mem.Allocator.Error!void {
        const loader = self.loader;

        if (self.definitions.len != 0 and !self.store_memory.reset(.retain_capacity)) return error.OutOfMemory;

        loader.owner = self.modules[index].path;
        loader.references = .{ .edges = self.registered[index] };
        loader.calls = .empty;
        loader.local_calls = true;
        loader.arguments = .empty;
        loader.plan = .{};
        loader.task_count = 0;
        loader.deferred_shortcut = false;
    }

    fn prepareModuleStores(self: *const State, index: usize) Error!void {
        const loader = self.loader;

        loader.stores = try StoreReferences.resolve(loader.allocator, self.store_memory.allocator(), self.modules[index], loader.references.edges, loader.signatures.graph.sources, self.definitions, &loader.issue);
    }

    fn prepareModuleFlow(self: *const State, index: usize) Error!void {
        self.plans[index].plan = try self.loader.moduleBody(self.modules[index]);
    }

    fn prepareModuleImports(self: *const State, index: usize) Error!void {
        const loader = self.loader;
        const types = loader.project.context.types;
        const imports = try TypeImports.collect(loader.allocator, loader.allocator, self.modules[index], loader.references.edges, loader.signatures, types.kinds, &loader.issue);
        const plan = &self.plans[index];
        plan.type_imports = imports.types;
        plan.value_imports = imports.values;
    }
    fn publishPreparedModule(self: *const State, index: usize) std.mem.Allocator.Error!void {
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
    const availability = @import("../call.zig").SeedAdmission;
    const wrapper = Libraries;
    const result_names = @import("../call.zig").result_name;
    const void_type = @import("zx").ir.Scalar.void;
    const Error = Loader.Error;
    const memory = @import("zx").memory;
    const entry = if (generated) @import("generated_rx_prepare_flow") else void;
    const Input = if (generated) std.meta.Child(@FieldType(std.meta.Child(entry.Input), "invocation")) else void;
    const AttributeView = if (generated) std.meta.Child(@FieldType(Input, "attributes")) else void;
    const EdgeView = if (generated) std.meta.Child(@FieldType(Input, "edges")) else void;
    const Reference = if (generated) std.meta.Child(std.meta.Child(@FieldType(EdgeView, "references"))) else void;
    const StoreState = if (generated) std.meta.Child(@FieldType(entry.zx_pending, "store_0")) else void;
    const Effect = if (generated) std.meta.Child(StoreState) else void;
    const Publication = if (generated) std.meta.Child(std.meta.Child(@FieldType(Effect, "publication"))) else void;
    const StoreScope = if (generated) std.meta.Child(@FieldType(Input, "store_scope")) else void;
    const StoreExpression = if (generated) std.meta.Child(@typeInfo(@FieldType(Effect, "expression")).optional.child) else void;
    const Admission = if (generated) std.meta.Child(@FieldType(Input, "admission")) else availability.Input;
    const Route = if (generated) @FieldType(Publication, "route") else availability.Route;
    const CalleeRoute = if (generated) @FieldType(Publication, "callee") else availability.Callee;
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
        loader: *Loader,
        cursors: Flow.Cursors = @splat(0),
        root: Flow.Unit = .{},
        capacity: FlowCapacity = undefined,
        node: rx.ast.Node = undefined,
        loop_condition: ?*const rx.ast.Attribute = null,
        attributes: Attributes = undefined,
        parsed: ?*const frontend.ExpressionInput.Result = null,
        getters: []const Store.Binding = &.{},
        setter: ?target.Setter = null,
        setter_input: ?frontend.ExpressionInput.Result = null,
        store_expression: StoreExpression = undefined,
        store_scope: StoreScope = undefined,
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
            .plan = null,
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
            .expression = null,
            .getters = null,
            .setter = null,
        } else {},
        store: StoreState = undefined,
        store_0: if (generated) *StoreState else void = undefined,
        pub fn commit(state: *Invocation, pending: anytype) Error!void {
            const effect = pending.store_0 orelse return;

            switch (effect.step) {
                .ReserveBody => try state.reserveBody(effect.plan.?),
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
                .ReadArgument => {
                    try readArgument(state);

                    state.snapshot.expression = state.readStoreExpression(state.parsed.?);
                },
                .PublishGetters => try state.publishGetters(effect.getters.?),
                .ReadSetter => {
                    try state.parseSetter();

                    state.snapshot.expression = state.readStoreExpression(&state.setter_input.?);
                },
                .PublishSetter => {
                    defer state.closeSetter();

                    const selected = effect.setter.?;

                    if (selected.binding) |binding| {
                        state.setter = .{ .name = binding.name, .path = binding.path, .type_id = @fromBackingInt(binding.type_id) };
                    } else {
                        return state.rejectSetter(@intCast(selected.offset), selected.message.?);
                    }
                },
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
        fn reserveBody(self: *Invocation, plan: anytype) std.mem.Allocator.Error!void {
            var capacity: FlowCapacity = undefined;

            inline for (@typeInfo(FlowCapacity).@"struct".field_names) |name| {
                @field(capacity, name) = std.math.cast(u32, @field(plan.capacity, name)) orelse return error.OutOfMemory;
            }

            const loader = self.loader;

            loader.plan = try Flow.Builder.init(loader.allocator, capacity);

            try loader.calls.setCapacity(loader.allocator, capacity.calls);

            self.root = .{ .first = plan.first, .count = plan.count };
            self.capacity = capacity;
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
            self.store_scope = zx.columns.view(StoreScope, self.loader.stores);

            self.input = .{
                .attributes = &self.attribute_view,
                .store_scope = &self.store_scope,
                .edges = &self.edges,
                .admission = &self.admission,
                .compiled = &self.compiled_view,
                .signatures = &self.signature_view,
                .previous_end = 0,
                .previous_kind = null,
            };

            return &self.input;
        }

        fn readStoreExpression(self: *Invocation, parsed: *const frontend.ExpressionInput.Result) ?*const StoreExpression {
            switch (parsed.*) {
                .native => return null,
                .indexed => |indexed| if (comptime frontend.ExpressionInput.indexed_enabled) {
                    self.store_expression = .{ .source = indexed.source, .tree = zx.columns.pointer(@FieldType(StoreExpression, "tree"), indexed.output.expressions), .root = indexed.output.result };

                    return &self.store_expression;
                } else unreachable,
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
    pub fn bind(loader: *Loader, source: rx.ast.Node, previous_end: u32) Error!usize {
        const index = loader.calls.len;
        var state: Invocation = .{ .loader = loader };
        const view = if (comptime generated) state.view() else {};

        defer state.closeSetter();
        state.open(source, previous_end);

        if (comptime generated) {
            var scratch = std.heap.ArenaAllocator.init(loader.backing);

            defer scratch.deinit();
            entry.executeIn(scratch.allocator(), &.{ .invocation = view, .body = null, .raw = null, .assembly = null, .capacity = null, .remaining = 0 }, &state) catch |err| return loadError(err);
        } else {
            state.attributes = Attributes.seed(state.node.attributes);

            try readArgument(&state);

            if (state.parsed) |parsed| {
                if (loader.stores.names.len != 0) state.getters = try SeedStoreAccess.reads(loader.allocator, parsed.native.value.parsed.expression, loader.stores);
            }

            if (state.attributes.setter != null) {
                try state.parseSetter();

                const parsed = &state.setter_input.?;

                switch (SeedStoreAccess.setter(parsed.native.value.parsed.expression, loader.stores)) {
                    .setter => |setter| state.setter = setter,
                    .invalid => |issue| return state.rejectSetter(issue.offset, issue.message),
                }

                state.closeSetter();
            }

            const row = loader.references.seedRow(.call);
            const facts = admission(&state, &loader.references.edges[row]);
            const route = availability.seed(facts);

            if (route == .Compiled) try prepareLibrarySeed(&state, row);

            const name = if (route == .NamedSource) @import("../call.zig").result_name.resolveCall(state.attributes.function.?.*).name else "";
            const callee = availability.seedCallee(loader.signatures, route, facts, name);
            const accepts_previous = try publishCall(&state, row, route, callee.callee, callee.module, callee.signature, callee.member, route == .Source or route == .NamedSource);

            if (previous_end != 0 and accepts_previous) {
                try seedPrevious(loader, index, previous_end - 1);
            }
        }

        return index;
    }
    fn beginCall(state: *Invocation, header: anytype, implicit_header: anytype, payload: anytype, previous_end: u32) std.mem.Allocator.Error!void {
        try Flow.install(&state.loader.plan, &state.cursors, header, implicit_header, payload, state.loader.allocator);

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
    fn publishCall(state: *Invocation, row: u64, route: Route, kind: CalleeRoute, module_row: ?u64, signature: ?u64, member: ?u64, local: bool) Error!bool {
        const loader = state.loader;
        const index = loader.calls.len;
        const attributes = state.attributes;
        const selected = loader.references.take(@intCast(row));
        const edge = selected.edge;

        const callee: Callee = switch (route) {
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
                inline .Source, .NamedSource, .AuthorizedSource, .Compiled => |target_kind| @field(CalleeKind, @tagName(target_kind)),
                else => unreachable,
            },
            .target = if (edge.target == .source) edge.target.source else selected.row,
            .callee = callee,
        });

        loader.local_calls = loader.local_calls and local;

        if (state.parsed) |parsed| try loader.recordArgument(index, parsed);

        return attributes.argument == null and (callee != .signature or @backingInt(callee.signature.input_type) != @backingInt(void_type));
    }
    fn loadSource(state: *const Invocation, edge: rx.ast.Location, named: bool, kind: CalleeRoute, module: ?u64, signature: ?u64, member: ?u64) Error!Callee {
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
    fn previousResult(loader: *const Loader, row: u32, task_output: bool) struct { name: ?[]const u8, output_type: ?u32 = null } {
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
    fn seedPrevious(loader: *Loader, index: usize, row: u32) std.mem.Allocator.Error!void {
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

    const FlowRun = std.meta.Child(entry.Input);
    const FlowInput = std.meta.Child(std.meta.Child(@FieldType(FlowRun, "body")));
    const FlowIndex = std.meta.Child(@FieldType(FlowInput, "index"));
    const FlowTree = std.meta.Child(@FieldType(FlowInput, "tree"));
    const FlowLayout = std.meta.Child(@FieldType(FlowTree, "layout"));
    const FlowCapacity = @FieldType(rx.IndexedFlow, "capacity");
    const Capacity = std.meta.Child(std.meta.Child(@FieldType(FlowRun, "capacity")));
    const RawTree = std.meta.Child(std.meta.Child(@FieldType(FlowRun, "raw")));
    const Assembly = std.meta.Child(std.meta.Child(@FieldType(FlowRun, "assembly")));

    fn prepareBody(loader: *Loader, source: *const rx.ModuleSource) Loader.Error!Flow.Plan {
        if (source.node.children.len == 0) return .{};

        var invocation: Invocation = .{ .loader = loader };

        defer invocation.closeSetter();

        const view = invocation.view();
        const Rows = std.meta.Child(@FieldType(Assembly, "rows"));

        const rows: Rows = .{
            .cursors = &invocation.cursors,
            .codes = &.{
                .call = @backingInt(Flow.Kind.Call),
                .result = @backingInt(Flow.Kind.Result),
                .task = @backingInt(Flow.Kind.Task),
                .parallel_task = @backingInt(Flow.Kind.ParallelTask),
                .parallel = @backingInt(Flow.Kind.Parallel),
                .selection = @backingInt(Flow.Kind.Selection),
            },
        };

        const Labels = std.meta.Child(@FieldType(Assembly, "labels"));

        const labels: Labels = .{
            .ordinary = @backingInt(Flow.Case.Label.Kind.Case),
            .affirmative = @backingInt(Flow.Case.Label.Kind.Affirmative),
            .fallback = @backingInt(Flow.Case.Label.Kind.Default),
        };

        var block: FlowInput = undefined;
        var index: FlowIndex = undefined;
        var tree: FlowTree = undefined;
        var capacity: Capacity = undefined;
        var raw: RawTree = undefined;
        const assembly: Assembly = .{ .rows = &rows, .labels = &labels };

        const input: FlowRun = if (source.indexedFlow()) |layout| indexed: {
            index = .{
                .facts = @ptrCast(layout.facts),
                .events = @ptrCast(layout.events),
                .unit_firsts = layout.unit_firsts,
                .unit_counts = layout.unit_counts,
                .step_rows = layout.step_rows,
                .parallel_tasks = layout.parallel_tasks,
            };

            tree = .{ .nodes = std.mem.sliceAsBytes(layout.base[0..layout.facts.len]), .borrowed = null, .layout = &comptime rx.astLayout(FlowLayout) };

            inline for (@typeInfo(Capacity).@"struct".field_names) |name| {
                @field(capacity, name) = @field(layout.capacity, name);
            }

            block = .{ .index = &index, .rows = &rows, .tree = &tree, .labels = &labels };

            break :indexed .{ .invocation = view, .body = &block, .capacity = &capacity, .raw = null, .assembly = null, .remaining = index.events.len };
        } else borrowed: {
            raw = .{ .root = std.mem.asBytes(&source.node), .layout = &comptime rx.astLayout(FlowLayout) };

            break :borrowed .{ .invocation = view, .body = null, .capacity = null, .raw = &raw, .assembly = &assembly, .remaining = 0 };
        };

        var scratch = std.heap.ArenaAllocator.init(loader.backing);

        defer scratch.deinit();
        entry.executeIn(scratch.allocator(), &input, &invocation) catch |err| return loadError(err);

        const expected = invocation.capacity;

        std.debug.assert(std.mem.eql(u32, &invocation.cursors, &.{
            expected.calls,
            expected.results,
            expected.tasks,
            expected.groups,
            expected.selections,
        }));

        return loader.plan.finish(invocation.root);
    }
    const SeedStoreAccess = struct {
        const syntax = zx.syntax.borrow;
        const Scope = @import("../store/references.zig").Scope;

        fn reads(allocator: std.mem.Allocator, expression: anytype, scope: Scope) std.mem.Allocator.Error![]const Store.Binding {
            var bindings: std.ArrayList(Store.Binding) = .empty;

            for (scope.names, 0..) |name, index| if (contains(expression, name)) {
                try bindings.append(allocator, scope.at(index));
            };

            return bindings.items;
        }
        fn setter(expression: anytype, scope: Scope) SetterResult {
            const value = syntax.value(expression);

            if (value != .list or value.list.len != 1) return invalidSetterList();

            const path = syntax.item(value.list, 0);

            for (scope.names, 0..) |name, index| if (matches(path, name)) {
                return selectedSetter(scope.at(index));
            };

            return missingSetter(path.span.start);
        }
        fn selectedSetter(binding: Store.Binding) SetterResult {
            return .{ .setter = .{ .name = binding.name, .path = binding.path, .type_id = binding.type_id } };
        }

        fn invalidSetterList() SetterResult {
            return .{ .invalid = .{ .offset = 0, .message = "Call.setter must list exactly one complete Store Object" } };
        }
        fn missingSetter(offset: usize) SetterResult {
            return .{ .invalid = .{ .offset = offset, .message = "Call.setter must reference a complete Object declared by this module" } };
        }

        const SetterResult = union(enum) {
            setter: target.Setter,
            invalid: struct { offset: usize, message: []const u8 },
        };
        fn matches(expression: anytype, name: []const u8) bool {
            const node = syntax.value(expression);

            if (node == .identifier) return std.mem.eql(u8, node.identifier.text, name);
            if (node != .field) return false;

            const separator = std.mem.lastIndexOfScalar(u8, name, '.') orelse return false;
            const field = node.field;

            return std.mem.eql(u8, field.name.text, name[separator + 1 ..]) and matches(field.target, name[0..separator]);
        }
        fn contains(expression: anytype, name: []const u8) bool {
            if (matches(expression, name)) return true;

            return switch (syntax.value(expression)) {
                .field => |field| contains(field.target, name),
                .index => |item| contains(item.target, name) or contains(item.index, name),
                .list => |items| sequence(items, name),
                .call => |call| contains(call.callee, name) or sequence(call.arguments, name),
                .template => |parts| block: {
                    for (0..parts.len) |index| {
                        const part = syntax.item(parts, index);

                        if (part == .expression and contains(part.expression, name)) {
                            break :block true;
                        }
                    }

                    break :block false;
                },
                .capture, .task, .await_task, .cancel_task => |child| contains(child, name),
                .unary => |unary| contains(unary.operand, name),
                .binary => |binary| contains(binary.left, name) or contains(binary.right, name),
                .pipeline => |pipe| contains(pipe.input, name) or contains(pipe.stage, name),
                .conditional => |branch| contains(branch.condition, name) or contains(branch.yes, name) or contains(branch.no, name),
                .match_expr => |selection| block: {
                    if (selection.subject) |subject| if (contains(subject, name)) {
                        break :block true;
                    };

                    for (0..selection.arms.len) |index| {
                        const arm = syntax.item(selection.arms, index);

                        if (contains(arm.condition, name) or contains(arm.result, name)) {
                            break :block true;
                        }
                    }

                    break :block contains(selection.fallback, name);
                },
                .object => |fields| block: {
                    for (0..fields.len) |index| if (contains(syntax.item(fields, index).value, name)) {
                        break :block true;
                    };

                    break :block false;
                },
                .number, .string, .boolean, .null_value, .identifier, .lambda, .state_block => false,
            };
        }
        fn sequence(expressions: anytype, name: []const u8) bool {
            for (0..expressions.len) |index| if (contains(syntax.item(expressions, index), name)) {
                return true;
            };

            return false;
        }
    };
};

pub const Declarations = struct {
    const enabled = @import("rx_options").generated_graph;
    const entry = if (enabled) @import("generated_rx_visit_declarations") else void;
    const Input = if (enabled) std.meta.Child(entry.Input) else void;
    pub const Kind = if (enabled) @FieldType(Input, "kind") else enum { Arguments, TypeImport, Store, Field };
    pub const Error = std.mem.Allocator.Error || error{InvalidFlow};

    pub const Attributes = struct {
        first: *const rx.ast.Attribute,
        second: ?*const rx.ast.Attribute,
    };

    pub fn walk(source: rx.ast.Node, comptime kind: Kind, work: anytype) Error!void {
        if (source.children.len == 0) return;
        if (comptime enabled) return visit(source, kind, work);

        for (source.children) |*node| {
            if (!seedMatches(node.*, kind)) continue;

            const attributes = seedAttributes(node, kind);

            if (kind == .Arguments) {
                try work.append(node, attributes);
            } else {
                try work.append(attributes);
            }
        }
    }
    fn visit(source: rx.ast.Node, comptime kind: Kind, work: anytype) Error!void {
        const Tree = std.meta.Child(@FieldType(Input, "tree"));
        const Layout = std.meta.Child(@FieldType(Tree, "layout"));
        const References = std.meta.Child(std.meta.Child(@FieldType(Input, "references")));
        const Targets = std.meta.Child(@FieldType(Input, "targets"));
        const Exports = std.meta.Child(std.meta.Child(@FieldType(Input, "exports")));
        const TargetKind = std.meta.Child(@FieldType(Targets, "kinds"));
        const names = zx.memory.borrowTextColumn("name", source.children);
        const edges: []const Graph.Edge = if (kind == .Arguments) &.{} else work.references.edges;
        const store_names = if (kind == .Store) zx.memory.borrowTextColumn("name", work.definitions) else {};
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
            .names = @ptrCast(&names),
            .tree = &.{ .nodes = std.mem.sliceAsBytes(source.children), .borrowed = null, .layout = &comptime rx.astLayout(Layout) },
            .next = 0,
            .count = source.children.len,
            .edge = 0,
            .references = if (kind == .Arguments) null else &work.references.view(References, if (kind == .Store) .store else .type_import),
            .targets = &.{ .owners = owners, .kinds = kinds },
            .stores = if (kind == .Store) &.{ .names = @ptrCast(&store_names), .first = work.sources.rx_end } else null,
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

        for (plan.entries) |row| {
            switch (kind) {
                .Arguments => try work.append(@ptrCast(@alignCast(row.node.ptr)), .{
                    .first = attribute(row.first),
                    .second = attribute(row.second.?),
                }),
                .TypeImport => try work.publishPlanned(row.imports.?),
                .Store => try work.publishDeclaration(@intCast(row.index.?), attribute(row.first), row.scope.?),
                .Field => unreachable,
            }
        }

        if (plan.failure) |failure| {
            const at = attribute(failure.at);

            switch (kind) {
                .TypeImport => return work.fail(at, failure.message),
                .Store => return work.fail(at.value_location, failure.message),
                .Arguments, .Field => unreachable,
            }
        }
    }
    pub inline fn attribute(bytes: []const u8) *const rx.ast.Attribute {
        std.debug.assert(bytes.len == @sizeOf(rx.ast.Attribute));

        return @ptrCast(@alignCast(bytes.ptr));
    }
    fn seedMatches(node: rx.ast.Node, kind: Kind) bool {
        return std.mem.eql(u8, node.name, switch (kind) {
            .Arguments => "Args",
            .TypeImport => "Type",
            .Store => "Store",
            .Field => "Field",
        });
    }
    pub fn seedAttributes(node: *const rx.ast.Node, kind: Kind) Attributes {
        const names: [2][]const u8 = switch (kind) {
            .Arguments => .{ "in", "out" },
            .Field => .{ "name", "value" },
            else => .{ "from", "as" },
        };

        var second = target.borrowAttribute(node.*, names[1]);

        if (kind == .Store) {
            for (node.attributes) |*item| if (std.mem.eql(u8, item.name, names[1])) {
                second = item;
            };
        }

        return .{ .first = target.borrowAttribute(node.*, names[0]).?, .second = second };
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
        var result: expressions.BindingStorage = .empty;

        if (comptime generated) {
            try appendGenerated(allocator, imports, types.kinds, &result);
        } else {
            for (imports) |alias| {
                if (valueKind(types.kinds[@backingInt(alias.type_id)])) {
                    try result.append(allocator, .{ .name = alias.name, .type_id = alias.type_id });
                }
            }
        }

        return expressions.BindingColumns.view(result.slice());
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
            try self.visible.ensureUnusedCapacity(self.value_allocator, result.visible.len);

            for (result.qualified) |row| self.types.appendAssumeCapacity(.{
                .name = try self.allocator.dupe(u8, row.name),
                .type_id = @fromBackingInt(row.id),
            });

            for (result.visible) |row| self.visible.appendAssumeCapacity(.{
                .name = try self.value_allocator.dupe(u8, row.name),
                .type_id = @fromBackingInt(row.id),
            });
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
    const entry = @import("generated_rx_publish_type_imports");
    const Export = zx.ir.Export;

    fn appendGenerated(allocator: std.mem.Allocator, exports: []const Export, kinds: []const u8, visible: *expressions.BindingStorage) std.mem.Allocator.Error!void {
        if (exports.len == 0) return;

        const rows = memory.borrowNamedRows("type_id", exports);
        var arena = std.heap.ArenaAllocator.init(allocator);

        defer arena.deinit();

        var buffer: [4096]u8 = undefined;
        var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());

        const result = entry.executeIn(scratch.allocator(), &.{
            .rows = @ptrCast(&rows),
            .length = rows.count,
            .kinds = kinds,
            .group = null,
            .alias = null,
        }) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.Overflow => return error.OutOfMemory,
            else => unreachable,
        };

        try visible.ensureUnusedCapacity(allocator, result.visible.len);

        for (result.visible) |row| {
            visible.appendAssumeCapacity(.{
                .name = row.name,
                .type_id = @fromBackingInt(row.id),
            });
        }
    }
};
