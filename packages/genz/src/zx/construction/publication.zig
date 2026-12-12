const std = @import("std");
const zx = @import("zx");
const Lower = @import("../lower.zig");
const blocks = @import("../../node/blocks.zig");
const node = @import("../../node.zig");
const view = @import("../../node/view.zig");
const dense = @import("../../node/import_payloads.zig").Dense;
const payloads = @import("../../node/import_payloads.zig");
const plain = @import("../../node/import_payloads.zig").Plain;
const Ast = @import("execution_abi").layouts.@"zig:ast_rows";
const AstNative = @import("execution_abi").native.@"zig:ast_rows";
const borrow = Lower.borrowFrame;

pub const Writer = struct {
    sink: *Lower,
    positions: [6][]const u8,
    capture: ?Ast.AstCapture,
    pub fn init(lowering: *Lower) Writer {
        const nodes = lowering.builder.nodes;

        return .{
            .sink = lowering,
            .positions = .{
                std.mem.asBytes(&nodes.expressions.tags.items.len),
                std.mem.asBytes(&nodes.statements.tags.items.len),
                std.mem.asBytes(&nodes.field_columns.fields.name.values.items.len),
                std.mem.asBytes(&nodes.declaration_rows.tags.items.len),
                std.mem.asBytes(&nodes.arm_columns.fields.value.values.items.len),
                std.mem.asBytes(&lowering.serial),
            },
            .capture = if (lowering.capture) |capture| .{
                .name = capture.name,
                .label = capture.label,
                .failure = @backingInt(capture.failure),
            } else null,
        };
    }

    pub fn bind(self: *const Writer) Ast.AstWriter {
        return .{
            .sink = @ptrCast(self.sink),
            .positions = &self.positions,
            .capture = if (self.capture) |*capture| zx.facade.ref(@FieldType(Ast.AstWriter, "capture"), capture) else null,
        };
    }
};

pub inline fn snapshot(comptime Origin: type, self: *const Lower) Origin {
    const capture_val: zx.facade.DerefOptionalField(Origin, "capture") = if (self.capture) |value| .{
        .name = value.name,
        .label = value.label,
        .failure = @backingInt(value.failure),
    } else undefined;

    return .{
        .expression_base = @intCast(self.builder.nodes.expressions.tags.items.len),
        .statement_base = @intCast(self.builder.nodes.statements.tags.items.len),
        .field_base = @intCast(self.builder.nodes.field_columns.count()),
        .serial = self.serial,
        .capture = if (self.capture != null) zx.facade.ref(@FieldType(Origin, "capture"), &capture_val) else null,
    };
}

pub fn onlyOom(comptime name: []const u8, err: Lower.Error) std.mem.Allocator.Error {
    return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.InternalOverflow => std.debug.panic("internal integer overflow (compiler bug) in execution hook {s}", .{name}),
    };
}

pub fn publishAstRows(writer: AstNative.AstWriter, publication: AstNative.AstPublication) std.mem.Allocator.Error![]const u8 {
    return publishAstRowsImpl(writer, publication) catch |err| return onlyOom("publishAstRows", err);
}

fn publishAstRowsImpl(writer: AstNative.AstWriter, publication: AstNative.AstPublication) Lower.Error![]const u8 {
    const self = borrow(writer.sink);
    var name: []const u8 = &.{};

    if (publication.function_request) |request| {
        const facade = @import("generated_requests_facade");
        const Request = @typeInfo(@TypeOf(facade.executeState)).@"fn".param_types[1].?;
        const Push = @typeInfo(@FieldType(Request, "function_requests_push")).optional.child;

        const result = facade.executeState(self.allocator, zx.columns.zeroInit(Request, .{
            .op = .FunctionRequestsPush,
            .state = self.function_requests.*,
            .function_requests_push = Push{ .id = request.id, .variant = @fromBackingInt(@intCast(request.variant)) },
        })) catch |err| return failure(err);

        self.function_requests.* = result.state;
    }

    if (publication.expression_binding) |binding| {
        try self.cache.put(self.allocator, @fromBackingInt(binding.id), @fromBackingInt(binding.value));
    }

    if (publication.scoped_bindings) |keys| {
        const active = self.scoped_bindings.?;

        if (keys.len == 0) self.cache.removeKeys(active.*);

        active.* = keys;
    }

    if (publication.module_declarations) |batch| {
        switch (batch.borrow_text) {
            inline else => |borrow_text| self.module_output.?.appendColumns(self.allocator, &batch.rows, borrow_text) catch |err| return failure(err),
        }
    }

    if (publication.module_span) |output| {
        if (output.uses_allocator) |uses_allocator| self.uses_allocator = uses_allocator;

        const span = unpackSpan(output.span);

        try self.module_output.?.spans.append(.{ .start = span.start, .len = span.len });
    }

    if (publication.iteration_spans) |fragment| {
        const sequence = self.iteration_spans.?;

        for (fragment.parts) |part| try sequence.append(unpackSpan(part));
        try sequence.append(unpackSpan(fragment.last));
    }

    if (publication.span) |range| {
        try blocks.appendSpans(self.allocator, self.builder.nodes, range);
    }

    if (publication.expression) |rows| {
        if (rows.arms) |arms| {
            plain.appendArms(self.allocator, &self.builder.nodes.arm_columns, &arms) catch |err| return failure(err);
        }

        if (rows.forms) |forms| {
            const source = view.join(rows.source, forms);

            try appendExpression(self, &source, rows.details, rows.ownership);
        } else try appendExpression(self, &rows.source, rows.details, rows.ownership);
    }

    if (publication.statement) |rows| {
        if (rows.basic) |source| try appendStatementRows(self, source, rows.ownership);
        if (rows.extended) |source| try appendStatementRows(self, source, rows.ownership);
    }

    if (publication.body) |rows| {
        if (rows.basic) |source| try appendStatementRows(self, source, rows.ownership);
        if (rows.extended) |source| try appendStatementRows(self, source, rows.ownership);
    }

    if (publication.field) |rows| {
        switch (rows.borrow_text) {
            inline else => |borrow_text| _ = plain.appendFields(self.allocator, &self.builder.nodes.field_columns, &rows.source, borrow_text) catch |err| return failure(err),
        }
    }

    if (publication.declaration) |rows| {
        if (rows.module_constants) |source| {
            try appendRows(self, &self.builder.nodes.declaration_rows, source, .BorrowingText);
        } else {
            name = try publishAstDeclarations(self, rows.functions, rows.constants, rows.parameter_base, rows.replace_slot);
        }
    }

    if (publication.fresh_name) |fresh| {
        name = try self.allocator.dupe(u8, fresh.text);

        if (fresh.serial) |serial| self.serial = @intCast(serial);
    }

    if (publication.effects) |effects| {
        if (effects.serial) |serial| self.serial = @intCast(serial);

        self.uses_allocator = self.uses_allocator or effects.allocation != null;
        self.uses_io = self.uses_io or (effects.io orelse false);
        self.uses_process = self.uses_process or (effects.process orelse false);
    }

    return name;
}

fn appendExpression(self: *Lower, source: anytype, details: ?AstNative.ExpressionDetails, ownership: Ast.AstPayloadOwnership) Lower.Error!void {
    const target = &self.builder.nodes.expressions;

    if (details) |columns| {
        const joined = view.join(zx.facade.val(source), zx.facade.val(columns));

        return appendRows(self, target, &joined, ownership);
    }

    return appendRows(self, target, source, ownership);
}

fn publishAstDeclarations(self: *Lower, functions: ?AstNative.FunctionRows, constants: ?AstNative.ConstantRows, parameter_base: ?u32, replace_slot: ?u64) Lower.Error![]const u8 {
    if (functions) |source| {
        if (parameter_base) |base| {
            try self.task_declarations.appendFunction(self.allocator, &source, base);
        } else {
            try appendRows(self, &self.builder.nodes.declaration_rows, &source, .BorrowingText);
        }

        return &.{};
    }

    const source = constants.?;

    if (replace_slot) |index| {
        return self.task_declarations.replaceConstant(self.allocator, @intCast(index), &source);
    }

    const values = try self.task_declarations.appendConstants(self.allocator, &source, false);

    return values[0];
}

fn appendStatementRows(self: *Lower, source: anytype, ownership: Ast.AstPayloadOwnership) Lower.Error!void {
    const target = &self.builder.nodes.statements;

    return switch (ownership) {
        .Hoisted => if (@hasField(@TypeOf(source), "variable_name")) {
            if (source.tags.len == 0) return;
            try self.reference_storage.ensureUnusedCapacity(self.allocator, 1);

            const start: u32 = @intCast(target.tags.items.len);

            payloads.append(self.allocator, target, &source, .selected, true, false) catch |err| return failure(err);
            self.reference_storage.appendAssumeCapacity(packSpan(.{ .start = start, .len = @intCast(source.tags.len) }));
        } else unreachable,
        .Selected => payloads.append(self.allocator, target, &source, .selected, true, false) catch |err| failure(err),
        .SelectedBorrowingText => payloads.append(self.allocator, target, &source, .selected, true, true) catch |err| failure(err),
        else => appendRows(self, target, &source, ownership),
    };
}

pub fn appendRows(self: *Lower, target: anytype, source: anytype, mode: Ast.AstPayloadOwnership) Lower.Error!void {
    const result = switch (mode) {
        .Owned => dense.append(self.allocator, target, source),
        .BorrowingText => dense.appendBorrowingText(self.allocator, target, source),
        .Borrowed => dense.appendBorrowed(self.allocator, target, source),
        .Selected, .SelectedBorrowingText, .Hoisted => unreachable,
    };

    return result catch |err| failure(err);
}

const Span = packed struct(u64) { count: u32, start: u32 };

pub fn packSpan(block: node.Block) u64 {
    return @bitCast(Span{ .start = block.start, .count = block.len });
}

pub fn unpackSpan(span: u64) node.Block {
    const decoded: Span = @bitCast(span);

    return .{ .start = decoded.start, .len = decoded.count };
}

pub fn failure(err: anyerror) Lower.Error {
    return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.IntegerOverflow, error.Overflow, error.TableFull => error.InternalOverflow,
        error.InvalidAst => @panic("invalid AST fragment publication"),
        else => unreachable,
    };
}

pub fn borrowExpressionColumns(comptime Target: type, self: *const Lower) Target {
    const rows = &self.builder.nodes.expressions;
    const conditional = &rows.payloads.conditional.fields;

    return .{
        .tags = view.slice(@FieldType(Target, "tags"), rows.tags.items),
        .offsets = rows.offsets.items,
        .tuple = view.slice(@FieldType(Target, "tuple"), rows.payloads.tuple.values.items),
        .conditional_condition = view.slice(@FieldType(Target, "conditional_condition"), conditional.condition.values.items),
        .conditional_yes = view.slice(@FieldType(Target, "conditional_yes"), conditional.yes.values.items),
        .conditional_no = view.slice(@FieldType(Target, "conditional_no"), conditional.no.values.items),
        .conditional_capture = view.slice(@FieldType(Target, "conditional_capture"), conditional.capture.values.items),
        .conditional_error_capture = view.slice(@FieldType(Target, "conditional_error_capture"), conditional.error_capture.values.items),
    };
}

pub fn readAstProjectionRows(allocator: std.mem.Allocator, writer: AstNative.AstWriter) std.mem.Allocator.Error!AstNative.AstProjectionRows {
    _ = allocator;

    const nodes = borrow(writer.sink).builder.nodes;
    const rows = &nodes.expressions;
    const builtin = &rows.payloads.builtin.fields;
    const object = &rows.payloads.object.fields.fields.fields;
    const fields = &nodes.field_columns.fields;
    const Result = Ast.AstProjectionRows;

    return .{
        .tags = view.slice(@FieldType(Result, "tags"), rows.tags.items),
        .offsets = rows.offsets.items,
        .builtin_name = view.slice(@FieldType(Result, "builtin_name"), builtin.name.values.items),
        .builtin_arguments = view.slice(@FieldType(Result, "builtin_arguments"), builtin.arguments.values.items),
        .object_fields_start = object.start.values.items,
        .object_fields_len = object.len.values.items,
        .tuple = view.slice(@FieldType(Result, "tuple"), rows.payloads.tuple.values.items),
        .member_names = view.slice(@FieldType(Result, "member_names"), fields.name.values.items),
        .member_values = view.slice(@FieldType(Result, "member_values"), fields.value.values.items),
    };
}

pub fn readAstAddressRows(allocator: std.mem.Allocator, writer: AstNative.AstWriter) std.mem.Allocator.Error!AstNative.AstAddressRows {
    _ = allocator;

    const rows = &borrow(writer.sink).builder.nodes.expressions;
    const Result = Ast.AstAddressRows;

    return .{
        .tags = view.slice(@FieldType(Result, "tags"), rows.tags.items),
        .offsets = rows.offsets.items,
        .field_target = rows.payloads.field.fields.target.values.items,
    };
}
