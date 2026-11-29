const std = @import("std");
const dsl = @import("dsl");
const schema = @import("schema.zig").builders;
const checks = @import("checks.zig");
const label = @import("schema.zig").label;

pub const Step = union(enum) {
    call: flow.Call.Data,
    task: flow.Task.Data,
    parallel: flow.Parallel.Data,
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
        .Task => .{ .task = try flow.Task.decode(allocator, input, reporter, context) },
        .Parallel => .{ .parallel = try flow.Parallel.decode(allocator, input, reporter, context) },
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

const generated = @import("rx_options").generated_rules;
const rule = if (generated) @import("generated_rx_execution_tag") else void;

pub const Tag = enum {
    Unknown,
    Module,
    Type,
    Args,
    Store,
    Import,
    Call,
    Task,
    Parallel,
    Switch,
    If,
    Else,
    Case,
    Default,
    Emit,
    Return,
    Route,
    Loop,
};

const Input = if (generated) std.meta.Child(rule.Input) else void;
pub const Scope = enum { Any, Body, Task, Parallel };

fn classify(name: []const u8, scope: @FieldType(Input, "scope")) rule.Output {
    var empty = std.heap.FixedBufferAllocator.init(&.{});

    return rule.executeValue(empty.allocator(), &.{ .name = name, .scope = scope }) catch unreachable;
}

pub fn admit(name: []const u8, scope: Scope) Tag {
    if (comptime generated) {
        const ScopeABI = @FieldType(Input, "scope");

        const selected = switch (scope) {
            inline else => |value| @field(ScopeABI, @tagName(value)),
        };

        return @fromBackingInt(@intCast(@backingInt(classify(name, selected))));
    }

    const tag = std.meta.stringToEnum(Tag, name) orelse return .Unknown;

    return switch (scope) {
        .Any => tag,
        .Parallel => switch (tag) {
            .Call, .Task => tag,
            else => .Unknown,
        },
        .Task, .Body => switch (tag) {
            .Call, .Parallel, .Switch, .If, .Loop, .Emit, .Return => tag,
            .Task => if (scope == .Body) tag else .Unknown,
            else => .Unknown,
        },
    };
}

fn admitIf(name: []const u8) Tag {
    if (comptime generated) return @fromBackingInt(@intCast(@backingInt(classify(name, .If))));
    if (std.mem.eql(u8, name, "Else")) return .Else;

    return admit(name, .Body);
}

const GatewayChild = enum { Unknown, Route, Group };

pub fn admitGateway(name: []const u8) GatewayChild {
    if (comptime generated) return switch (classify(name, .Gateway)) {
        .Route => .Route,
        .Group => .Group,
        else => .Unknown,
    };

    return std.meta.stringToEnum(GatewayChild, name) orelse .Unknown;
}

pub const flow = struct {
    pub const Type = label("Type", struct { from: []const u8, as: []const u8 }, schema.empty);
    pub const Args = label("Args", struct { in: []const u8, out: []const u8 }, schema.empty);
    pub const Field = label("Field", struct { name: []const u8, type: []const u8 }, schema.empty);
    pub const Import = label("Import", struct { from: []const u8 }, schema.empty);
    pub const Return = label("Return", struct { value: []const u8 }, schema.empty);
    pub const Emit = label("Emit", struct { event: []const u8, value: []const u8 }, schema.empty);

    pub const Call = label("Call", struct {
        @"fn": ?[]const u8 = null,
        module: ?[]const u8 = null,
        in: ?[]const u8 = null,
        setter: ?[]const u8 = null,
    }, schema.empty);

    pub const Task = label("Task", struct { name: []const u8, out: ?[]const u8 = null }, children(.Task));
    pub const Parallel = schema.element("Parallel", struct {}, children(.Parallel));
    pub const Loop = label("Loop", struct { on: []const u8 }, schema.sequence(.{Call}));
    pub const Case = label("Case", struct { value: []const u8 }, children(.Body));
    pub const Default = schema.element("Default", struct {}, children(.Body));
    pub const Else = schema.element("Else", struct {}, children(.Body));
    pub const StoreReference = @import("root.zig").store.StoreReference;
    const IfBase = schema.element("If", struct { on: []const u8 }, schema.list(IfChild, .{ .min = 1 }));

    const SwitchBase = schema.element("Switch", struct { on: []const u8 }, schema.list(schema.choice(.{
        .case = Case,
        .default = Default,
    }), .{ .min = 1 }));

    const ModuleBase = schema.element("Module", struct { @"fn": ?[]const u8 = null }, schema.list(schema.choice(.{
        .type = Type,
        .args = Args,
        .store = StoreReference,
        .import = Import,
        .call = Call,
        .task = Task,
        .parallel = Parallel,
        .@"switch" = Switch,
        .@"if" = If,
        .loop = Loop,
        .emit = Emit,
        .@"return" = Return,
    }), .{}));

    pub const If = dsl.refineAlloc(IfBase, checkIf);
    pub const Switch = dsl.refineAlloc(SwitchBase, checkSwitch);
    pub const Module = dsl.refineAlloc(ModuleBase, checkModule);

    fn checkIf(allocator: std.mem.Allocator, data: IfBase.Data, input: anytype, _: anytype, reporter: *dsl.Reporter) dsl.Error!void {
        const node = dsl.ast.view(input);

        try checks.validate("If", data.attributes, node, reporter);

        return checks.checkIf(allocator, node, reporter);
    }
    fn checkSwitch(allocator: std.mem.Allocator, data: SwitchBase.Data, input: anytype, _: anytype, reporter: *dsl.Reporter) dsl.Error!void {
        const node = dsl.ast.view(input);

        try checks.validate("Switch", data.attributes, node, reporter);

        return checks.checkSwitch(allocator, node, reporter);
    }
    fn checkModule(allocator: std.mem.Allocator, data: ModuleBase.Data, input: anytype, context: anytype, reporter: *dsl.Reporter) dsl.Error!void {
        const node = dsl.ast.view(input);

        try checks.validate("Module", data.attributes, node, reporter);

        if (data.attributes.@"fn" != null) return;
        try checks.checkCallSequence(allocator, node, context, reporter);

        return checks.checkModule(allocator, node, reporter);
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
