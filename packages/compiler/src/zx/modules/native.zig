const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const Native = @import("interface.zig").Native;
const Members = @import("native/members.zig");
const Types = @import("../analysis/types.zig");
pub const Member = Members.Member;

pub const PublishedMembers = if (@import("parser_options").generated_parser)
    []const @import("function_import.zig")

else
    []const Member;

pub const Result = struct {
    types: ir.TypeTable,
    exports: []const ir.Export,
    members: PublishedMembers,
};

pub const Target = struct {
    types: *ir.TypeStorage,
    origins: ?*@import("nominal_origins.zig") = null,
};

pub fn loadSeed(arena: *std.heap.ArenaAllocator, entry: Native, module: ir.NativeModuleId, target: Target, reporter: *zx.Reporter, span: zx.Span) zx.Error!Result {
    const allocator = arena.allocator();
    var local: zx.Reporter = .{};
    var types = Types{ .native_interface = true, .allocator = allocator, .reporter = &local, .declarations = &.{}, .shared = if (target.origins) |items| Types.Shared{ .origins = items, .origin = .{ .native = entry.key() } } else null };

    types.items = target.types.*;
    target.types.* = .{};
    defer target.types.* = types.items;

    return @import("native/seed.zig").analyze(arena, &types, entry, module) catch |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;

        const issue = local.diagnostic.?;
        const location = zx.source.locate(entry.source, issue.span.start);
        const message = try std.fmt.allocPrint(allocator, "{s}:{d}:{d}: {s}", .{ entry.path, location.line, location.column, issue.message });

        return reporter.fail(issue.code, span, message);
    };
}

pub const Context = struct {
    const generated = @import("parser_options").generated_parser;

    pub fn valid(types: ir.TypeTable, modules: ir.NativeModuleTable) bool {
        if (comptime !generated) return @import("../ir/seed_native_modules.zig").validateContext(types, modules);

        const rule = @import("generated_native_modules");
        const Input = std.meta.Child(rule.Input);
        const table = ir.TypeTable.borrow(std.meta.Child(@FieldType(Input, "table")), types);

        const input: Input = .{
            .table = &table,
            .modules = zx.columns.pointer(@FieldType(Input, "modules"), &modules),
        };

        var scratch = std.heap.FixedBufferAllocator.init(&.{});

        return zx.columns.invoke(rule.executeValue, scratch.allocator(), &input) catch unreachable;
    }
    pub fn copy(allocator: std.mem.Allocator, modules: ir.NativeModuleTable) std.mem.Allocator.Error!ir.NativeModuleTable {
        var result = try storage(allocator, modules);

        if (comptime generated) return result.view();

        return result.finish(allocator);
    }
    pub fn storage(allocator: std.mem.Allocator, modules: ir.NativeModuleTable) std.mem.Allocator.Error!ir.NativeModuleStorage {
        if (comptime !generated) return storageSeed(allocator, modules);

        const count = modules.count();

        if (count == 0) return .{};
        if (count > std.math.maxInt(u32)) return error.OutOfMemory;

        const entry = @import("generated_native_context_copy");
        const Parameter = @typeInfo(@TypeOf(entry.executeIn)).@"fn".param_types[1].?;
        const Input = if (@typeInfo(Parameter) == .pointer) std.meta.Child(Parameter) else Parameter;
        const source = zx.columns.columns(Input, modules);

        const copied = entry.executeIn(allocator, if (@typeInfo(Parameter) == .pointer) &source else source) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
            else => unreachable,
        };

        return zx.columns.storage.adopt(ir.NativeModuleStorage, copied);
    }
    fn storageSeed(allocator: std.mem.Allocator, modules: ir.NativeModuleTable) std.mem.Allocator.Error!ir.NativeModuleStorage {
        var result: ir.NativeModuleStorage = .{};

        errdefer result.deinit(allocator);

        for (0..modules.count()) |index| {
            var module = modules.at(index);

            module.specifier = try allocator.dupe(u8, module.specifier);
            module.identity = if (module.identity) |identity| try allocator.dupe(u8, identity) else null;
            module.import_name = try allocator.dupe(u8, module.import_name);
            const namespace = try allocator.alloc([]const u8, module.type_namespace.len);

            for (module.type_namespace, namespace) |name, *owned| owned.* = try allocator.dupe(u8, name);

            module.type_namespace = namespace;

            const names = try allocator.alloc([]const u8, module.types.count());
            const ids = try allocator.dupe(u32, module.types.type_ids);

            for (module.types.names, names) |name, *owned| owned.* = try allocator.dupe(u8, name);

            module.types = .{ .names = names, .type_ids = ids };

            try result.append(allocator, module);
        }

        return result;
    }
};
