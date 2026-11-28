const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const memory = zx.memory;
const Source = @import("../../source.zig");
const Nodes = @import("../../../artifact/nodes.zig");
const Binding = @import("../../../function_import.zig");
const Initializer = @import("../../../compiled.zig").StoreInitializer;
const Error = @import("../../program.zig").Error;
const remap = @import("../../../artifact/nodes/remap.zig");
const generated = @import("generated_source_surface");
const Input = std.meta.Child(generated.Input);
const Declarations = std.meta.Child(@typeInfo(@FieldType(Input, "declarations")).optional.child);
const Surface = @import("../../../artifact/surface.zig").Publication(std.meta.Child(@FieldType(Declarations, "rows")));
const Initializers = std.meta.Child(@FieldType(Input, "initializers"));
const Members = std.meta.Child(@FieldType(Input, "members"));
const Ports = std.meta.Child(@FieldType(Input, "ports"));
const Mapping = std.meta.Child(@FieldType(Ports, "types"));
const Prefix = std.meta.Child(@typeInfo(@FieldType(Initializers, "prefix")).optional.child);

const Publication = struct {
    allocator: std.mem.Allocator,
    shared: []const Initializer,
    entry: *const EntryView.Entry,
    surface: ?*Surface = null,
    rows: []Initializer = &.{},
    first: usize = 0,
    written: usize = 0,
    pub fn commit(self: *Publication, pending: anytype) error{ OutOfMemory, InvalidModule }!void {
        inline for (@typeInfo(generated.zx_pending).@"struct".field_names) |field_name| {
            if (@field(pending, field_name)) |row| {
                const Row = std.meta.Child(@TypeOf(row));

                if (comptime @hasField(Row, "function_id")) {
                    const entry = self.entry;

                    std.debug.assert(row.function_id.? == entry.storage.count());

                    entry.nodes.appendProgram(entry.storage, entry.program, entry.temporary) catch |err| switch (err) {
                        error.OutOfMemory => return error.OutOfMemory,
                        else => return error.InvalidModule,
                    };
                } else if (comptime @hasField(Row, "imported")) {
                    try self.surface.?.publishExport(self.allocator, row);
                } else {
                    try self.publishInitializer(row);
                }
            }
        }
    }

    fn publishInitializer(self: *Publication, entry: anytype) std.mem.Allocator.Error!void {
        if (self.rows.len == 0) {
            self.first = @intCast(entry.first);
            self.written = self.first;
            self.rows = try self.allocator.alloc(Initializer, @intCast(entry.end));

            @memcpy(self.rows[0..self.first], self.shared[0..self.first]);
        }

        const identity = try self.allocator.dupe(u8, entry.identity);

        self.rows[@intCast(entry.row)] = .{
            .identity = identity,
            .schema_version = entry.schema_version,
            .function = @fromBackingInt(entry.function),
        };

        self.written += 1;
    }

    fn release(self: *Publication) void {
        if (self.rows.len == 0) return;
        for (self.rows[self.first..self.written]) |entry| self.allocator.free(entry.identity);

        self.allocator.free(self.rows);
    }
};

pub fn publish(body: *const Source.Body, nodes: *Nodes, tail: *const ir.FunctionTable, type_prefix: usize, values: []const Initializer) Error!void {
    const input = body.input;
    const output = body.output;
    const allocator = nodes.allocator;
    const storage = body.destination.functions;

    var entry: EntryView.Entry = .{
        .program = &input.program,
        .storage = storage,
        .nodes = nodes,
        .temporary = body.destination.temporary,
    };

    const functions = remap.idMapping(Mapping, nodes.functions);
    const types = remap.typeMapping(Mapping, nodes.types);
    const shared = body.shared_initializers;
    const initial_rows = memory.borrowReadFields(.{ .identity = "identity", .function = "function", .schema_version = "schema_version" }, values);

    const prefix: ?Prefix = if (values.len == 0 or shared.len == 0 or nodes.functions != .range) null else .{
        .left = &.{ .data = initial_rows.column("identity").bytes, .count = values.len },
        .right = &.{ .data = std.mem.sliceAsBytes(shared), .count = shared.len },
        .stride = @sizeOf(Initializer),
        .identity_offset = @offsetOf(Initializer, "identity"),
        .function_id = @offsetOf(Initializer, "function"),
        .schema_version = @offsetOf(Initializer, "schema_version"),
        .little_endian = @import("builtin").target.cpu.arch.endian() == .little,
        .shared = values.ptr == shared.ptr,
        .identity = true,
        .function_prefix = nodes.functions.range.prefix,
    };

    var publication: Publication = .{ .allocator = allocator, .shared = shared, .entry = &entry };

    const initializers: Initializers = .{
        .source = &initial_rows.bind(std.meta.Child(@FieldType(Initializers, "source"))),
        .functions = zx.columns.pointer(@FieldType(Initializers, "functions"), &functions),
        .end = values.len,
        .prefix = if (prefix) |*found| found else null,
    };

    const member_source = input.members;
    const member_rows = memory.borrowReadFields(.{ .names = "name", .intrinsics = "intrinsic", .ids = "id", .inputs = "input_type", .outputs = "output_type" }, member_source);

    const members: Members = .{
        .anonymous = .Entry,
        .selection = null,
        .source = &member_rows.bind(std.meta.Child(@FieldType(Members, "source"))),
        .type_ids = if (member_source.len == 0) &.{} else @ptrCast(nodes.types.mapped),
        .functions = zx.columns.pointer(@FieldType(Members, "functions"), &functions),
    };

    const program = &input.program;
    const declared = program.exports.len != 0 or program.constant_exports.len != 0;
    var surface: Surface = undefined;
    var export_types: memory.ReadColumn = undefined;
    var declarations: Declarations = undefined;

    if (declared) {
        surface.init(program.exports, program.constant_exports, nodes.types);

        publication.surface = &surface;
        export_types = memory.borrowReadColumn(ir.TypeId, "type_id", program.exports);
        declarations = .{ .rows = &surface.input, .export_types = @ptrCast(&export_types), .prefix = if (input.owned_declarations) type_prefix else 0 };
    }

    errdefer if (declared) surface.release(allocator);

    const request: Input = .{
        .entry = &entry.bind(tail, body.prefix),
        .declarations = if (declared) &declarations else null,
        .initializers = &initializers,
        .members = &members,
        .ports = &.{
            .declared = &.{ .input_type = @backingInt(input.program.input_type), .output_type = @backingInt(input.program.output_type) },
            .inputs = storage.input_types.items,
            .outputs = storage.output_types.items,
            .types = &types,
        },
    };

    errdefer publication.release();

    const selected = generated.executeIn(allocator, &request, &publication) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.InvalidModule,
    };

    const published = selected orelse return error.InvalidModule;
    const first: usize = @intCast(published.initializer_prefix);
    const owned = publication.rows;
    const member_output = try Binding.takePublished(allocator, published.rows);
    const result = output.surface;

    result.exports = if (declared and surface.exports().len != 0) surface.exports() else program.exports;
    result.constant_exports = if (declared and surface.constants().len != 0) surface.constants() else program.constant_exports;
    output.function.* = published.entry;
    result.input_type = @fromBackingInt(published.input_type);
    result.output_type = @fromBackingInt(published.output_type);
    result.store_initializers = if (owned.len != 0) owned else if (first != 0) shared[0..first] else &.{};
    result.members = member_output;
}

pub const EntryView = struct {
    const EntryInput = std.meta.Child(@FieldType(Input, "entry"));
    const Candidate = std.meta.Child(@typeInfo(@FieldType(EntryInput, "candidate")).optional.child);
    const Body = std.meta.Child(@FieldType(Candidate, "source"));
    const FunctionMapping = std.meta.Child(@FieldType(EntryInput, "functions"));

    pub const Entry = struct {
        program: *const ir.Program,
        storage: *ir.FunctionStorage,
        nodes: *Nodes,
        temporary: std.mem.Allocator,
        candidate: Candidate = undefined,
        current: Body = undefined,
        last: Body = undefined,
        mapping: FunctionMapping = undefined,
        pub fn bind(self: *Entry, tail: *const ir.FunctionTable, first: usize) EntryInput {
            const program = self.program;
            const count = if (program.type_only or program.expressions.call_functions.len == 0) 0 else tail.count();

            if (count != 0) {
                const row = count - 1;

                self.current = body(ir.FunctionView.borrow(program));
                self.last = body(ir.FunctionView.at(tail, row));

                self.candidate = .{
                    .source = &self.current,
                    .last = &self.last,
                    .calls = program.expressions.call_functions,
                    .function = @intCast(first + row),
                    .native = tail.native_modules[row] != null,
                };
            }

            self.mapping = @import("../../../artifact/nodes/remap.zig").idMapping(FunctionMapping, self.nodes.functions);

            return .{
                .candidate = if (count != 0) &self.candidate else null,
                .type_only = program.type_only,
                .next = self.storage.count(),
                .functions = &self.mapping,
            };
        }
    };
    fn body(view: ir.FunctionView) Body {
        return .{
            .file = view.signature.file_name,
            .input_type = @backingInt(view.signature.input_type),
            .output_type = @backingInt(view.signature.output_type),
            .ownership = @backingInt(view.signature.output_ownership),
            .store_mode = @backingInt(view.store_mode),
            .root = if (view.body.root) |id| @backingInt(id) else null,
            .control = std.mem.asBytes(view.body.control),
            .stores = columns(view.stores),
            .symbols = columns(view.symbols),
            .expressions = columns(view.expressions),
            .contracts = columns(view.contracts),
        };
    }
    // The views are used only for pointer and length comparison. The payload stays in its original columns.
    fn columns(table: anytype) []const []const u8 {
        const Table = std.meta.Child(@TypeOf(table));
        const fields = @typeInfo(Table).@"struct".field_types;

        comptime {
            for (fields) |Slice| {
                if (@typeInfo(Slice).pointer.size != .slice or @sizeOf(Slice) != @sizeOf([]const u8) or
                    @alignOf(Slice) != @alignOf([]const u8)) @compileError("Expected a table of slice descriptors");
            }

            if (@sizeOf(Table) != fields.len * @sizeOf([]const u8)) @compileError("Unexpected column descriptor layout");
        }

        const descriptors: [*]const []const u8 = @ptrCast(table);

        return descriptors[0..fields.len];
    }
};
