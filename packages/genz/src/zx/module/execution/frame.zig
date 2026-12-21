const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const Lower = @import("../../lower.zig");
const publication = @import("../../../node/blocks.zig").DeclarationSequence;
const Stored = @import("../../../node/stored.zig").Declarations;
const rows = @import("../../construction/publication.zig");
const requests_facade = @import("generated_requests_facade");
const RequestsRequest = @typeInfo(@TypeOf(requests_facade.executeState)).@"fn".param_types[1].?;
const Body = @import("../../functions/body.zig");
const Auxiliary = @import("../../auxiliary.zig");
const Self = @This();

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
    return .{ .lowering = lowering, .output = publication.init(lowering.builder.nodes, lowering.workspace), .tasks = Auxiliary.init() };
}

pub fn install(self: *Self) void {
    self.lowering.comparisons = &self.comparisons;
    self.lowering.task_declarations = &self.tasks;

    if (self.requests) |requests| self.lowering.function_requests = &requests.queue;
}

pub fn deinit(self: *Self) void {
    self.output.deinit();
}

pub fn execute(self: *Self, comptime entry: type, input: entry.ValueInput) Lower.Error!Stored {
    _ = try self.run(entry, input);

    return self.output.spans.finish(self.lowering.allocator);
}

pub fn run(self: *Self, comptime entry: type, input: entry.ValueInput) Lower.Error!bool {
    const Input = zx.facade.DerefOne(entry.Input);
    const Resume = zx.facade.DerefOptionalField(Input, "resume");
    const Operation = zx.facade.DerefField(Resume, "reply");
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
    var request = input;
    var reply: Operation = undefined;
    var progress: Resume = undefined;
    var outcome = entry.executeCanonical(allocator, request) catch |err| return rows.failure(err);

    while (outcome.next) |next| {
        reply = try host.perform(next.operation);
        progress = .{ .state = next.state, .reply = zx.facade.ref(@FieldType(Resume, "reply"), &reply) };

        request.@"resume" = zx.facade.ref(@FieldType(Input, "resume"), &progress);
        outcome = entry.executeCanonical(allocator, request) catch |err| return rows.failure(err);
    }

    return outcome.valid;
}

pub fn openTarget(lowering: *Lower, id: ir.FunctionId) Lower.Error!void {
    const context = @import("../../functions/context.zig");

    try lowering.selectFunction(id);

    context.selectPlan(lowering, id);

    try context.reserve(lowering);
}

fn Delivery(comptime Record: type) type {
    const state_value = @import("../../state_value/root.zig");
    const scope = @import("../../functions/scope.zig");
    const context = @import("../../functions/context.zig");

    return struct {
        frame: *Self,
        body_scratch: std.heap.ArenaAllocator,
        view_scope: ?state_value.Scope.Frame(.Represented) = null,
        view: zx.facade.DerefOptionalField(Record, "view") = undefined,
        adapter_flags: zx.facade.DerefOptionalField(Record, "adapter_flags") = undefined,
        fn perform(host: *@This(), operation: anytype) Lower.Error!Record {
            const frame = host.frame;
            const self = frame.lowering;
            var receipt: Record = zx.facade.val(operation);

            switch (operation.step.?) {
                .Types => try @import("../../types.zig").lower(self, &frame.output, false),
                .Body => {
                    _ = host.body_scratch.reset(.retain_capacity);
                    const req = operation.body_request.?;
                    const lowering = if (req.requested) &frame.requests.?.selected else self;
                    const prior = lowering.public_value_output;
                    const prior_thread = lowering.thread_state;
                    lowering.public_value_output = req.public_value_output;
                    lowering.thread_state = req.thread;

                    defer {
                        lowering.public_value_output = prior;
                        lowering.thread_state = prior_thread;
                    }

                    const body = if (req.adapter_id) |arg_id| adapter_body: {
                        const saved = state_value.Scope.activate(lowering, .Adapter, .{ .cache = .{ .allocator = lowering.allocator }, .plan = .{ .flags = &.{} } });

                        defer saved.restore();
                        context.reset(lowering, .Adapter);

                        try context.clear(lowering);

                        const adapter_borrow = req.borrow_input;
                        const prior_borrow = lowering.borrow_input;
                        const prior_name = if (lowering.names.len != 0) lowering.names[0] else "";
                        lowering.borrow_input = adapter_borrow;

                        if (adapter_borrow and lowering.names.len != 0) lowering.names[0] = "in";

                        defer {
                            lowering.borrow_input = prior_borrow;

                            if (lowering.names.len != 0) lowering.names[0] = prior_name;
                        }
                        lowering.used[0] = true;

                        const invoked = try @import("../../expressions/evaluate.zig").pointerInvocation(lowering, .{ .function = frame.function.?, .argument = @as(ir.ExprId, @fromBackingInt(arg_id)), .stores = &.{}, .bind = @as(?[]const u8, if (adapter_borrow) null else "in") });
                        const errors = if (lowering.function_errors) |known| known[@backingInt(frame.function.?)] else null;

                        break :adapter_body try Body.run(lowering, host.body_scratch.allocator(), .{ .name = "call", .prototype_only = true, .internal = req.internal, .errors = errors, .adapter = invoked });
                    } else try Body.run(lowering, host.body_scratch.allocator(), .{ .name = req.name, .exported = req.exported, .internal = req.internal, .aggregate = req.aggregate });

                    receipt.body = zx.columns.pointer(@typeInfo(@FieldType(Record, "body")).optional.child, body);
                },
                .OpenView => {
                    host.view_scope = try state_value.enter(self);

                    context.reset(self, .StateView);

                    const errors = self.builder.nodes.get(@fromBackingInt(operation.view_return_type.?)).error_union;
                    host.view = .{ .errors = errors.errors, .inferred = errors.inferred };
                    receipt.view = zx.facade.ref(@FieldType(Record, "view"), &host.view);
                },
                .ViewReferences => {
                    receipt.references = self.reference_storage.items;

                    if (host.view_scope) |saved| saved.restore();

                    host.view_scope = null;
                },
                .Suffix => {
                    receipt.uses_parallel = self.uses_parallel;
                    receipt.comparisons = @ptrCast(frame.comparisons.items);
                    receipt.scalars = self.program.types.first;
                    receipt.named = self.type_names != null;
                    receipt.shared = self.shared_types;
                },
                .Auxiliary => {
                    try frame.output.spans.append(try frame.tasks.store(self.allocator, self.builder.nodes));

                    const suffix = rows.unpackSpan(operation.suffix.?);

                    try frame.output.spans.append(.{ .start = suffix.start, .len = suffix.len });
                },
                .OpenFunction, .OpenValue => {
                    self.local_regular_function = operation.step.? == .OpenFunction;

                    try openTarget(self, frame.function.?);

                    if (self.local_regular_function) {
                        host.adapter_flags = .{ .tasks = self.entry_flags.tasks, .io = self.entry_flags.io, .process = self.entry_flags.process };
                        receipt.adapter_flags = zx.facade.ref(@FieldType(Record, "adapter_flags"), &host.adapter_flags);
                    }
                },
                .ReadRequests => {
                    const queue = &frame.requests.?.queue;
                    receipt.queued_ids = zx.columns.listSlice(@FieldType(Record, "queued_ids"), queue.ids);
                    receipt.queued_forms = zx.columns.listSlice(@FieldType(Record, "queued_forms"), queue.forms);
                },
                .RequestedOpen => {
                    const helper = &frame.requests.?.selected;
                    helper.* = scope.inherit(self, .Function);
                    helper.pending_name = operation.function_name.?;

                    try openTarget(helper, @fromBackingInt(operation.requested_id.?));
                },
                .RequestedPublish => scope.publish(self, &frame.requests.?.selected, .Function),
            }

            return receipt;
        }
    };
}

pub fn lower(self: *Lower) Lower.Error!Stored {
    return lowerPublic(self, &.{});
}

pub fn lowerTypeOnly(allocator: std.mem.Allocator, backing: std.mem.Allocator, program: ir.Program, type_names: ?[]const []const u8, function_modules: ?[]const []const u8, facts: @import("../../function_analysis.zig"), local: bool, members: []const @import("../../modules.zig").PublicMember) Lower.Error![]u8 {
    const op = zx.facade.Operation(@import("generated_execution_genz_facade"), "LowerTypeOnlyEntry", "lower_type_only_entry");
    const Input = zx.facade.DerefOne(op.Input);
    const types_view = ir.TypeTable.borrow(zx.facade.DerefField(Input, "types"), program.types);
    const constants = zx.memory.borrowReadFields(.{ .names = "name", .types = "type_id", .values = "value" }, program.constant_exports);
    const exports = zx.memory.borrowReadFields(.{ .names = "name", .types = "type_id" }, program.exports);
    const const_view = constants.bind(zx.facade.DerefField(Input, "constants"));
    const exp_view = exports.bind(zx.facade.DerefField(Input, "exports"));
    const PublicExports = zx.facade.DerefOptionalField(Input, "public_exports");
    const pub_member_names = if (members.len != 0) zx.memory.borrowTextColumn("name", members) else undefined;
    const pub_functions = if (members.len != 0) zx.memory.borrowReadColumn(ir.FunctionId, "function", members) else undefined;
    const pub_const_names = if (members.len != 0) zx.memory.borrowTextColumn("name", program.constant_exports) else undefined;
    const pub_type_names = if (members.len != 0) zx.memory.borrowTextColumn("name", program.exports) else undefined;

    const pub_exports: PublicExports = if (members.len != 0) .{
        .names = zx.columns.pointer(@FieldType(PublicExports, "names"), &pub_member_names),
        .functions = zx.columns.pointer(@FieldType(PublicExports, "functions"), &pub_functions),
        .count = members.len,
        .paths = function_modules.?,
        .values = facts.value.values,
        .type_only = true,
        .constants = zx.columns.pointer(@FieldType(PublicExports, "constants"), &pub_const_names),
        .constant_count = program.constant_exports.len,
        .types = zx.columns.pointer(@FieldType(PublicExports, "types"), &pub_type_names),
        .type_count = program.exports.len,
    } else undefined;

    const input: Input = .{
        .local = local,
        .native_modules = program.native_modules.import_names,
        .types = zx.facade.ref(@FieldType(Input, "types"), &types_view),
        .type_names = type_names,
        .state_selected = facts.value.state.selected,
        .state_borrowed = facts.value.state.borrowed,
        .state_keys = std.mem.sliceAsBytes(facts.value.state.keys),
        .constants = zx.facade.ref(@FieldType(Input, "constants"), &const_view),
        .exports = zx.facade.ref(@FieldType(Input, "exports"), &exp_view),
        .io = facts.entry_flags.io,
        .process = facts.entry_flags.process,
        .public_exports = if (members.len != 0) zx.facade.ref(@FieldType(Input, "public_exports"), &pub_exports) else null,
    };

    return @import("../../modules.zig").renderPureOp(allocator, backing, op, input);
}

pub fn lowerPublic(self: *Lower, members: []const @import("../../modules.zig").PublicMember) Lower.Error!Stored {
    const type_only = self.program.type_only;
    const local = self.function_modules == null;
    var frame = init(self);

    defer frame.deinit();

    const local_functions = if (local and (!type_only or self.program.c_exports.len != 0)) self.program.functions.count() else 0;

    const initial_requests = requests_facade.executeState(self.allocator, std.mem.zeroInit(RequestsRequest, .{
        .op = .FunctionRequestsCreate,
        .function_requests_create = local_functions,
    })) catch |err| return rows.failure(err);

    var queue: RequestsFrame = .{ .queue = initial_requests.state };

    frame.requests = &queue;

    frame.install();

    const entry = zx.facade.Operation(@import("generated_execution_genz_facade"), "LowerEntryDeclarations", "lower_entry_declarations");
    const Input = zx.facade.DerefOne(entry.Input);
    const Public = zx.facade.DerefField(Input, "public");
    const Shape = zx.facade.DerefField(Input, "shape");
    const constants = zx.memory.borrowReadFields(.{ .names = "name", .types = "type_id", .values = "value" }, self.program.constant_exports);
    const exports = zx.memory.borrowReadFields(.{ .names = "name", .types = "type_id" }, self.program.exports);
    const table = ir.TypeTable.borrow(zx.facade.DerefField(Shape, "types"), self.program.types);
    const ast_writer = rows.Writer.init(self);
    const writer = ast_writer.bind();
    const Forward = zx.facade.DerefField(Input, "forward");
    const Ownership = zx.facade.DerefField(Forward, "ownership");
    const Environment = zx.facade.DerefField(Forward, "environment");

    comptime std.debug.assert(@bitSizeOf(std.meta.Elem(@TypeOf(self.plan.flags))) == @bitSizeOf(u8));

    const NativeSignatures = zx.facade.DerefField(Input, "native_signatures");
    const NativeSigExtField = @FieldType(NativeSignatures, "external");
    var native_signatures: NativeSignatures = undefined;
    var native_signatures_ext: zx.facade.DerefOne(NativeSigExtField) = undefined;

    ir.SignatureTable.bind(NativeSignatures, &native_signatures, &native_signatures_ext, &self.program.functions);

    const const_view = constants.bind(zx.facade.DerefField(Input, "constants"));
    const exp_view = exports.bind(zx.facade.DerefField(Input, "exports"));
    const pub_val: Public = .{ .tasks = self.entry_flags.tasks, .enabled = self.entry_flags.value, .queries = zx.columns.slice(@FieldType(Public, "queries"), self.state_plan.queries) };
    const fwd_exprs = zx.columns.borrow(zx.facade.DerefField(Forward, "expressions"), @as(*const ir.ExpressionTable, &self.program.expressions));
    const fwd_own: Ownership = .{ .selected = self.state_plan.selected, .counts = self.slot_counts, .first = self.plan.slot_first, .transfers = self.plan.transfers };
    const fwd_env: Environment = .{ .modules = self.function_modules, .self_function = if (self.self_function) |id| @backingInt(id) else null, .local_regular = self.local_regular_function };

    const fwd_val: Forward = .{
        .control = zx.columns.pointer(@FieldType(Forward, "control"), self.program.body.control),
        .root = if (self.program.body.root) |root| @backingInt(root) else null,
        .expressions = zx.facade.ref(@FieldType(Forward, "expressions"), &fwd_exprs),
        .contracts = self.program.contracts.count(),
        .values = self.value_functions,
        .flags = std.mem.sliceAsBytes(self.plan.flags),
        .ownership = zx.facade.ref(@FieldType(Forward, "ownership"), &fwd_own),
        .environment = zx.facade.ref(@FieldType(Forward, "environment"), &fwd_env),
    };

    const shape_val: Shape = .{ .types = zx.facade.ref(@FieldType(Shape, "types"), &table), .input = @backingInt(self.program.input_type), .output = @backingInt(self.program.output_type) };
    const PublicExports = zx.facade.DerefOptionalField(Input, "public_exports");
    const pub_member_names = if (members.len != 0) zx.memory.borrowTextColumn("name", members) else undefined;
    const pub_functions = if (members.len != 0) zx.memory.borrowReadColumn(ir.FunctionId, "function", members) else undefined;
    const pub_const_names = if (members.len != 0) zx.memory.borrowTextColumn("name", self.program.constant_exports) else undefined;
    const pub_type_names = if (members.len != 0) zx.memory.borrowTextColumn("name", self.program.exports) else undefined;

    const pub_exports: PublicExports = if (members.len != 0) .{
        .names = zx.columns.pointer(@FieldType(PublicExports, "names"), &pub_member_names),
        .functions = zx.columns.pointer(@FieldType(PublicExports, "functions"), &pub_functions),
        .count = members.len,
        .paths = self.function_modules.?,
        .values = self.value_functions,
        .type_only = type_only,
        .constants = zx.columns.pointer(@FieldType(PublicExports, "constants"), &pub_const_names),
        .constant_count = self.program.constant_exports.len,
        .types = zx.columns.pointer(@FieldType(PublicExports, "types"), &pub_type_names),
        .type_count = self.program.exports.len,
    } else undefined;

    const CExports = zx.facade.DerefOptionalField(Input, "c_exports");

    const c_exports_fields = if (self.program.c_exports.len != 0) zx.memory.borrowReadFields(.{
        .symbol_names = "symbol_name",
        .function_ids = "function_id",
        .param_names = "param_names",
        .param_types = "param_types",
        .return_types = "return_type",
    }, self.program.c_exports) else undefined;

    const c_exports_val: CExports = if (self.program.c_exports.len != 0) c_exports_fields.bind(CExports) else undefined;

    const input: Input = .{
        .@"resume" = null,
        .type_only = type_only,
        .local = local,
        .native_modules = self.program.native_modules.import_names,
        .native_signatures = zx.facade.ref(@FieldType(Input, "native_signatures"), &native_signatures),
        .function_stores = zx.columns.slice(@FieldType(Input, "function_stores"), self.program.functions.stores),
        .store_types = self.program.stores.types,
        .pending_name = self.pending_name,
        .writer = zx.columns.pointer(@FieldType(Input, "writer"), &writer),
        .frame = @ptrCast(self),
        .constants = zx.facade.ref(@FieldType(Input, "constants"), &const_view),
        .exports = zx.facade.ref(@FieldType(Input, "exports"), &exp_view),
        .io = self.entry_flags.io,
        .process = self.entry_flags.process,
        .public = zx.facade.ref(@FieldType(Input, "public"), &pub_val),
        .forward = zx.facade.ref(@FieldType(Input, "forward"), &fwd_val),
        .shape = zx.facade.ref(@FieldType(Input, "shape"), &shape_val),
        .public_exports = if (members.len != 0) zx.facade.ref(@FieldType(Input, "public_exports"), &pub_exports) else null,
        .c_exports = if (self.program.c_exports.len != 0) zx.facade.ref(@FieldType(Input, "c_exports"), &c_exports_val) else null,
    };

    _ = try frame.run(entry, input);

    return frame.output.spans.finish(self.allocator);
}

pub fn lowerFunction(self: *Lower, id: ir.FunctionId, regular: bool, thread_needed: []const bool) Lower.Error!Stored {
    var frame = Self.init(self);

    defer frame.deinit();

    frame.function = id;

    frame.install();

    const index = @backingInt(id);
    const entry = zx.facade.Operation(@import("generated_execution_genz_facade"), "LowerFunctionDeclarations", "lower_function_declarations");
    const Input = zx.facade.DerefOne(entry.Input);
    const AdapterArg = zx.facade.DerefField(Input, "adapter_argument");
    const ast_writer = rows.Writer.init(self);
    const writer = ast_writer.bind();
    const expr_table = self.program.functions.expressions[index];
    const NativeSignatures = zx.facade.DerefField(Input, "native_signatures");
    const NativeSigExtField = @FieldType(NativeSignatures, "external");
    var native_signatures: NativeSignatures = undefined;
    var native_signatures_ext: zx.facade.DerefOne(NativeSigExtField) = undefined;

    ir.SignatureTable.bind(NativeSignatures, &native_signatures, &native_signatures_ext, &self.program.functions);

    const native_types = ir.TypeTable.borrow(zx.facade.DerefField(Input, "native_types"), self.program.types);

    const adapter_arg: AdapterArg = .{
        .kinds = @import("../../../node/view.zig").slice(@FieldType(AdapterArg, "kinds"), expr_table.kinds),
        .lhs = expr_table.lhs,
        .errors = (if (self.function_errors) |known| known[index] else null) orelse &.{},
    };

    return frame.execute(entry, .{
        .@"resume" = null,
        .value_function = self.value_functions[index],
        .pointer_variant = regular,
        .thread_needed = thread_needed,
        .writer = zx.columns.pointer(@FieldType(Input, "writer"), &writer),
        .frame = @ptrCast(self),
        .native_modules = self.program.native_modules.import_names,
        .native_module = if (self.program.functions.externals[index]) |ext| self.program.functions.external.modules[ext] else null,
        .native_signatures = zx.facade.ref(@FieldType(Input, "native_signatures"), &native_signatures),
        .native_types = zx.facade.ref(@FieldType(Input, "native_types"), &native_types),
        .store_types = self.program.functions.stores[index].types,
        .pending_name = self.pending_name,
        .id = index,
        .contracts = self.program.functions.contracts[index].count() != 0,
        .queries = zx.columns.slice(@FieldType(Input, "queries"), self.state_plan.queries),
        .adapter_argument = zx.facade.ref(@FieldType(Input, "adapter_argument"), &adapter_arg),
    });
}
