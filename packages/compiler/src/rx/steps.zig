const std = @import("std");
const dsl = @import("dsl");
const schema = @import("schema.zig").builders;
const flow = @import("flow.zig");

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

            return switch (admit(node.name(), scope)) {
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
    };
}

const generated = @import("rx_options").generated_rules;
const rule = if (generated) @import("generated_rx_execution_tag") else void;

pub const Tag = if (generated) rule.Output else enum {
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
pub const Scope = if (generated) @FieldType(Input, "scope") else enum { Any, Body, Task, Parallel };

pub fn admit(name: []const u8, scope: Scope) Tag {
    if (comptime generated) {
        var empty = std.heap.FixedBufferAllocator.init(&.{});

        return rule.executeValue(empty.allocator(), &.{ .name = name, .scope = scope }) catch unreachable;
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
