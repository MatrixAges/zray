const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const Rule = zx.facade.Operation(@import("generated_frontend_modules_facade"), "TestTier", "test_tier");

pub const ProviderBinding = struct { capability: []const u8, provider: []const u8, scope_depth: u32 = 0, args: []const u8 = "" };
pub const Tier = enum { Pure, TargetPure, Sandboxed, HostEffectful, Uncacheable };
pub const Report = struct { tier: Tier, cacheable: bool, transitive_ir_digest: []const u8, provider_bindings_digest: []const u8, capabilities: []const []const u8, has_os: bool, has_state: bool, has_ffi: bool };

pub fn classify(allocator: std.mem.Allocator, backing: std.mem.Allocator, functions: ir.FunctionTable, table: ir.TypeTable, natives: ir.NativeModuleTable, program: *const ir.Program, roots: []const u32, provider_bindings: []const ProviderBinding, is_gateway: bool) zx.HostError!Report {
    var scratch = std.heap.ArenaAllocator.init(backing);

    defer scratch.deinit();

    const temp = scratch.allocator();
    const bindings = try temp.alloc(std.meta.Elem(@FieldType(Rule.ValueInput, "provider_bindings")), provider_bindings.len);

    for (bindings, provider_bindings) |*dst, b| dst.* = .{ .capability = b.capability, .provider = b.provider, .scope_depth = b.scope_depth, .args = b.args };

    const Functions = @FieldType(Rule.ValueInput, "functions");
    var bound: Functions = undefined;
    var external: zx.facade.DerefOne(@FieldType(Functions, "external")) = undefined;

    ir.FunctionTable.bind(Functions, &bound, &external, &functions);

    const res = Rule.executeCanonical(temp, .{ .functions = bound, .table = ir.TypeTable.borrow(@FieldType(Rule.ValueInput, "table"), table), .native_specifiers = natives.specifiers, .entry_expressions = zx.columns.view(@FieldType(Rule.ValueInput, "entry_expressions"), program.expressions), .entry_stores = zx.columns.view(@FieldType(Rule.ValueInput, "entry_stores"), program.stores), .entry_roots = roots, .provider_bindings = bindings, .is_gateway = is_gateway, .windows = @import("builtin").os.tag == .windows }) catch |err| return switch (@as(anyerror, err)) {
        error.OutOfMemory => error.OutOfMemory,
        else => error.InternalOverflow,
    };

    const caps = try allocator.alloc([]const u8, res.capabilities.len);

    for (caps, res.capabilities) |*dst, c| dst.* = try allocator.dupe(u8, c);

    return .{ .tier = @enumFromInt(@intFromEnum(res.tier)), .cacheable = res.cacheable, .transitive_ir_digest = try allocator.dupe(u8, res.transitive_ir_digest), .provider_bindings_digest = try allocator.dupe(u8, res.provider_bindings_digest), .capabilities = caps, .has_os = res.has_os, .has_state = res.has_state, .has_ffi = res.has_ffi };
}
