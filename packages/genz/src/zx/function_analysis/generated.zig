const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const columns = zx.columns;
const generated = @import("generated_function_facts");
const Input = std.meta.Child(generated.Input);
const Program = std.meta.Child(@FieldType(Input, "program"));
const Functions = std.meta.Child(@FieldType(Program, "functions"));
const Errors = std.meta.Child(@FieldType(Input, "errors"));
const Boundaries = std.meta.Child(@FieldType(Input, "boundaries"));

pub const Facts = struct {
    value: @import("../value_call/analysis.zig").Summary,
    io: []const bool,
    process: []const bool,
    tasks: []const bool,
    fresh_outputs: []const bool,
    constructed_outputs: []const bool,
    identity_free: []const bool,
    errors: []const ?[]const []const u8,
    return_allocations: []const bool,
    layout_types: []const @import("../iteration_layout.zig").Generated.Type,
    grows: []const bool,
};

/// Borrowed program views remain available until the analyzed result has been published.
pub fn analyze(allocator: std.mem.Allocator, workspace: std.mem.Allocator, program: ir.Program, exported: []const ir.FunctionId) std.mem.Allocator.Error!Facts {
    var scratch = std.heap.ArenaAllocator.init(workspace);

    defer scratch.deinit();

    const temporary = scratch.allocator();
    const sources = try ErrorSources.collect(temporary, program.types, program.functions);

    defer sources.deinit();

    const types = ir.TypeTable.borrow(std.meta.Child(@FieldType(Program, "types")), program.types);
    var functions: Functions = undefined;

    inline for (@typeInfo(Functions).@"struct".field_names) |name| {
        @field(functions, name) = columns.slice(@FieldType(Functions, name), @field(program.functions, name));
    }

    const view = Program{
        .types = &types,
        .symbols = columns.pointer(@FieldType(Program, "symbols"), &program.symbols),
        .functions = &functions,
        .stores = columns.pointer(@FieldType(Program, "stores"), &program.stores),
        .expressions = columns.pointer(@FieldType(Program, "expressions"), &program.expressions),
        .contracts = columns.pointer(@FieldType(Program, "contracts"), &program.contracts),
        .control = columns.pointer(@FieldType(Program, "control"), program.body.control),
        .root = if (program.body.root) |root| @backingInt(root) else null,
        .output_type = @backingInt(program.output_type),
    };

    const error_sources: Errors = .{
        .names = sources.columns.names,
        .unknown = sources.columns.unknown,
        .callees = sources.columns.callees,
    };

    comptime std.debug.assert(@typeInfo(ir.FunctionId).@"enum".tag_type == u32);

    const boundaries: Boundaries = .{
        .input_type = @backingInt(program.input_type),
        .output_type = @backingInt(program.output_type),
        .exported = @ptrCast(exported),
    };

    const Allocators = std.meta.Child(@FieldType(Input, "allocators"));

    const allocators: Allocators = .{
        .owned = @ptrCast(&allocator),
    };

    const input: Input = .{
        .program = &view,
        .errors = &error_sources,
        .boundaries = &boundaries,
        .allocators = &allocators,
    };

    const output = generated.executeIn(temporary, &input) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => unreachable,
    };

    const groups = try temporary.alloc([]const []const u8, output.groups.len);

    for (groups, output.groups) |*target, group| target.* = try allocator.dupe([]const u8, group);

    const errors = try allocator.alloc(?[]const []const u8, output.error_groups.len);

    for (errors, output.error_groups) |*target, group| target.* = if (group) |index| groups[index] else null;

    return .{
        .value = .{
            .pure = try allocator.dupe(bool, output.pure),
            .local = try allocator.dupe(bool, output.local),
            .values = try allocator.dupe(bool, output.values),
            .state = .{
                .element_storage = try allocator.dupe(bool, output.element_storage),
                .selected = try allocator.dupe(bool, output.selected),
                .borrowed = try allocator.dupe(bool, output.borrowed),
                .queries = try allocator.dupe(std.meta.Elem(@TypeOf(output.state_queries)), output.state_queries),
                .keys = std.mem.bytesAsSlice([32]u8, try allocator.dupe(u8, output.keys)),
            },
        },
        .io = try allocator.dupe(bool, output.io),
        .process = try allocator.dupe(bool, output.process),
        .tasks = try allocator.dupe(bool, output.tasks),
        .grows = try allocator.dupe(bool, output.grows),
        .fresh_outputs = try allocator.dupe(bool, output.fresh_outputs),
        .constructed_outputs = try allocator.dupe(bool, output.constructed_outputs),
        .identity_free = try allocator.dupe(bool, output.identity_free),
        .errors = errors,
        .return_allocations = try allocator.dupe(bool, output.return_allocations),
        .layout_types = try allocator.dupe(std.meta.Elem(@TypeOf(output.layout_types)), output.layout_types),
    };
}

const ErrorSources = struct {
    const scanner = @import("generated_function_error_sources");
    const ScanInput = std.meta.Child(scanner.Input);
    const Context = std.meta.Child(@FieldType(ScanInput, "context"));
    const Tables = std.meta.Child(@FieldType(Context, "types"));
    const FunctionColumns = std.meta.Child(@FieldType(Context, "functions"));

    const Columns = struct {
        names: [][]const []const u8,
        unknown: []bool,
        callees: [][]const u32,
    };
    const Sources = struct {
        allocator: std.mem.Allocator,
        columns: Columns,
        arenas: []std.heap.ArenaAllocator,
        pub fn deinit(self: Sources) void {
            for (self.arenas) |*arena| arena.deinit();

            self.allocator.free(self.arenas);
            self.allocator.free(self.columns.callees);
            self.allocator.free(self.columns.unknown);
            self.allocator.free(self.columns.names);
        }
    };
    pub fn collect(allocator: std.mem.Allocator, types: ir.TypeTable, functions: ir.FunctionTable) std.mem.Allocator.Error!Sources {
        const count = functions.count();
        const names = try allocator.alloc([]const []const u8, count);

        errdefer allocator.free(names);

        const unknown = try allocator.alloc(bool, count);

        errdefer allocator.free(unknown);

        const callees = try allocator.alloc([]const u32, count);

        errdefer allocator.free(callees);

        const arenas = try allocator.alloc(std.heap.ArenaAllocator, @max(@min(zx.parallel.width(), count), 1));

        errdefer allocator.free(arenas);

        for (arenas) |*arena| arena.* = .init(std.heap.smp_allocator);

        errdefer for (arenas) |*arena| arena.deinit();

        const base = ir.TypeTable.borrow(std.meta.Child(@FieldType(Tables, "base")), types);
        const delta = ir.TypeTable.borrow(std.meta.Child(@FieldType(Tables, "delta")), .{});
        const tables: Tables = .{ .base = &base, .delta = &delta };
        const borrowed_functions = zx.columns.borrow(FunctionColumns, &functions);
        const context: Context = .{ .types = &tables, .functions = &borrowed_functions };
        const collected: Columns = .{ .names = names, .unknown = unknown, .callees = callees };
        var work = Visits{ .context = &context, .columns = collected, .arenas = arenas };

        zx.parallel.spread(Visits, &work, Visits.run, arenas.len);

        if (work.failed.load(.monotonic)) return error.OutOfMemory;

        return .{ .allocator = allocator, .columns = collected, .arenas = arenas };
    }
    const Visits = struct {
        context: *const Context,
        columns: Columns,
        arenas: []std.heap.ArenaAllocator,
        next: std.atomic.Value(usize) = .init(0),
        failed: std.atomic.Value(bool) = .init(false),
        fn run(self: *@This(), participant: usize) void {
            var scratch = std.heap.ArenaAllocator.init(std.heap.smp_allocator);

            defer scratch.deinit();

            const lasting = self.arenas[participant].allocator();

            while (!self.failed.load(.monotonic)) {
                const index = self.next.fetchAdd(1, .monotonic);

                if (index >= self.columns.names.len) return;

                _ = scratch.reset(.retain_capacity);

                const input: ScanInput = .{ .context = self.context, .index = index };

                const output = scanner.executeIn(scratch.allocator(), &input) catch {
                    self.failed.store(true, .monotonic);

                    return;
                };

                self.columns.names[index] = lasting.dupe([]const u8, output.names) catch {
                    self.failed.store(true, .monotonic);

                    return;
                };

                self.columns.callees[index] = lasting.dupe(u32, output.callees) catch {
                    self.failed.store(true, .monotonic);

                    return;
                };

                self.columns.unknown[index] = output.unknown;
            }
        }
    };
};
