const std = @import("std");
const zx = @import("zx");
const Frame = @import("frame.zig");
const Lower = @import("../../lower.zig");
const Requests = @import("../../functions/requests.zig");
const scope = @import("../../functions/scope.zig");
const context = @import("../../functions/context.zig");
const Api = @import("../../expressions/evaluate.zig").Api;
const generated = @import("genz_options").generated_analysis;
const Form = if (generated) Api.ModuleRequestForm else Requests.Form;
const Error = Lower.Error;

pub fn takeModuleFunction(frame: *Frame) Form {
    const state = frame.requests.?;
    const request = state.queue.next(frame.lowering.program.functions.native_modules) orelse return .Done;

    state.current = request;

    return zx.columns.view(Form, request.form);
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
