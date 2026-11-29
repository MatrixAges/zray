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
pub const batch_callees = generated and @bitSizeOf(usize) == 64 and @alignOf(usize) >= @alignOf(u64);
const CalleeInput = if (batch_callees) std.meta.Child(@import("generated_rx_mixed_callees").Input) else void;
const CalleeTargets = if (batch_callees) std.meta.Child(@FieldType(CalleeInput, "calls")) else void;
pub const CalleeKind = if (batch_callees) std.meta.Child(@FieldType(CalleeTargets, "kinds")) else enum(u8) { Source, AuthorizedSource, Compiled, NamedSource };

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
            const body = @import("prepare/invocation/host.zig");

            if (source.indexedFlow()) |flow| return body.prepareIndexed(self, flow);

            return body.prepareBorrowed(self, &source.node);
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

    pub const call = @import("prepare/invocation/host.zig").bind;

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
    const TypeImports = @import("type_imports.zig");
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
