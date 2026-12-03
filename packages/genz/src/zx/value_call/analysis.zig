const std = @import("std");
const zx = @import("zx");
const ir = @import("zx").ir;

pub fn functions(allocator: std.mem.Allocator, program: ir.Program) std.mem.Allocator.Error![]bool {
    const summary = try analyze(allocator, program);

    allocator.free(summary.pure);
    allocator.free(summary.local);
    allocator.free(summary.state.selected);
    allocator.free(summary.state.borrowed);
    allocator.free(summary.state.unboxed);
    allocator.free(summary.state.keys);
    allocator.free(summary.state.queries);
    allocator.free(summary.state.element_storage);

    return summary.values;
}

pub const Summary = struct { pure: []const bool, local: []const bool, values: []const bool, state: @import("../state_value/analysis.zig") };

pub fn analyze(allocator: std.mem.Allocator, program: ir.Program) std.mem.Allocator.Error!Summary {
    return @import("../function_analysis/generated.zig").summarize(allocator, program);
}

pub fn sharesAggregate(program: ir.Program, input: ir.TypeId, output: ir.TypeId) bool {
    return Relations.shared(program, input, output);
}

pub fn containsDescendant(program: ir.Program, parent: ir.TypeId, root: ir.TypeId) bool {
    return Relations.descendant(program, parent, root);
}

const Relations = struct {
    pub fn descendant(program: ir.Program, parent: ir.TypeId, root: ir.TypeId) bool {
        return query(zx.facade.Operation(@import("generated_genz_analysis_facade"), "TypeDescendant", "type_descendant"), program, .{ .parent = @backingInt(parent), .root = @backingInt(root) });
    }

    pub fn shared(program: ir.Program, input: ir.TypeId, output: ir.TypeId) bool {
        return query(zx.facade.Operation(@import("generated_genz_analysis_facade"), "TypeShared", "type_shared"), program, .{ .input = @backingInt(input), .output = @backingInt(output) });
    }

    fn query(comptime entry: type, program: ir.Program, arguments: anytype) bool {
        const Input = std.meta.Child(entry.Input);
        const types = ir.TypeTable.borrow(std.meta.Child(@FieldType(Input, "types")), program.types);

        const input: Input = input: {
            var value: Input = undefined;
            value.types = &types;

            inline for (@typeInfo(@TypeOf(arguments)).@"struct".field_names) |name| @field(value, name) = @field(arguments, name);

            break :input value;
        };

        var arena = std.heap.ArenaAllocator.init(if (@import("builtin").single_threaded) std.heap.page_allocator else std.heap.smp_allocator);

        defer arena.deinit();

        var storage: [4096]u8 = undefined;
        var buffered = std.heap.BufferFirstAllocator.init(&storage, arena.allocator());

        return zx.columns.invoke(entry.executeValue, buffered.allocator(), &input) catch @panic("invalid type relation query");
    }
};
