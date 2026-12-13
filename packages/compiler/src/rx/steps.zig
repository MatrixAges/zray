const std = @import("std");
const zx = @import("zx");
const dsl = @import("dsl");
const rx_schema = @import("schema.zig");
const schema = rx_schema.builders;
const label = rx_schema.label;

pub const Step = union(enum) {
    call: flow.Call.Data,
    dispatch: flow.Dispatch.Data,
    provider: flow.Provider.Data,
    task: flow.Task.Data,
    parallel: flow.Parallel.Data,
    transaction: flow.Transaction.Data,
    @"switch": flow.Switch.Data,
    @"if": flow.If.Data,
    loop: flow.Loop.Data,
    emit: flow.Emit.Data,
    @"return": flow.Return.Data,
};

pub fn children(comptime scope: Scope) type {
    return schema.list(child(scope), .{ .min = 1 });
}

pub fn child(comptime scope: Scope) type {
    return struct {
        pub const Data = Step;

        pub fn decode(allocator: std.mem.Allocator, input: anytype, reporter: *dsl.Reporter, context: anytype) dsl.Error!Data {
            const node = dsl.ast.view(input);

            return decodeStep(admit(node.name(), scope), allocator, input, reporter, context);
        }
    };
}

fn decodeStep(tag: Tag, allocator: std.mem.Allocator, input: anytype, reporter: *dsl.Reporter, context: anytype) dsl.Error!Step {
    const node = dsl.ast.view(input);

    return switch (tag) {
        .Call => .{ .call = try flow.Call.decode(allocator, input, reporter, context) },
        .Dispatch => .{ .dispatch = try flow.Dispatch.decode(allocator, input, reporter, context) },
        .Provider => .{ .provider = try flow.Provider.decode(allocator, input, reporter, context) },
        .Task => .{ .task = try flow.Task.decode(allocator, input, reporter, context) },
        .Parallel => .{ .parallel = try flow.Parallel.decode(allocator, input, reporter, context) },
        .Transaction => .{ .transaction = try flow.Transaction.decode(allocator, input, reporter, context) },
        .Switch => .{ .@"switch" = try flow.Switch.decode(allocator, input, reporter, context) },
        .Loop => .{ .loop = try flow.Loop.decode(allocator, input, reporter, context) },
        .If => .{ .@"if" = try flow.If.decode(allocator, input, reporter, context) },
        .Emit => .{ .emit = try flow.Emit.decode(allocator, input, reporter, context) },
        .Return => .{ .@"return" = try flow.Return.decode(allocator, input, reporter, context) },
        else => reporter.fail(.{
            .code = .unexpected_element,
            .location = node.location(),
            .element = node.name(),
            .message = "Element is not allowed in this RX execution scope",
        }),
    };
}

const rule = zx.facade.Operation(@import("generated_rx_facade"), "RxExecutionTag", "rx_execution_tag");
pub const Tag = rule.ValueOutput;
const Input = rule.ValueInput;
pub const Scope = enum { Any, Body, Task, Parallel, Transaction };

fn classify(name: []const u8, scope: @FieldType(Input, "scope")) Tag {
    var buffer: [512]u8 = undefined;
    var scratch = std.heap.FixedBufferAllocator.init(&buffer);

    return rule.executeCanonical(scratch.allocator(), .{ .name = name, .scope = scope }) catch unreachable;
}

pub fn admit(name: []const u8, scope: Scope) Tag {
    const ScopeABI = @FieldType(Input, "scope");

    const selected = switch (scope) {
        inline else => |value| @field(ScopeABI, @tagName(value)),
    };

    return classify(name, selected);
}

fn admitIf(name: []const u8) Tag {
    return classify(name, .If);
}

const GatewayChild = enum { Unknown, Route, Group };

pub fn admitGateway(name: []const u8) GatewayChild {
    return switch (classify(name, .Gateway)) {
        .Route => .Route,
        .Group => .Group,
        else => .Unknown,
    };
}

pub const flow = struct {
    pub const Type = label("Type", struct { from: []const u8, as: []const u8 }, schema.empty);
    pub const Args = schema.element("Args", struct { in: []const u8, out: []const u8 }, schema.empty);
    pub const Import = schema.element("Import", struct { from: []const u8 }, schema.empty);
    pub const Return = schema.element("Return", struct { value: []const u8 }, schema.empty);
    pub const Emit = schema.element("Emit", struct { event: []const u8, value: []const u8 }, schema.empty);

    pub const Call = schema.element("Call", struct {
        @"fn": ?[]const u8 = null,
        module: ?[]const u8 = null,
        in: ?[]const u8 = null,
        setter: ?[]const u8 = null,
    }, schema.empty);

    pub const Dispatch = schema.element("Dispatch", struct {
        action: []const u8,
        payload: ?[]const u8 = null,
    }, schema.empty);

    pub const Provider = schema.element("Provider", struct {
        context: ?[]const u8 = null,
        value: ?[]const u8 = null,
        capability: ?[]const u8 = null,
        with: ?[]const u8 = null,
        state: ?[]const u8 = null,
    }, schema.empty);

    pub const Task = schema.element("Task", struct { name: []const u8, out: ?[]const u8 = null }, children(.Task));
    pub const Parallel = schema.element("Parallel", struct {}, children(.Parallel));
    pub const Transaction = schema.element("Transaction", struct {}, children(.Transaction));
    pub const Loop = schema.element("Loop", struct { on: []const u8 }, schema.sequence(.{Call}));
    pub const Case = schema.element("Case", struct { value: []const u8 }, children(.Body));
    pub const Default = schema.element("Default", struct {}, children(.Body));
    pub const Else = schema.element("Else", struct {}, children(.Body));
    pub const StoreReference = @import("root.zig").store.StoreReference;
    pub const StateReference = @import("root.zig").store.StateReference;
    pub const If = schema.element("If", struct { on: []const u8 }, schema.list(IfChild, .{ .min = 1 }));

    pub const Switch = schema.element("Switch", struct { on: []const u8 }, schema.list(schema.choice(.{
        .case = Case,
        .default = Default,
    }), .{ .min = 1 }));

    const ModuleBase = schema.element("Module", struct { @"fn": ?[]const u8 = null }, schema.list(schema.choice(.{
        .type = Type,
        .args = Args,
        .store = StoreReference,
        .state = StateReference,
        .import = Import,
        .call = Call,
        .dispatch = Dispatch,
        .provider = Provider,
        .task = Task,
        .parallel = Parallel,
        .transaction = Transaction,
        .@"switch" = Switch,
        .@"if" = If,
        .loop = Loop,
        .emit = Emit,
        .@"return" = Return,
    }), .{}));

    pub const Module = dsl.refineAlloc(ModuleBase, checkModule);

    fn checkCallSequence(allocator: std.mem.Allocator, parent: anytype, context: anytype, reporter: *dsl.Reporter) dsl.Error!void {
        if (comptime @TypeOf(context) == ?@import("frontend").xml_references.Sequence) {
            if (context) |sequence| {
                if (sequence.missing) |missing| return reporter.fail(.{ .code = .missing_attribute, .location = missing.location, .element = "Call", .attribute = "in", .message = "Call.fn needs in or a preceding output in the same sequence" });

                return;
            }
        }

        if (parent.childCount() == 0) return;

        const found = try rx_schema.Tree.run(zx.facade.OperationWith(@import("generated_rx_facade"), "RxCallInputTree", "rx_call_input_tree", .{ .wrap_out = true }), allocator, parent) orelse return;

        return reporter.fail(.{ .code = .missing_attribute, .location = rx_schema.Tree.location(parent, found), .element = "Call", .attribute = "in", .message = found.message });
    }
    fn checkModule(allocator: std.mem.Allocator, data: ModuleBase.Data, input: anytype, context: anytype, reporter: *dsl.Reporter) dsl.Error!void {
        const node = dsl.ast.view(input);

        try rx_schema.validateAttributes(node, false, reporter);

        if (data.attributes.@"fn" != null) return;
        try checkCallSequence(allocator, node, context, reporter);
        if (node.childCount() == 0) return;

        const finding = try rx_schema.Tree.run(zx.facade.OperationWith(@import("generated_rx_facade"), "RxValidateTree", "rx_validate_tree", .{ .wrap_out = true }), allocator, node) orelse return;

        return rx_schema.reportFinding(rx_schema.Tree.at(node, finding), finding, reporter);
    }
    const IfChild = struct {
        pub const Data = union(enum) { step: Step, @"else": Else.Data };

        pub fn decode(allocator: std.mem.Allocator, input: anytype, reporter: *dsl.Reporter, context: anytype) dsl.Error!Data {
            const node = dsl.ast.view(input);
            const tag = admitIf(node.name());

            if (tag == .Else) return .{ .@"else" = try Else.decode(allocator, input, reporter, context) };

            return .{ .step = try decodeStep(tag, allocator, input, reporter, context) };
        }
    };
};
