const std = @import("std");
const zx = @import("zx");
const Artifact = @import("../artifact.zig");
const format = @import("binary/format.zig");
const Plan = @import("binary/measure.zig");
const Writer = @import("binary/writer.zig");
const Reader = @import("binary/reader.zig");
const encode_value = @import("binary/encode_value.zig");
const decode_value = @import("binary/decode_value.zig");
const maximum_file_size = @import("generated_bootstrap_constants").@"zx.constants".semantic_cache_maximum_file_size;

comptime {
    std.debug.assert(@sizeOf(format.Header) == 96 and @sizeOf(format.SectionEntry) == 16);
}

pub const marker: []const u8 = format.marker;
pub const Decoded = struct { result: Artifact.Result, context_digest: [32]u8 };
pub const Error = format.Error;

pub fn encode(allocator: std.mem.Allocator, module: Artifact.Module, context_digest: [32]u8, compiler_digest: [32]u8) std.mem.Allocator.Error![]u8 {
    var out: std.Io.Writer.Allocating = .init(allocator);

    defer out.deinit();

    try encodeInto(&out, module, context_digest, compiler_digest);

    return out.toOwnedSlice();
}

pub fn encodeInto(out: *std.Io.Writer.Allocating, module: Artifact.Module, context_digest: [32]u8, compiler_digest: [32]u8) std.mem.Allocator.Error!void {
    var plan: Plan = .{};

    try encode_value.write(&plan, module);

    const size = try plan.size();

    out.clearRetainingCapacity();

    const bytes = out.writer.writableSlice(size) catch return error.OutOfMemory;
    var writer = Writer.init(bytes, plan);

    try encode_value.write(&writer, module);

    const payload = bytes[@sizeOf(format.Header)..];

    const header: format.Header = .{
        .ir_version = zx.ir_version,
        .section_count = @intCast(plan.sections),
        .payload_bytes = payload.len,
        .compiler_digest = compiler_digest,
        .context_digest = context_digest,
        .body_checksum = std.hash.Wyhash.hash(0, payload),
    };

    @memcpy(bytes[0..@sizeOf(format.Header)], std.mem.asBytes(&header));
}

pub fn decode(allocator: std.mem.Allocator, bytes: []const u8, compiler_digest: [32]u8) Error!Decoded {
    return decodeForPath(allocator, bytes, compiler_digest, null);
}

pub fn decodeForPath(allocator: std.mem.Allocator, bytes: []const u8, compiler_digest: [32]u8, expected: ?[]const u8) Error!Decoded {
    if (bytes.len < @sizeOf(format.Header) or bytes.len > maximum_file_size) return error.InvalidCache;

    const header = std.mem.bytesToValue(format.Header, bytes[0..@sizeOf(format.Header)]);
    const payload = bytes[@sizeOf(format.Header)..];

    if (!std.mem.eql(u8, &header.magic, marker) or header.ir_version != zx.ir_version or
        header.endian_and_arch != format.architecture or header.payload_bytes != payload.len or
        !std.mem.eql(u8, &header.compiler_digest, &compiler_digest) or
        header.body_checksum != std.hash.Wyhash.hash(0, payload)) return error.InvalidCache;

    var arena = std.heap.ArenaAllocator.init(allocator);

    errdefer arena.deinit();

    const memory = arena.allocator();
    const owned = try memory.alignedAlloc(u8, .@"8", bytes.len);

    @memcpy(owned, bytes);

    var reader = try Reader.init(owned, header.section_count);
    const module = try decode_value.read(Artifact.Module, &reader, memory);

    if (!reader.done() or !module.nominal_types.hasValidShape() or
        !try Admission.validate(allocator, &module, expected)) return error.InvalidCache;

    return .{ .result = .{ .arena = arena, .value = module }, .context_digest = header.context_digest };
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
