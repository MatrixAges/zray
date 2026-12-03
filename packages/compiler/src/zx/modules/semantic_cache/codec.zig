const std = @import("std");
const zx = @import("zx");
const Artifact = @import("../artifact.zig");
pub const marker = @import("generated_bootstrap_constants").@"zx.constants".semantic_cache_marker;

const Payload = struct { ir_version: u32, context_digest: [32]u8, module: Artifact.Module };
pub const Decoded = struct { result: Artifact.Result, context_digest: [32]u8 };
pub const Error = std.mem.Allocator.Error || error{InvalidCache};

pub fn encode(allocator: std.mem.Allocator, module: Artifact.Module, context_digest: [32]u8, compiler_digest: [32]u8) std.mem.Allocator.Error![]u8 {
    var out: std.Io.Writer.Allocating = .init(allocator);

    defer out.deinit();

    try encodeInto(&out, module, context_digest, compiler_digest);

    return out.toOwnedSlice();
}

pub fn encodeInto(out: *std.Io.Writer.Allocating, module: Artifact.Module, context_digest: [32]u8, compiler_digest: [32]u8) std.mem.Allocator.Error!void {
    const value = Payload{ .ir_version = zx.ir_version, .context_digest = context_digest, .module = module };
    const layout = zx.facade.Operation(@import("generated_frontend_modules_facade"), "SemanticCacheLayout", "semantic_cache_layout");
    const sealing = zx.facade.Operation(@import("generated_frontend_modules_facade"), "SemanticCacheSeal", "semantic_cache_seal");

    const payload_start: usize = start: {
        var buffer: [2048]u8 = undefined;
        var scratch = std.heap.FixedBufferAllocator.init(&buffer);
        const shape = layout.executeIn(scratch.allocator(), compiler_digest.len) catch unreachable;

        break :start @intCast(shape.payload_start);
    };

    try Artifact.Json.writeInto(out, value, payload_start);

    const encoded = out.writer.buffered();

    const input: std.meta.Child(sealing.Input) = .{
        .compiler = &compiler_digest,
        .payload = encoded[payload_start..],
    };

    var buffer: [2048]u8 = undefined;
    var scratch = std.heap.FixedBufferAllocator.init(&buffer);

    const header = sealing.executeIn(scratch.allocator(), &input) catch |err| {
        std.debug.panic("semantic cache header could not be written: {s}", .{@errorName(err)});
    };

    std.debug.assert(header.len == payload_start);
    @memcpy(encoded[0..payload_start], header);
}

pub fn decode(allocator: std.mem.Allocator, bytes: []const u8, compiler_digest: [32]u8) Error!Decoded {
    return decodeForPath(allocator, bytes, compiler_digest, null);
}

pub fn decodeForPath(allocator: std.mem.Allocator, bytes: []const u8, compiler_digest: [32]u8, expected: ?[]const u8) Error!Decoded {
    const opening = zx.facade.OperationWith(@import("generated_frontend_modules_facade"), "SemanticCacheOpen", "semantic_cache_open", .{ .wrap_out = true });

    const input: std.meta.Child(opening.Input) = .{
        .source = bytes,
        .compiler = &compiler_digest,
        .ir_version = zx.ir_version,
    };

    var buffer: [2048]u8 = undefined;
    var scratch = std.heap.FixedBufferAllocator.init(&buffer);

    const payload = (zx.columns.invoke(opening.executeIn, scratch.allocator(), &input) catch |err| {
        std.debug.panic("semantic cache header could not be checked: {s}", .{@errorName(err)});
    }) orelse return error.InvalidCache;

    const maximum_depth: usize = @intCast(payload.maximum_depth);
    var arena = std.heap.ArenaAllocator.init(allocator);

    errdefer arena.deinit();

    const memory = arena.allocator();
    const scanner = Artifact.Json;

    if (!payload.current_ir) {
        const version = scanner.parse(struct { ir_version: u32 }, memory, payload.bytes, maximum_depth, .{ .ignore_unknown_fields = true }) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return error.InvalidCache,
        };

        const rule = zx.facade.Operation(@import("generated_frontend_modules_facade"), "SemanticCacheVersion", "semantic_cache_version");
        const version_input: std.meta.Child(rule.Input) = .{ .actual = version.ir_version, .expected = zx.ir_version };

        const ok = rule.executeIn(memory, &version_input) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
            else => unreachable,
        };

        if (!ok) return error.InvalidCache;
    }

    const parsed = scanner.parse(Payload, memory, payload.bytes, maximum_depth, .{ .allocate = .alloc_always }) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.InvalidCache,
    };

    if (!try Admission.validate(allocator, &parsed.module, expected)) return error.InvalidCache;

    return .{ .result = .{ .arena = arena, .value = parsed.module }, .context_digest = parsed.context_digest };
}

const Admission = struct {
    const ir = zx.ir;
    const columns = zx.columns;
    const FunctionImport = @import("../function_import.zig");
    const rule = zx.facade.Operation(@import("generated_frontend_modules_facade"), "SemanticCacheAdmit", "semantic_cache_admit");
    const Input = std.meta.Child(rule.Input);
    const Header = std.meta.Child(@FieldType(Input, "header"));
    const Function = std.meta.Child(@typeInfo(@FieldType(Input, "function_body")).optional.child);
    const Bindings = std.meta.Child(@FieldType(Input, "imports"));
    const AllocationError = std.mem.Allocator.Error;

    pub fn validate(allocator: std.mem.Allocator, module: *const Artifact.Module, expected: ?[]const u8) AllocationError!bool {
        var arena = std.heap.ArenaAllocator.init(allocator);
        var buffer: [2048]u8 = undefined;
        var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());

        defer arena.deinit();

        const temporary = scratch.allocator();
        const Tables = std.meta.Child(@FieldType(Header, "tables"));
        const signatures = columns.columns(std.meta.Child(@FieldType(Tables, "signatures")), module.functions);
        const natives = columns.columns(std.meta.Child(@FieldType(Tables, "modules")), module.native_modules);
        const stores = columns.columns(std.meta.Child(@FieldType(Tables, "stores")), module.stores);
        const tables: Tables = .{ .signatures = &signatures, .modules = &natives, .stores = &stores };
        const Type = std.meta.Child(@FieldType(Header, "types"));
        const types = ir.TypeTable.borrow(Type, module.types);
        const Constants = std.meta.Child(@typeInfo(@FieldType(Header, "constants")).optional.child);
        var constants: @import("../../analysis/constants/input.zig").Pair(Constants) = undefined;
        const has_constants = module.constant_exports.len != 0 or module.constant_imports.len != 0;

        if (has_constants) constants.init(module.types, module.constant_exports, module.constant_imports);

        const header: Header = .{
            .tables = &tables,
            .types = &types,
            .scalar_count = std.enums.values(ir.Scalar).len,
            .maximum_count = std.math.maxInt(u32),
            .constants = if (has_constants) &constants.input else null,
        };

        const Body = std.meta.Child(@FieldType(Function, "body"));
        var body: Body = undefined;
        var function: Function = undefined;

        if (module.function) |*unit| {
            body = .{
                .stores = columns.pointer(@FieldType(Body, "stores"), &unit.stores),
                .symbols = columns.pointer(@FieldType(Body, "symbols"), &unit.symbols),
                .expressions = columns.pointer(@FieldType(Body, "expressions"), &unit.expressions),
                .control = columns.pointer(@FieldType(Body, "control"), unit.body.control),
                .root = if (unit.body.root) |root| @backingInt(root) else null,
            };

            function = .{
                .body = &body,
                .contracts = columns.pointer(@FieldType(Function, "contracts"), &unit.contracts),
                .max_offset = std.math.maxInt(usize),
            };
        }

        const imports = FunctionImport.Readable.borrowRows(module.function_imports);
        const members = FunctionImport.Readable.borrowRows(module.members);

        const input: Input = .{
            .path = module.path,
            .expected_path = expected,
            .header = &header,
            .imports = &imports.view(Bindings),
            .members = &members.view(Bindings),
            .function_body = if (module.function != null) &function else null,
        };

        return rule.executeIn(temporary, &input) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory => return error.OutOfMemory,
            else => false,
        };
    }
};
