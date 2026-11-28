const std = @import("std");
const frontend = @import("frontend");
const rx = @import("rx");
const zx = @import("zx");
const expression = @import("expression.zig");
pub const named = @import("call/named.zig");
pub const target = @import("call/target.zig");

pub const Options = struct {
    target: target.Options,
    bindings: []const frontend.expressions.Binding = &.{},
};

pub const Invocation = struct {
    callee: zx.ir.Program,
    argument: zx.ir.Program,
    nominal_types: @FieldType(frontend.AnalysisResult, "nominal_types"),
    store_initializers: @FieldType(frontend.AnalysisResult, "store_initializers") = &.{},
};

pub const Value = union(enum) { invocation: Invocation, diagnostic: target.Diagnostic };

pub const Result = struct {
    arena: std.heap.ArenaAllocator,
    value: Value,
    pub fn deinit(self: *Result) void {
        self.arena.deinit();

        self.* = undefined;
    }
};

pub fn link(allocator: std.mem.Allocator, options: Options) std.mem.Allocator.Error!Result {
    var arena = std.heap.ArenaAllocator.init(allocator);

    errdefer arena.deinit();

    const value = try linkIn(arena.allocator(), options);

    return .{ .arena = arena, .value = value };
}

fn linkIn(allocator: std.mem.Allocator, options: Options) std.mem.Allocator.Error!Value {
    const config = options.target;
    const type_count = if (config.project.context.types.count() == 0) std.enums.values(zx.ir.Scalar).len else config.project.context.types.count();

    for (options.bindings) |binding| {
        if (@backingInt(binding.type_id) >= type_count) {
            const failed = try target.failure(allocator, .{ .path = config.owner, .location = config.call.location, .code = "contract", .message = "call bindings must reference the supplied type table" });

            return .{ .diagnostic = failed.diagnostic };
        }
    }

    const loaded = try target.load(allocator, config);

    if (loaded.value == .diagnostic) return .{ .diagnostic = loaded.value.diagnostic };

    var callee = loaded.value.function.program;

    if (target.optionalAttribute(config.call, "in") == null) {
        const void_type: zx.ir.TypeId = @fromBackingInt(@intCast(@backingInt(zx.ir.Scalar.void)));

        if (callee.input_type != void_type) {
            const failed = try target.failure(allocator, .{ .path = config.owner, .location = config.call.location, .code = "type_mismatch", .message = "Call.module requires in when its Input is not void" });

            return .{ .diagnostic = failed.diagnostic };
        }

        var argument = try unit(allocator, config.owner, callee.types, config.call.location);

        argument.native_modules = callee.native_modules;

        return .{ .invocation = .{ .callee = callee, .argument = argument, .nominal_types = loaded.value.function.nominal_types, .store_initializers = loaded.value.function.store_initializers } };
    }

    const compiled = try expression.compile(allocator, config.owner, target.attribute(config.call, "in"), .{ .types = callee.types, .native_modules = callee.native_modules, .bindings = options.bindings, .expected = callee.input_type });

    if (compiled.value == .diagnostic) {
        const issue = compiled.value.diagnostic;
        const failed = try target.failure(allocator, .{ .path = config.owner, .location = issue.location, .code = @tagName(issue.issue.code), .message = issue.issue.message });

        return .{ .diagnostic = failed.diagnostic };
    }

    var argument = compiled.value.ir;

    callee.types = argument.types;
    argument.native_modules = callee.native_modules;

    return .{ .invocation = .{ .callee = callee, .argument = argument, .nominal_types = loaded.value.function.nominal_types, .store_initializers = loaded.value.function.store_initializers } };
}

pub const SeedAdmission = struct {
    const Signatures = @import("project/references/signatures.zig");

    pub const Input = struct {
        target: enum { Source, Compiled, Native },
        owner: usize,
        reference: []const u8,
        named: bool,
        declared_setter: bool,
        setter: bool,
        ambient_store: bool,
    };
    pub const Route = enum { Source, AuthorizedSource, NamedSource, NamedSetter, NamedTarget, Compiled, Native, Denied };
    pub const Callee = enum { Unused, Module, Function, NamedFunction, MissingModule, InvalidNamedTarget, NamedStore, MissingNamedFunction, MissingSignature, MissingForward, SetterOnForward, TypeOnly, MissingStore };
    const Plan = struct { callee: Callee, module: ?u64 = null, signature: ?u64 = null, member: ?u64 = null };

    pub fn seed(input: Input) Route {
        if (input.named) {
            if (input.target != .Source) return .NamedTarget;

            return if (input.setter) .NamedSetter else .NamedSource;
        }

        return switch (input.target) {
            .Source => if (input.setter) .AuthorizedSource else .Source,
            .Compiled => if (input.declared_setter == input.setter and !input.ambient_store) .Compiled else .Denied,
            .Native => .Native,
        };
    }

    pub fn seedCallee(signatures: Signatures, route: Route, input: Input, name: []const u8) Plan {
        switch (route) {
            .Source, .AuthorizedSource, .NamedSource => {},
            else => return .{ .callee = .Unused },
        }

        const row = switch (signatures.graph.sources.at(input.owner)) {
            .rx => |module| return if (input.named) .{ .callee = .InvalidNamedTarget } else .{ .callee = .Module, .module = module },
            .store => return .{ .callee = if (input.named) .InvalidNamedTarget else .MissingModule },
            .zx => |source| Signatures.indexAt(signatures.indices, source) orelse return .{ .callee = .MissingSignature },
        };

        const signature = signatures.modules[row].signature;

        if (input.named) {
            const selected = @import("call/named.zig").signatureSeed(signature.members, name);

            if (selected.has_store) return .{ .callee = .NamedStore };

            return .{ .callee = if (selected.row == null) .MissingNamedFunction else .NamedFunction, .signature = row, .member = selected.row };
        }

        const forward = if (signatures.forwards.len != 0) signatures.forwards[row] else 0;

        if (forward != 0) {
            if (input.setter) return .{ .callee = .SetterOnForward };
            if (forward == std.math.maxInt(u64)) return .{ .callee = .MissingForward };

            return .{ .callee = .Module, .module = forward - 1 };
        }

        if (signature.type_only) return .{ .callee = .TypeOnly };
        if (input.setter and !signature.has_store) return .{ .callee = .MissingStore };

        return .{ .callee = .Function, .signature = row };
    }
};

pub fn unit(allocator: std.mem.Allocator, owner: []const u8, types: zx.ir.TypeTable, location: rx.ast.Location) std.mem.Allocator.Error!zx.ir.Program {
    const void_type: zx.ir.TypeId = @fromBackingInt(@intCast(@backingInt(zx.ir.Scalar.void)));
    const span = zx.Span{ .start = location.offset, .end = location.offset };

    return .{
        .file_name = try allocator.dupe(u8, owner),
        .types = types,
        .input_type = void_type,
        .output_type = void_type,
        .symbols = try zx.ir.SymbolTable.fromValues(allocator, &.{.{ .name = "$in", .type_id = void_type, .span = span }}),
        .expressions = try zx.ir.ExpressionTable.fromValues(allocator, &.{.{ .type_id = void_type, .span = span, .value = .unit }}),
        .body = try zx.ir.ControlBody.fromValues(allocator, &.{.{ .result = @fromBackingInt(@intCast(0)) }}),
    };
}
