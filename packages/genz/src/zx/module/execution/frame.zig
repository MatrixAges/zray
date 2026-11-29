const std = @import("std");
const ir = @import("zx").ir;
const Lower = @import("../../lower.zig");
const publication = @import("../../../node/declarations.zig");
const Stored = @import("../../../node/stored.zig").Declarations;
const Requests = @import("../../functions/requests.zig");
const Auxiliary = @import("../../auxiliary.zig");
const generated = @import("genz_options").generated_analysis;
const Self = @This();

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
    const functions = @import("function.zig");
    const requests = @import("requests.zig");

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
                .Constants => try emission.emitModuleConstants(frame),
                .Shape => try emission.emitModuleShape(frame),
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
                .OpenFunction => try functions.openFunctionModule(frame),
                .OpenNative => functions.openNativeFunctionModule(frame),
                .NativeBody => try functions.emitFunctionModuleBody(frame, .Native),
                .RegularBody => try functions.emitFunctionModuleBody(frame, .Regular),
                .ValueBody => try functions.emitFunctionModuleBody(frame, .Value),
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
        const input: std.meta.Child(entry.Input) = .{ .type_only = type_only, .local = local };

        return frame.execute(entry, &input);
    }

    try @import("../seed.zig").emitDeclarations(&frame, type_only, local);

    return frame.finishSeed(type_only);
}
