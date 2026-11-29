const std = @import("std");
const zx = @import("zx");
const Types = @import("../../analysis/types.zig");
const NativeModule = @import("../native.zig");
const Member = NativeModule.Member;
const Native = @import("../interface.zig").Native;

pub fn analyze(arena: *std.heap.ArenaAllocator, types: *Types, entry: Native, module: zx.ir.NativeModuleId) zx.Error!@import("../native.zig").Result {
    const allocator = arena.allocator();
    const parsed = try @import("../declarations.zig").parse(allocator, entry.source, types.reporter);
    const view = View{ .value = parsed };
    const type_view = view.typeView();

    try @import("../../analysis/types/resolve.zig").initialize(types, type_view);

    for (entry.namespace) |part| {
        if (part.len == 0 or std.mem.indexOfScalar(u8, part, 0) != null or !std.unicode.utf8ValidateSlice(part)) return types.reporter.fail(.module, .{ .start = 0, .end = 0 }, "native namespaces require nonempty UTF-8 member names");
    }

    const declarations = type_view.declarations();
    const exports = try allocator.alloc(zx.ir.Export, declarations.count());
    var iterator = declarations.iterator();

    for (exports) |*item| {
        const declaration = iterator.next().?;

        item.* = .{ .name = try allocator.dupe(u8, declaration.name.text), .type_id = types.resolved.get(declaration.name.text).? };
    }

    const signatures = try @import("seed_signatures.zig").analyze(arena, types, view);
    const members = try allocator.alloc(Member, signatures.len);

    if (members.len != 0) {
        const namespace = try NativeModule.Publication.copyStrings(allocator, entry.namespace);
        const file_name = try allocator.dupe(u8, entry.path);

        for (members, signatures, 0..) |*member, signature, index| {
            const declaration = view.functionAt(index);
            const name = try allocator.dupe(u8, declaration.name.text);
            const path = try allocator.alloc([]const u8, namespace.len + 1);

            @memcpy(path[0..namespace.len], namespace);

            path[namespace.len] = name;

            member.* = .{ .name = name, .signature = .{
                .file_name = file_name,
                .input_type = signature.input,
                .output_type = signature.output,
                .output_ownership = .borrowed,
                .external = .{
                    .input = signature.native,
                    .module = module,
                    .member = path,
                    .export_name = name,
                    .allocator_argument = declaration.allocator_argument,
                    .io_argument = declaration.io_argument,
                    .process_argument = declaration.process_argument,
                    .expand_tuple = declaration.parameters.len > 1,
                    .fallible = declaration.fallible,
                    .errors = if (declaration.errors) |errors| try NativeModule.Publication.copyStrings(allocator, errors) else null,
                    .concurrent = declaration.concurrent,
                },
            } };
        }
    }

    return .{ .types = types.items.view(), .exports = exports, .members = members };
}

const native_declarations = @import("../declarations.zig");

const View = struct {
    value: native_declarations.Program,
    pub fn typeView(self: @This()) @import("type_views").Native {
        return .{ .items = self.value.types };
    }
    pub fn functionCount(self: @This()) usize {
        return self.value.functions.len;
    }

    pub fn functionAt(self: @This(), index: usize) native_declarations.Function {
        return self.value.functions[index];
    }
};
