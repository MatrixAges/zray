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
pub const Error = zx.HostError || error{InvalidCache};

const architecture: u32 = (@as(u32, @sizeOf(usize)) << 8) | switch (builtin.cpu.arch.endian()) {
    .little => 1,
    .big => 2,
};

pub fn encode(allocator: std.mem.Allocator, module: Artifact.Module, context_digest: [32]u8, compiler_digest: [32]u8) zx.HostError![]u8 {
    var out: std.Io.Writer.Allocating = .init(allocator);

    defer out.deinit();

    try encodeInto(&out, module, context_digest, compiler_digest);

    return out.toOwnedSlice();
}

pub fn encodeInto(out: *std.Io.Writer.Allocating, module: Artifact.Module, context_digest: [32]u8, compiler_digest: [32]u8) zx.HostError!void {
    var arena = std.heap.ArenaAllocator.init(out.allocator);

    defer arena.deinit();

    const scratch = arena.allocator();
    const rule = zx.facade.Operation(@import("generated_frontend_modules_facade"), "SemanticCacheBinaryEncode", "semantic_cache_binary_encode");
    const Input = rule.ValueInput;
    const Exports = @FieldType(Input, "exports");
    const Constants = @FieldType(Input, "constant_exports");
    const Members = @FieldType(Input, "function_imports");
    const FnOwned = @typeInfo(@FieldType(Input, "function")).optional.child;
    const Ports = @FieldType(FnOwned, "ports");
    const External = @typeInfo(@FieldType(FnOwned, "external")).optional.child;
    const table = ir.TypeTable.borrow(@FieldType(Input, "table"), module.types);
    const origins = Origins.borrow(@FieldType(Input, "origins"), module.nominal_types);
    const Signatures = @FieldType(Input, "signatures");
    const SignaturesExternal = @FieldType(Signatures, "external");
    var signatures: Signatures = undefined;
    var signatures_external: SignaturesExternal = undefined;

    ir.SignatureTable.bind(Signatures, &signatures, &signatures_external, &module.functions);

    const natives = zx.columns.columns(@FieldType(Input, "natives"), module.native_modules);
    const stores = zx.columns.columns(@FieldType(Input, "stores"), module.stores);
    const exp_rows = ir.Export.borrowNames(module.exports);
    const imp_rows = ir.Export.borrowNames(module.type_imports);
    const const_exp = ConstantRows.borrow(module.constant_exports);
    const const_imp = ConstantRows.borrow(module.constant_imports);
    const fn_imports = Binding.borrowColumns(module.function_imports);
    const members = Binding.borrowColumns(module.members);
    var dependencies: Record.ArtifactRows(@FieldType(Input, "dependencies")) = undefined;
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
            .ports = ports,
            .symbols = zx.columns.pointer(@FieldType(FnOwned, "symbols"), &unit.symbols),
            .expressions = zx.columns.pointer(@FieldType(FnOwned, "expressions"), &unit.expressions),
            .stores = &.{},
            .contracts = zx.columns.borrow(@FieldType(FnOwned, "contracts"), &unit.contracts),
            .recursive = null,
            .file = unit.file_name,
            .external = if (unit.external != null) external else null,
            .ownership = @fromBackingInt(@intCast(@backingInt(unit.output_ownership))),
            .mut_mask = unit.mut_mask,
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
        .interface_digest = &module.interface_digest,
        .body_digest = &module.body_digest,
        .compiled_context_digest = if (module.compiled_context_digest) |*digest| digest else null,
        .dependencies = dependencies.input,
        .table = table,
        .origins = origins,
        .origin_names = module.nominal_types.names,
        .exports = exports_view,
        .constant_exports = const_exp_view,
        .constant_imports = const_imp_view,
        .type_imports = type_imp_view,
        .function_imports = fn_imp_view,
        .members = members_view,
        .signatures = signatures,
        .natives = natives,
        .stores = stores,
        .function = if (module.function != null) function else null,
    }) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Overflow, error.IntegerOverflow, error.TableFull => return error.InternalOverflow,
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
        error.OutOfMemory => error.OutOfMemory,
        error.Overflow, error.IntegerOverflow, error.TableFull => error.InternalOverflow,
        else => error.InvalidCache,
    };

    const published = output.decoded orelse return error.InvalidCache;
    var value = try surface.Owned.artifact(memory, published.source_digest[0..32].*, published.artifact);
    value.compiled_context_digest = if (published.compiled_context_digest) |digest| digest[0..32].* else null;

    return .{ .result = .{ .arena = arena, .value = value }, .context_digest = published.context_digest[0..32].* };
}
