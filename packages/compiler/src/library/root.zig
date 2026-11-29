const std = @import("std");
const frontend = @import("frontend");
const zx = @import("zx");
const ir = zx.ir;
const compiled = frontend.project.compiled;
const artifact = frontend.project.artifact;
const Types = artifact.type_link.Table;
pub const PublicReference = compiled.PublicReference;
pub const Initializer = frontend.project.SourceStoreInitializer;

pub const Input = struct {
    name: []const u8,
    analysis: *const frontend.AnalysisResult,
    initializers: []const Initializer = &.{},
    borrowed_initializers: []const Initializer.Borrowed = &.{},
};

pub const Export = compiled.Export;

pub const Result = struct {
    arena: std.heap.ArenaAllocator,
    program: ir.Program,
    exports: []const Export,
    nominal_types: @FieldType(frontend.AnalysisResult, "nominal_types"),
    store_initializers: []const frontend.project.compiled.StoreInitializer = &.{},
    pub fn deinit(self: *Result) void {
        self.arena.deinit();

        self.* = undefined;
    }

    pub fn graph(self: *const Result) frontend.project.compiled.Graph {
        return .{
            .program = self.program,
            .exports = self.exports,
            .nominal_types = self.nominal_types,
            .store_initializers = self.store_initializers,
        };
    }

    pub fn module(self: *const Result, index: usize) error{InvalidModule}!ir.Program {
        if (index >= self.exports.len) return error.InvalidModule;

        const exported = self.exports[index];
        var result = self.program;
        result.file_name = exported.path;
        result.exports = exported.types;
        result.constant_exports = exported.constants;

        applyEntry(&result, exported.function, false);

        return result;
    }
};

pub fn load(allocator: std.mem.Allocator, input: compiled.Library, selected: []const PublicReference) !Result {
    var arena = std.heap.ArenaAllocator.init(allocator);

    errdefer arena.deinit();

    var functions: ir.FunctionStorage = .{};
    var native_modules: ir.NativeModuleStorage = .{};

    const imported = try compiled.load(arena.allocator(), .{
        .library = input,
        .types = .{},
        .nominal_types = .{},
        .functions = &functions,
        .native_modules = &native_modules,
        .selected = selected,
    });

    const result: Result = .{
        .arena = arena,
        .program = program(imported.types, functions.view(), native_modules.view()),
        .exports = imported.exports,
        .nominal_types = imported.nominal_types,
        .store_initializers = imported.store_initializers,
    };

    try compiled.validate(allocator, result.graph());

    return result;
}

pub fn program(types: ir.TypeTable, functions: ir.FunctionTable, native_modules: ir.NativeModuleTable) ir.Program {
    const unit: ir.TypeId = @fromBackingInt(@as(u32, @backingInt(ir.Scalar.void)));

    return .{
        .file_name = "library",
        .types = types,
        .input_type = unit,
        .output_type = unit,
        .symbols = .{},
        .expressions = .{},
        .body = .{},
        .functions = functions,
        .native_modules = native_modules,
        .type_only = true,
    };
}

const empty_entry_stores: ir.StoreTable = .{};

pub fn applyEntry(target: *ir.Program, function: ?ir.FunctionId, initializer: bool) void {
    if (comptime !@import("parser_options").generated_parser) {
        const id = function orelse return;
        const body = target.functions.at(@backingInt(id));
        target.type_only = false;
        target.input_type = body.input_type;
        target.output_type = body.output_type;
        target.output_ownership = body.output_ownership;
        target.symbols = body.symbols;
        target.expressions = body.expressions;
        target.body = body.body;
        target.contracts = body.contracts;

        if (initializer) {
            target.stores = .{};
        } else {
            target.file_name = body.file_name;
            target.store_mode = body.store_mode;
            target.stores = body.stores;
        }

        return;
    }

    const entry = @import("generated_library_entry_view");
    const columns = zx.columns;
    const EntryInput = std.meta.Child(entry.Input);
    const Functions = std.meta.Child(@FieldType(EntryInput, "functions"));
    const EntryInitializer = std.meta.Child(@typeInfo(@FieldType(EntryInput, "initializer")).optional.child);
    const functions: *const ir.FunctionTable = &target.functions;
    const source = columns.borrow(Functions, functions);

    const init: EntryInitializer = .{
        .file = target.file_name,
        .store_mode = @fromBackingInt(@backingInt(target.store_mode)),
        .empty_stores = columns.pointer(@FieldType(EntryInitializer, "empty_stores"), &empty_entry_stores),
    };

    const input: EntryInput = .{
        .functions = &source,
        .function_id = if (function) |id| @backingInt(id) else null,
        .initializer = if (initializer) &init else null,
    };

    var fixed = std.heap.FixedBufferAllocator.init(&.{});
    const body = (columns.invoke(entry.executeValue, fixed.allocator(), &input) catch unreachable) orelse return;

    frontend.applyFunctionBody(@ptrCast(target), &.{
        .files = body.file,
        .input_types = body.input_type,
        .output_types = body.output_type,
        .ownership = body.ownership,
        .store_modes = body.store_mode,
        .contracts = body.contracts,
        .symbols = body.symbols,
        .expressions = body.expressions,
        .control = body.control,
        .roots = body.root,
        .stores = body.stores,
    });
}

pub const Error = Types.Error || artifact.Error || error{ ConflictingInterface, InvalidAnalysis, InvalidIr, DuplicateExport, ConflictingStore, InvalidLibrary, InvalidInitializer, ConflictingInitializer };

pub fn link(allocator: std.mem.Allocator, inputs: []const Input) Error!Result {
    if (inputs.len == 0) return error.InvalidModule;

    var arena = std.heap.ArenaAllocator.init(allocator);

    errdefer arena.deinit();

    var temporary = std.heap.ArenaAllocator.init(allocator);

    defer temporary.deinit();

    const owned = arena.allocator();
    const scratch = temporary.allocator();

    var frame: Link = .{
        .inputs = inputs,
        .owned = owned,
        .scratch = scratch,
        .types = try Types.init(owned),
        .initializers = .{ .allocator = allocator },
        .exports = try owned.alloc(Export, inputs.len),
        .operation = &.{
            .step = .Bind,
            .source = 0,
            .initializer = null,
            .append_body = false,
            .function_id = null,
            .count = 0,
            .entry = &.{ .count = 0, .first = 0, .next = 0, .requested = null, .type_only = false },
        },
        .store_0 = undefined,
    };

    defer frame.initializers.deinit();

    frame.store_0 = &frame.operation;

    const analyzed = try scratch.alloc(bool, inputs.len);

    for (analyzed, inputs) |*valid, input| valid.* = input.analysis.value == .ir;

    const names = zx.memory.borrowTextColumn("name", inputs);
    const request: std.meta.Child(Link.rule.Input) = .{ .names = @ptrCast(&names), .analyzed = analyzed };

    const status = Link.rule.executeIn(scratch, &request, &frame) catch |err| switch (@as(anyerror, err)) {
        error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
        else => return @errorCast(err),
    };

    switch (status) {
        .Accepted => {},
        .InvalidName, .InvalidEntry => return error.InvalidModule,
        .Duplicate => return error.DuplicateExport,
        .InvalidAnalysis => return error.InvalidAnalysis,
        .Full => return error.OutOfMemory,
    }

    const result: Result = .{
        .arena = arena,
        .program = program(frame.types.items.view(), frame.functions.view(), frame.native_modules.view()),
        .exports = frame.exports,
        .nominal_types = frame.types.origins.items.view(),
        .store_initializers = frame.initializers.rows.items,
    };

    try compiled.validateLinked(allocator, result.graph());

    return result;
}

const Link = struct {
    const rule = @import("generated_library_export_admission");
    const Store = std.meta.Child(@FieldType(rule.zx_pending, "store_0"));
    const Operation = std.meta.Child(Store);
    const Entry = std.meta.Child(@FieldType(Operation, "entry"));
    const memory = zx.memory;
    const Nodes = frontend.ArtifactNodes;
    const Member = frontend.project.FunctionImport;

    inputs: []const Input,
    owned: std.mem.Allocator,
    scratch: std.mem.Allocator,
    types: Types,
    functions: ir.FunctionStorage = .{},
    native_modules: ir.NativeModuleStorage = .{},
    initializers: compiled.InitializerRegistry,
    exports: []Export,
    nodes: frontend.ArtifactNodes = undefined,
    operation: Store,
    prepared: Operation = undefined,
    entry: Entry = undefined,
    store_0: *Store,
    pub fn commit(self: *Link, pending: anytype) Error!void {
        const operation = pending.store_0 orelse return;
        const input = self.inputs[@intCast(operation.source)];

        switch (operation.step) {
            .Bind => {
                try self.bind(input);

                const range = self.nodes.functions.range;

                self.entry = .{
                    .requested = if (input.analysis.entry_function) |id| @backingInt(id) else null,
                    .first = range.first,
                    .count = range.count,
                    .next = self.functions.count(),
                    .type_only = input.analysis.value.ir.type_only,
                };

                self.prepared = operation.*;
                self.prepared.count = input.initializers.len + input.borrowed_initializers.len;
                self.prepared.entry = &self.entry;
                self.store_0.* = &self.prepared;
            },
            .Initializer => {
                const index: usize = @intCast(operation.initializer.?);

                const initializer = if (index < input.initializers.len)
                    input.initializers[index].borrow()
                else
                    input.borrowed_initializers[index - input.initializers.len];

                try artifact.source_initializer.publish(&self.types, self.scratch, &self.functions, &self.initializers, initializer, input.analysis.nominal_types);

                self.entry.next = self.functions.count();
                self.store_0.* = &self.prepared;
            },
            .Publish => {
                if (operation.append_body) try self.nodes.appendProgram(&self.functions, &input.analysis.value.ir, self.scratch);

                const function: ?ir.FunctionId = if (operation.function_id) |id| @fromBackingInt(id) else null;

                try self.publish(@intCast(operation.source), input, function);

                self.store_0.* = operation;
            },
        }
    }
    fn bind(self: *Link, input: Input) Error!void {
        self.nodes = try artifact.program_link.append(.{
            .program = input.analysis.value.ir,
            .nominal_types = input.analysis.nominal_types,
        }, .{
            .allocator = self.owned,
            .temporary = self.scratch,
            .types = &self.types,
            .functions = &self.functions,
            .native_modules = &self.native_modules,
        });

        const range = self.nodes.functions.range;

        try self.initializers.merge(self.owned, input.analysis.store_initializers, .{ .first = range.first, .count = range.count, .prefix = range.prefix }, &.{ .local = &self.functions }, true);
    }
    fn publish(self: *Link, index: usize, source: Input, function: ?ir.FunctionId) Error!void {
        const allocator = self.owned;
        const nodes = &self.nodes;
        const program_ir = &source.analysis.value.ir;
        const renderer = @import("generated_library_source_exports");
        const Request = std.meta.Child(renderer.Input);
        const TypeRows = std.meta.Child(@FieldType(Request, "types"));
        const Constants = std.meta.Child(@FieldType(Request, "constants"));
        const Mapping = std.meta.Child(@FieldType(Constants, "types"));
        const MemberInput = std.meta.Child(@FieldType(Request, "members"));
        const PublicMembers = std.meta.Child(@FieldType(MemberInput, "public_members"));
        const type_names = memory.borrowTextColumn("name", program_ir.exports);
        const type_ids = memory.borrowReadColumn(ir.TypeId, "type_id", program_ir.exports);

        const types: TypeRows = .{
            .names = @ptrCast(&type_names),
            .ids = @ptrCast(&type_ids),
            .count = program_ir.exports.len,
            .mapping = @ptrCast(nodes.types.mapped),
            .input_type = @backingInt(program_ir.input_type),
            .output_type = @backingInt(program_ir.output_type),
            .executable = !program_ir.type_only,
        };

        const values = frontend.ConstantRows.borrow(program_ir.constant_exports);
        const constant_source = values.view(std.meta.Child(@FieldType(Constants, "source")));
        const mapping = Nodes.typeMapping(Mapping, nodes.types);

        const constants: Constants = .{
            .source = &constant_source,
            .types = &mapping,
            .own_text = true,
        };

        const direct = memory.borrowReadFields(member_fields, source.analysis.public_functions);
        const reexports = memory.borrowListFields(&.{ "reexports", "functions" }, member_fields, source.analysis.modules);
        const paths = memory.borrowTextColumn("path", source.analysis.modules);
        const range = nodes.functions.range;

        const public_members: PublicMembers = .{
            .source = &direct.bind(std.meta.Child(@FieldType(PublicMembers, "source"))),
            .selection = null,
            .type_ids = @ptrCast(nodes.types.mapped),
            .functions = &.{ .kind = .Range, .dense = &.{}, .sparse = &.{}, .planned = &.{}, .first = range.first, .prefix = range.prefix, .count = range.count },
            .anonymous = .Keep,
        };

        const input: Request = .{
            .types = &types,
            .constants = &constants,
            .members = &.{
                .public_members = &public_members,
                .records = &.{ .paths = @ptrCast(&paths), .count = source.analysis.modules.len, .entry_path = program_ir.file_name },
                .members = &reexports.bind(std.meta.Child(@FieldType(MemberInput, "members"))),
            },
            .row = &.{
                .name = source.name,
                .path = program_ir.file_name,
            },
        };

        const result = renderer.executeIn(allocator, &input) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return error.InvalidModule,
        };

        switch (result.status) {
            .Valid => {
                const public_types = try allocator.alloc(ir.Export, result.exports.len);

                for (result.exports, public_types) |item, *slot| {
                    slot.* = .{ .name = item.name, .type_id = @fromBackingInt(item.type_id) };
                }

                self.exports[index] = .{
                    .name = result.name,
                    .path = result.path,
                    .function = function,
                    .types = public_types,
                    .constants = try constantRows(allocator, result.constants),
                    .members = try Member.takePublished(allocator, result.members),
                };
            },
            .ConflictingInterface => return error.ConflictingInterface,
            .InvalidModule => return error.InvalidModule,
        }
    }
    fn constantRows(allocator: std.mem.Allocator, rows: anytype) std.mem.Allocator.Error![]const ir.Constant {
        const result = try allocator.alloc(ir.Constant, rows.len);

        for (rows, result) |row, *slot| {
            slot.* = .{
                .name = row.name,
                .type_id = @fromBackingInt(row.value.type_id),
                .value = frontend.viewConstant(row.value),
            };
        }

        return result;
    }

    const member_fields = .{
        .names = "name",
        .intrinsics = "intrinsic",
        .ids = "id",
        .inputs = "input_type",
        .outputs = "output_type",
    };
};

pub const codec = struct {
    const ExportIndex = compiled.ExportIndex;
    const generated = @import("parser_options").generated_parser;
    const marker = "zxc.library.v2\n";
    const legacy_marker = "zxc.library.v1\n";
    const seed_header_width = marker.len + 65;
    const constants = if (generated) @import("generated_library_envelope_constants").@"zx.constants" else void;
    const opening = @import("generated_library_envelope_open");
    const sealing = @import("generated_library_envelope_seal");
    const header = @import("generated_library_envelope_header");
    const versions_rule = @import("generated_library_envelope_versions");

    comptime {
        if (generated) std.debug.assert(constants.header_width == seed_header_width);
    }

    const Frame = struct {
        bytes: []const u8,
        maximum_depth: usize,
        legacy: bool,
        current_ir: bool = false,
    };

    const Versions = struct { ir_version: u32, program: struct { version: u32 } };

    const Payload = struct {
        ir_version: u32,
        program: zx.ir.Program,
        exports: []const Export,
        nominal_types: @FieldType(Result, "nominal_types"),
        store_initializers: @FieldType(Result, "store_initializers") = &.{},
    };

    const CodecError = std.mem.Allocator.Error || error{ InvalidLibrary, IncompatibleLibraryVersion };
    pub const Error = CodecError;

    pub fn encode(allocator: std.mem.Allocator, library: *const Result) CodecError![]u8 {
        try compiled.validate(allocator, library.graph());

        const value = payloadOf(library);

        if (comptime generated) {
            const width = constants.header_width;
            var out = try frontend.artifact_json.write(allocator, value, width);

            errdefer out.deinit();

            const encoded = out.writer.buffered();
            var buffer: [512]u8 = undefined;
            var scratch = std.heap.FixedBufferAllocator.init(&buffer);

            const text = sealing.executeValue(scratch.allocator(), encoded[width..]) catch |err| {
                std.debug.panic("library header could not be written: {s}", .{@errorName(err)});
            };

            std.debug.assert(text.len == width);
            @memcpy(encoded[0..width], text);

            return out.toOwnedSlice();
        }

        const payload = try std.json.Stringify.valueAlloc(allocator, value, .{});

        defer allocator.free(payload);

        var digest: [32]u8 = undefined;

        zx.Sha256.hash(payload, &digest, .{});

        return std.fmt.allocPrint(allocator, marker ++ "{s}\n{s}", .{ std.fmt.bytesToHex(digest, .lower), payload });
    }
    pub fn writeFile(io: std.Io, file: std.Io.File, allocator: std.mem.Allocator, library: *const Result) !void {
        if (comptime !generated) {
            const bytes = try encode(allocator, library);

            defer allocator.free(bytes);

            return file.writeStreamingAll(io, bytes);
        }

        try compiled.validate(allocator, library.graph());

        const width = constants.header_width;
        var writer = file.writer(io, &.{});

        try writer.seekToUnbuffered(width);

        var buffer: [16 * 1024]u8 = undefined;
        var hashed = writer.interface.hashed(zx.Sha256.init(.{}), &buffer);

        std.json.Stringify.value(payloadOf(library), .{}, &hashed.writer) catch return writer.err.?;
        hashed.writer.flush() catch return writer.err.?;

        const digest = hashed.hasher.finalResult();
        var scratch_buffer: [256]u8 = undefined;
        var scratch = std.heap.FixedBufferAllocator.init(&scratch_buffer);
        const text = header.executeValue(scratch.allocator(), &digest) catch unreachable;

        std.debug.assert(text.len == width);

        try file.writePositionalAll(io, text, 0);
    }
    fn payloadOf(library: *const Result) Payload {
        return .{
            .ir_version = zx.ir_version,
            .program = library.program,
            .exports = library.exports,
            .nominal_types = library.nominal_types,
            .store_initializers = library.store_initializers,
        };
    }
    pub fn decode(allocator: std.mem.Allocator, bytes: []const u8) CodecError!Result {
        return decodePayload(allocator, bytes, null);
    }
    pub const Indexed = struct {
        library: Result,
        names: ExportIndex,
    };
    /// The validated name index is owned by the returned library's arena.
    pub fn decodeIndexed(allocator: std.mem.Allocator, bytes: []const u8) CodecError!Indexed {
        var names: ExportIndex = undefined;
        const library = try decodePayload(allocator, bytes, &names);

        return .{ .library = library, .names = names };
    }
    fn decodePayload(allocator: std.mem.Allocator, bytes: []const u8, names: ?*ExportIndex) CodecError!Result {
        const frame = (if (generated) open(bytes) else openSeed(bytes)) orelse return error.InvalidLibrary;
        var arena = std.heap.ArenaAllocator.init(allocator);

        errdefer arena.deinit();

        const memory = arena.allocator();

        if (!frame.current_ir) try checkVersions(memory, frame);

        const options: std.json.ParseOptions = .{ .allocate = .alloc_always };

        const parsed = (if (generated)
            frontend.artifact_json.parse(Payload, memory, frame.bytes, frame.maximum_depth, options)
        else
            std.json.parseFromSliceLeaky(Payload, memory, frame.bytes, options)) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return error.InvalidLibrary,
        };

        if (frame.legacy and parsed.store_initializers.len != 0) return error.InvalidLibrary;

        const result = Result{ .arena = arena, .program = parsed.program, .exports = parsed.exports, .nominal_types = parsed.nominal_types, .store_initializers = parsed.store_initializers };

        if (names) |index| {
            index.* = try ExportIndex.init(memory, parsed.exports.len);

            try compiled.validateIndexed(allocator, result.graph(), index);
        } else {
            try compiled.validate(allocator, result.graph());
        }

        return result;
    }
    fn checkVersions(allocator: std.mem.Allocator, frame: Frame) CodecError!void {
        const options: std.json.ParseOptions = .{ .ignore_unknown_fields = true };

        if (!generated) try checkSeedDepth(allocator, frame.bytes, frame.maximum_depth);

        const versions = (if (generated)
            frontend.artifact_json.parse(Versions, allocator, frame.bytes, frame.maximum_depth, options)
        else
            std.json.parseFromSliceLeaky(Versions, allocator, frame.bytes, options)) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return error.InvalidLibrary,
        };

        const compatible = if (generated) compatibleVersions(versions) else versions.ir_version == zx.ir_version and versions.program.version == zx.ir_version;

        if (!compatible) return error.IncompatibleLibraryVersion;
    }
    fn open(source: []const u8) ?Frame {
        var buffer: [256]u8 = undefined;
        var scratch = std.heap.FixedBufferAllocator.init(&buffer);
        const input: std.meta.Child(opening.Input) = .{ .source = source, .ir_version = zx.ir_version };

        const payload = (zx.columns.invoke(opening.executeValue, scratch.allocator(), &input) catch |err| {
            std.debug.panic("library header could not be checked: {s}", .{@errorName(err)});
        }) orelse return null;

        return .{ .bytes = payload.bytes, .maximum_depth = @intCast(payload.maximum_depth), .legacy = payload.legacy, .current_ir = payload.current_ir };
    }
    fn compatibleVersions(versions: Versions) bool {
        var empty = std.heap.FixedBufferAllocator.init(&.{});

        const input: std.meta.Child(versions_rule.Input) = .{
            .outer = versions.ir_version,
            .program = versions.program.version,
            .expected = zx.ir_version,
        };

        return versions_rule.executeValue(empty.allocator(), &input) catch unreachable;
    }
    fn openSeed(bytes: []const u8) ?Frame {
        const header_len = seed_header_width;
        const legacy = std.mem.startsWith(u8, bytes, legacy_marker);

        if (bytes.len < header_len or (!legacy and !std.mem.startsWith(u8, bytes, marker)) or bytes[header_len - 1] != '\n') return null;

        const payload = bytes[header_len..];
        var digest: [32]u8 = undefined;

        zx.Sha256.hash(payload, &digest, .{});

        const expected = std.fmt.bytesToHex(digest, .lower);

        if (!std.mem.eql(u8, bytes[marker.len..][0..64], &expected)) return null;

        return .{ .bytes = payload, .maximum_depth = 2048, .legacy = legacy };
    }
    fn checkSeedDepth(allocator: std.mem.Allocator, bytes: []const u8, maximum_depth: usize) CodecError!void {
        var scanner = std.json.Scanner.initCompleteInput(allocator, bytes);

        defer scanner.deinit();

        while (true) {
            const token = scanner.next() catch |err| {
                if (err == error.OutOfMemory) return error.OutOfMemory;

                return error.InvalidLibrary;
            };

            if (scanner.stackHeight() > maximum_depth) return error.InvalidLibrary;
            if (token == .end_of_document) return;
        }
    }
};
