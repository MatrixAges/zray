const std = @import("std");
const frontend = @import("frontend");
const zx = @import("zx");
const ir = zx.ir;
const compiled = frontend.project.compiled;
const Self = @This();
const Error = zx.HostError;

pub const Bound = struct {
    functions: ir.FunctionStorage = .{},
    exports: compiled.ExportIndex,
    checked: []u64 = &.{},
};

pub const Target = struct {
    binding: *Bound,
    export_row: *const compiled.Export,
    pub fn validate(self: Target, backing: std.mem.Allocator, context: *const frontend.Context, offset: usize, verified_prefix: bool) Error!?zx.Diagnostic {
        var temporary = std.heap.ArenaAllocator.init(backing);

        defer temporary.deinit();

        const id = self.export_row.function.?;
        const binding = self.binding;
        const functions = binding.functions.view();
        const function = functions.at(@backingInt(id));

        var program: ir.Program = .{
            .file_name = self.export_row.path,
            .types = context.types,
            .stores = function.stores,
            .store_mode = function.store_mode,
            .input_type = function.input_type,
            .output_type = function.output_type,
            .output_ownership = function.output_ownership,
            .symbols = .{},
            .expressions = .{},
            .body = .{},
            .functions = functions,
            .native_modules = context.native_modules,
        };

        try frontend.writeForwardEntry(temporary.allocator(), &program, .{
            .id = id,
            .parameter = .{
                .name = "$in",
                .type_id = function.input_type,
                .span = .{ .start = offset, .end = offset },
            },
            .unit = @backingInt(function.input_type) == @backingInt(ir.Scalar.void),
            .store_types = function.stores.types,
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

    workspace.publish(context);

    try self.bound.put(temporary, index, binding);

    return binding;
}

pub fn bindMember(comptime Member: type, function: ir.FunctionId, functions: *const ir.FunctionStorage) Member {
    const row = @backingInt(function);

    return .{
        .input_type = functions.input_types.items[row],
        .output_type = functions.output_types.items[row],
        .store_count = functions.stores.items[row].count(),
        .store_mode = @fromBackingInt(@backingInt(functions.store_modes.items[row])),
        .mut_mask = functions.mut_masks.items[row],
    };
}
