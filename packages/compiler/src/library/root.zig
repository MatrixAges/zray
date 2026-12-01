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

    pub fn publishInitializers(self: *Result, owned: std.mem.Allocator, backing: std.mem.Allocator, sources: []const Initializer.Borrowed) Error!void {
        if (sources.len == 0) return;

        var functions: ir.FunctionStorage = .{};
        var registry: compiled.InitializerRegistry = .{ .allocator = backing };

        defer registry.deinit();
        inline for (@typeInfo(ir.FunctionStorage).@"struct".field_names) |name| try @field(functions, name).appendSlice(owned, @field(self.program.functions, name));

        const initializers = try owned.alloc(compiled.StoreInitializer, sources.len);

        for (sources, initializers) |source, *row| {
            row.* = .{ .identity = source.identity, .schema_version = source.schema_version, .function = @fromBackingInt(@intCast(functions.count())) };

            try functions.append(owned, frontend.functionFromProgram(source.program.*));
        }

        const range: compiled.InitializerRegistry.Range = .{ .count = functions.count(), .prefix = functions.count() };

        try registry.merge(owned, self.store_initializers, range, &.{ .local = &functions }, false);
        try registry.merge(owned, initializers, range, &.{ .local = &functions }, false);

        self.program.functions = functions.view();
        self.store_initializers = registry.rows.items;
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
        var result = try self.moduleMetadata(index);

        applyEntry(&result, self.exports[index].function, false);

        return result;
    }

    pub fn moduleMetadata(self: *const Result, index: usize) error{InvalidModule}!ir.Program {
        if (index >= self.exports.len) return error.InvalidModule;

        const exported = self.exports[index];
        var result = self.program;
        result.file_name = exported.path;
        result.exports = exported.types;
        result.constant_exports = exported.constants;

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
    };

    const input: EntryInput = .{
        .functions = &source,
        .function_id = if (function) |id| @backingInt(id) else null,
        .initializer = if (initializer) &init else null,
    };

    const Row = std.meta.Child(@typeInfo(entry.Output).optional.child);
    const Workspace = struct { body: Row, empty_stores: ir.StoreTable };
    var buffer: [@sizeOf(Workspace)]u8 align(@alignOf(Workspace)) = undefined;
    var fixed = std.heap.FixedBufferAllocator.init(&buffer);
    const body = (columns.invoke(entry.executeValue, fixed.allocator(), &input) catch unreachable) orelse return;

    frontend.applyFunctionBody(target, body);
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
                const position = @import("generated_library_initializer_position");
                const request: std.meta.Child(position.Input) = .{ .position = operation.initializer.?, .owned = input.initializers.len };
                var scratch = std.heap.FixedBufferAllocator.init(&.{});
                const row = zx.columns.invoke(position.executeValue, scratch.allocator(), &request) catch unreachable;

                const initializer = if (row.borrowed)
                    input.borrowed_initializers[@intCast(row.row)]
                else
                    input.initializers[@intCast(row.row)].borrow();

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
        const type_rows = ir.Export.borrowNames(program_ir.exports);

        const types: TypeRows = .{
            .rows = zx.columns.pointer(@FieldType(TypeRows, "rows"), &type_rows),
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
                self.exports[index] = .{
                    .name = result.name,
                    .path = result.path,
                    .function = function,
                    .types = try zx.columns.bridge([]const ir.Export, allocator, result.exports),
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
    const constants = @import("generated_library_envelope_constants").@"zx.constants";
    const opening = @import("generated_library_envelope_open");
    const sealing = @import("generated_library_envelope_seal");
    const header = @import("generated_library_envelope_header");
    const versions_rule = @import("generated_library_envelope_versions");
    const Admission = @typeInfo(@typeInfo(@TypeOf(opening.executeValue)).@"fn".return_type.?).error_union.payload;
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
    pub fn writeFile(io: std.Io, file: std.Io.File, allocator: std.mem.Allocator, library: *const Result) !void {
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
        const frame = open(bytes) orelse return error.InvalidLibrary;
        var arena = std.heap.ArenaAllocator.init(allocator);

        errdefer arena.deinit();

        const memory = arena.allocator();

        if (!frame.current_ir) try checkVersions(memory, frame);

        const options: std.json.ParseOptions = .{ .allocate = .alloc_always };

        const parsed = frontend.artifact_json.parse(Payload, memory, frame.bytes, @intCast(frame.maximum_depth), options) catch |err| switch (err) {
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
    fn checkVersions(allocator: std.mem.Allocator, frame: std.meta.Child(Admission)) CodecError!void {
        const options: std.json.ParseOptions = .{ .ignore_unknown_fields = true };

        const versions = frontend.artifact_json.parse(Versions, allocator, frame.bytes, @intCast(frame.maximum_depth), options) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return error.InvalidLibrary,
        };

        if (!compatibleVersions(versions)) return error.IncompatibleLibraryVersion;
    }
    fn open(source: []const u8) Admission {
        var buffer: [256]u8 = undefined;
        var scratch = std.heap.FixedBufferAllocator.init(&buffer);
        const input: std.meta.Child(opening.Input) = .{ .source = source, .ir_version = zx.ir_version };

        return opening.executeValue(scratch.allocator(), &input) catch |err| {
            std.debug.panic("library header could not be checked: {s}", .{@errorName(err)});
        };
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
};
