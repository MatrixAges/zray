const std = @import("std");
const builtin = @import("builtin");
const zx = @import("zx");
const ir = zx.ir;
const Artifact = @import("../artifact.zig");
const Binding = @import("../function_import.zig");
const Record = @import("../module_record.zig");
const Origins = @import("../nominal_origins.zig").Table;
const surface = @import("../artifact/surface.zig");
const ConstantRows = @import("../../analysis/constants/input.zig").Rows;
const maximum_file_size = @import("generated_bootstrap_constants").@"zx.constants".semantic_cache_maximum_file_size;

pub const marker: []const u8 = "ZXCM";
pub const Decoded = struct { result: Artifact.Result, context_digest: [32]u8 };
pub const Error = std.mem.Allocator.Error || error{InvalidCache};

const architecture: u32 = (@as(u32, @sizeOf(usize)) << 8) | switch (builtin.cpu.arch.endian()) {
    .little => 1,
    .big => 2,
};

pub fn encode(allocator: std.mem.Allocator, module: Artifact.Module, context_digest: [32]u8, compiler_digest: [32]u8) std.mem.Allocator.Error![]u8 {
    var out: std.Io.Writer.Allocating = .init(allocator);

    defer out.deinit();

    try encodeInto(&out, module, context_digest, compiler_digest);

    return out.toOwnedSlice();
}

fn ptrOrVal(comptime T: type, value: anytype) T {
    return if (comptime @typeInfo(T) == .pointer and @typeInfo(T).pointer.size == .one) value else value.*;
}

pub fn encodeInto(out: *std.Io.Writer.Allocating, module: Artifact.Module, context_digest: [32]u8, compiler_digest: [32]u8) std.mem.Allocator.Error!void {
    var arena = std.heap.ArenaAllocator.init(out.allocator);

    defer arena.deinit();

    const scratch = arena.allocator();
    const rule = zx.facade.Operation(@import("generated_frontend_modules_facade"), "SemanticCacheBinaryEncode", "semantic_cache_binary_encode");
    const Input = rule.ValueInput;
    const Exports = zx.facade.DerefOne(@FieldType(Input, "exports"));
    const Constants = zx.facade.DerefOne(@FieldType(Input, "constant_exports"));
    const Members = zx.facade.DerefOne(@FieldType(Input, "function_imports"));
    const FnOwned = zx.facade.DerefOne(@typeInfo(@FieldType(Input, "function")).optional.child);
    const Ports = zx.facade.DerefOne(@FieldType(FnOwned, "ports"));
    const External = zx.facade.DerefOne(@typeInfo(@FieldType(FnOwned, "external")).optional.child);
    const table = ir.TypeTable.borrow(zx.facade.DerefOne(@FieldType(Input, "table")), module.types);
    const origins = Origins.borrow(zx.facade.DerefOne(@FieldType(Input, "origins")), module.nominal_types);
    const Signatures = zx.facade.DerefOne(@FieldType(Input, "signatures"));
    const SignaturesExternal = zx.facade.DerefOne(@FieldType(Signatures, "external"));
    var signatures: Signatures = undefined;
    var signatures_external: SignaturesExternal = undefined;

    ir.SignatureTable.bind(Signatures, &signatures, &signatures_external, &module.functions);

    const natives = zx.columns.columns(zx.facade.DerefOne(@FieldType(Input, "natives")), module.native_modules);
    const stores = zx.columns.columns(zx.facade.DerefOne(@FieldType(Input, "stores")), module.stores);
    const exp_rows = ir.Export.borrowNames(module.exports);
    const imp_rows = ir.Export.borrowNames(module.type_imports);
    const const_exp = ConstantRows.borrow(module.constant_exports);
    const const_imp = ConstantRows.borrow(module.constant_imports);
    const fn_imports = Binding.borrowColumns(module.function_imports);
    const members = Binding.borrowColumns(module.members);
    var dependencies: Record.ArtifactRows(zx.facade.DerefOne(@FieldType(Input, "dependencies"))) = undefined;
    var ports: Ports = undefined;
    var external: External = undefined;
    var function: FnOwned = undefined;

    dependencies.bind(module.dependencies);

    if (module.function) |*unit| {
        if (unit.external) |ext| external = Artifact.FunctionPublication.Descriptors.borrowExternal(External, ext);

        ports = .{
            .input = @backingInt(unit.input_type),
            .output = @backingInt(unit.output_type),
            .native_module = if (unit.external) |ext| @backingInt(ext.module) else null,
        };

        function = .{
            .ports = ptrOrVal(@FieldType(FnOwned, "ports"), &ports),
            .symbols = zx.columns.pointer(@FieldType(FnOwned, "symbols"), &unit.symbols),
            .expressions = zx.columns.pointer(@FieldType(FnOwned, "expressions"), &unit.expressions),
            .stores = &.{},
            .contracts = try zx.columns.viewAlloc(@FieldType(FnOwned, "contracts"), scratch, &unit.contracts, true),
            .recursive = null,
            .file = unit.file_name,
            .external = if (unit.external != null) ptrOrVal(@typeInfo(@FieldType(FnOwned, "external")).optional.child, &external) else null,
            .ownership = @fromBackingInt(@intCast(@backingInt(unit.output_ownership))),
            .allocator_argument = if (unit.external) |ext| ext.allocator_argument else false,
            .io_argument = if (unit.external) |ext| ext.io_argument else false,
            .process_argument = if (unit.external) |ext| ext.process_argument else false,
            .expand_tuple = if (unit.external) |ext| ext.expand_tuple else false,
            .fallible = if (unit.external) |ext| ext.fallible else false,
            .concurrent = if (unit.external) |ext| ext.concurrent else false,
            .store_mode = @fromBackingInt(@intCast(@backingInt(unit.store_mode))),
            .root = if (unit.body.root) |root| @backingInt(root) else null,
            .control = zx.columns.pointer(@typeInfo(@FieldType(FnOwned, "control")).optional.child, unit.body.control),
            .store_table = if (unit.stores.count() != 0) zx.columns.pointer(@typeInfo(@FieldType(FnOwned, "store_table")).optional.child, &unit.stores) else null,
        };
    }

    const exports_view = ir.Export.viewNames(Exports, &exp_rows);
    const const_exp_view = const_exp.view(Constants);
    const const_imp_view = const_imp.view(Constants);
    const type_imp_view = ir.Export.viewNames(Exports, &imp_rows);
    const fn_imp_view = fn_imports.bind(Members);
    const members_view = members.bind(Members);

    const encoded = rule.executeCanonical(scratch, .{
        .ir_version = zx.ir_version,
        .architecture = architecture,
        .compiler_digest = &compiler_digest,
        .context_digest = &context_digest,
        .path = module.path,
        .source_digest = &module.source_digest,
        .compiled_context_digest = if (module.compiled_context_digest) |*digest| digest else null,
        .dependencies = ptrOrVal(@FieldType(Input, "dependencies"), &dependencies.input),
        .table = ptrOrVal(@FieldType(Input, "table"), &table),
        .origins = ptrOrVal(@FieldType(Input, "origins"), &origins),
        .origin_names = module.nominal_types.names,
        .exports = ptrOrVal(@FieldType(Input, "exports"), &exports_view),
        .constant_exports = ptrOrVal(@FieldType(Input, "constant_exports"), &const_exp_view),
        .constant_imports = ptrOrVal(@FieldType(Input, "constant_imports"), &const_imp_view),
        .type_imports = ptrOrVal(@FieldType(Input, "type_imports"), &type_imp_view),
        .function_imports = ptrOrVal(@FieldType(Input, "function_imports"), &fn_imp_view),
        .members = ptrOrVal(@FieldType(Input, "members"), &members_view),
        .signatures = ptrOrVal(@FieldType(Input, "signatures"), &signatures),
        .natives = ptrOrVal(@FieldType(Input, "natives"), &natives),
        .stores = ptrOrVal(@FieldType(Input, "stores"), &stores),
        .function = if (module.function != null) ptrOrVal(@typeInfo(@FieldType(Input, "function")).optional.child, &function) else null,
    }) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
        else => unreachable,
    };

    const raw = encoded.bytes orelse return error.OutOfMemory;

    out.clearRetainingCapacity();

    const dest = out.writer.writableSlice(raw.len) catch return error.OutOfMemory;

    @memcpy(dest, raw);
}

pub fn decode(allocator: std.mem.Allocator, bytes: []const u8, compiler_digest: [32]u8) Error!Decoded {
    return decodeForPath(allocator, bytes, compiler_digest, null);
}

pub fn decodeForPath(allocator: std.mem.Allocator, bytes: []const u8, compiler_digest: [32]u8, expected: ?[]const u8) Error!Decoded {
    var arena = std.heap.ArenaAllocator.init(allocator);

    errdefer arena.deinit();

    const memory = arena.allocator();
    const rule = zx.facade.Operation(@import("generated_frontend_modules_facade"), "SemanticCacheBinaryDecode", "semantic_cache_binary_decode");

    const output = rule.executeCanonical(memory, .{
        .bytes = bytes,
        .expected_ir_version = zx.ir_version,
        .expected_architecture = architecture,
        .expected_compiler_digest = &compiler_digest,
        .maximum_file_size = maximum_file_size,
        .expected_path = expected,
        .scalar_count = std.enums.values(ir.Scalar).len,
        .maximum_count = std.math.maxInt(u32),
        .max_offset = std.math.maxInt(usize),
    }) catch |err| return switch (@as(anyerror, err)) {
        error.OutOfMemory, error.Overflow, error.IntegerOverflow => error.OutOfMemory,
        else => error.InvalidCache,
    };

    const published = output.decoded orelse return error.InvalidCache;
    var value = try surface.Owned.artifact(memory, published.source_digest[0..32].*, published.artifact);
    value.compiled_context_digest = if (published.compiled_context_digest) |digest| digest[0..32].* else null;

    return .{ .result = .{ .arena = arena, .value = value }, .context_digest = published.context_digest[0..32].* };
}
