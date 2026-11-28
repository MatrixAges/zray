const std = @import("std");
const zx = @import("zx");
const Artifact = @import("../artifact/model.zig");
const generated = @import("parser_options").generated_parser;
pub const marker = if (generated) @import("generated_semantic_cache_constants").@"zx.constants".marker else "zxc.module.v7\n";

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

    if (comptime generated) {
        const layout = @import("generated_semantic_cache_layout");
        const sealing = @import("generated_semantic_cache_seal");
        var empty = std.heap.FixedBufferAllocator.init(&.{});
        const shape = layout.executeValue(empty.allocator(), compiler_digest.len) catch unreachable;
        const payload_start: usize = @intCast(shape.payload_start);

        try @import("../../artifact_codec/json_writer.zig").writeInto(out, value, payload_start);

        const encoded = out.writer.buffered();

        const input: std.meta.Child(sealing.Input) = .{
            .compiler = &compiler_digest,
            .payload = encoded[payload_start..],
        };

        var buffer: [1024]u8 = undefined;
        var scratch = std.heap.FixedBufferAllocator.init(&buffer);

        const header = sealing.executeIn(scratch.allocator(), &input) catch |err| {
            std.debug.panic("semantic cache header could not be written: {s}", .{@errorName(err)});
        };

        std.debug.assert(header.len == payload_start);
        @memcpy(encoded[0..payload_start], header);
    } else {
        const compiler_hex = std.fmt.bytesToHex(compiler_digest, .lower);
        const header_size = marker.len + compiler_hex.len + 1 + compiler_hex.len + 1;

        try @import("../../artifact_codec/json_writer.zig").writeInto(out, value, header_size);

        const encoded = out.writer.buffered();
        var digest: [32]u8 = undefined;

        zx.Sha256.hash(encoded[header_size..], &digest, .{});

        _ = std.fmt.bufPrint(encoded[0..header_size], marker ++ "{s}\n{s}\n", .{ &compiler_hex, std.fmt.bytesToHex(digest, .lower) }) catch unreachable;
    }
}

pub fn decode(allocator: std.mem.Allocator, bytes: []const u8, compiler_digest: [32]u8) Error!Decoded {
    return decodeForPath(allocator, bytes, compiler_digest, null);
}

pub fn decodeForPath(allocator: std.mem.Allocator, bytes: []const u8, compiler_digest: [32]u8, expected: ?[]const u8) Error!Decoded {
    if (!generated) {
        var decoded = try decodeSeed(allocator, bytes, compiler_digest);

        errdefer decoded.result.deinit();

        if (expected) |path| if (!std.mem.eql(u8, path, decoded.result.value.path)) return error.InvalidCache;

        return decoded;
    }

    const opening = @import("generated_semantic_cache_open");

    const input: std.meta.Child(opening.Input) = .{
        .source = bytes,
        .compiler = &compiler_digest,
        .ir_version = zx.ir_version,
    };

    var buffer: [320]u8 = undefined;
    var scratch = std.heap.FixedBufferAllocator.init(&buffer);

    const payload = (zx.columns.invoke(opening.executeValue, scratch.allocator(), &input) catch |err| {
        std.debug.panic("semantic cache header could not be checked: {s}", .{@errorName(err)});
    }) orelse return error.InvalidCache;

    const maximum_depth: usize = @intCast(payload.maximum_depth);
    var arena = std.heap.ArenaAllocator.init(allocator);

    errdefer arena.deinit();

    const memory = arena.allocator();
    const scanner = @import("../../artifact_codec/json_scanner.zig");

    if (!payload.current_ir) {
        const version = scanner.parse(struct { ir_version: u32 }, memory, payload.bytes, maximum_depth, .{ .ignore_unknown_fields = true }) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return error.InvalidCache,
        };

        const rule = @import("generated_semantic_cache_version");
        const version_input: std.meta.Child(rule.Input) = .{ .actual = version.ir_version, .expected = zx.ir_version };

        if (!(rule.executeValue(memory, &version_input) catch unreachable)) return error.InvalidCache;
    }

    const parsed = scanner.parse(Payload, memory, payload.bytes, maximum_depth, .{ .allocate = .alloc_always }) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.InvalidCache,
    };

    if (!try Admission.validate(allocator, &parsed.module, expected)) return error.InvalidCache;

    return .{ .result = .{ .arena = arena, .value = parsed.module }, .context_digest = parsed.context_digest };
}

fn decodeSeed(allocator: std.mem.Allocator, bytes: []const u8, compiler_digest: [32]u8) Error!Decoded {
    const payload = openSeed(bytes, compiler_digest) orelse return error.InvalidCache;
    var arena = std.heap.ArenaAllocator.init(allocator);

    errdefer arena.deinit();

    try checkSeedDepth(arena.allocator(), payload);

    const Envelope = struct { ir_version: u32 };

    const envelope = std.json.parseFromSliceLeaky(Envelope, arena.allocator(), payload, .{ .ignore_unknown_fields = true }) catch |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;

        return error.InvalidCache;
    };

    if (envelope.ir_version != zx.ir_version) return error.InvalidCache;

    const parsed = std.json.parseFromSliceLeaky(Payload, arena.allocator(), payload, .{ .allocate = .alloc_always }) catch |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;

        return error.InvalidCache;
    };

    try validateSeed(allocator, &parsed.module);

    return .{ .result = .{ .arena = arena, .value = parsed.module }, .context_digest = parsed.context_digest };
}

fn validateSeed(allocator: std.mem.Allocator, module: *const Artifact.Module) Error!void {
    if (!module.functions.validStructure() or !module.native_modules.validStructure() or !module.stores.validStructure() or !@import("../../ir/type_rules.zig").validate(module.types)) return error.InvalidCache;

    const constants = @import("../../analysis/constants/input.zig").nativeValid;

    if (!constants(module.types, module.constant_exports)) return error.InvalidCache;
    if (!constants(module.types, module.constant_imports)) return error.InvalidCache;

    for ([_][]const @import("../function_import.zig"){ module.function_imports, module.members }) |bindings| for (bindings) |binding| {
        if (!binding.valid()) return error.InvalidCache;
        if (binding.intrinsic != null) continue;
        if (@backingInt(binding.id.?) >= module.functions.count()) return error.InvalidCache;

        const signature = module.functions.at(@backingInt(binding.id.?));

        if (binding.input_type != signature.input_type or binding.output_type != signature.output_type) return error.InvalidCache;
    };

    if (module.function) |function| {
        if (!function.stores.validStructure() or !try function.body.validStructure(allocator) or !function.symbols.validStructure() or !function.expressions.validStructure()) return error.InvalidCache;
        if (!function.contracts.validStructure()) return error.InvalidCache;

        for (0..function.contracts.count()) |contract_index| {
            const contract = function.contracts.at(contract_index);

            if (!contract.symbols.validStructure() or !contract.expressions.validStructure()) return error.InvalidCache;
        }
    }
}

fn openSeed(bytes: []const u8, compiler_digest: [32]u8) ?[]const u8 {
    const header_len = marker.len + 65 + 65;

    if (bytes.len < header_len or !std.mem.startsWith(u8, bytes, marker)) return null;

    const expected_compiler = std.fmt.bytesToHex(compiler_digest, .lower);

    if (!std.mem.eql(u8, bytes[marker.len..][0..64], &expected_compiler) or bytes[marker.len + 64] != '\n' or bytes[header_len - 1] != '\n') return null;

    const payload = bytes[header_len..];
    var digest: [32]u8 = undefined;

    @import("zx").Sha256.hash(payload, &digest, .{});

    const expected_content = std.fmt.bytesToHex(digest, .lower);

    if (!std.mem.eql(u8, bytes[marker.len + 65 ..][0..64], &expected_content)) return null;

    return payload;
}

fn checkSeedDepth(allocator: std.mem.Allocator, bytes: []const u8) Error!void {
    var scanner = std.json.Scanner.initCompleteInput(allocator, bytes);

    defer scanner.deinit();

    while (true) {
        const token = scanner.next() catch |err| {
            if (err == error.OutOfMemory) return error.OutOfMemory;

            return error.InvalidCache;
        };

        if (scanner.stackHeight() > 2048) return error.InvalidCache;
        if (token == .end_of_document) return;
    }
}

const Admission = struct {
    const ir = zx.ir;
    const columns = zx.columns;
    const FunctionImport = @import("../function_import.zig");
    const rule = @import("generated_semantic_cache_admit");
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
        var constants: @import("../../analysis/constants/columns.zig").Pair(Constants) = undefined;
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

        return columns.invoke(rule.executeValue, temporary, &input) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory => return error.OutOfMemory,
            else => false,
        };
    }
};
