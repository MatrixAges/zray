const std = @import("std");
pub const source = @import("source.zig");
pub const syntax = @import("syntax.zig");
pub const ast = @import("ast.zig");
pub const ir = @import("ir.zig");
pub const utf8 = @import("utf8.zig");
pub const columns = @import("columns.zig");
pub const facade = @import("facade.zig");
pub const simd = @import("simd");
pub const memory = @import("memory");
pub const parallel = @import("parallel.zig");
pub const profile = @import("profile.zig");
pub const Arena = memory.ScratchArena;

pub fn errorEffects(allocator: std.mem.Allocator, value: ir.Program) std.mem.Allocator.Error!?[]const []const u8 {
    const generated = @import("generated_core_facade");
    const Param = @typeInfo(@TypeOf(generated.error_effects)).@"fn".param_types[1].?;
    const by_ptr = @typeInfo(Param) == .pointer and @typeInfo(Param).pointer.size == .one;
    const Request = facade.DerefOne(Param);
    const Context = @FieldType(Request, "context");
    const Types = @FieldType(Context, "types");
    const TypeTable = @FieldType(Types, "base");
    const Functions = @FieldType(Context, "functions");
    const ExternalFunctions = @FieldType(Functions, "external");
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    var external_functions: ExternalFunctions = undefined;
    var functions: Functions = undefined;

    ir.FunctionTable.bind(Functions, &functions, &external_functions, &value.functions);

    const request: Request = .{
        .context = .{
            .types = .{
                .base = ir.TypeTable.borrow(TypeTable, value.types),
                .delta = ir.TypeTable.borrow(TypeTable, .{}),
            },
            .functions = functions,
        },
        .expressions = columns.borrow(@FieldType(Request, "expressions"), &value.expressions),
        .control = columns.borrow(@FieldType(Request, "control"), value.body.control),
        .root = if (value.body.root) |id| @backingInt(id) else null,
        .contracts = columns.borrow(@FieldType(Request, "contracts"), &value.contracts),
        .stores = value.stores.count() != 0,
        .expression = 0,
        .program = true,
        .proven_bounds = null,
        .known = null,
    };

    const effects = (generated.error_effects(arena.allocator(), if (by_ptr) &request else request) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => unreachable,
    }) orelse return null;

    return try allocator.dupe([]const u8, effects);
}

pub const bytes = struct {
    const fast = @import("bytes_backend");
    pub const equal = fast.equal;
    pub const hash = fast.hash;
    pub const StringId = @import("bytes/intern.zig").StringId;
    pub const StringInterner = @import("bytes/intern.zig").StringInterner;

    /// Keys maps by byte strings hashed and compared through `hash` and `equal`.
    pub const Context = struct {
        pub fn hash(_: Context, key: []const u8) u64 {
            return bytes.hash(0, key);
        }
        pub fn eql(_: Context, left: []const u8, right: []const u8) bool {
            return equal(left, right);
        }
    };
    pub fn Map(comptime Value: type) type {
        return simd.SimdMap([]const u8, Value, Context);
    }
};

pub const Sha256 = @import("sha256_backend").Sha256;
pub const Diagnostic = source.Diagnostic;
pub const Reporter = source.Reporter;
pub const HostError = source.HostError;
pub const Error = source.Error;
pub const Span = source.Span;
pub const ir_version: u32 = 44;

pub const native_lookup = struct {
    pub const marker = "$zray";
    pub const field = "resolveNative";

    pub fn Resolver(comptime modules: []const type) type {
        return struct {
            pub fn resolve(comptime name: []const u8) @TypeOf(@field(owner(name), name)) {
                return @field(owner(name), name);
            }
            fn owner(comptime name: []const u8) type {
                @setEvalBranchQuota(10_000);

                if (@hasDecl(modules[0], name)) return modules[0];

                var match: ?type = null;

                inline for (modules[1..]) |module| {
                    if (@hasDecl(module, name)) {
                        if (match != null) @compileError("More than one native module exports " ++ name);
                        match = module;
                    }
                }

                return match orelse @compileError("No native module exports " ++ name);
            }
        };
    }
};
