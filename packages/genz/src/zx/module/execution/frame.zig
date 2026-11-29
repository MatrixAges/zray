const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const Lower = @import("../../lower.zig");
const publication = @import("../../../node/blocks.zig").DeclarationSequence;
const Stored = @import("../../../node/stored.zig").Declarations;
const Requests = @import("../../functions/requests.zig");
const Auxiliary = @import("../../auxiliary.zig");
const generated = @import("genz_options").generated_analysis;
const Self = @This();
const Frame = Self;
const Form = @import("../../modules.zig").Workflow.FunctionForm;

pub const RequestsFrame = struct {
    queue: Requests,
    current: Requests.Request = undefined,
    selected: Lower = undefined,
};

lowering: *Lower,
output: publication.Output,
suffix: publication.Output,
comparisons: @import("../../collections/workflow.zig").Comparisons = .{},
tasks: Auxiliary,
requests: ?*RequestsFrame = null,

function: ?ir.FunctionId = null,
result: Stored = undefined,
pub fn init(lowering: *Lower) Self {
    return .{
        .lowering = lowering,
        .output = publication.init(lowering.builder.nodes, lowering.workspace),
        .suffix = publication.init(lowering.builder.nodes, lowering.workspace),
        .tasks = Auxiliary.init(),
    };
}

pub fn install(self: *Self) void {
    const lowering = self.lowering;

    lowering.comparisons = &self.comparisons;
    lowering.task_declarations = &self.tasks;

    if (self.requests) |requests| lowering.function_requests = &requests.queue;
}

pub fn deinit(self: *Self) void {
    if (generated) {
        self.output.deinit();
        self.suffix.deinit();
    }
}

pub fn finishSeed(self: *Self, type_only: bool) Lower.Error!Stored {
    const lowering = self.lowering;

    if (type_only) return publication.finish(&self.output, lowering.builder.nodes, lowering.allocator);

    return self.tasks.assembleSeed(lowering.allocator, lowering.builder.nodes, &self.output, &self.suffix);
}

pub fn appendModuleAuxiliary(frame: *Self) Lower.Error!void {
    const lowering = frame.lowering;

    try frame.output.spans.append(try frame.tasks.store(lowering.allocator, lowering.builder.nodes));
}

pub fn appendModuleSuffix(frame: *Self) Lower.Error!void {
    try frame.output.spans.extend(&frame.suffix.spans);
}

pub fn finishModuleDeclarations(frame: *Self) Lower.Error!void {
    const lowering = frame.lowering;
    frame.result = try frame.output.spans.finish(lowering.allocator);
}

pub fn execute(self: *Self, comptime entry: type, input: entry.Input) Lower.Error!Stored {
    const State = std.meta.Child(@FieldType(entry.zx_pending, "store_0"));
    const Receipt = std.meta.Child(State);

    var receipt: Receipt = .{
        .step = null,
        .declarations = null,
        .comparison = 0,
        .request = .Done,
        .uses_parallel = false,
        .comparisons = 0,
    };

    var state: State = &receipt;
    var host: Delivery(State) = .{ .frame = self, .receipt = &receipt, .store_0 = &state };
    var scratch = std.heap.ArenaAllocator.init(self.lowering.workspace);
    var buffer: [512]u8 = undefined;
    var memory = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

    defer scratch.deinit();
    entry.executeIn(memory.allocator(), input, &host) catch |err| return @import("../../construction/publication.zig").failure(err);

    return self.result;
}

fn Delivery(comptime State: type) type {
    const emission = @import("emission.zig");
    const failure = @import("../../construction/publication.zig").failure;
    const requests = RequestDelivery;

    return struct {
        frame: *Self,
        receipt: *std.meta.Child(State),
        store_0: *State,
        pub fn commit(host: *@This(), pending: anytype) Lower.Error!void {
            const operation = pending.store_0 orelse return;
            const frame = host.frame;
            var receipt = operation.*;

            switch (operation.step.?) {
                .Standard => try emission.emitModuleStandard(frame),
                .Imports => try emission.emitModuleImports(frame),
                .Types => try emission.emitModuleTypes(frame),
                .Exports => try emission.emitModuleExports(frame),
                .Declarations => {
                    const batch = operation.declarations.?;
                    const owner = frame.lowering.allocator;

                    if (batch.borrow_text) {
                        frame.output.appendColumns(owner, batch.rows, true) catch |err| return failure(err);
                    } else {
                        frame.output.appendColumns(owner, batch.rows, false) catch |err| return failure(err);
                    }

                    receipt.declarations = null;
                },
                .Aliases => try emission.emitModuleAliases(frame),
                .Store => try emission.emitModuleStore(frame),
                .Entry => try emission.emitModuleEntry(frame),
                .ValueEntry => try emission.emitModuleValueEntry(frame),
                .Suffix => {
                    receipt.uses_parallel = frame.lowering.uses_parallel;
                    receipt.comparisons = frame.comparisons.rows.items.len;
                },
                .Auxiliary => try frame.appendModuleAuxiliary(),
                .AppendSuffix => try frame.appendModuleSuffix(),
                .Finish => try frame.finishModuleDeclarations(),
                .OpenFunction => try openFunctionModule(frame),
                .OpenNative => openNativeFunctionModule(frame),
                .NativeBody => try emitFunctionModuleBody(frame, .Native),
                .RegularBody => try emitFunctionModuleBody(frame, .Regular),
                .ValueBody => try emitFunctionModuleBody(frame, .Value),
                .TakeRequest => receipt.request = @fromBackingInt(@backingInt(requests.takeModuleFunction(frame))),
                .RequestedNative => try requests.emitRequestedNative(frame),
                .RequestedOpen => try requests.openRequestedFunction(frame),
                .RequestedStore => try requests.emitRequestedStore(frame),
                .RequestedRegular => try requests.emitRequestedBody(frame, false),
                .RequestedValue => try requests.emitRequestedBody(frame, true),
                .RequestedPublish => requests.publishRequestedFunction(frame),
                .ParallelAllocator => try emission.emitModuleParallelAllocator(frame),
                .Comparisons => try emission.emitModuleComparison(frame, operation.comparison),
                .Requests => unreachable,
            }

            host.receipt.* = receipt;
            host.store_0.* = host.receipt;
        }
    };
}

pub fn lower(self: *Lower) Lower.Error!Stored {
    const type_only = self.program.type_only;
    const local = self.function_modules == null;
    var frame = init(self);

    defer frame.deinit();

    const local_functions = if (local and !type_only) self.program.functions.count() else 0;
    var queue: RequestsFrame = .{ .queue = try Requests.init(self.allocator, local_functions) };

    frame.requests = &queue;

    frame.install();

    if (generated) {
        const entry = @import("generated_lower_entry_declarations");
        const Input = std.meta.Child(entry.Input);
        const Constants = std.meta.Child(@FieldType(Input, "constants"));
        const Rows = std.meta.Child(@FieldType(Constants, "rows"));
        const exports = self.program.constant_exports;
        const names = zx.memory.borrowTextColumn("name", exports);
        const types = zx.memory.borrowReadColumn(ir.TypeId, "type_id", exports);
        const values = zx.memory.borrowReadColumn(ir.ConstantValue, "value", exports);
        const Shape = std.meta.Child(@FieldType(Input, "shape"));
        const table = ir.TypeTable.borrow(std.meta.Child(@FieldType(Shape, "types")), self.program.types);

        const rows: Rows = .{
            .names = zx.columns.pointer(@FieldType(Rows, "names"), &names),
            .types = zx.columns.pointer(@FieldType(Rows, "types"), &types),
            .values = zx.columns.pointer(@FieldType(Rows, "values"), &values),
            .count = exports.len,
        };

        const ast_writer = @import("../../construction/publication.zig").Writer.init(self);
        const writer = ast_writer.bind();

        const input: Input = .{
            .type_only = type_only,
            .local = local,
            .constants = &.{
                .writer = @ptrCast(&writer),
                .frame = @ptrCast(self),
                .rows = &rows,
                .types = &.{ .first = self.program.types.first, .names = self.program.types.names },
            },
            .shape = &.{
                .writer = @ptrCast(&writer),
                .types = &table,
                .input = @backingInt(self.program.input_type),
                .output = @backingInt(self.program.output_type),
            },
        };

        return frame.execute(entry, &input);
    }

    try @import("../seed.zig").emitDeclarations(&frame, type_only, local);

    return frame.finishSeed(type_only);
}

pub fn lowerFunction(self: *Lower, id: ir.FunctionId, form: Form) Lower.Error!Stored {
    var frame = Frame.init(self);

    defer frame.deinit();

    frame.function = id;

    frame.install();

    self.local_regular_function = form != .Value;

    if (generated) {
        const entry = @import("generated_lower_function_declarations");
        const input: std.meta.Child(entry.Input) = .{ .form = form };

        return frame.execute(entry, &input);
    }

    try seedFunction(&frame, form);

    return frame.finishSeed(false);
}

pub fn openFunctionModule(frame: *Frame) Lower.Error!void {
    const self = frame.lowering;
    const id = frame.function.?;
    const context = @import("../../functions/context.zig");

    try self.selectFunction(id);

    context.selectPlan(self, id);

    try context.reserve(self);
}

pub fn openNativeFunctionModule(frame: *Frame) void {
    @import("../../functions/scope.zig").installFunction(&frame.lowering.program, @backingInt(frame.function.?), .Native);
}

fn seedFunction(frame: *Frame, form: Form) Lower.Error!void {
    const emission = @import("emission.zig");

    try emission.emitModuleStandard(frame);
    try emission.emitModuleTypes(frame);
    try emission.emitModuleStore(frame);

    if (form == .Native) {
        try emission.emitModuleImports(frame);
        try emitFunctionModuleBody(frame, .Native);
    } else {
        if (form != .Value) try emitFunctionModuleBody(frame, .Regular);
        if (form != .Regular) try emitFunctionModuleBody(frame, .Value);
    }

    try emission.suffixSeed(frame);
}

pub fn emitFunctionModuleBody(frame: *Frame, form: Form) Lower.Error!void {
    const self = frame.lowering;
    const id = frame.function.?;

    var declaration = switch (form) {
        .Native => native: {
            const index = @backingInt(id);
            const signature = ir.SignatureTable.read(&self.program.functions, index);

            break :native try @import("../../external.zig").lower(self, &signature, index);
        },
        .Regular => if (try @import("../../functions/adapter.zig").build(self, id)) |adapter| adapter else try self.function("call", false),
        .Value => try self.functionValue("callValue"),
        .RegularAndValue => unreachable,
    };

    if (form != .Value) declaration.function.name = "call";

    declaration.function.exported = true;

    try frame.output.append(self.allocator, declaration);
}

pub const RequestDelivery = struct {
    const scope = @import("../../functions/scope.zig");
    const context = @import("../../functions/context.zig");
    const Api = @import("../../expressions/evaluate.zig").Api;
    const RequestForm = if (generated) Api.ModuleRequestForm else Requests.Form;
    const Error = Lower.Error;

    pub fn takeModuleFunction(frame: *Frame) RequestForm {
        const state = frame.requests.?;
        const request = state.queue.next(frame.lowering.program.functions.native_modules) orelse return .Done;

        state.current = request;

        return zx.columns.view(RequestForm, request.form);
    }
    pub fn emitRequestedNative(frame: *Frame) Error!void {
        const lowering = frame.lowering;
        const index = @backingInt(frame.requests.?.current.id);
        const signature = zx.ir.SignatureTable.read(&lowering.program.functions, index);

        try frame.output.append(lowering.allocator, try @import("../../external.zig").lower(lowering, &signature, index));
    }
    pub fn openRequestedFunction(frame: *Frame) Error!void {
        const state = frame.requests.?;
        const self = frame.lowering;
        const helper = &state.selected;
        const id = state.current.id;
        helper.* = if (generated) scope.inherit(self, .Function) else self.*;

        try helper.selectFunction(id);

        context.selectPlan(helper, id);

        helper.pending_name = try std.fmt.allocPrint(self.allocator, "zx_pending_{d}", .{@backingInt(id)});

        try context.reserve(helper);

        if (!generated) {
            helper.cache = .empty;
            helper.stack_symbols = .empty;
            helper.state_symbols = .empty;
            helper.state_active = false;
            helper.value_output = false;
            helper.public_value_output = false;
            helper.iteration_value = null;
            helper.loop_fields = null;
            helper.capture = null;
            helper.serial = 0;
        }
    }

    pub fn emitRequestedStore(frame: *Frame) Error!void {
        return @import("../../store/transaction.zig").declaration(&frame.requests.?.selected, &frame.output);
    }
    pub fn emitRequestedBody(frame: *Frame, value: bool) Error!void {
        const state = frame.requests.?;
        const helper = &state.selected;
        const variant: Requests.Variant = if (value) .value else .regular;
        const name = try variant.name(helper.allocator, state.current.id);

        const declaration = switch (variant) {
            .regular => try helper.function(name, false),
            .value => try helper.functionValue(name),
        };

        try frame.output.append(helper.allocator, declaration);
    }
    pub fn publishRequestedFunction(frame: *Frame) void {
        const self = frame.lowering;
        const helper = &frame.requests.?.selected;

        if (generated) {
            scope.publish(self, helper, .Function);
        } else {
            self.uses_parallel = self.uses_parallel or helper.uses_parallel;
        }
    }

    pub fn drainSeed(frame: *Frame) Error!void {
        while (true) {
            const form = takeModuleFunction(frame);

            switch (form) {
                .Done => return,
                .Native => try emitRequestedNative(frame),
                .FirstRegular, .Regular, .FirstValue, .Value => {
                    try openRequestedFunction(frame);
                    if (form == .FirstRegular or form == .FirstValue) try emitRequestedStore(frame);
                    try emitRequestedBody(frame, form == .Value or form == .FirstValue);

                    publishRequestedFunction(frame);
                },
            }
        }
    }
};
