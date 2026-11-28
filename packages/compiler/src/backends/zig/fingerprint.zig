const std = @import("std");
const ir = @import("zx").ir;
const Names = @import("genz").zx.modules.Names;
const Hash = @import("zx").Sha256;
const generated = @import("parser_options").generated_parser;
const Self = @This();
pub const Unit = @import("genz").zx.modules.Unit;

hash: Hash,
program: ir.Program,
current_function: ?ir.FunctionId = null,
names: Names,
value_functions: []const bool,
pure_functions: []const bool,
local_functions: []const bool,
io_functions: []const bool,
process_functions: []const bool,
task_functions: []const bool,
uniqueness: @import("genz").zx.function_analysis.Uniqueness.Result,
entry_flags: @import("genz").zx.function_analysis.Entry.Flags,
/// A caller's signature lists the errors of the functions it calls, so a call covers the callee's set.
errors: []const ?[]const []const u8,
/// A loop that calls a function lowers in place only when the callee compares no aggregates by identity.
identity_free: []const bool,
fresh_outputs: []const bool,
constructed_outputs: []const bool,
state_plan: @import("genz").zx.state_value.Analysis,
pub fn createAnalyzed(scratch: std.mem.Allocator, program: ir.Program, names: Names, unit: Unit, facts: @import("genz").zx.modules.Analysis) std.mem.Allocator.Error![32]u8 {
    var self = Self{
        .hash = Hash.init(.{}),
        .program = program,
        .names = names,
        .value_functions = facts.value.values,
        .pure_functions = facts.value.pure,
        .local_functions = facts.value.local,
        .io_functions = facts.io,
        .process_functions = facts.process,
        .task_functions = facts.tasks,
        .uniqueness = facts.uniqueness,
        .entry_flags = facts.entry_flags,
        .errors = facts.errors,
        .identity_free = facts.identity_free,
        .fresh_outputs = facts.fresh_outputs,
        .constructed_outputs = facts.constructed_outputs,
        .state_plan = facts.value.state,
    };

    return self.finish(scratch, unit);
}

fn finish(self: *Self, scratch: std.mem.Allocator, unit: Unit) std.mem.Allocator.Error![32]u8 {
    var pending: [8192]u8 = undefined;
    var arena = std.heap.ArenaAllocator.init(scratch);

    defer arena.deinit();

    var local = std.heap.BufferFirstAllocator.init(&pending, arena.allocator());
    const allocator = local.allocator();
    const program = &self.program;
    const value_functions = self.value_functions;

    if (comptime generated) {
        const value_function: ?bool = switch (unit) {
            .function, .regular => |id| value_functions[@backingInt(id)],
            else => null,
        };

        self.update(try Source.header(allocator, unit, program.version, self.entry_flags, value_function));
    } else {
        self.bytes("zxc.zig.input.v88");
        self.bytes(@tagName(unit));
        self.write(program.version);

        if (unit == .entry) self.write(self.entry_flags);
    }

    switch (unit) {
        .function, .regular => |id| {
            self.current_function = id;

            if (comptime !generated) self.write(value_functions[@backingInt(id)]);
            try self.plan(allocator, self.uniqueness.functions[@backingInt(id)]);

            if (comptime generated) {
                self.update(try Source.function(allocator, self, @backingInt(id)));
            } else {
                self.write(program.functions.at(@backingInt(id)));
            }
        },
        .entry => {
            try self.plan(allocator, self.uniqueness.entry);

            if (comptime generated) {
                try Source.entry(allocator, &self.hash, self);
            } else {
                self.write(.{
                    .file_name = program.file_name,
                    .input_type = program.input_type,
                    .output_type = program.output_type,
                    .symbols = program.symbols,
                    .expressions = program.expressions,
                    .body = program.body,
                    .exports = program.exports,
                    .contracts = program.contracts,
                    .stores = program.stores,
                    .store_mode = program.store_mode,
                    .type_only = program.type_only,
                });

                if (program.constant_exports.len != 0) self.write(program.constant_exports);
            }
        },
        .types => {
            if (comptime generated) {
                self.update(try Source.types(allocator, &self.program, self.names.types, self.state_plan.keys));
            } else {
                self.typesSeed();
            }
        },
    }

    var result: [32]u8 = undefined;

    self.hash.final(&result);

    return result;
}

fn typesSeed(self: *Self) void {
    const program = &self.program;
    const keys = self.state_plan.keys;

    self.write(keys.len);

    for (keys) |key| self.update(&key);

    self.write(self.names.types);
    self.write(program.types);
    self.write(program.native_modules);

    var count: usize = 0;

    for (0..program.functions.count()) |function_row| {
        if (program.functions.at(function_row).external != null) count += 1;
    }

    self.write(count);

    for (0..program.functions.count()) |function_row| {
        const function = program.functions.at(function_row);

        if (function.external) |external| {
            self.write(.{ .input_type = function.input_type, .output_type = function.output_type, .external = external });
        }
    }
}

fn plan(self: *Self, allocator: std.mem.Allocator, value: @import("genz").zx.function_analysis.Uniqueness.Plan) std.mem.Allocator.Error!void {
    if (comptime generated and @typeInfo(@TypeOf(value.renewals)) == .@"struct") {
        self.update(try Source.plan(allocator, value));

        return;
    }

    self.update(std.mem.sliceAsBytes(value.flags));
    self.bytes(std.mem.sliceAsBytes(value.transfers));
    self.bytes(std.mem.sliceAsBytes(value.slot_first));

    const renewals = value.renewalCount();

    self.write(renewals);

    for (0..renewals) |index| {
        const renewal = value.renewalAt(index);

        self.write(renewal.owner);
        self.write(renewal.path);
        self.write(renewal.value);
    }
}

fn write(self: *Self, value: anytype) void {
    const T = @TypeOf(value);

    if (T == @FieldType(ir.ExpressionRow, "span")) return;
    if (T == ir.ControlBody) return self.write(value.block());

    if (T == ir.Block or T == @FieldType(ir.StatementRow, "parallel") or T == @FieldType(@FieldType(ir.StatementRow, "destructure"), "symbols") or T == @FieldType(@FieldType(ir.StatementRow, "switch_stmt"), "cases")) {
        self.write(value.len);

        for (0..value.len) |index| self.write(value.at(index));

        return;
    }

    if (T == ir.ExpressionTable or T == ir.SymbolTable or T == ir.ContractTable or T == ir.NativeModuleTable or T == ir.NativeBindings) {
        self.write(value.count());

        for (0..value.count()) |index| self.write(value.at(index));

        return;
    }

    if (T == ir.TypeId) {
        self.bytes(self.names.types[@backingInt(value)]);
        self.update(&self.state_plan.keys[@backingInt(value)]);

        return;
    }

    if (T == ir.FunctionId) {
        if (self.current_function) |owner| self.write(@backingInt(value) < @backingInt(owner));

        self.bytes(self.names.functions[@backingInt(value)]);
        self.write(self.program.functions.at(@backingInt(value)).stores);
        self.write(self.value_functions[@backingInt(value)]);
        self.write(self.pure_functions[@backingInt(value)]);
        self.write(self.local_functions[@backingInt(value)]);
        self.write(self.io_functions[@backingInt(value)]);
        self.write(self.process_functions[@backingInt(value)]);
        self.write(self.task_functions[@backingInt(value)]);
        self.write(self.errors[@backingInt(value)]);
        self.write(self.identity_free[@backingInt(value)]);

        const function = self.program.functions.at(@backingInt(value));

        self.write(function.input_type);
        self.write(function.output_type);
        self.write(self.fresh_outputs[@backingInt(value)]);
        self.write(self.constructed_outputs[@backingInt(value)]);

        return;
    }

    if (T == ir.NativeModuleId) {
        const module = self.program.native_modules.at(@backingInt(value));

        return self.write(.{ .specifier = module.specifier, .identity = module.identity, .import_name = module.import_name, .type_namespace = module.type_namespace });
    }

    switch (@typeInfo(T)) {
        // The generator digest in each cache record already fixes these layouts, so fields go in by position and
        // union variants by tag.
        .@"struct" => |info| inline for (info.field_names) |field| self.write(@field(value, field)),
        .@"union" => switch (value) {
            inline else => |payload, tag| {
                self.write(@backingInt(tag));
                self.write(payload);
            },
        },
        .@"enum" => self.write(@backingInt(value)),
        .optional => {
            self.write(value != null);

            if (value) |child| self.write(child);
        },
        .pointer => |info| {
            if (info.size != .slice) @compileError("generation fingerprints require value data");
            if (info.child == u8) return self.bytes(value);

            self.write(value.len);

            for (value) |item| self.write(item);
        },
        .bool => self.update(&.{@intFromBool(value)}),
        .int => |info| {
            const Wide = if (info.signedness == .signed) i64 else u64;
            var encoded: [8]u8 = undefined;

            std.mem.writeInt(u64, &encoded, @bitCast(@as(Wide, value)), .little);
            self.update(&encoded);
        },
        .float => self.write(@as(@Int(.unsigned, @bitSizeOf(T)), @bitCast(value))),
        .void => {},
        else => @compileError("unsupported generation fingerprint field"),
    }
}

fn bytes(self: *Self, value: []const u8) void {
    self.write(value.len);
    self.update(value);
}

fn update(self: *Self, value: []const u8) void {
    self.hash.update(value);
}

pub const Source = struct {
    const zx = @import("zx");
    const generating = @import("genz").zx.modules;

    pub fn header(allocator: std.mem.Allocator, unit: generating.Unit, version: u32, flags: generating.Analysis.Entry.Flags, value_function: ?bool) std.mem.Allocator.Error![]const u8 {
        const rule = @import("generated_generation_key_header");
        const fields = @typeInfo(@TypeOf(flags)).@"struct".field_names;
        var entry_flags: [fields.len]u8 = undefined;
        var encoded: []const u8 = &.{};

        if (unit == .entry) {
            inline for (fields, &entry_flags) |field, *byte| byte.* = @intFromBool(@field(flags, field));

            encoded = &entry_flags;
        }

        return execute(rule, allocator, .{
            .unit = @fromBackingInt(@intFromEnum(std.meta.activeTag(unit))),
            .version = version,
            .entry_flags = encoded,
            .value_function = value_function,
        });
    }
    pub fn plan(allocator: std.mem.Allocator, value: generating.Analysis.Uniqueness.Plan) std.mem.Allocator.Error![]const u8 {
        const rule = @import("generated_generation_key_plan");

        return execute(rule, allocator, .{
            .flags = std.mem.sliceAsBytes(value.flags),
            .transfers = std.mem.sliceAsBytes(value.transfers),
            .slot_first = std.mem.sliceAsBytes(value.slot_first),
            .keys = value.renewals.keys,
            .paths = value.renewals.paths,
        });
    }
    pub fn function(allocator: std.mem.Allocator, state: anytype, index: usize) std.mem.Allocator.Error![]const u8 {
        const rule = @import("generated_generation_key_function");
        const Input = std.meta.Child(rule.Input);
        const Context = std.meta.Child(@FieldType(Input, "context"));
        const facts: Facts(Context) = .init(state);
        const context = facts.borrow();
        const program: *const zx.ir.Program = &state.program;
        const functions = zx.columns.columns(std.meta.Child(@FieldType(Input, "functions")), program.functions);

        return execute(rule, allocator, .{
            .context = &context,
            .functions = &functions,
            .modules = zx.columns.pointer(@FieldType(Input, "modules"), &program.native_modules),
            .index = index,
        });
    }
    pub fn entry(allocator: std.mem.Allocator, hash: *zx.Sha256, state: anytype) std.mem.Allocator.Error!void {
        const rule = @import("generated_generation_key_entry");
        const Input = std.meta.Child(rule.Input);
        const Context = std.meta.Child(@FieldType(Input, "context"));
        const Ports = std.meta.Child(@FieldType(Input, "ports"));
        const Exported = std.meta.Child(@FieldType(Input, "exported"));
        const facts: Facts(Context) = .init(state);
        const context = facts.borrow();
        const program: *const zx.ir.Program = &state.program;
        const view = zx.memory.borrowNamedRows("type_id", program.exports);

        const ports: Ports = .{
            .prefix = context.prefix,
            .file = program.file_name,
            .input_type = @backingInt(program.input_type),
            .output_type = @backingInt(program.output_type),
        };

        const exported: Exported = .{ .prefix = context.prefix, .rows = @ptrCast(&view), .count = view.len };

        hash.update(try execute(rule, allocator, .{
            .context = &context,
            .ports = &ports,
            .exported = &exported,
            .contracts = zx.columns.pointer(@FieldType(Input, "contracts"), &program.contracts),
            .stores = zx.columns.pointer(@FieldType(Input, "stores"), &program.stores),
            .symbols = zx.columns.pointer(@FieldType(Input, "symbols"), &program.symbols),
            .expressions = zx.columns.pointer(@FieldType(Input, "expressions"), &program.expressions),
            .control = zx.columns.pointer(@FieldType(Input, "control"), program.body.control),
            .root = if (program.body.root) |id| @backingInt(id) else null,
            .mode = @fromBackingInt(@backingInt(program.store_mode)),
            .type_only = program.type_only,
        }));

        try constants(allocator, hash, context.prefix, program.constant_exports);
    }
    fn constants(allocator: std.mem.Allocator, hash: *zx.Sha256, prefix: anytype, source: []const zx.ir.Constant) std.mem.Allocator.Error!void {
        if (source.len == 0) return;

        const rule = @import("generated_generation_key_constants");
        const Input = std.meta.Child(rule.Input);
        const Values = std.meta.Child(@FieldType(Input, "values"));
        const Literal = std.meta.Child(std.meta.Child(@FieldType(Values, "values")));
        const chunk_size = 32;
        var names: [chunk_size][]const u8 = undefined;
        var literals: [chunk_size]Literal = undefined;
        var pointers: [chunk_size]*const Literal = undefined;
        var remaining = source;
        var total: ?u64 = source.len;

        while (remaining.len > 0) {
            const count = @min(remaining.len, chunk_size);

            for (remaining[0..count], names[0..count], literals[0..count], pointers[0..count]) |row, *name, *literal, *pointer| {
                name.* = row.name;
                literal.* = zx.ir.Constant.borrow(Literal, row);
                pointer.* = literal;
            }

            const values: Values = .{ .names = names[0..count], .values = pointers[0..count] };

            hash.update(try execute(rule, allocator, .{
                .prefix = zx.columns.pointer(@FieldType(Input, "prefix"), prefix),
                .values = &values,
                .total = total,
            }));

            total = null;
            remaining = remaining[count..];
        }
    }

    fn Facts(comptime Context: type) type {
        return struct {
            const View = @This();
            const Prefix = std.meta.Child(@FieldType(Context, "prefix"));
            const Calls = std.meta.Child(@FieldType(Context, "calls"));
            prefix: Prefix,
            calls: Calls,
            fn init(state: anytype) View {
                const functions = &state.program.functions;

                return .{
                    .prefix = .{
                        .key_count = state.state_plan.keys.len,
                        .keys = std.mem.sliceAsBytes(state.state_plan.keys),
                        .names = state.names.types,
                    },
                    .calls = .{
                        .owner = if (state.current_function) |id| @backingInt(id) else null,
                        .names = state.names.functions,
                        .stores = zx.columns.slice(@FieldType(Calls, "stores"), functions.stores),
                        .input_types = functions.input_types,
                        .output_types = functions.output_types,
                        .errors = state.errors,
                        .value = state.value_functions,
                        .pure = state.pure_functions,
                        .local = state.local_functions,
                        .io = state.io_functions,
                        .process = state.process_functions,
                        .tasks = state.task_functions,
                        .identity_free = state.identity_free,
                        .fresh = state.fresh_outputs,
                        .constructed = state.constructed_outputs,
                    },
                };
            }
            fn borrow(self: *const View) Context {
                return .{ .prefix = &self.prefix, .calls = &self.calls };
            }
        };
    }
    pub fn types(allocator: std.mem.Allocator, program: *const zx.ir.Program, names: []const []const u8, keys: []const [32]u8) std.mem.Allocator.Error![]const u8 {
        const rule = @import("generated_generation_key_types");
        const Input = std.meta.Child(rule.Input);
        const Prefix = std.meta.Child(@FieldType(Input, "prefix"));
        const Table = std.meta.Child(@FieldType(Input, "table"));
        const prefix: Prefix = .{ .key_count = keys.len, .keys = std.mem.sliceAsBytes(keys), .names = names };
        const table = zx.ir.TypeTable.borrow(Table, program.types);
        const functions = zx.columns.columns(std.meta.Child(@FieldType(Input, "functions")), program.functions);

        return execute(rule, allocator, .{
            .prefix = &prefix,
            .table = &table,
            .modules = zx.columns.pointer(@FieldType(Input, "modules"), &program.native_modules),
            .functions = &functions,
        });
    }
    pub fn members(allocator: std.mem.Allocator, digest: *const [32]u8, rows: []const generating.PublicMember, names: []const []const u8) std.mem.Allocator.Error![32]u8 {
        const rule = @import("generated_generation_key_members");
        const view = zx.memory.borrowNamedRows("function", rows);

        const out = try execute(rule, allocator, .{
            .digest = digest,
            .count = rows.len,
            .members = @ptrCast(&view),
            .names = names,
            .word_width = @sizeOf(usize),
            .little_endian = @import("builtin").cpu.arch.endian() == .little,
        });

        std.debug.assert(out.len == 32);

        return out[0..32].*;
    }
    fn execute(comptime rule: type, allocator: std.mem.Allocator, input: std.meta.Child(rule.Input)) std.mem.Allocator.Error![]const u8 {
        return zx.columns.invoke(rule.executeValue, allocator, &input) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory => error.OutOfMemory,
            else => std.debug.panic("generation fingerprint failed: {s}", .{@errorName(err)}),
        };
    }
};
