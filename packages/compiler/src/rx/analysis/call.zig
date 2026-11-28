const std = @import("std");
const frontend = @import("frontend");
const rx = @import("rx");
const zx = @import("zx");
const expression = @import("expression.zig");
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
    const Signatures = @import("project/signatures.zig").SignatureIndex;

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
            const selected = named.signatureSeed(signature.members, name);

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

pub const result_name = struct {
    pub const Resolved = struct { name: []const u8, attribute: rx.ast.Attribute };
    pub const Binding = union(enum) { name: []const u8, invalid, reserved };

    pub fn bind(allocator: std.mem.Allocator, name: []const u8, task: bool) std.mem.Allocator.Error!Binding {
        if (comptime @import("rx_options").generated_graph) {
            const rule = @import("generated_rx_result_binding");
            const input: std.meta.Child(rule.Input) = .{ .name = name, .task = task };

            const output = zx.columns.invoke(rule.executeValue, allocator, &input) catch |err| switch (@as(anyerror, err)) {
                error.InvalidUtf8 => return .invalid,
                error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
                else => unreachable,
            };

            return if (output.issue) |issue| switch (issue) {
                .Invalid => .invalid,
                .Reserved => .reserved,
            } else .{ .name = output.path };
        }

        if (!@import("frontend").binding_path.valid(name) or std.mem.indexOfScalar(u8, name, '.') != null) return .invalid;
        if (!task and std.mem.eql(u8, name, "task")) return .reserved;

        return .{ .name = try std.fmt.allocPrint(allocator, "{s}.{s}", .{ if (task) "$ctx.task" else "$ctx", name }) };
    }
    pub fn resolve(node: rx.ast.Node) Resolved {
        if (std.mem.eql(u8, node.name, "Task")) {
            const attribute = target.attribute(node, "name");

            return .{ .name = attribute.value, .attribute = attribute };
        }

        return resolveCall(target.optionalAttribute(node, "fn") orelse target.attribute(node, "module"));
    }

    pub fn resolveCall(attribute: rx.ast.Attribute) Resolved {
        const function_target = std.mem.eql(u8, attribute.name, "fn");

        if (comptime @import("rx_options").generated_graph) {
            const rule = @import("generated_rx_result_name");
            var empty = std.heap.FixedBufferAllocator.init(&.{});
            const input: std.meta.Child(rule.Input) = .{ .reference = attribute.value, .function_target = function_target };
            const name = zx.columns.invoke(rule.executeValue, empty.allocator(), &input) catch unreachable;

            return .{ .name = name, .attribute = attribute };
        }

        const file = seed(attribute.value);
        const name = if (function_target) @import("frontend").project.module_path.callMember(file) orelse file else file;

        return .{ .name = name, .attribute = attribute };
    }
    fn seed(value: []const u8) []const u8 {
        const separator = std.mem.lastIndexOfAny(u8, value, "/\\");
        var name = value[if (separator) |index| index + 1 else 0..];

        for ([_][]const u8{ ".zx", ".rx", ".zig" }) |suffix| {
            if (std.mem.endsWith(u8, name, suffix)) {
                name = name[0 .. name.len - suffix.len];

                break;
            }
        }

        return name;
    }
};

pub const named = struct {
    const generated = @import("rx_options").generated_graph;
    const Signature = @FieldType(frontend.project.signature_project.Module, "signature");
    const Members = @FieldType(Signature, "members");

    pub const MemberColumns = struct {
        names: zx.memory.ListColumn,
        ids: zx.memory.ListColumn,
        pub fn borrow(comptime path: []const []const u8, records: anytype) MemberColumns {
            return .{
                .names = zx.memory.borrowListPath([]const u8, path, &.{"name"}, records),
                .ids = zx.memory.borrowListPath(?u32, path, &.{"id"}, records),
            };
        }

        pub fn view(self: *const MemberColumns, comptime View: type) View {
            return .{ .names = @ptrCast(&self.names), .ids = @ptrCast(&self.ids) };
        }
    };
    const Selection = struct { row: ?u64, has_store: bool };

    pub fn signatureSeed(members: Members, name: []const u8) Selection {
        const row = position("name", members, name) orelse return .{ .row = null, .has_store = false };
        const member = members[row];

        return .{ .row = if (member.kind == .callable) row else null, .has_store = member.has_store };
    }
    pub fn linked(modules: @FieldType(frontend.AnalysisResult, "modules"), path: []const u8, name: []const u8) ?zx.ir.FunctionId {
        if (comptime generated) {
            const entry = @import("generated_rx_named_record");
            const Input = std.meta.Child(entry.Input);
            const paths = zx.memory.borrowTextColumn("path", modules);
            const members = MemberColumns.borrow(&.{ "reexports", "functions" }, modules);
            var buffer: [512]u8 = undefined;
            var empty = std.heap.FixedBufferAllocator.init(&buffer);

            const input: std.meta.Child(entry.Input) = .{
                .paths = &.{ .rows = @ptrCast(&paths), .length = modules.len, .default_name = null },
                .path = path,
                .members = &members.view(std.meta.Child(@FieldType(Input, "members"))),
                .name = name,
            };

            const id = entry.executeIn(empty.allocator(), &input) catch unreachable;

            return if (id) |value| @fromBackingInt(value) else null;
        }

        const row = position("path", modules, path) orelse return null;

        return memberId(modules[row].reexports.functions, name);
    }
    pub fn memberId(members: []const frontend.project.FunctionImport, name: []const u8) ?zx.ir.FunctionId {
        const row = position("name", members, name) orelse return null;

        return members[row].id;
    }

    const Check = struct { rejected: ?u64 = null, default_call: bool = false };

    pub fn inspect(calls: anytype, modules: anytype, path: []const u8) Check {
        if (calls.len == 0) return .{};

        const signed = @hasField(std.meta.Elem(@TypeOf(modules)), "signature");
        const Source = if (signed) Members else []const frontend.project.FunctionImport;
        const row = position("path", modules, path);
        const members: Source = if (row) |index| if (signed) modules[index].signature.members else modules[index].reexports.functions else &.{};

        if (comptime generated) {
            const entry = @import("generated_rx_named_requests");
            const names = zx.memory.borrowTextColumn("name", members);
            const requests = zx.memory.borrowReadColumn(?[]const u8, "member", calls);
            const kinds = if (signed) zx.memory.borrowReadColumn(std.meta.Elem(Members).Kind, "kind", members) else {};
            const stores = if (signed) zx.memory.borrowReadColumn(bool, "has_store", members) else {};
            const ids = if (signed) {} else zx.memory.borrowOptionalU32Column("id", members);
            var buffer: [512]u8 = undefined;
            var scratch = std.heap.FixedBufferAllocator.init(&buffer);

            const input: std.meta.Child(entry.Input) = .{
                .calls = @ptrCast(&requests),
                .count = calls.len,
                .names = &.{ .rows = @ptrCast(&names), .length = members.len, .default_name = null },
                .signature = if (signed and row != null) &.{ .kinds = @ptrCast(&kinds), .stores = @ptrCast(&stores), .callable = @backingInt(std.meta.Elem(Members).Kind.callable) } else null,
                .ids = if (!signed and row != null) @ptrCast(&ids) else null,
            };

            const result = entry.executeIn(scratch.allocator(), &input) catch unreachable;

            return .{ .default_call = result.default_call, .rejected = result.rejected };
        }

        var result: Check = .{};

        for (calls, 0..) |call, index| {
            const name = call.member orelse {
                result.default_call = true;

                continue;
            };

            if (row == null) continue;

            const valid = if (signed) valid: {
                const selected = signatureSeed(members, name);

                break :valid selected.row != null and !selected.has_store;
            } else memberId(members, name) != null;

            if (!valid) {
                result.rejected = index;

                break;
            }
        }

        return result;
    }
    fn position(comptime field: []const u8, rows: anytype, name: []const u8) ?usize {
        if (comptime generated) {
            const entry = @import("generated_rx_named_position");
            const names = zx.memory.borrowTextColumn(field, rows);
            var buffer: [512]u8 = undefined;
            var scratch = std.heap.FixedBufferAllocator.init(&buffer);

            const input: std.meta.Child(entry.Input) = .{
                .names = &.{ .rows = @ptrCast(&names), .length = rows.len, .default_name = null },
                .name = name,
            };

            const row = entry.executeIn(scratch.allocator(), &input) catch unreachable;

            return if (row) |index| @intCast(index) else null;
        }

        for (rows, 0..) |*row, index| {
            if (std.mem.eql(u8, @field(row, field), name)) return index;
        }

        return null;
    }
};
