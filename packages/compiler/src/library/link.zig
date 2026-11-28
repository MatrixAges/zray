const std = @import("std");
const zx = @import("zx");
const generated = @import("parser_options").generated_parser;
const frontend = @import("frontend");
const ir = @import("zx").ir;
const model = @import("root.zig");
const artifact = frontend.project.artifact;
const Types = artifact.type_link.Table;
const Initializers = @import("initializers.zig");
pub const Error = Types.Error || artifact.Error || Initializers.Error || error{ ConflictingInterface, InvalidAnalysis, InvalidIr, DuplicateExport, ConflictingStore, InvalidLibrary };

pub fn link(allocator: std.mem.Allocator, inputs: []const model.Input) Error!model.Result {
    if (inputs.len == 0) return error.InvalidModule;

    var arena = std.heap.ArenaAllocator.init(allocator);

    errdefer arena.deinit();

    const owned = arena.allocator();
    var temporary = std.heap.ArenaAllocator.init(allocator);

    defer temporary.deinit();

    const scratch = temporary.allocator();
    var types = try Types.init(owned);
    var functions: ir.FunctionStorage = .{};
    var native_modules: ir.NativeModuleStorage = .{};
    var initializers = Initializers{ .allocator = owned, .scratch = scratch, .types = &types, .functions = &functions, .registry = .{ .allocator = allocator } };

    defer initializers.registry.deinit();

    const exports = try owned.alloc(model.Export, inputs.len);
    var name_buffer: [1024]u8 = undefined;
    var name_memory = std.heap.BufferFirstAllocator.init(&name_buffer, scratch);
    var names: ExportAdmission = .{};

    for (inputs, 0..) |input, row| {
        try names.admit(name_memory.allocator(), input.name, row, input.analysis.value == .ir);

        const program = input.analysis.value.ir;

        var nodes = try artifact.program_link.append(.{
            .program = program,
            .nominal_types = input.analysis.nominal_types,
        }, .{
            .allocator = owned,
            .temporary = scratch,
            .types = &types,
            .functions = &functions,
            .native_modules = &native_modules,
        });

        const range = nodes.functions.range;

        try initializers.registry.merge(owned, input.analysis.store_initializers, .{ .first = range.first, .count = range.count, .prefix = range.prefix }, &.{ .local = &functions }, true);
        for (input.initializers) |*initial| try initializers.source(initial.borrow(), input.analysis.nominal_types);
        for (input.borrowed_initializers) |initial| try initializers.source(initial, input.analysis.nominal_types);

        const function_id = try bindEntry(&functions, &nodes, program, input.analysis.entry_function, scratch);

        try @import("publication/host.zig").publish(owned, exports, row, input, function_id, &nodes);
    }

    const program = ir.Program{
        .file_name = "library",
        .types = types.items.view(),
        .input_type = @fromBackingInt(@intCast(@backingInt(ir.Scalar.void))),
        .output_type = @fromBackingInt(@intCast(@backingInt(ir.Scalar.void))),
        .symbols = .{},
        .expressions = .{},
        .body = .{},
        .functions = functions.view(),
        .native_modules = native_modules.view(),
        .type_only = true,
    };

    const result = model.Result{ .arena = arena, .program = program, .exports = exports, .nominal_types = types.origins.items.view(), .store_initializers = initializers.registry.rows.items };

    try frontend.project.compiled.validateLinked(allocator, result.graph());

    return result;
}

fn bindEntry(functions: *ir.FunctionStorage, nodes: *frontend.ArtifactNodes, program: ir.Program, requested: ?ir.FunctionId, scratch: std.mem.Allocator) artifact.Error!?ir.FunctionId {
    if (!generated) {
        if (requested) |id| return try nodes.functionId(id);
        if (program.type_only) return null;
        if (functions.count() == std.math.maxInt(u32)) return error.OutOfMemory;

        const id: ir.FunctionId = @fromBackingInt(@as(u32, @intCast(functions.count())));

        try nodes.appendProgram(functions, &program, scratch);

        return id;
    }

    const entry = @import("generated_library_public_entry");
    const range = nodes.functions.range;

    const input: std.meta.Child(entry.Input) = .{
        .requested = if (requested) |id| @backingInt(id) else null,
        .first = range.first,
        .count = range.count,
        .next = functions.count(),
        .type_only = program.type_only,
    };

    var fixed = std.heap.FixedBufferAllocator.init(&.{});
    const plan = zx.columns.invoke(entry.executeValue, fixed.allocator(), &input) catch unreachable;

    switch (plan.kind) {
        .Invalid => return error.InvalidModule,
        .Full => return error.OutOfMemory,
        .Declaration => return null,
        .Existing => {},
        .Body => try nodes.appendProgram(functions, &program, scratch),
    }

    return @fromBackingInt(plan.id.?);
}

const ExportAdmission = struct {
    const AdmissionError = std.mem.Allocator.Error || error{ InvalidModule, DuplicateExport, InvalidAnalysis };
    names: frontend.project.source_index.Owned = .{},
    fn admit(self: *ExportAdmission, allocator: std.mem.Allocator, name: []const u8, row: usize, analyzed: bool) AdmissionError!void {
        if (!generated) {
            if (name.len == 0 or std.mem.indexOfScalar(u8, name, 0) != null or !std.unicode.utf8ValidateSlice(name)) return error.InvalidModule;
            if (try self.names.register(allocator, name, row) != null) return error.DuplicateExport;
            if (!analyzed) return error.InvalidAnalysis;

            return;
        }

        const Admission = StateCall(@import("generated_library_export_admission").executeState);

        const result = Admission.run(allocator, .{
            .index = self.names.state,
            .name = name,
            .row = std.math.cast(u32, row) orelse return error.OutOfMemory,
            .analyzed = analyzed,
        }) catch |err| return failure(err);

        self.names.state = result.index;

        return switch (result.status) {
            .Accepted => {},
            .InvalidName => error.InvalidModule,
            .Duplicate => error.DuplicateExport,
            .InvalidAnalysis => error.InvalidAnalysis,
        };
    }

    fn StateCall(comptime execute: anytype) type {
        const function = @typeInfo(@TypeOf(execute)).@"fn";
        const Parameter = function.param_types[1].?;
        const indirect = @typeInfo(Parameter) == .pointer;

        return struct {
            pub const Input = if (indirect) std.meta.Child(Parameter) else Parameter;

            pub fn run(allocator: std.mem.Allocator, input: Input) function.return_type.? {
                return execute(allocator, if (indirect) &input else input);
            }
        };
    }

    fn failure(err: anyerror) std.mem.Allocator.Error {
        return switch (err) {
            error.OutOfMemory, error.IntegerOverflow, error.Overflow => error.OutOfMemory,
            else => unreachable,
        };
    }
};
