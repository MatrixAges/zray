const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const Lower = @import("../../lower.zig");
const publication = @import("../../../node/blocks.zig").DeclarationSequence;
const Stored = @import("../../../node/stored.zig").Declarations;
const requests_facade = @import("generated_requests_facade");
const RequestsRequest = @typeInfo(@TypeOf(requests_facade.executeState)).@"fn".param_types[1].?;
const Body = @import("../../functions/body.zig");
const Adapter = @import("../../functions/adapter.zig");
const Auxiliary = @import("../../auxiliary.zig");
const Self = @This();
const Frame = Self;

pub const RequestsFrame = struct {
    queue: @FieldType(RequestsRequest, "state"),
    selected: Lower = undefined,
};

lowering: *Lower,
output: publication.Batch,
comparisons: std.ArrayList(ir.TypeId) = .empty,
tasks: Auxiliary,
requests: ?*RequestsFrame = null,

function: ?ir.FunctionId = null,
pub fn init(lowering: *Lower) Self {
    return .{
        .lowering = lowering,
        .output = publication.init(lowering.builder.nodes, lowering.workspace),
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
    self.output.deinit();
}

pub fn execute(self: *Self, comptime entry: type, input: entry.Input) Lower.Error!Stored {
    _ = try self.run(entry, input);

    return self.output.spans.finish(self.lowering.allocator);
}

pub fn run(self: *Self, comptime entry: type, input: entry.Input) Lower.Error!bool {
    const Input = std.meta.Child(entry.Input);
    const Resume = std.meta.Child(@typeInfo(@FieldType(Input, "resume")).optional.child);
    const Operation = std.meta.Child(@FieldType(Resume, "reply"));
    const failure = @import("../../construction/publication.zig").failure;
    const previous_output = self.lowering.module_output;
    var scratch = std.heap.ArenaAllocator.init(self.lowering.workspace);
    var buffer: [512]u8 = undefined;
    var memory = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

    self.lowering.module_output = &self.output;
    defer self.lowering.module_output = previous_output;

    defer scratch.deinit();

    var host: Delivery(Operation) = .{ .frame = self, .body_scratch = std.heap.ArenaAllocator.init(self.lowering.workspace) };

    defer host.body_scratch.deinit();
    defer if (host.view_scope) |scope| scope.restore();

    const allocator = memory.allocator();
    var request = input.*;
    var reply: Operation = undefined;
    var progress: Resume = undefined;
    var outcome = entry.executeIn(allocator, &request) catch |err| return failure(err);

    while (outcome.next) |next| {
        reply = try host.perform(next.operation);
        progress = .{ .state = next.state, .reply = &reply };
        request.@"resume" = &progress;
        outcome = entry.executeIn(allocator, &request) catch |err| return failure(err);
    }

    return outcome.valid;
}

fn Delivery(comptime Record: type) type {
    const requests = RequestDelivery;
    const signatures = @import("../../modules/signature.zig");
    const state_value = @import("../../state_value/root.zig");
    const Signature = std.meta.Child(@typeInfo(@FieldType(Record, "signature")).optional.child);
    const Prototypes = std.meta.Child(@typeInfo(@FieldType(Signature, "prototypes")).optional.child);
    const View = std.meta.Child(std.meta.Child(@FieldType(Record, "view")));
    const Adapt = std.meta.Child(@typeInfo(@FieldType(Record, "adapter")).optional.child);

    return struct {
        frame: *Self,
        body_scratch: std.heap.ArenaAllocator,
        view_scope: ?state_value.Scope.Frame(.Represented) = null,
        view: View = undefined,
        prototypes: signatures.Buffers(Prototypes) = undefined,
        signature: Signature = undefined,
        adapter: Adapt = undefined,
        eligibility: std.meta.Child(@FieldType(Adapt, "eligibility")) = undefined,
        argument: std.meta.Child(@FieldType(Adapt, "argument")) = undefined,
        fn perform(host: *@This(), operation: *const Record) Lower.Error!Record {
            const frame = host.frame;
            var receipt = operation.*;

            switch (operation.step.?) {
                .Types => try @import("../../types.zig").lower(frame.lowering, &frame.output, false),
                .SignaturePrototype => {
                    const selected = receipt.signature.?;
                    _ = host.body_scratch.reset(.retain_capacity);
                    host.signature = .{ .row = selected.row, .prototypes = try host.prototypes.read(frame.lowering, host.body_scratch.allocator(), selected.row) };
                    receipt.signature = &host.signature;
                },
                .Body => {
                    _ = host.body_scratch.reset(.retain_capacity);

                    const request = operation.body_request.?;
                    const lowering = if (request.requested) &frame.requests.?.selected else frame.lowering;
                    const temporary = host.body_scratch.allocator();
                    const prior = lowering.public_value_output;
                    const prior_thread = lowering.thread_state;
                    lowering.public_value_output = request.public_value_output;
                    lowering.thread_state = request.thread;

                    defer {
                        lowering.public_value_output = prior;
                        lowering.thread_state = prior_thread;
                    }

                    const body = if (request.adapter_id) |id|
                        try Adapter.lower(lowering, temporary, frame.function.?, @fromBackingInt(id))
                    else
                        try Body.run(lowering, temporary, .{
                            .name = request.name,
                            .exported = request.exported,
                            .aggregate = request.aggregate,
                        });

                    const Result = @typeInfo(@FieldType(Record, "body")).optional.child;

                    receipt.body = zx.columns.pointer(Result, body);
                },
                .OpenView => {
                    const lowering = frame.lowering;
                    host.view_scope = try state_value.enter(lowering);
                    @import("../../functions/context.zig").reset(lowering, .StateView);
                    const errors = lowering.builder.nodes.get(@fromBackingInt(operation.view_return_type.?)).error_union;
                    host.view = .{ .errors = errors.errors, .inferred = errors.inferred };
                    receipt.view = &host.view;
                },
                .ViewReferences => {
                    receipt.references = frame.lowering.reference_storage.items;

                    if (host.view_scope) |scope| scope.restore();

                    host.view_scope = null;
                },
                .Suffix => {
                    receipt.uses_parallel = frame.lowering.uses_parallel;
                    receipt.comparisons = @ptrCast(frame.comparisons.items);
                    receipt.scalars = frame.lowering.program.types.first;
                    receipt.named = frame.lowering.type_names != null;
                },
                .Auxiliary => {
                    try frame.output.spans.append(try frame.tasks.store(frame.lowering.allocator, frame.lowering.builder.nodes));

                    const suffix = @import("../../construction/publication.zig").unpackSpan(operation.suffix.?);

                    try frame.output.spans.append(.{ .start = suffix.start, .len = suffix.len });
                },
                .OpenFunction, .OpenValue => {
                    frame.lowering.local_regular_function = operation.step.? == .OpenFunction;

                    try openFunctionModule(frame);

                    if (frame.lowering.local_regular_function) {
                        Adapter.facts(frame.lowering, frame.function.?, &host.adapter, &host.eligibility, &host.argument);

                        receipt.adapter = &host.adapter;
                    }
                },
                .OpenNative => {
                    frame.lowering.local_regular_function = true;

                    openNativeFunctionModule(frame);
                },
                .ReadRequests => {
                    const queue = &frame.requests.?.queue;
                    receipt.queued_ids = zx.columns.listSlice(@FieldType(Record, "queued_ids"), queue.ids);
                    receipt.queued_forms = zx.columns.listSlice(@FieldType(Record, "queued_forms"), queue.forms);
                },
                .RequestedOpen => try requests.openRequestedFunction(frame, @fromBackingInt(operation.requested_id.?), operation.function_name.?),
                .RequestedPublish => requests.publishRequestedFunction(frame),
            }

            return receipt;
        }
    };
}

pub fn lower(self: *Lower) Lower.Error!Stored {
    const type_only = self.program.type_only;
    const local = self.function_modules == null;
    var frame = init(self);

    defer frame.deinit();

    const local_functions = if (local and !type_only) self.program.functions.count() else 0;

    const initial_requests = requests_facade.executeState(self.allocator, std.mem.zeroInit(RequestsRequest, .{
        .op = .FunctionRequestsCreate,
        .function_requests_create = local_functions,
    })) catch |err| return @import("../../construction/publication.zig").failure(err);

    var queue: RequestsFrame = .{ .queue = initial_requests.state };

    frame.requests = &queue;

    frame.install();

    const entry = zx.facade.Operation(@import("generated_execution_genz_facade"), "LowerEntryDeclarations", "lower_entry_declarations");
    const Input = std.meta.Child(entry.Input);
    const constants = zx.memory.borrowReadFields(.{ .names = "name", .types = "type_id", .values = "value" }, self.program.constant_exports);
    const exports = zx.memory.borrowReadFields(.{ .names = "name", .types = "type_id" }, self.program.exports);
    const Shape = std.meta.Child(@FieldType(Input, "shape"));
    const table = ir.TypeTable.borrow(std.meta.Child(@FieldType(Shape, "types")), self.program.types);
    const ast_writer = @import("../../construction/publication.zig").Writer.init(self);
    const writer = ast_writer.bind();
    const Forward = std.meta.Child(@FieldType(Input, "forward"));

    comptime std.debug.assert(@bitSizeOf(std.meta.Elem(@TypeOf(self.plan.flags))) == @bitSizeOf(u8));

    const input: Input = .{
        .@"resume" = null,
        .type_only = type_only,
        .local = local,
        .native_modules = self.program.native_modules.import_names,
        .native_signatures = &ir.SignatureTable.borrow(std.meta.Child(@FieldType(Input, "native_signatures")), &self.program.functions),
        .function_stores = zx.columns.slice(@FieldType(Input, "function_stores"), self.program.functions.stores),
        .store_types = self.program.stores.types,
        .pending_name = self.pending_name,
        .writer = @ptrCast(&writer),
        .frame = @ptrCast(self),
        .constants = &constants.bind(std.meta.Child(@FieldType(Input, "constants"))),
        .exports = &exports.bind(std.meta.Child(@FieldType(Input, "exports"))),
        .io = self.entry_flags.io,
        .process = self.entry_flags.process,
        .public = &.{
            .tasks = self.entry_flags.tasks,
            .enabled = self.entry_flags.value,
            .queries = zx.columns.slice(@FieldType(std.meta.Child(@FieldType(Input, "public")), "queries"), self.state_plan.queries),
        },
        .forward = &.{
            .control = zx.columns.pointer(@FieldType(Forward, "control"), self.program.body.control),
            .root = if (self.program.body.root) |root| @backingInt(root) else null,
            .expressions = &zx.columns.borrow(std.meta.Child(@FieldType(Forward, "expressions")), @as(*const ir.ExpressionTable, &self.program.expressions)),
            .contracts = self.program.contracts.count(),
            .values = self.value_functions,
            .flags = std.mem.sliceAsBytes(self.plan.flags),
            .ownership = &.{
                .selected = self.state_plan.selected,
                .counts = self.slot_counts,
                .first = self.plan.slot_first,
                .transfers = self.plan.transfers,
            },
            .environment = &.{
                .modules = self.function_modules,
                .self_function = if (self.self_function) |id| @backingInt(id) else null,
                .local_regular = self.local_regular_function,
            },
        },
        .shape = &.{
            .types = &table,
            .input = @backingInt(self.program.input_type),
            .output = @backingInt(self.program.output_type),
        },
    };

    return frame.execute(entry, &input);
}

pub fn lowerFunction(self: *Lower, id: ir.FunctionId, regular: bool) Lower.Error!Stored {
    var frame = Frame.init(self);

    defer frame.deinit();

    frame.function = id;

    frame.install();

    const index = @backingInt(id);
    const native_module = self.program.functions.native_modules[index];
    const value = self.value_functions[index];
    const entry = zx.facade.Operation(@import("generated_execution_genz_facade"), "LowerFunctionDeclarations", "lower_function_declarations");
    const Input = std.meta.Child(entry.Input);
    const ast_writer = @import("../../construction/publication.zig").Writer.init(self);
    const writer = ast_writer.bind();

    return frame.execute(entry, &.{
        .@"resume" = null,
        .value_function = value,
        .pointer_variant = regular,
        .writer = @ptrCast(&writer),
        .frame = @ptrCast(self),
        .native_modules = self.program.native_modules.import_names,
        .native_module = native_module,
        .native_signatures = &ir.SignatureTable.borrow(std.meta.Child(@FieldType(Input, "native_signatures")), &self.program.functions),
        .native_types = &ir.TypeTable.borrow(std.meta.Child(@FieldType(Input, "native_types")), self.program.types),
        .store_types = self.program.functions.stores[index].types,
        .pending_name = self.pending_name,
        .id = index,
    });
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

pub const RequestDelivery = struct {
    const scope = @import("../../functions/scope.zig");
    const context = @import("../../functions/context.zig");
    const Error = Lower.Error;

    fn openRequestedFunction(frame: *Frame, id: ir.FunctionId, pending_name: []const u8) Error!void {
        const state = frame.requests.?;
        const self = frame.lowering;
        const helper = &state.selected;
        helper.* = scope.inherit(self, .Function);

        try helper.selectFunction(id);

        context.selectPlan(helper, id);

        helper.pending_name = pending_name;

        try context.reserve(helper);
    }
    pub fn publishRequestedFunction(frame: *Frame) void {
        const self = frame.lowering;
        const helper = &frame.requests.?.selected;

        scope.publish(self, helper, .Function);
    }
};
