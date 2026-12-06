const std = @import("std");
const frontend = @import("frontend");
const rx = @import("rx");
const zx = @import("zx");
pub const target = @import("call/target.zig");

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
        const input: rule.ValueInput = .{ .name = name, .task = task };

        const output = zx.columns.invoke(rule.executeCanonical, allocator, &input) catch |err| switch (@as(anyerror, err)) {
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
        const rule = zx.facade.Operation(@import("generated_rx_analysis_facade"), "RxResultNameNode", "rx_result_name_node");
        const LayoutField = @FieldType(rule.ValueInput, "layout");
        const layout_val = comptime rx.astLayout(zx.facade.DerefOne(LayoutField));
        var buffer: [2048]u8 = undefined;
        var scratch = std.heap.FixedBufferAllocator.init(&buffer);
        const out = rule.executeCanonical(scratch.allocator(), .{ .node = std.mem.asBytes(&node), .layout = rx.ptrOrVal(LayoutField, &layout_val) }) catch unreachable;

        return .{ .name = out.name, .attribute = @import("project/flow.zig").borrow(rx.ast.Attribute, out.attribute).* };
    }

    pub fn resolveCall(attribute: rx.ast.Attribute) Resolved {
        const function_target = std.mem.eql(u8, attribute.name, "fn");
        const rule = zx.facade.Operation(@import("generated_rx_analysis_facade"), "RxResultName", "rx_result_name");
        var buffer: [2048]u8 = undefined;
        var scratch = std.heap.FixedBufferAllocator.init(&buffer);
        const input: rule.ValueInput = .{ .reference = attribute.value, .function_target = function_target };
        const name = zx.columns.invoke(rule.executeCanonical, scratch.allocator(), &input) catch unreachable;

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
            return .{ .names = zx.columns.pointer(@FieldType(View, "names"), &self.names), .ids = zx.columns.pointer(@FieldType(View, "ids"), &self.ids) };
        }
    };
    pub fn linked(modules: @FieldType(frontend.AnalysisResult, "modules"), path: []const u8, name: []const u8) ?zx.ir.FunctionId {
        const entry = zx.facade.OperationWith(@import("generated_rx_analysis_facade"), "RxNamedRecord", "rx_named_record", .{ .wrap_out = true });
        const Input = entry.ValueInput;
        const MembersField = @FieldType(Input, "members");
        const paths = zx.memory.borrowTextColumn("path", modules);
        const members = MemberColumns.borrow(&.{ "reexports", "functions" }, modules);
        const members_view = members.view(zx.facade.DerefOne(MembersField));
        var buffer: [2048]u8 = undefined;
        var scratch = std.heap.FixedBufferAllocator.init(&buffer);

        const input: Input = .{
            .paths = zx.columns.pointer(@FieldType(Input, "paths"), &paths),
            .path = path,
            .members = rx.ptrOrVal(MembersField, &members_view),
            .name = name,
        };

        const id = entry.executeCanonical(scratch.allocator(), input) catch unreachable;

        return if (id) |value| @fromBackingInt(value) else null;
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
        const Input = entry.ValueInput;
        const SigOptChild = @typeInfo(@FieldType(Input, "signatures")).optional.child;
        const SigVal = zx.facade.DerefOne(SigOptChild);
        const sig_val: SigVal = if (signed) .{ .stores = zx.columns.pointer(@FieldType(SigVal, "stores"), &stores), .callable = @backingInt(std.meta.Elem(Members).Kind.callable) } else undefined;

        const input: Input = .{
            .calls = zx.columns.pointer(@FieldType(Input, "calls"), &requests),
            .paths = zx.columns.pointer(@FieldType(Input, "paths"), &paths),
            .path = path,
            .names = zx.columns.pointer(@FieldType(Input, "names"), members.column("names")),
            .values = zx.columns.pointer(@FieldType(Input, "values"), members.column("values")),
            .signatures = if (signed) rx.ptrOrVal(SigOptChild, &sig_val) else null,
        };

        const result = entry.executeCanonical(scratch.allocator(), input) catch unreachable;

        return .{ .default_call = result.default_call, .rejected = result.rejected };
    }
};
