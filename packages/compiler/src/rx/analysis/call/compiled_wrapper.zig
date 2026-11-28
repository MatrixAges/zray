const std = @import("std");
const zx = @import("zx");
const frontend = @import("frontend");
const ir = zx.ir;

pub const Input = struct {
    file_name: []const u8,
    offset: usize,
    id: ir.FunctionId,
    types: ir.TypeTable,
    functions: ir.FunctionTable,
    native_modules: ir.NativeModuleTable,
};

pub fn build(allocator: std.mem.Allocator, input: Input) std.mem.Allocator.Error!ir.Program {
    const function = input.functions.at(@backingInt(input.id));

    var program: ir.Program = .{
        .file_name = input.file_name,
        .types = input.types,
        .stores = function.stores,
        .store_mode = function.store_mode,
        .input_type = function.input_type,
        .output_type = function.output_type,
        .output_ownership = function.output_ownership,
        .symbols = .{},
        .expressions = .{},
        .body = .{},
        .functions = input.functions,
        .native_modules = input.native_modules,
    };

    try frontend.writeForwardEntry(allocator, &program, .{
        .id = input.id,
        .parameter = .{
            .name = "$in",
            .type_id = function.input_type,
            .span = .{ .start = input.offset, .end = input.offset },
        },
        .unit = @backingInt(function.input_type) == @backingInt(ir.Scalar.void),
        .store_types = function.stores.types,
    });

    return program;
}

pub const Rejection = struct { code: []const u8, message: []const u8 };
const generated = @import("rx_options").generated_graph;
const rule = if (generated) @import("generated_rx_compiled_admission") else void;
const Admission = if (generated) @typeInfo(@TypeOf(rule.executeValue(undefined, undefined))).error_union.payload else void;

pub const Status = if (generated)
    @FieldType(Admission, "status")
else
    enum { Ready, Missing, Conflict, Unlinked, MissingExport, MissingFunction, Setter, Transaction };

pub fn reject(function: ?ir.FunctionId, functions: *const ir.FunctionStorage, setter: bool) ?Rejection {
    if (comptime generated) {
        const inspected = admit(function, functions, setter);

        return if (inspected.message) |message| .{ .code = inspected.code, .message = message } else null;
    }

    const status = check(function, functions, setter);

    return if (status == .Ready) null else rejection(status);
}

pub fn rejection(kind: Status) Rejection {
    return switch (kind) {
        .Missing => .{ .code = "module", .message = "compiled library is missing from the input set" },
        .Conflict => .{ .code = "module", .message = "compiled package instance has conflicting artifacts" },
        .Unlinked => .{ .code = "module", .message = "compiled library cannot be linked to the shared type table" },
        .MissingExport => .{ .code = "module", .message = "compiled package does not export the requested public module" },
        .MissingFunction => .{ .code = "module", .message = "Call.module requires an executable public module" },
        .Setter => .{ .code = "capability", .message = "Call.module cannot grant a setter; Store authorization belongs inside the published RX module" },
        .Transaction => .{ .code = "capability", .message = "compiled Store transactions require an explicit authorized RX module" },
        .Ready => unreachable,
    };
}

pub fn check(function: ?zx.ir.FunctionId, functions: *const zx.ir.FunctionStorage, setter: bool) Status {
    if (comptime generated) return admit(function, functions, setter).status;

    const row = @backingInt(function orelse return .MissingFunction);

    if (setter) return .Setter;
    if (functions.stores.items[row].count() != 0 and functions.store_modes.items[row] != .orchestration) return .Transaction;

    return .Ready;
}

pub fn facts(comptime Facts: type, function: ?ir.FunctionId, functions: *const ir.FunctionStorage, setter: bool) Facts {
    const row = if (function) |id| @backingInt(id) else null;

    return .{
        .executable = function != null,
        .setter = setter,
        .has_stores = if (row) |index| functions.stores.items[index].count() != 0 else false,
        .orchestration = if (row) |index| functions.store_modes.items[index] == .orchestration else false,
    };
}

fn admit(function: ?ir.FunctionId, functions: *const ir.FunctionStorage, setter: bool) Admission {
    var bytes: [256]u8 = undefined;
    var scratch = std.heap.FixedBufferAllocator.init(&bytes);
    const input = facts(std.meta.Child(rule.Input), function, functions, setter);

    return zx.columns.invoke(rule.executeValue, scratch.allocator(), &input) catch unreachable;
}
