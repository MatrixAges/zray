const std = @import("std");
const frontend = @import("frontend");
const zx = @import("zx");
const ir = zx.ir;
const compiled = frontend.project.compiled;
const Self = @This();
const Error = std.mem.Allocator.Error;

pub const Bound = struct {
    functions: ir.FunctionStorage = .{},
    exports: compiled.ExportIndex,
    checked: []u64 = &.{},
};

pub const Target = struct {
    binding: *Bound,
    export_row: *const compiled.Export,
    pub fn ports(self: Target) frontend.project.signature_project.Ports {
        const function = @backingInt(self.export_row.function.?);

        return .{
            .input_type = @fromBackingInt(self.binding.functions.input_types.items[function]),
            .output_type = @fromBackingInt(self.binding.functions.output_types.items[function]),
        };
    }
    pub fn validate(self: Target, backing: std.mem.Allocator, context: *const frontend.Context, offset: usize, verified_prefix: bool) Error!?zx.Diagnostic {
        var temporary = std.heap.ArenaAllocator.init(backing);

        defer temporary.deinit();

        const id = self.export_row.function.?;
        const binding = self.binding;
        const functions = binding.functions.view();

        const program = try build(temporary.allocator(), .{
            .file_name = self.export_row.path,
            .offset = offset,
            .id = id,
            .types = context.types,
            .functions = functions,
            .native_modules = context.native_modules,
        });

        return frontend.validateIrExtending(backing, program, if (verified_prefix) functions else .{});
    }
};

allocator: std.mem.Allocator,
scratch: std.heap.ArenaAllocator,
bound: std.AutoHashMapUnmanaged(usize, *Bound) = .empty,
workspace: ?*compiled.CallWorkspace = null,
pub fn link(self: *Self, project: *frontend.project.Options, index: usize) !*Bound {
    const library = &project.compiled_libraries[index];
    const temporary = self.scratch.allocator();
    const binding = try temporary.create(Bound);
    binding.* = .{ .exports = .{} };
    const context = &project.context;

    const workspace = self.workspace orelse new: {
        const storage = try temporary.create(compiled.CallWorkspace);
        storage.* = try compiled.CallWorkspace.init(self.allocator, context);
        self.workspace = storage;

        break :new storage;
    };

    binding.exports = try compiled.ExportIndex.init(temporary, library.exports.len);

    try workspace.link(self.allocator, library.*, &binding.functions, .{
        .functions = temporary,
        .temporary = self.scratch.child_allocator,
        .export_buckets = binding.exports.buckets(),
    });

    const count = binding.functions.count();

    if (count != 0) {
        binding.checked = try temporary.alloc(u64, count / @bitSizeOf(u64) + 1);

        @memset(binding.checked, 0);
    }

    try binding.exports.finish(library.exports);

    workspace.publish(context);

    try self.bound.put(temporary, index, binding);

    return binding;
}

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
        const inspected = admit(facts(std.meta.Child(rule.Input), function, functions, setter));

        return if (inspected.message) |message| .{ .code = inspected.code, .message = message } else null;
    }

    const status = check(function, functions, setter);

    return if (status == .Ready) null else rejection(status);
}

pub fn rejection(kind: Status) Rejection {
    if (comptime generated) {
        const inspected = admit(.{
            .failure = kind,
            .executable = false,
            .setter = false,
            .has_stores = false,
            .orchestration = false,
        });

        return .{ .code = inspected.code, .message = inspected.message.? };
    }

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
    if (comptime generated) return admit(facts(std.meta.Child(rule.Input), function, functions, setter)).status;

    const row = @backingInt(function orelse return .MissingFunction);

    if (setter) return .Setter;
    if (functions.stores.items[row].count() != 0 and functions.store_modes.items[row] != .orchestration) return .Transaction;

    return .Ready;
}

pub fn facts(comptime Facts: type, function: ?ir.FunctionId, functions: *const ir.FunctionStorage, setter: bool) Facts {
    const row = if (function) |id| @backingInt(id) else null;

    return .{
        .failure = null,
        .executable = function != null,
        .setter = setter,
        .has_stores = if (row) |index| functions.stores.items[index].count() != 0 else false,
        .orchestration = if (row) |index| functions.store_modes.items[index] == .orchestration else false,
    };
}

fn admit(input: std.meta.Child(rule.Input)) Admission {
    var bytes: [256]u8 = undefined;
    var scratch = std.heap.FixedBufferAllocator.init(&bytes);

    return zx.columns.invoke(rule.executeValue, scratch.allocator(), &input) catch unreachable;
}
