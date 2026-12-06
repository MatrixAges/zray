const std = @import("std");
pub const source = @import("source.zig");
pub const syntax = @import("syntax.zig");
pub const ast = @import("ast.zig");
pub const ir = @import("ir.zig");
pub const utf8 = @import("utf8.zig");
pub const columns = @import("columns.zig");
pub const facade = @import("facade.zig");
pub const memory = @import("memory");
pub const parallel = @import("parallel.zig");
pub const Arena = memory.ScratchArena;

pub fn errorEffects(allocator: std.mem.Allocator, value: ir.Program) std.mem.Allocator.Error!?[]const []const u8 {
    const generated = @import("generated_core_facade");
    const view = @import("facade_view.zig");
    const RequestParam = @typeInfo(@TypeOf(generated.error_effects)).@"fn".param_types[1].?;
    const Request = view.DerefOne(RequestParam);
    const ContextField = @FieldType(Request, "context");
    const Context = view.DerefOne(ContextField);
    const TypesField = @FieldType(Context, "types");
    const Types = view.DerefOne(TypesField);
    const BaseField = @FieldType(Types, "base");
    const DeltaField = @FieldType(Types, "delta");
    const TypeTable = view.DerefOne(BaseField);
    const FunctionsField = @FieldType(Context, "functions");
    const Functions = view.DerefOne(FunctionsField);
    const ExternalFunctions = view.DerefOne(@FieldType(Functions, "external"));
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const base_types = ir.TypeTable.borrow(TypeTable, value.types);
    const delta_types = ir.TypeTable.borrow(TypeTable, .{});

    const types: Types = .{
        .base = if (@typeInfo(BaseField) == .pointer) &base_types else base_types,
        .delta = if (@typeInfo(DeltaField) == .pointer) &delta_types else delta_types,
    };

    var external_functions: ExternalFunctions = undefined;
    var functions: Functions = undefined;

    try ir.FunctionTable.bindAlloc(Functions, arena.allocator(), &functions, &external_functions, &value.functions);

    const context: Context = .{
        .types = if (@typeInfo(TypesField) == .pointer) &types else types,
        .functions = if (@typeInfo(FunctionsField) == .pointer) &functions else functions,
    };

    const request: Request = .{
        .context = if (@typeInfo(ContextField) == .pointer) &context else context,
        .expressions = columns.pointer(@FieldType(Request, "expressions"), &value.expressions),
        .control = columns.pointer(@FieldType(Request, "control"), value.body.control),
        .root = if (value.body.root) |id| @backingInt(id) else null,
        .contracts = try columns.viewAlloc(@FieldType(Request, "contracts"), arena.allocator(), &value.contracts, true),
        .stores = value.stores.count() != 0,
        .expression = 0,
        .program = true,
        .known = null,
    };

    const effects = (generated.error_effects(arena.allocator(), if (@typeInfo(RequestParam) == .pointer) &request else request) catch |err| switch (err) {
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
        return std.HashMapUnmanaged([]const u8, Value, Context, std.hash_map.default_max_load_percentage);
    }
};

pub const Sha256 = @import("sha256_backend").Sha256;
pub const Diagnostic = source.Diagnostic;
pub const Reporter = source.Reporter;
pub const Error = source.Error;
pub const Span = source.Span;
pub const ir_version: u32 = 38;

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
