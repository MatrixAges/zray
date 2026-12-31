const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const Scope = @import("package_scope.zig").Scope;
const Rule = zx.facade.Operation(@import("generated_frontend_modules_facade"), "CapabilityFirewall", "capability_firewall");
const Input = Rule.ValueInput;
pub const Violation = struct { path: []const u8, message: []const u8 };

pub fn check(allocator: std.mem.Allocator, backing: std.mem.Allocator, functions: ir.FunctionTable, table: ir.TypeTable, natives: ir.NativeModuleTable, program: *const ir.Program, roots: []const u32, scopes: []const Scope) zx.HostError!?Violation {
    if (!hasExternal(scopes)) return null;

    var scratch = std.heap.ArenaAllocator.init(backing);

    defer scratch.deinit();

    const temp = scratch.allocator();
    const policies = try temp.alloc(std.meta.Elem(@FieldType(Input, "scopes")), scopes.len);

    for (policies, scopes) |*policy, s| policy.* = .{
        .root = s.root, .external = s.external, .package_name = s.package_name,
        .allowed_caps = s.allowed_caps, .allow_ffi = s.allow_ffi, .via_chain = s.via_chain,
    };

    const Functions = @FieldType(Input, "functions");
    var bound: Functions = undefined;
    var external: zx.facade.DerefOne(@FieldType(Functions, "external")) = undefined;

    ir.FunctionTable.bind(Functions, &bound, &external, &functions);

    const result = Rule.executeCanonical(temp, .{
        .functions = bound, .table = ir.TypeTable.borrow(@FieldType(Input, "table"), table),
        .native_specifiers = natives.specifiers, .scopes = policies,
        .entry_expressions = zx.columns.view(@FieldType(Input, "entry_expressions"), program.expressions),
        .entry_input_type = @backingInt(program.input_type), .entry_roots = roots,
        .windows = @import("builtin").os.tag == .windows,
    }) catch |err| return switch (@as(anyerror, err)) {
        error.OutOfMemory => error.OutOfMemory,
        else => error.InternalOverflow,
    };

    const issue = result.violation orelse return null;

    return .{ .path = try allocator.dupe(u8, issue.path), .message = try allocator.dupe(u8, issue.message) };
}

fn hasExternal(scopes: []const Scope) bool {
    for (scopes) |s| if (s.external) return true;

    return false;
}
