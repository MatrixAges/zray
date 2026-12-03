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
        const rule = zx.facade.Operation(@import("generated_rx_analysis_facade"), "RxResultBinding", "rx_result_binding");
        const input: std.meta.Child(rule.Input) = .{ .name = name, .task = task };

        const output = zx.columns.invoke(rule.executeIn, allocator, &input) catch |err| switch (@as(anyerror, err)) {
            error.InvalidUtf8 => return .invalid,
            error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
            else => unreachable,
        };

        return if (output.issue) |issue| switch (issue) {
            .Invalid => .invalid,
            .Reserved => .reserved,
        } else .{ .name = output.path };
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
        const rule = zx.facade.Operation(@import("generated_rx_analysis_facade"), "RxResultName", "rx_result_name");
        var buffer: [2048]u8 = undefined;
        var scratch = std.heap.FixedBufferAllocator.init(&buffer);
        const input: std.meta.Child(rule.Input) = .{ .reference = attribute.value, .function_target = function_target };
        const name = zx.columns.invoke(rule.executeIn, scratch.allocator(), &input) catch unreachable;

        return .{ .name = name, .attribute = attribute };
    }
};

pub const named = struct {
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

    pub fn linked(modules: @FieldType(frontend.AnalysisResult, "modules"), path: []const u8, name: []const u8) ?zx.ir.FunctionId {
        const entry = zx.facade.OperationWith(@import("generated_rx_analysis_facade"), "RxNamedRecord", "rx_named_record", .{ .wrap_out = true });
        const Input = std.meta.Child(entry.Input);
        const paths = zx.memory.borrowTextColumn("path", modules);
        const members = MemberColumns.borrow(&.{ "reexports", "functions" }, modules);
        var buffer: [2048]u8 = undefined;
        var scratch = std.heap.FixedBufferAllocator.init(&buffer);

        const input: std.meta.Child(entry.Input) = .{
            .paths = @ptrCast(&paths),
            .path = path,
            .members = &members.view(std.meta.Child(@FieldType(Input, "members"))),
            .name = name,
        };

        const id = entry.executeIn(scratch.allocator(), &input) catch unreachable;

        return if (id) |value| @fromBackingInt(value) else null;
    }
    pub fn memberId(members: []const frontend.project.FunctionImport, name: []const u8) ?zx.ir.FunctionId {
        const row = position("name", members, name) orelse return null;

        return members[row].id;
    }

    const Check = struct { rejected: ?u64 = null, default_call: bool = false };

    pub fn inspect(calls: anytype, modules: anytype, path: []const u8) Check {
        if (calls.len == 0) return .{};

        const entry = zx.facade.Operation(@import("generated_rx_analysis_facade"), "RxNamedRequests", "rx_named_requests");
        const signed = @hasField(std.meta.Elem(@TypeOf(modules)), "signature");
        const member_path: []const []const u8 = if (signed) &.{ "signature", "members" } else &.{ "reexports", "functions" };
        const paths = zx.memory.borrowTextColumn("path", modules);
        const members = zx.memory.borrowListFields(member_path, .{ .names = "name", .values = if (signed) "kind" else "id" }, modules);
        const requests = zx.memory.borrowReadColumn(?[]const u8, "member", calls);
        const stores = if (signed) zx.memory.borrowListPath(bool, member_path, &.{"has_store"}, modules) else {};
        var buffer: [2048]u8 = undefined;
        var scratch = std.heap.FixedBufferAllocator.init(&buffer);

        const input: std.meta.Child(entry.Input) = .{
            .calls = @ptrCast(&requests),
            .paths = @ptrCast(&paths),
            .path = path,
            .names = @ptrCast(members.column("names")),
            .values = @ptrCast(members.column("values")),
            .signatures = if (signed) &.{ .stores = @ptrCast(&stores), .callable = @backingInt(std.meta.Elem(Members).Kind.callable) } else null,
        };

        const result = entry.executeIn(scratch.allocator(), &input) catch unreachable;

        return .{ .default_call = result.default_call, .rejected = result.rejected };
    }
    fn position(comptime field: []const u8, rows: anytype, name: []const u8) ?usize {
        const entry = zx.facade.OperationWith(@import("generated_rx_analysis_facade"), "RxNamedPosition", "rx_named_position", .{ .wrap_out = true });
        const names = zx.memory.borrowTextColumn(field, rows);
        var buffer: [2048]u8 = undefined;
        var scratch = std.heap.FixedBufferAllocator.init(&buffer);

        const input: std.meta.Child(entry.Input) = .{
            .names = &.{ .rows = @ptrCast(&names), .length = rows.len, .default_name = null },
            .name = name,
        };

        const row = entry.executeIn(scratch.allocator(), &input) catch unreachable;

        return if (row) |index| @intCast(index) else null;
    }
};
