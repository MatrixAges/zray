const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const Lower = @import("../../lower.zig");
const publication = @import("../../../node/blocks.zig").DeclarationSequence;
const Stored = @import("../../../node/stored.zig").Declarations;
const Requests = @import("../../functions/requests.zig");
const Body = @import("../../functions/body.zig");
const Adapter = @import("../../functions/adapter.zig");
const Auxiliary = @import("../../auxiliary.zig");
const generated = @import("genz_options").generated_analysis;
const Self = @This();
const Frame = Self;
const Form = enum { Native, Regular, RegularAndValue, Value };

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
    }
}

pub fn finishSeed(self: *Self, type_only: bool) Lower.Error!Stored {
    const lowering = self.lowering;

    if (type_only) return publication.finish(&self.output, lowering.builder.nodes, lowering.allocator);

    return self.tasks.assembleSeed(lowering.allocator, lowering.builder.nodes, &self.output, &self.suffix);
}

pub fn execute(self: *Self, comptime entry: type, input: entry.Input) Lower.Error!Stored {
    try self.run(entry, input);

    return self.output.spans.finish(self.lowering.allocator);
}

pub fn run(self: *Self, comptime entry: type, input: entry.Input) Lower.Error!entry.Output {
    const State = std.meta.Child(@FieldType(entry.zx_pending, "store_0"));
    var receipt = std.mem.zeroes(std.meta.Child(State));
    var state: State = &receipt;
    var scratch = std.heap.ArenaAllocator.init(self.lowering.workspace);
    var buffer: [512]u8 = undefined;
    var memory = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

    defer scratch.deinit();

    var host: Delivery(State) = .{ .frame = self, .receipt = &receipt, .store_0 = &state, .body_scratch = std.heap.ArenaAllocator.init(self.lowering.workspace) };

    defer host.body_scratch.deinit();
    defer if (host.view_scope) |scope| scope.restore();

    return entry.executeIn(memory.allocator(), input, &host) catch |err| return @import("../../construction/publication.zig").failure(err);
}

fn Delivery(comptime State: type) type {
    const failure = @import("../../construction/publication.zig").failure;
    const requests = RequestDelivery;
    const signatures = @import("../../modules/signature.zig");
    const state_value = @import("../../state_value/root.zig");
    const Record = std.meta.Child(State);
    const Signature = std.meta.Child(@typeInfo(@FieldType(std.meta.Child(State), "signature")).optional.child);
    const Prototypes = std.meta.Child(@typeInfo(@FieldType(Signature, "prototypes")).optional.child);
    const View = std.meta.Child(std.meta.Child(@FieldType(Record, "view")));
    const Adapt = std.meta.Child(@typeInfo(@FieldType(std.meta.Child(State), "adapter")).optional.child);

    return struct {
        frame: *Self,
        receipt: *std.meta.Child(State),
        store_0: *State,
        body_scratch: std.heap.ArenaAllocator,
        view_scope: ?state_value.Scope.Frame(.Represented) = null,
        view: View = undefined,
        prototypes: signatures.Buffers(Prototypes) = undefined,
        signature: Signature = undefined,
        adapter: Adapt = undefined,
        eligibility: std.meta.Child(@FieldType(Adapt, "eligibility")) = undefined,
        argument: std.meta.Child(@FieldType(Adapt, "argument")) = undefined,
        pub fn commit(host: *@This(), pending: anytype) Lower.Error!void {
            const frame = host.frame;

            inline for (@typeInfo(@TypeOf(pending)).@"struct".field_names) |slot| {
                if (comptime @hasField(std.meta.Child(std.meta.Child(@FieldType(@TypeOf(pending), slot))), "variant")) {
                    if (@field(pending, slot)) |request| {
                        try frame.lowering.function_requests.add(frame.lowering.allocator, @fromBackingInt(request.id), @enumFromInt(request.variant));
                    }
                }
            }

            const operation = pending.store_0 orelse return;
            var receipt = operation.*;

            switch (operation.step.?) {
                .Types => try @import("../../types.zig").lower(frame.lowering, &frame.output, false),
                .SignaturePrototype => {
                    const selected = receipt.signature.?;
                    _ = host.body_scratch.reset(.retain_capacity);
                    host.signature = .{ .row = selected.row, .prototypes = try host.prototypes.read(frame.lowering, host.body_scratch.allocator(), selected.row) };
                    receipt.signature = &host.signature;
                },
                .Declarations => {
                    const batch = operation.declarations.?;
                    const owner = frame.lowering.allocator;

                    switch (batch.borrow_text) {
                        inline else => |borrow| frame.output.appendColumns(owner, batch.rows, borrow) catch |err| return failure(err),
                    }

                    receipt.declarations = null;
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
                .OutputSpan => {
                    if (operation.uses_allocator) |uses_allocator| frame.lowering.uses_allocator = uses_allocator;
                    try frame.output.spans.append(.{ .start = operation.span.?.start, .len = operation.span.?.count });
                },
                .Suffix => {
                    receipt.uses_parallel = frame.lowering.uses_parallel;
                    receipt.comparisons = @ptrCast(frame.comparisons.rows.items);
                    receipt.scalars = frame.lowering.program.types.first;
                    receipt.named = frame.lowering.type_names != null;
                },
                .Auxiliary => try frame.output.spans.append(try frame.tasks.store(frame.lowering.allocator, frame.lowering.builder.nodes)),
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
                    const queue = &frame.requests.?.queue.state;
                    receipt.queued_ids = queue.ids.items;
                    receipt.queued_forms = zx.columns.slice(@FieldType(Record, "queued_forms"), queue.forms.items);
                },
                .RequestedOpen => try requests.openRequestedFunction(frame, @fromBackingInt(operation.requested_id.?), operation.function_name.?),
                .RequestedPublish => requests.publishRequestedFunction(frame),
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
        const constants = zx.memory.borrowReadFields(.{ .names = "name", .types = "type_id", .values = "value" }, self.program.constant_exports);
        const exports = zx.memory.borrowReadFields(.{ .names = "name", .types = "type_id" }, self.program.exports);
        const Shape = std.meta.Child(@FieldType(Input, "shape"));
        const table = ir.TypeTable.borrow(std.meta.Child(@FieldType(Shape, "types")), self.program.types);
        const ast_writer = @import("../../construction/publication.zig").Writer.init(self);
        const writer = ast_writer.bind();
        const Forward = std.meta.Child(@FieldType(Input, "forward"));

        comptime std.debug.assert(@bitSizeOf(std.meta.Elem(@TypeOf(self.plan.flags))) == @bitSizeOf(u8));

        const input: Input = .{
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

    try @import("../seed.zig").emitDeclarations(&frame, type_only, local);

    return frame.finishSeed(type_only);
}

pub fn lowerFunction(self: *Lower, id: ir.FunctionId, regular: bool) Lower.Error!Stored {
    var frame = Frame.init(self);

    defer frame.deinit();

    frame.function = id;

    frame.install();

    const index = @backingInt(id);
    const native_module = self.program.functions.native_modules[index];
    const value = self.value_functions[index];

    if (generated) {
        const entry = @import("generated_lower_function_declarations");
        const Input = std.meta.Child(entry.Input);
        const ast_writer = @import("../../construction/publication.zig").Writer.init(self);
        const writer = ast_writer.bind();

        return frame.execute(entry, &.{
            .value_function = value,
            .pointer_variant = regular,
            .thread_variant = threadEligible(self, id),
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

    const form: Form = if (native_module != null) .Native else if (!value) .Regular else if (regular) .RegularAndValue else .Value;

    self.local_regular_function = form != .Value;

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

fn threadEligible(self: *const Lower, id: ir.FunctionId) bool {
    return Requests.threadEligible(self, id);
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

        if (form != .Regular) {
            try emitFunctionModuleBody(frame, .Value);

            if (threadEligible(frame.lowering, frame.function.?)) {
                frame.lowering.thread_state = true;
                defer frame.lowering.thread_state = false;

                try emitFunctionModuleBody(frame, .Thread);
            }
        }
    }

    try emission.suffixSeed(frame);
}

fn emitFunctionModuleBody(frame: *Frame, form: Form) Lower.Error!void {
    const self = frame.lowering;
    const id = frame.function.?;

    var declaration = switch (form) {
        .Native => native: {
            const index = @backingInt(id);
            const signature = ir.SignatureTable.read(&self.program.functions, index);

            break :native try @import("../../external_seed.zig").lower(self, &signature, index);
        },
        .Regular => if (try Adapter.build(self, id)) |adapter| adapter else try self.function("call", false),
        .Value => try self.functionValue("callValue"),
        .Thread => try self.functionValue("callThread"),
        .RegularAndValue => unreachable,
    };

    if (form != .Value and form != .Thread) declaration.function.name = "call";

    declaration.function.exported = true;

    try frame.output.append(self.allocator, declaration);
}

pub const RequestDelivery = struct {
    const scope = @import("../../functions/scope.zig");
    const context = @import("../../functions/context.zig");
    const Error = Lower.Error;

    pub fn takeModuleFunction(frame: *Frame) Requests.Form {
        const state = frame.requests.?;
        const request = state.queue.next(frame.lowering.program.functions.native_modules) orelse return .Done;

        state.current = request;

        return request.form;
    }
    pub fn emitRequestedNative(frame: *Frame) Error!void {
        const lowering = frame.lowering;
        const index = @backingInt(frame.requests.?.current.id);
        const signature = zx.ir.SignatureTable.read(&lowering.program.functions, index);

        try frame.output.append(lowering.allocator, try @import("../../external_seed.zig").lower(lowering, &signature, index));
    }

    fn openRequestedFunction(frame: *Frame, id: ir.FunctionId, pending_name: []const u8) Error!void {
        const state = frame.requests.?;
        const self = frame.lowering;
        const helper = &state.selected;
        helper.* = if (generated) scope.inherit(self, .Function) else self.*;

        try helper.selectFunction(id);

        context.selectPlan(helper, id);

        helper.pending_name = pending_name;

        try context.reserve(helper);

        if (!generated) {
            helper.cache = .empty;
            helper.stack_symbols = .empty;
            helper.state_symbols = .empty;
            helper.state_active = false;
            helper.value_output = false;
            helper.public_value_output = false;
            helper.thread_state = false;
            helper.iteration_value = null;
            helper.loop_fields = null;
            helper.capture = null;
            helper.serial = 0;
        }
    }

    pub fn emitRequestedStore(frame: *Frame) Error!void {
        return @import("emission.zig").emitPendingStore(&frame.requests.?.selected, &frame.output);
    }
    fn emitRequestedBody(frame: *Frame, name: []const u8, variant: Requests.Variant) Error!void {
        const helper = &frame.requests.?.selected;
        helper.thread_state = variant == .thread;
        defer helper.thread_state = false;

        const declaration = if (variant == .regular) try helper.function(name, false) else try helper.functionValue(name);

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
                .FirstRegular, .Regular, .FirstValue, .Value, .FirstThread, .Thread => {
                    const id = frame.requests.?.current.id;
                    const owner = frame.lowering.allocator;
                    const pending_name = try std.fmt.allocPrint(owner, "zx_pending_{d}", .{@backingInt(id)});

                    try openRequestedFunction(frame, id, pending_name);

                    if (form == .FirstRegular or form == .FirstValue or form == .FirstThread) try emitRequestedStore(frame);

                    const variant: Requests.Variant = switch (form) {
                        .FirstRegular, .Regular => .regular,
                        .FirstValue, .Value => .value,
                        .FirstThread, .Thread => .thread,
                        else => unreachable,
                    };

                    try emitRequestedBody(frame, try variant.name(owner, id), variant);

                    publishRequestedFunction(frame);
                },
            }
        }
    }
};
