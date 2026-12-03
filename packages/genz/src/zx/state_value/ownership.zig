const std = @import("std");
const zx = @import("zx");
const AstWriterStorage = @import("../construction/publication.zig").Writer;
const ir = @import("zx").ir;
const node = @import("../../node.zig");
const Lower = @import("../lower.zig");

pub const Projection = struct {
    const Ast = @import("execution_abi").layouts.@"zig:ast_rows";
    const emitter = zx.facade.Operation(@import("generated_execution_genz_facade"), "OwnershipProjection", "ownership_projection");

    pub fn publish(self: *Lower, type_id: ?u32, value: u32, ownership: *const Ast.OwnershipRequest) Lower.Error!Ast.ConvertedValue {
        const Request = std.meta.Child(emitter.Input);
        const Facts = std.meta.Child(@FieldType(Request, "facts"));
        const target = type_id orelse self.program.expressions.types[ownership.origin.?];
        const types = ir.TypeTable.borrow(std.meta.Child(@FieldType(Facts, "types")), self.program.types);
        const facts = Query.borrowFacts(Facts, self, &types);
        const ast_writer = AstWriterStorage.init(self);
        const writer = ast_writer.bind();

        const request: Request = .{
            .frame = @ptrCast(self),
            .writer = @ptrCast(&writer),
            .ownership = @import("zx").columns.pointer(@FieldType(Request, "ownership"), ownership),
            .type_id = target,
            .facts = &facts,
            .referenced = self.state_plan.borrowed,
            .names = self.type_names,
            .existing_names = self.task_declarations.functionNames(),
            .key = &self.state_plan.keys[target],
            .layouts = @ptrCast(self.state_layouts),
            .value = value,
            .declaration_base = @intCast(self.task_declarations.count()),
        };

        var scratch = std.heap.ArenaAllocator.init(self.workspace);
        var buffer: [std.heap.page_size_min]u8 = undefined;
        var buffered = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

        defer scratch.deinit();

        const published = emitter.executeIn(buffered.allocator(), &request) catch |err|
            return @import("../construction/publication.zig").failure(err);

        return .{ .root = published.root, .binding = published.binding, .body = published.body };
    }
};

pub const Query = struct {
    pub fn borrowFacts(comptime Facts: type, self: *const Lower, types: @FieldType(Facts, "types")) Facts {
        return .{
            .types = types,
            .selected = self.state_plan.selected,
            .counts = self.slot_counts,
            .first = self.plan.slot_first,
            .transfers = self.plan.transfers,
        };
    }
};
