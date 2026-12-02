const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const syntax = zx.syntax.borrow;
const Types = @import("types.zig");
const expressions = Expressions;
const Self = @This();
const AnalyzerOwner = Self;

allocator: std.mem.Allocator,
reporter: *zx.Reporter,
types: Types,
constants: []const ir.Constant = &.{},
symbols: ir.SymbolStorage = .{},
active: std.ArrayList(ir.SymbolId) = .empty,
nodes: ir.ExpressionStorage = .{},
control: ir.ControlStorage = .{},
output_type: ir.TypeId = undefined,
function_imports: []const FunctionImport = &.{},
self_function: ?FunctionImport = null,
functions: ir.FunctionTable = .{},
stores: ir.StoreTable = .{},
store_bindings: []const @import("analyze.zig").StoreBinding = &.{},
store_type_count: usize = 0,
expression_bindings: std.ArrayList(ir.SymbolId) = .empty,
expression_units: std.ArrayList([]const u8) = .empty,
allow_store: bool = false,
lambda_depth: usize = 0,
scope_floor: usize = 0,
collection_captures: ?*CollectionCaptures = null,
pipeline: ?struct { symbol: ir.SymbolId, depth: usize, owner: ?*CollectionCaptures, scope_start: usize, uses: usize = 0 } = null,
refinement: @import("refinement_seed") = .{},
pub const FunctionImport = @import("../modules/function_import.zig");

pub fn run(self: *Self, program: zx.ast.Program, file_name: []const u8) zx.Error!ir.Program {
    try self.types.initialize();

    return self.runInitialized(program, @import("type_views").Native{ .items = program.declarations }, file_name);
}

fn runInitialized(self: *Self, program: zx.ast.Program, view: @import("type_views").Native, file_name: []const u8) zx.Error!ir.Program {
    const contract_span = if (program.body) |body| body.span else zx.Span{ .start = 0, .end = 0 };
    const signature = try @import("../modules/source_signature.zig").ports(&self.types, program);
    const input_type = signature.input_type;
    self.output_type = signature.output_type;

    const constants = try @import("constants/declarations/seed.zig").apply(&self.types, program.constants, self.constants);

    self.constants = constants.scope;

    try self.resolveStores(program.has_store, contract_span);
    if (program.function_name) |name| self.self_function = .{ .name = name.text, .id = @fromBackingInt(@intCast(self.functions.count())), .input_type = input_type, .output_type = self.output_type };

    const body: ?ir.BlockId = if (program.body) |source_body| blk: {
        _ = try self.bind(.{ .text = "in", .span = contract_span }, input_type, 0);

        break :blk try self.block(source_body);
    } else null;

    if (self.output_type != Types.scalarId(.void) and !self.control.returns(body.?)) return self.reporter.fail(.return_path, contract_span, "every path must return Output");

    const exports = try @import("../modules/source_signature.zig").exports(&self.types, view);
    const contracts = try analyzeContracts(self, program.contracts, input_type, exports);

    return self.finish(.{
        .contracts = contracts,
        .file_name = file_name,
        .input_type = input_type,
        .body = body,
        .exports = exports,
        .constant_exports = constants.exports,
        .type_only = program.body == null,
    });
}

fn resolveStores(self: *Self, has_store: bool, span: zx.Span) zx.Error!void {
    if (self.store_bindings.len > 0) self.stores = try Stores.resolve(self, self.store_bindings, span);

    self.allow_store = has_store or self.stores.count() > 0;

    if (has_store and self.stores.count() == 0) return self.reporter.fail(.capability, span, "Store setters require an authorized call context");
}

const Output = struct {
    file_name: []const u8,
    input_type: ir.TypeId,
    exports: []const ir.Export,
    constant_exports: []const ir.Constant,
    type_only: bool,
    body: ?ir.BlockId = null,
    contracts: ir.ContractTable = .{},
};

fn finish(self: *Self, output: Output) zx.Error!ir.Program {
    return .{
        .contracts = output.contracts,
        .file_name = try self.allocator.dupe(u8, output.file_name),
        .types = self.types.items.view(),
        .symbols = try self.symbols.finish(self.allocator),
        .expressions = try self.nodes.finish(self.allocator),
        .input_type = output.input_type,
        .output_type = self.output_type,
        .body = try self.control.finish(self.allocator, output.body),
        .exports = output.exports,
        .constant_exports = output.constant_exports,
        .stores = self.stores,
        .type_only = output.type_only,
    };
}

pub fn expression(self: *Self, value: anytype, expected: ?ir.TypeId) zx.Error!ir.ExprId {
    const source = if (@TypeOf(value) == *zx.ast.Expression) @as(*const zx.ast.Expression, value) else value;
    const result = try expressions.analyze(self, source, expected);

    return if (expected) |type_id| self.coerce(result, type_id, value.span) else result;
}

pub fn coerce(self: *Self, id: ir.ExprId, expected: ir.TypeId, span: zx.Span) zx.Error!ir.ExprId {
    if (self.node(id).type_id == expected) return id;

    const target = self.types.get(expected);

    if (target == .optional) {
        const child = try self.coerce(id, target.optional, span);

        return self.append(.{ .type_id = expected, .span = span, .value = .{ .some = child } });
    }

    return self.reporter.fail(.type_mismatch, span, "expression type does not match its context");
}

pub fn append(self: *Self, value: ir.Expression) zx.Error!ir.ExprId {
    const id: ir.ExprId = @fromBackingInt(@intCast(self.nodes.count()));
    _ = try self.nodes.append(self.allocator, value);

    return id;
}

pub fn node(self: *const Self, id: ir.ExprId) ir.ExpressionRow {
    return self.nodes.at(@backingInt(id));
}

pub fn lookup(self: *const Self, name: []const u8) ?ir.SymbolId {
    var index = self.active.items.len;

    while (index > self.scope_floor) {
        index -= 1;
        const id = self.active.items[index];

        if (std.mem.eql(u8, self.symbols.at(@backingInt(id)).name, name)) return id;
    }

    return null;
}

pub fn resolveValue(self: *Self, name: zx.ast.Name) zx.Error!ir.SymbolId {
    if (self.lookup(name.text)) |id| return id;

    if (self.collection_captures) |captures| {
        if (try captures.resolve(self, name)) |id| return id;
    }

    for (self.active.items[0..self.scope_floor]) |id| {
        if (std.mem.eql(u8, self.symbols.at(@backingInt(id)).name, name.text)) {
            return self.reporter.fail(.ownership, name.span, "ZX callbacks cannot capture outer bindings; use explicit callback parameters");
        }
    }

    return self.reporter.fail(.name, name.span, "unknown value or use before declaration");
}

pub fn bind(self: *Self, name: zx.ast.Name, type_id: ir.TypeId, scope_start: usize) zx.Error!ir.SymbolId {
    if (std.mem.startsWith(u8, name.text, "$")) return self.reporter.fail(.capability, name.span, "$ names are reserved for Call-injected handles");

    for (self.active.items[scope_start..]) |id| {
        if (std.mem.eql(u8, self.symbols.at(@backingInt(id)).name, name.text)) return self.reporter.fail(.name, name.span, "duplicate binding in the same scope");
    }

    const id: ir.SymbolId = @fromBackingInt(@intCast(self.symbols.count()));

    try self.symbols.append(self.allocator, .{ .name = try self.allocator.dupe(u8, name.text), .type_id = type_id, .span = name.span });
    try self.active.append(self.allocator, id);

    return id;
}

pub fn block(self: *Self, value: anytype) zx.Error!ir.BlockId {
    return Statements.block(self, value);
}

pub const returns = ir.terminates;

fn analyzeContracts(owner: *Self, source: anytype, input_type: ir.TypeId, exports: []const ir.Export) zx.Error!ir.ContractTable {
    if (source.len == 0) return .{};

    const aliases = try owner.allocator.alloc(ir.Export, owner.types.aliases.len + exports.len);

    @memcpy(aliases[0..owner.types.aliases.len], owner.types.aliases);
    @memcpy(aliases[owner.types.aliases.len..], exports);

    var contracts: ir.ContractStorage = .{};

    errdefer contracts.deinit(owner.allocator);

    for (0..source.len) |index| {
        const item = syntax.item(source, index);

        var analyzer = Self{
            .allocator = owner.allocator,
            .reporter = owner.reporter,
            .constants = owner.constants,
            .types = .{ .allocator = owner.allocator, .reporter = owner.reporter, .declarations = &.{}, .aliases = aliases },
        };

        analyzer.types.items = owner.types.items;
        owner.types.items = .{};
        defer owner.types.items = analyzer.types.items;
        _ = try analyzer.bind(.{ .text = "in", .span = item.span }, input_type, 0);

        if (item.kind == .ensures) _ = try analyzer.bind(.{ .text = "out", .span = item.span }, owner.output_type, 0);

        const predicate = try analyzer.expression(item.predicate, Types.scalarId(.bool));

        for (0..analyzer.nodes.view().count()) |expression_index| {
            const row = analyzer.nodes.view().at(expression_index);

            switch (row.value) {
                .call, .store_get, .list_operation, .transform, .scope, .iteration, .list_update, .capture, .optional_value, .task, .await_task, .cancel_task, .parallel => return owner.reporter.fail(.contract, row.span, "contracts cannot call functions, transform collections, capture errors, run tasks, unwrap optionals or access injected capabilities"),
                else => {},
            }
        }

        try contracts.append(owner.allocator, .{
            .kind = item.kind,
            .symbols = try analyzer.symbols.finish(owner.allocator),
            .expressions = try analyzer.nodes.finish(owner.allocator),
            .predicate = predicate,
            .span = item.span,
        });
    }

    return contracts.finish(owner.allocator);
}

pub const Aggregates = struct {
    const Analyzer = Self;

    pub fn payload(self: *const Analyzer, expected: ?ir.TypeId) ?ir.TypeId {
        var result = expected orelse return null;

        while (self.types.get(result) == .optional) result = self.types.get(result).optional;

        return result;
    }
    pub fn list(self: *Analyzer, items: anytype, span: zx.Span, expected: ?ir.TypeId) zx.Error!ir.ExprId {
        const hint = payload(self, expected);
        const target = if (hint) |id| self.types.get(id) else null;
        const values = try self.allocator.alloc(ir.ExprId, items.len);

        if (target != null and target.? == .tuple) {
            const children = target.?.tuple;

            if (children.len != items.len) return self.reporter.fail(.type_mismatch, span, "tuple arity does not match the declared type");
            for (0..children.len) |index| values[index] = try self.expression(syntax.item(items, index), self.types.get(hint.?).tuple.at(index));

            return self.append(.{ .span = span, .type_id = hint.?, .value = .{ .tuple = values } });
        }

        if (target != null and target.? != .list) return self.reporter.fail(.type_mismatch, span, "a list literal requires a list or tuple type");
        if (target == null and items.len == 0) return self.reporter.fail(.type_mismatch, span, "an empty list requires a declared element type");

        var element_type: ?ir.TypeId = if (target) |value_type| value_type.list else null;

        for (0..items.len) |index| {
            const item = syntax.item(items, index);

            values[index] = try self.expression(item, element_type);

            if (element_type == null) element_type = self.node(values[index]).type_id;
        }

        const type_id = try self.types.wrap(.list, element_type.?);

        return self.append(.{ .span = span, .type_id = type_id, .value = .{ .list = values } });
    }

    const Entry = struct { name: []const u8, value: ir.ExprId };

    fn setEntry(self: *Analyzer, entries: *std.ArrayList(Entry), name: []const u8, value: ir.ExprId) zx.Error!void {
        for (entries.items) |*entry| if (std.mem.eql(u8, entry.name, name)) {
            entry.value = value;

            return;
        };

        try entries.append(self.allocator, .{ .name = name, .value = value });
    }
    fn findField(self: *const Analyzer, type_id: ir.TypeId, name: []const u8) ?struct { index: u32, type_id: ir.TypeId } {
        const obj = self.types.get(type_id).object;

        for (0..obj.len) |i| if (std.mem.eql(u8, obj.at(i).name, name)) return .{ .index = @intCast(i), .type_id = obj.at(i).type_id };

        return null;
    }
    fn nestedField(self: *Analyzer, expr: ir.ExprId, index: u32, span: zx.Span, field_type: ir.TypeId) zx.Error!ir.ExprId {
        if (self.node(expr).value == .object) {
            const inner = self.node(expr).value.object;

            if (inner.evaluation.len == 0) for (0..inner.fields.len) |i| {
                const f = inner.fields.at(i);

                if (f.index == index) return f.value;
            };
        }

        return self.append(.{ .span = span, .type_id = field_type, .value = .{ .field = .{ .target = expr, .index = index } } });
    }
    fn updateNested(self: *Analyzer, entries: []Entry, evaluation: *std.ArrayList(ir.ExprId), field: anytype, hint: ?ir.TypeId, span: zx.Span) zx.Error!void {
        const ws = " \t\r\n";
        var iter = std.mem.splitScalar(u8, field.name.text, '.');
        const root_name = std.mem.trim(u8, iter.first(), ws);

        const root_entry = for (entries) |*e| {
            if (std.mem.eql(u8, e.name, root_name)) break e;
        } else return self.reporter.fail(.name, field.name.span, "nested object field update requires an existing base object");

        var cur_expr = root_entry.value;
        var cur_type = self.node(cur_expr).type_id;
        var hint_cur: ?ir.TypeId = if (hint) |id| (findField(self, id, root_name) orelse return self.reporter.fail(.name, field.name.span, "unexpected object field")).type_id else null;
        var levels: std.ArrayList(struct { expr: ir.ExprId, type_id: ir.TypeId, index: u32 }) = .empty;

        while (iter.next()) |raw| {
            const seg = std.mem.trim(u8, raw, ws);

            if (self.types.get(cur_type) != .object) return self.reporter.fail(.type_mismatch, field.name.span, "nested object update requires an object field");

            const found = findField(self, cur_type, seg) orelse return self.reporter.fail(.name, field.name.span, "unexpected object field");

            try levels.append(self.allocator, .{ .expr = cur_expr, .type_id = cur_type, .index = found.index });

            cur_type = found.type_id;
            hint_cur = if (payload(self, hint_cur)) |hid| (if (self.types.get(hid) == .object) (findField(self, hid, seg) orelse return self.reporter.fail(.name, field.name.span, "unexpected object field")).type_id else null) else null;

            if (iter.peek() != null) cur_expr = try nestedField(self, cur_expr, found.index, span, cur_type);
        }

        var updated = try self.expression(field.value, hint_cur orelse cur_type);

        if (hint_cur != null) updated = try self.coerce(updated, hint_cur.?, span) else if (self.types.get(cur_type) == .optional) updated = try self.coerce(updated, cur_type, span);
        try evaluation.append(self.allocator, updated);

        while (levels.pop()) |lvl| {
            const obj = self.types.get(lvl.type_id).object;
            const out_fields = try self.allocator.alloc(ir.ObjectField, obj.len);

            for (out_fields, 0..) |*slot, i| slot.* = .{
                .index = @intCast(i),
                .value = if (i == lvl.index) updated else try nestedField(self, lvl.expr, @intCast(i), span, obj.at(i).type_id),
            };

            const out_type = if (self.node(updated).type_id == obj.at(lvl.index).type_id) lvl.type_id else blk: {
                const tf = try @import("types.zig").Fields.init(self.allocator, obj.len);

                for (0..obj.len) |i| tf.set(i, try self.types.allocator.dupe(u8, obj.at(i).name), self.node(out_fields[i].value).type_id);

                break :blk try self.types.object(tf);
            };

            updated = try self.append(.{ .span = span, .type_id = out_type, .value = .{ .object = .{ .fields = out_fields, .evaluation = &.{} } } });
        }

        root_entry.value = updated;
    }
    pub fn object(self: *Analyzer, fields: anytype, span: zx.Span, expected: ?ir.TypeId) zx.Error!ir.ExprId {
        const hint = payload(self, expected);

        if (hint) |id| {
            const target = self.types.get(id);

            if (target != .object) return self.reporter.fail(.type_mismatch, span, "an object literal requires an object type");
        }

        var entries: std.ArrayList(Entry) = .empty;
        var evaluation: std.ArrayList(ir.ExprId) = .empty;

        for (0..fields.len) |field_index| {
            const field = syntax.item(fields, field_index);

            if (field.spread) {
                const base = try self.expression(field.value, null);
                const base_type = self.types.get(self.node(base).type_id);

                if (base_type != .object) return self.reporter.fail(.type_mismatch, field.value.span, "only objects can be spread");
                try evaluation.append(self.allocator, base);

                for (0..base_type.object.len) |index| {
                    const base_field = base_type.object.at(index);
                    const value = try self.append(.{ .span = field.value.span, .type_id = base_field.type_id, .value = .{ .field = .{ .target = base, .index = @intCast(index) } } });

                    try setEntry(self, &entries, base_field.name, value);
                }

                continue;
            }

            if (std.mem.indexOfScalar(u8, field.name.text, '.') != null) {
                try updateNested(self, entries.items, &evaluation, field, hint, span);

                continue;
            }

            const field_type = if (hint) |expected_id| (findField(self, expected_id, field.name.text) orelse return self.reporter.fail(.name, field.name.span, "unexpected object field")).type_id else null;
            const value = try self.expression(field.value, field_type);

            try evaluation.append(self.allocator, value);
            try setEntry(self, &entries, field.name.text, value);
        }

        if (hint) |expected_id| {
            const required_count = self.types.get(expected_id).object.len;

            for (0..required_count) |index| {
                const field = self.types.get(expected_id).object.at(index);
                var present = false;

                for (entries.items) |*entry| {
                    if (std.mem.eql(u8, entry.name, field.name)) {
                        entry.value = try self.coerce(entry.value, field.type_id, span);
                        present = true;

                        break;
                    }
                }

                if (!present) {
                    if (self.types.get(field.type_id) != .optional) return self.reporter.fail(.type_mismatch, span, "missing required object field");

                    const value = try self.append(.{ .span = span, .type_id = field.type_id, .value = .none });

                    try entries.append(self.allocator, .{ .name = field.name, .value = value });
                    try evaluation.append(self.allocator, value);
                }
            }

            if (entries.items.len != required_count) return self.reporter.fail(.type_mismatch, span, "spread introduces fields outside the required object type");
        }

        const type_fields = try @import("types.zig").Fields.init(self.allocator, entries.items.len);

        for (entries.items, 0..) |entry, index| type_fields.set(index, try self.types.allocator.dupe(u8, entry.name), self.node(entry.value).type_id);

        const type_id = try self.types.object(type_fields);
        const output_fields = try self.allocator.alloc(ir.ObjectField, entries.items.len);

        for (entries.items, 0..) |entry, index| {
            for (0..self.types.get(type_id).object.len, 0..) |view_index, field_index| {
                const field = self.types.get(type_id).object.at(view_index);

                if (std.mem.eql(u8, entry.name, field.name)) output_fields[index] = .{ .index = @intCast(field_index), .value = entry.value };
            }
        }

        return self.append(.{ .span = span, .type_id = type_id, .value = .{ .object = .{ .fields = output_fields, .evaluation = try evaluation.toOwnedSlice(self.allocator) } } });
    }
};

pub const BindingPattern = struct {
    const Analyzer = Self;
    const Scope = IterationBlock;

    pub fn statements(analyzer: *Analyzer, target: *std.ArrayList(ir.Statement), pattern: anytype, value: ir.ExprId, scope_start: usize) zx.Error!void {
        var sink = StatementSink{ .analyzer = analyzer, .target = target, .scope_start = scope_start };

        try lower(&sink, pattern, value);
    }
    pub fn scope(owner: *Scope, pattern: anytype, value: ir.ExprId) zx.Error!void {
        var sink = Scoped{ .analyzer = owner.analyzer, .owner = owner };

        try lower(&sink, pattern, value);
    }
    pub fn flat(pattern: anytype) bool {
        if (syntax.bindingKind(pattern) != .sequence) return false;

        for (0..syntax.bindingCount(pattern)) |index| {
            if (syntax.bindingChild(pattern, index)) |child| {
                if (syntax.bindingKind(child) != .name) return false;
            }
        }

        return true;
    }
    fn lower(sink: anytype, pattern: anytype, value: ir.ExprId) zx.Error!void {
        const analyzer = sink.analyzer;
        const kind = syntax.bindingKind(pattern);

        if (kind == .name) {
            const name = syntax.bindingName(pattern);

            if (!std.mem.eql(u8, name.text, "_")) _ = try sink.bind(name, value, false);

            return;
        }

        const type_id = analyzer.node(value).type_id;
        const target = analyzer.types.get(type_id);
        const count = syntax.bindingCount(pattern);

        if (kind == .sequence) {
            if (target != .list and target != .tuple and type_id != Types.scalarId(.string)) return analyzer.reporter.fail(.type_mismatch, pattern.span, "sequence binding requires a list, tuple or string");
            if (target == .tuple and count > target.tuple.len) return analyzer.reporter.fail(.type_mismatch, pattern.span, "tuple binding contains more positions than the tuple");
        } else if (target != .object and target != .list and type_id != Types.scalarId(.string)) {
            return analyzer.reporter.fail(.type_mismatch, pattern.span, "object binding requires an object or existing named members");
        }

        var saved = value;

        if (!reusable(analyzer, value)) {
            const symbol = try sink.bind(.{ .text = "destructure_value", .span = pattern.span }, value, true);

            saved = try analyzer.append(.{ .span = pattern.span, .type_id = type_id, .value = .{ .reference = symbol } });
        }

        for (0..count) |index| {
            const child = syntax.bindingChild(pattern, index) orelse continue;

            const selected = if (kind == .object)
                try field(analyzer, saved, syntax.bindingKey(pattern, index), child.span)

            else if (target == .tuple)
                try analyzer.append(.{ .span = child.span, .type_id = target.tuple.at(index), .value = .{ .tuple_field = .{ .target = saved, .index = @intCast(index) } } })
            else selected: {
                const position = try analyzer.append(.{ .span = child.span, .type_id = Types.scalarId(.u64), .value = .{ .integer = index } });

                break :selected try analyzer.append(.{ .span = child.span, .type_id = if (target == .list) target.list else Types.scalarId(.u8), .value = .{ .index = .{ .target = saved, .index = position } } });
            };

            try lower(sink, child, selected);
        }
    }
    fn field(analyzer: *Analyzer, value: ir.ExprId, name: zx.ast.Name, span: zx.Span) zx.Error!ir.ExprId {
        const type_id = analyzer.node(value).type_id;
        const target = analyzer.types.get(type_id);

        if ((target == .list or type_id == Types.scalarId(.string)) and std.mem.eql(u8, name.text, "length")) return analyzer.append(.{ .span = span, .type_id = Types.scalarId(.u64), .value = .{ .length = value } });
        if (target != .object) return analyzer.reporter.fail(.type_mismatch, name.span, "field access requires an object");

        for (0..target.object.len) |index| {
            const item = target.object.at(index);

            if (!std.mem.eql(u8, item.name, name.text)) continue;

            const selected = try analyzer.append(.{ .span = span, .type_id = item.type_id, .value = .{ .field = .{ .target = value, .index = @intCast(index) } } });

            return Refinement.project(analyzer, selected);
        }

        return analyzer.reporter.fail(.name, name.span, "unknown object field");
    }
    fn reusable(analyzer: *Analyzer, source: ir.ExprId) bool {
        var value = source;

        while (true) switch (analyzer.node(value).value) {
            .reference => return true,
            .field, .tuple_field => |item| value = item.target,
            .optional_value => |child| value = child,
            else => return false,
        };
    }
    const StatementSink = struct {
        analyzer: *Analyzer,
        target: *std.ArrayList(ir.Statement),
        scope_start: usize,
        fn bind(self: *@This(), name: zx.ast.Name, value: ir.ExprId, temporary: bool) zx.Error!ir.SymbolId {
            const analyzer = self.analyzer;
            const type_id = analyzer.node(value).type_id;

            if (!temporary) try Statements.bindingName(analyzer, name);
            if (type_id == Types.scalarId(.void)) return analyzer.reporter.fail(.type_mismatch, name.span, "void results cannot be bound to a value");

            const symbol = try analyzer.bind(name, type_id, if (temporary) analyzer.active.items.len else self.scope_start);

            if (temporary) _ = analyzer.active.pop();
            if (type_id == Types.scalarId(.bool)) try analyzer.refinement.alias(analyzer.allocator, analyzer.nodes.view(), symbol, value);
            try self.target.append(analyzer.allocator, .{ .constant = .{ .symbol = symbol, .value = value } });

            return symbol;
        }
    };
    const Scoped = struct {
        analyzer: *Analyzer,
        owner: *Scope,
        fn bind(self: *@This(), name: zx.ast.Name, value: ir.ExprId, temporary: bool) zx.Error!ir.SymbolId {
            if (!temporary) try self.owner.bindingName(name);

            const symbol = try self.owner.bind(name, value, if (temporary) self.analyzer.active.items.len else self.owner.scope_start);

            if (temporary) _ = self.analyzer.active.pop();

            return symbol;
        }
    };
};

const Calls = struct {
    const Analyzer = Self;

    pub fn analyze(self: *Analyzer, syntax_expression: anytype, expected: ?ir.TypeId) zx.Error!ir.ExprId {
        var projected = false;

        return analyzeProjected(self, syntax_expression, expected, null, &projected);
    }
    pub fn analyzeProjected(self: *Analyzer, syntax_expression: anytype, expected: ?ir.TypeId, projection: ?u64, projected: *bool) zx.Error!ir.ExprId {
        const call_expected = if (projection == null) expected else null;
        const call = syntax.value(syntax_expression).call;
        const callee = syntax.value(call.callee);

        if (call.type_argument != null) return self.reporter.fail(.unsupported, syntax_expression.span, "generic calls and database operations are not available");

        if (callee == .identifier) {
            const name = callee.identifier;

            if (ExpressionBindings.findConstant(self, name.text) != null) return self.reporter.fail(.type_mismatch, name.span, "a constant value is not a callable function");
            if (self.lookup(name.text) != null) return self.reporter.fail(.type_mismatch, name.span, "a local value is not a callable function");

            for (self.active.items[0..self.scope_floor]) |symbol| {
                if (std.mem.eql(u8, self.symbols.at(@backingInt(symbol)).name, name.text)) {
                    _ = try self.resolveValue(name);

                    return self.reporter.fail(.type_mismatch, name.span, "a captured value is not a callable function");
                }
            }

            if (self.self_function) |function| {
                if (std.mem.eql(u8, function.name, name.text)) return importedCall(self, syntax_expression, function, call_expected);
            }

            for (self.function_imports) |function| {
                if (function.namespace != null or !std.mem.eql(u8, function.name, name.text)) continue;

                return importedCall(self, syntax_expression, function, call_expected);
            }

            if (std.mem.eql(u8, name.text, "loop")) return Iteration.analyze(self, syntax_expression, call_expected);
            if (std.mem.eql(u8, name.text, "parallel")) return Tasks.parallel(self, syntax_expression);

            return self.reporter.fail(.name, name.span, "unknown imported function");
        }

        if (callee != .field) return self.reporter.fail(.unsupported, syntax_expression.span, "only imported functions and collection methods are callable");

        const field = callee.field;
        const target_value = syntax.value(field.target);

        if (target_value == .identifier) {
            const namespace = target_value.identifier;

            if (self.lookup(namespace.text) == null and ExpressionBindings.findConstant(self, namespace.text) == null) {
                var shadowed = false;

                for (self.active.items[0..self.scope_floor]) |symbol| {
                    if (std.mem.eql(u8, self.symbols.at(@backingInt(symbol)).name, namespace.text)) {
                        _ = try self.resolveValue(namespace);
                        shadowed = true;
                    }
                }

                var known_namespace = false;

                for (self.function_imports) |function| {
                    if (shadowed) continue;

                    const owner = function.namespace orelse continue;

                    if (!std.mem.eql(u8, owner, namespace.text)) continue;

                    known_namespace = true;

                    if (std.mem.eql(u8, function.name, field.name.text)) return importedCall(self, syntax_expression, function, call_expected);
                }

                if (known_namespace) return self.reporter.fail(.name, field.name.span, "unknown module member");
            }
        }

        const target = try self.expression(field.target, null);
        const target_type = self.node(target).type_id;
        const name = field.name.text;

        if (std.mem.eql(u8, name, "clone")) return self.reporter.fail(.unsupported, syntax_expression.span, "deep copying is not supported; move an owned value or borrow it read-only");

        if (self.types.get(target_type) != .list) {
            if (self.types.get(target_type) == .object and @import("../frontend/object_selection.zig").name(name)) return ObjectSelection.analyze(self, syntax_expression, target);

            return self.reporter.fail(.type_mismatch, field.name.span, "collection methods require a list");
        }

        const kind = std.meta.stringToEnum(@FieldType(ir.Transform, "kind"), name);

        if (kind) |transform_kind| {
            if (transform_kind == .sort and call.arguments.len == 0) return ListOperations.analyze(self, syntax_expression, target);

            projected.* = projection != null and projection.? < 2 and (transform_kind == .map or transform_kind == .filter or transform_kind == .reduce or transform_kind == .sort);

            return ListOperations.transformProjected(self, syntax_expression, target, transform_kind, expected, if (projected.*) projection else null);
        }

        return ListOperations.analyze(self, syntax_expression, target);
    }
    fn importedCall(self: *Analyzer, syntax_expression: anytype, function: Analyzer.FunctionImport, expected: ?ir.TypeId) zx.Error!ir.ExprId {
        if (function.intrinsic) |operation| return Utilities.analyze(self, syntax_expression, operation, expected);

        const self_call = if (self.self_function) |current| current.id == function.id else false;
        const signature: ?ir.Function = if (self_call) null else self.functions.at(@backingInt(function.id.?));
        const stores = if (signature) |value| value.stores else self.stores;

        if (stores.count() != 0) return self.reporter.fail(.capability, syntax_expression.span, "Store functions require an explicitly authorized orchestration Call");

        const call = syntax.value(syntax_expression).call;
        const native_tuple = if (signature) |value| if (value.external) |external| external.expand_tuple else false else false;
        const input = self.types.get(function.input_type.?);
        const expand_tuple = native_tuple or (input == .tuple and call.arguments.len > 1);

        const argument = if (expand_tuple) blk: {
            const count = self.types.get(function.input_type.?).tuple.len;

            if (count != call.arguments.len) return self.reporter.fail(.type_mismatch, syntax_expression.span, if (native_tuple) "native argument count does not match its registered signature" else "argument count does not match the Input tuple");

            const values = try self.allocator.alloc(ir.ExprId, count);

            for (0..count) |index| {
                const parameter = self.types.get(function.input_type.?).tuple.at(index);

                values[index] = try self.expression(syntax.item(call.arguments, index), parameter);
            }

            break :blk try self.append(.{ .span = syntax_expression.span, .type_id = function.input_type.?, .value = .{ .tuple = values } });
        } else if (function.input_type.? == Types.scalarId(.void) and call.arguments.len == 0)
            try self.append(.{ .span = syntax_expression.span, .type_id = function.input_type.?, .value = .unit })

        else blk: {
            if (call.arguments.len != 1) return self.reporter.fail(.type_mismatch, syntax_expression.span, "a ZX function requires one Input argument; void Input permits no arguments");

            break :blk try self.expression(syntax.item(call.arguments, 0), function.input_type.?);
        };

        return self.append(.{ .span = syntax_expression.span, .type_id = function.output_type.?, .value = .{ .call = .{ .function = function.id.?, .argument = argument } } });
    }
};

pub const ExpressionBindings = struct {
    const Builder = CollectionBuilder;
    const Analyzer = Self;

    pub fn bind(self: *Analyzer, name: zx.ast.Name, type_id: zx.ir.TypeId) zx.Error!void {
        if (type_id == @import("types.zig").scalarId(.void)) return self.reporter.fail(.type_mismatch, name.span, "expression bindings cannot have type void");
        try validateName(self, name);

        const id: zx.ir.SymbolId = @fromBackingInt(@intCast(self.symbols.count()));

        try self.symbols.append(self.allocator, .{ .name = try self.allocator.dupe(u8, name.text), .type_id = type_id, .span = name.span });
        try self.active.append(self.allocator, id);
        try self.expression_bindings.append(self.allocator, id);
    }
    pub fn lookup(self: *const Analyzer, syntax_expression: anytype) ?zx.ir.SymbolId {
        var root = syntax_expression;

        while (syntax.value(root) == .field) root = syntax.value(root).field.target;
        if (syntax.value(root) != .identifier) return null;

        for (self.expression_bindings.items) |id| {
            const symbol = self.symbols.at(@backingInt(id));

            if (self.lookup(syntax.value(root).identifier.text)) |local| {
                if (local != id) continue;
            }

            if (matches(syntax_expression, symbol.name)) return id;
        }

        return null;
    }

    pub const matches = @import("binding_path.zig").matches;

    pub fn bindUnit(self: *Analyzer, name: zx.ast.Name) zx.Error!void {
        try validateName(self, name);
        try self.expression_units.append(self.allocator, try self.allocator.dupe(u8, name.text));
    }
    pub fn unit(self: *const Analyzer, syntax_expression: anytype) bool {
        var root = syntax_expression;

        while (syntax.value(root) == .field) root = syntax.value(root).field.target;
        if (syntax.value(root) != .identifier or self.lookup(syntax.value(root).identifier.text) != null) return false;
        for (self.expression_units.items) |name| if (matches(syntax_expression, name)) return true;

        return false;
    }
    fn validateName(self: *Analyzer, name: zx.ast.Name) zx.Error!void {
        if (!@import("binding_path.zig").valid(name.text)) return self.reporter.fail(.name, name.span, "expression bindings require identifier paths");

        for (0..self.symbols.count()) |symbol_index| {
            const symbol = self.symbols.at(symbol_index);

            if (@import("binding_path.zig").overlaps(symbol.name, name.text)) return self.reporter.fail(.name, name.span, "expression binding paths must not overlap");
        }

        for (self.expression_units.items) |unit_name| {
            if (@import("binding_path.zig").overlaps(unit_name, name.text)) return self.reporter.fail(.name, name.span, "expression binding paths must not overlap");
        }
    }
    pub fn resolveEnumeration(self: *const Analyzer, owner: anytype) ?zx.ir.TypeId {
        const value = syntax.value(owner);
        const root = if (value == .identifier) owner else if (value == .field and syntax.value(value.field.target) == .identifier) value.field.target else return null;
        const name = syntax.value(root).identifier.text;

        for (self.active.items) |id| {
            if (std.mem.eql(u8, self.symbols.at(@backingInt(id)).name, name)) return null;
        }

        if (findConstant(self, name) != null) return null;
        if (ExpressionBindings.lookup(self, root) != null or unit(self, root)) return null;

        if (value == .identifier) {
            if (self.types.resolved.get(name)) |id| return enumeration(self, id);

            for (self.types.aliases) |alias| {
                if (std.mem.eql(u8, alias.name, name)) return enumeration(self, alias.type_id);
            }

            return null;
        }

        if (self.types.aliases.len == 0 or ExpressionBindings.lookup(self, owner) != null or unit(self, owner)) return null;

        for (self.types.aliases) |alias| {
            if (matches(owner, alias.name)) return enumeration(self, alias.type_id);
        }

        return null;
    }
    fn enumeration(self: *const Analyzer, id: zx.ir.TypeId) ?zx.ir.TypeId {
        return if (self.types.get(id) == .enumeration) id else null;
    }
    pub fn findConstant(analyzer: *const Analyzer, name: []const u8) ?ir.Constant {
        if (analyzer.constants.len == 0) return null;

        for (analyzer.active.items) |id| {
            if (std.mem.eql(u8, analyzer.symbols.at(@backingInt(id)).name, name)) return null;
        }

        for (analyzer.constants) |constant| {
            if (std.mem.eql(u8, constant.name, name)) return constant;
        }

        return null;
    }
    pub fn analyzePipeline(self: *Analyzer, syntax_expression: anytype, expected: ?ir.TypeId) zx.Error!ir.ExprId {
        const pipe = syntax.value(syntax_expression).pipeline;
        const parent = self.pipeline;
        self.pipeline = null;
        defer self.pipeline = parent;

        const input = try self.expression(pipe.input, null);
        const builder = Builder{ .analyzer = self, .span = syntax_expression.span };
        const symbol = try builder.symbol("$pipeline_input", self.node(input).type_id);

        if (self.node(input).type_id == @import("types.zig").scalarId(.bool)) try self.refinement.alias(self.allocator, self.nodes.view(), symbol, input);

        self.pipeline = .{ .symbol = symbol, .depth = self.lambda_depth, .owner = self.collection_captures, .scope_start = self.active.items.len };

        const result = try self.expression(pipe.stage, expected);

        if (self.pipeline.?.uses == 0) return self.reporter.fail(.name, pipe.stage.span, "a pipeline stage must reference its input with _");

        const bindings = try self.allocator.alloc(ir.ScopeBinding, 1);

        const borrow = switch (self.node(input).value) {
            .reference, .field, .tuple_field, .index, .optional_value => true,
            else => false,
        };

        bindings[0] = .{ .symbol = symbol, .value = input, .borrow = borrow };

        return builder.expression(self.node(result).type_id, .{ .scope = .{ .bindings = bindings, .result = result } });
    }

    pub fn probeSymbol(self: *const Analyzer, syntax_expression: anytype) ?ir.SymbolId {
        if (unit(self, syntax_expression)) return null;
        if (ExpressionBindings.lookup(self, syntax_expression)) |binding| return binding;

        const value = syntax.value(syntax_expression);

        if (value != .identifier) return null;

        if (std.mem.eql(u8, value.identifier.text, "_")) {
            if (self.pipeline) |pipe| {
                var index = self.active.items.len;

                while (index > pipe.scope_start and index > self.scope_floor) {
                    index -= 1;
                    const binding = self.active.items[index];

                    if (std.mem.eql(u8, self.symbols.at(@backingInt(binding)).name, "_")) return binding;
                }

                if (self.collection_captures == pipe.owner) return if (self.lambda_depth == pipe.depth) pipe.symbol else null;
                if (self.collection_captures) |captures| return captures.cachedSymbol(pipe.owner, pipe.symbol) orelse pipe.symbol;

                return null;
            }
        }

        return self.lookup(value.identifier.text);
    }
};

const Expressions = struct {
    const Analyzer = Self;
    const aggregates = Aggregates;
    const string_literal = @import("../frontend/parser.zig").StringLiteral;

    pub fn analyze(self: *Analyzer, syntax_expression: anytype, expected: ?ir.TypeId) zx.Error!ir.ExprId {
        const span = syntax_expression.span;

        if (ExpressionBindings.unit(self, syntax_expression)) return self.append(.{ .span = span, .type_id = Types.scalarId(.void), .value = .unit });

        if (ExpressionBindings.lookup(self, syntax_expression)) |binding| {
            const symbol = try self.resolveValue(.{ .text = self.symbols.at(@backingInt(binding)).name, .span = span });

            return Refinement.reference(self, symbol, span);
        }

        switch (syntax.value(syntax_expression)) {
            .number => |text| return numericLiteral(self, text, span, aggregates.payload(self, expected), false),
            .string => |text| return self.append(.{ .span = span, .type_id = Types.scalarId(.string), .value = .{ .string = try string_literal.decode(self.allocator, text[1 .. text.len - 1]) } }),
            .boolean => |value| return self.append(.{ .span = span, .type_id = Types.scalarId(.bool), .value = .{ .boolean = value } }),
            .identifier => |name| {
                if (std.mem.eql(u8, name.text, "_")) {
                    if (self.pipeline) |*pipe| {
                        var shadowed = false;
                        var index = self.active.items.len;

                        while (index > pipe.scope_start and index > self.scope_floor) {
                            index -= 1;

                            if (std.mem.eql(u8, self.symbols.at(@backingInt(self.active.items[index])).name, "_")) {
                                shadowed = true;

                                break;
                            }
                        }

                        if (!shadowed) {
                            const source = if (self.collection_captures != pipe.owner) captured: {
                                const captures = self.collection_captures orelse return self.reporter.fail(.name, span, "pipeline placeholders cannot cross callback boundaries");

                                break :captured try captures.bySymbol(self, pipe.owner, pipe.symbol, span) orelse return self.reporter.fail(.name, span, "pipeline placeholders cannot cross callback boundaries");
                            } else if (pipe.depth == self.lambda_depth) pipe.symbol else return self.reporter.fail(.name, span, "pipeline placeholders cannot cross callback boundaries");

                            pipe.uses += 1;

                            return Refinement.reference(self, source, span);
                        }
                    }
                }

                if (self.lookup(name.text)) |symbol| return Refinement.reference(self, symbol, span);

                if (ExpressionBindings.findConstant(self, name.text)) |constant| {
                    var literal = @import("constants/input.zig").value(@FieldType(ir.Expression, "value"), constant.value);

                    if (literal == .string) literal.string = try self.allocator.dupe(u8, literal.string);

                    return self.append(.{ .span = span, .type_id = constant.type_id, .value = literal });
                }

                const symbol = try self.resolveValue(name);

                return Refinement.reference(self, symbol, span);
            },
            .field => |field| {
                const target_value = syntax.value(field.target);

                if (target_value == .identifier and std.mem.startsWith(u8, target_value.identifier.text, "$") and ExpressionBindings.lookup(self, field.target) == null and !ExpressionBindings.unit(self, field.target)) {
                    return Stores.read(self, syntax_expression);
                }

                if (target_value == .identifier) {
                    const name = target_value.identifier.text;

                    if (std.mem.eql(u8, name, "error") and self.lookup(name) == null and ExpressionBindings.findConstant(self, name) == null) return errorMember(self, field.name, span, aggregates.payload(self, expected));
                }

                if (ExpressionBindings.resolveEnumeration(self, field.target)) |type_id| {
                    for (self.types.get(type_id).enumeration.members, 0..) |member, index| {
                        if (std.mem.eql(u8, member, field.name.text)) return self.append(.{ .span = span, .type_id = type_id, .value = .{ .enum_value = @intCast(index) } });
                    }

                    return self.reporter.fail(.name, field.name.span, "unknown enum member");
                }

                const target = try self.expression(field.target, null);
                const target_type = self.types.items.view().at(@backingInt(self.node(target).type_id));

                if ((target_type == .list or self.node(target).type_id == Types.scalarId(.string)) and std.mem.eql(u8, field.name.text, "length")) {
                    return self.append(.{ .span = span, .type_id = Types.scalarId(.u64), .value = .{ .length = target } });
                }

                if (target_type != .object) return self.reporter.fail(.type_mismatch, field.name.span, "field access requires an object");

                for (0..target_type.object.len, 0..) |view_index, index| {
                    const item = target_type.object.at(view_index);

                    if (std.mem.eql(u8, item.name, field.name.text)) {
                        const selected = try self.append(.{
                            .span = span,
                            .type_id = item.type_id,
                            .value = .{ .field = .{ .target = target, .index = @intCast(index) } },
                        });

                        return Refinement.project(self, selected);
                    }
                }

                return self.reporter.fail(.name, field.name.span, "unknown object field");
            },
            .capture => |child| return captureError(self, child, span),
            .propagate => |child| return propagateError(self, child, span, expected),
            .task => |child| return Tasks.start(self, child, span),
            .await_task => |child| return Tasks.wait(self, child, span),
            .cancel_task => |child| return Tasks.cancel(self, child, span),
            .unary => |unary| {
                if (unary.operator == .negate and syntax.value(unary.operand) == .number) return numericLiteral(self, syntax.value(unary.operand).number, span, aggregates.payload(self, expected), true);

                const operand = try self.expression(unary.operand, if (unary.operator == .not) Types.scalarId(.bool) else aggregates.payload(self, expected));
                const type_id = self.node(operand).type_id;

                if (unary.operator == .negate and !Types.isSigned(type_id) and !Types.isFloat(type_id)) return self.reporter.fail(.type_mismatch, span, "negation requires a signed integer or float");

                return self.append(.{ .span = span, .type_id = type_id, .value = .{ .unary = .{ .operator = if (unary.operator == .not) .not else .negate, .operand = operand } } });
            },
            .pipeline => return ExpressionBindings.analyzePipeline(self, syntax_expression, expected),
            .binary => |binary| {
                if (binary.operator == .coalesce) {
                    var left = try self.expression(binary.left, null);

                    if (self.node(left).value == .optional_value) left = self.node(left).value.optional_value;

                    const left_type = self.types.get(self.node(left).type_id);

                    if (left_type != .optional) return self.reporter.fail(.type_mismatch, span, "?? requires an optional left operand");

                    const right = try self.expression(binary.right, left_type.optional);

                    return self.append(.{ .span = span, .type_id = left_type.optional, .value = .{ .binary = .{ .operator = .coalesce, .left = left, .right = right } } });
                }

                const logical = binary.operator == .logical_and or binary.operator == .logical_or;

                const comparison = switch (binary.operator) {
                    .equal, .not_equal, .less, .less_equal, .greater, .greater_equal => true,
                    else => false,
                };

                const null_comparison = (binary.operator == .equal or binary.operator == .not_equal) and (syntax.value(binary.left) == .null_value or syntax.value(binary.right) == .null_value);
                const hint = if (logical) Types.scalarId(.bool) else probeType(self, binary.left, null_comparison) orelse probeType(self, binary.right, null_comparison) orelse (if (comparison) null else aggregates.payload(self, expected)) orelse literalHint(binary.left, binary.right);
                const left = try self.expression(binary.left, hint);
                const operand_type = self.node(left).type_id;
                const facts = self.refinement.mark();

                if (logical) try self.refinement.assume(self.allocator, self.nodes.view(), left, binary.operator == .logical_and);

                const right = try self.expression(binary.right, operand_type);

                self.refinement.restore(facts);

                const numeric = Types.isInteger(operand_type) or Types.isFloat(operand_type);
                const equality = binary.operator == .equal or binary.operator == .not_equal;

                if (equality and self.types.get(operand_type) == .optional and !comparable(self, operand_type) and self.node(left).value != .none and self.node(right).value != .none) return self.reporter.fail(.type_mismatch, span, "optional aggregates can only be compared with null");
                if (!logical and !numeric and !(equality and (operand_type == Types.scalarId(.bool) or operand_type == Types.scalarId(.string) or self.types.get(operand_type) == .enumeration or self.types.get(operand_type) == .error_set or self.types.get(operand_type) == .optional))) return self.reporter.fail(.type_mismatch, span, "operator is not supported for these operand types");

                return self.append(.{
                    .span = span,
                    .type_id = if (logical or comparison) Types.scalarId(.bool) else operand_type,
                    .value = .{ .binary = .{ .operator = binary.operator, .left = left, .right = right } },
                });
            },
            .conditional => |conditional| {
                const condition = try self.expression(conditional.condition, Types.scalarId(.bool));
                const hint = expected orelse knownType(self, conditional.yes) orelse knownType(self, conditional.no) orelse literalHint(conditional.yes, conditional.no);
                const facts = self.refinement.mark();

                try self.refinement.assume(self.allocator, self.nodes.view(), condition, true);

                const yes = try self.expression(conditional.yes, hint);
                const type_id = self.node(yes).type_id;

                self.refinement.restore(facts);

                try self.refinement.assume(self.allocator, self.nodes.view(), condition, false);

                const no = try self.expression(conditional.no, type_id);

                self.refinement.restore(facts);

                return self.append(.{ .span = span, .type_id = type_id, .value = .{ .conditional = .{ .condition = condition, .yes = yes, .no = no } } });
            },
            .match_expr => return MatchAnalysis.analyze(self, syntax_expression, expected),
            .object => |fields| return aggregates.object(self, fields, span, expected),
            .list => |items| return aggregates.list(self, items, span, expected),
            .null_value => {
                const type_id = expected orelse return self.reporter.fail(.type_mismatch, span, "null requires an optional type context");

                if (self.types.get(type_id) != .optional) return self.reporter.fail(.type_mismatch, span, "null requires an optional type context");

                return self.append(.{ .span = span, .type_id = type_id, .value = .none });
            },
            .index => |item| {
                const projection = if (syntax.value(item.index) == .number) std.fmt.parseInt(u64, syntax.value(item.index).number, 0) catch null else null;
                var projected = false;

                const target = if (projection != null and syntax.value(item.target) == .call)
                    try Calls.analyzeProjected(self, item.target, expected, projection, &projected)
                else
                    try self.expression(item.target, null);

                if (projected) return target;

                var target_type = self.types.get(self.node(target).type_id);
                const is_string = self.node(target).type_id == Types.scalarId(.string);

                if (target_type != .list and target_type != .tuple and !is_string) return self.reporter.fail(.type_mismatch, span, "indexing requires a list, tuple or string");

                const index = try self.expression(item.index, Types.scalarId(.u64));

                target_type = self.types.get(self.node(target).type_id);

                if (target_type == .tuple) {
                    const value = self.node(index).value;

                    if (value != .integer) return self.reporter.fail(.type_mismatch, item.index.span, "tuple indexing requires an integer literal");
                    if (value.integer >= target_type.tuple.len) return self.reporter.fail(.type_mismatch, item.index.span, "tuple index is out of bounds");

                    return self.append(.{ .span = span, .type_id = target_type.tuple.at(@intCast(value.integer)), .value = .{ .tuple_field = .{ .target = target, .index = @intCast(value.integer) } } });
                }

                return self.append(.{ .span = span, .type_id = if (is_string) Types.scalarId(.u8) else target_type.list, .value = .{ .index = .{ .target = target, .index = index } } });
            },
            .call => return Calls.analyze(self, syntax_expression, expected),
            .lambda => return self.reporter.fail(.unsupported, span, "callbacks are only allowed directly in map, filter, reduce or loop rules"),
            .state_block => |body| {
                if (self.lambda_depth == 0) return self.reporter.fail(.unsupported, span, "state update blocks are only allowed in loop");

                return IterationBlock.analyzeValue(self, body, expected);
            },
            .template => return template(self, syntax_expression),
        }
    }

    pub fn knownType(self: *const Analyzer, value: anytype) ?ir.TypeId {
        return probeType(self, value, false);
    }
    fn probeType(self: *const Analyzer, value: anytype, declared: bool) ?ir.TypeId {
        if (ExpressionBindings.unit(self, value)) return Types.scalarId(.void);
        if (ExpressionBindings.lookup(self, value)) |binding| return if (declared) self.symbols.at(@backingInt(binding)).type_id else Refinement.typeOf(self, binding);

        return switch (syntax.value(value)) {
            .await_task => |child| blk: {
                if (syntax.value(child) == .task) break :blk knownType(self, syntax.value(child).task);

                const type_id = knownType(self, child) orelse break :blk null;
                const target = self.types.get(type_id);

                break :blk if (target == .task) target.task.result else null;
            },
            .identifier => |name| if (if (self.pipeline != null) ExpressionBindings.probeSymbol(self, value) else self.lookup(name.text)) |id| (if (declared) self.symbols.at(@backingInt(id)).type_id else Refinement.typeOf(self, id)) else if (ExpressionBindings.findConstant(self, name.text)) |constant| constant.type_id else null,
            .field => |field| blk: {
                const target_value = syntax.value(field.target);

                if (ExpressionBindings.resolveEnumeration(self, field.target)) |id| break :blk id;

                if (target_value == .identifier and std.mem.startsWith(u8, target_value.identifier.text, "$")) {
                    for (0..self.stores.count()) |store_index| {
                        const slot = self.stores.at(store_index);

                        if (std.mem.eql(u8, slot.handle, target_value.identifier.text) and std.mem.eql(u8, field.name.text, "value")) break :blk slot.type_id;
                    }
                }

                const type_id = knownType(self, field.target) orelse break :blk null;
                const value_type = self.types.items.view().at(@backingInt(type_id));

                if ((value_type == .list or type_id == Types.scalarId(.string)) and std.mem.eql(u8, field.name.text, "length")) break :blk Types.scalarId(.u64);

                if (value_type == .object) {
                    for (0..value_type.object.len) |item_index| {
                        const item = value_type.object.at(item_index);

                        if (std.mem.eql(u8, item.name, field.name.text)) {
                            const field_type = self.types.get(item.type_id);

                            break :blk if (!declared and field_type == .optional and Refinement.containsField(self, value)) field_type.optional else item.type_id;
                        }
                    }
                }

                break :blk null;
            },
            .index => |item| blk: {
                const type_id = knownType(self, item.target) orelse break :blk null;
                const target = self.types.get(type_id);

                if (type_id == Types.scalarId(.string)) break :blk Types.scalarId(.u8);
                if (target == .list) break :blk target.list;
                if (target != .tuple or syntax.value(item.index) != .number) break :blk null;

                const index = std.fmt.parseInt(u64, syntax.value(item.index).number, 10) catch break :blk null;

                break :blk if (index < target.tuple.len) target.tuple.at(@intCast(index)) else null;
            },
            .call => |call| blk: {
                const callee = syntax.value(call.callee);

                if (callee == .identifier) {
                    if (self.lookup(callee.identifier.text) != null or ExpressionBindings.findConstant(self, callee.identifier.text) != null) break :blk null;

                    for (self.function_imports) |function| {
                        if (function.namespace == null and std.mem.eql(u8, function.name, callee.identifier.text)) break :blk function.output_type;
                    }
                } else if (callee == .field and syntax.value(callee.field.target) == .identifier) {
                    const field = callee.field;
                    const owner = syntax.value(field.target).identifier.text;

                    if (self.lookup(owner) != null or ExpressionBindings.findConstant(self, owner) != null) break :blk null;

                    for (self.function_imports) |function| {
                        const namespace = function.namespace orelse continue;

                        if (std.mem.eql(u8, namespace, owner) and std.mem.eql(u8, function.name, field.name.text)) break :blk function.output_type;
                    }
                }

                break :blk null;
            },
            .unary => |unary| if (unary.operator == .not) Types.scalarId(.bool) else knownType(self, unary.operand),
            .binary => |binary| switch (binary.operator) {
                .coalesce => blk: {
                    const type_id = probeType(self, binary.left, true) orelse break :blk null;
                    const target = self.types.get(type_id);

                    break :blk if (target == .optional) target.optional else null;
                },
                .equal, .not_equal, .less, .less_equal, .greater, .greater_equal, .logical_and, .logical_or => Types.scalarId(.bool),
                else => knownType(self, binary.left) orelse knownType(self, binary.right),
            },
            .conditional => |conditional| knownType(self, conditional.yes) orelse knownType(self, conditional.no),
            .match_expr => |selection| MatchAnalysis.hint(self, selection),
            .boolean => Types.scalarId(.bool),
            .string => Types.scalarId(.string),
            else => null,
        };
    }

    pub fn literalHint(left: anytype, right: @TypeOf(left)) ?ir.TypeId {
        var signed = false;

        for ([_]@TypeOf(left){ left, right }) |syntax_expression| {
            const value = if (syntax.value(syntax_expression) == .unary and syntax.value(syntax_expression).unary.operator == .negate) blk: {
                signed = true;

                break :blk syntax.value(syntax_expression).unary.operand;
            } else syntax_expression;

            if (syntax.value(value) == .number and std.mem.indexOfAny(u8, syntax.value(value).number, ".eE") != null) return Types.scalarId(.f64);
        }

        return if (signed) Types.scalarId(.i64) else null;
    }
    fn comparable(self: *const Analyzer, id: ir.TypeId) bool {
        return switch (self.types.get(id)) {
            .scalar => |scalar| scalar != .void,
            .enumeration, .error_set => true,
            .optional => |child| comparable(self, child),
            else => false,
        };
    }
    fn template(self: *Analyzer, syntax_expression: anytype) zx.Error!ir.ExprId {
        const template_parts = syntax.value(syntax_expression).template;
        const parts = try self.allocator.alloc(ir.ExprId, template_parts.len);

        for (0..template_parts.len) |index| {
            const part = syntax.item(template_parts, index);

            parts[index] = switch (part) {
                .text => |text| try self.append(.{ .span = syntax_expression.span, .type_id = Types.scalarId(.string), .value = .{ .string = try string_literal.decodeTemplate(self.allocator, text) } }),
                .expression => |value| try self.expression(value, null),
            };

            const value_type = self.types.get(self.node(parts[index]).type_id);

            if (value_type != .scalar or value_type.scalar == .void) return self.reporter.fail(.type_mismatch, syntax_expression.span, "template interpolation requires a scalar value");
        }

        return self.append(.{ .span = syntax_expression.span, .type_id = Types.scalarId(.string), .value = .{ .template = parts } });
    }
    fn numericLiteral(analyzer: *Analyzer, text: []const u8, span: zx.Span, expected: ?ir.TypeId, negative: bool) zx.Error!ir.ExprId {
        const floating = std.mem.indexOfAny(u8, text, ".eE") != null;
        const type_id = expected orelse Types.scalarId(if (floating) .f64 else if (negative) .i64 else .u64);

        if (!Types.isFloat(type_id) and !Types.isInteger(type_id)) return analyzer.reporter.fail(.type_mismatch, span, "a numeric literal requires a numeric type");

        if (Types.isFloat(type_id)) {
            var clean: std.ArrayList(u8) = .empty;

            for (text) |byte| {
                if (byte != '_') try clean.append(analyzer.allocator, byte);
            }

            var value: f64 = switch (type_id) {
                Types.scalarId(.f32) => std.fmt.parseFloat(f32, clean.items) catch return analyzer.reporter.fail(.type_mismatch, span, "invalid floating-point literal"),
                else => std.fmt.parseFloat(f64, clean.items) catch return analyzer.reporter.fail(.type_mismatch, span, "invalid floating-point literal"),
            };

            if (negative) value = -value;
            if (!std.math.isFinite(value)) return analyzer.reporter.fail(.type_mismatch, span, "floating-point literal is outside the target range");

            if (!floating) {
                const exact = std.fmt.parseInt(u1024, clean.items, 10) catch return analyzer.reporter.fail(.type_mismatch, span, "integer literal is outside the floating-point range");
                const significant_bits = 1024 - @clz(exact);
                const precision: u11 = if (type_id == Types.scalarId(.f32)) 24 else 53;

                if (significant_bits > precision and @ctz(exact) < significant_bits - precision) return analyzer.reporter.fail(.type_mismatch, span, "integer literal cannot be represented exactly by its floating-point type");
            }

            return analyzer.append(.{ .span = span, .type_id = type_id, .value = .{ .float = value } });
        }

        if (floating) return analyzer.reporter.fail(.type_mismatch, span, "floating-point literals cannot be implicitly converted to integers");

        const value = (try @import("../frontend/parse_expression.zig").parseInteger(analyzer.allocator, text)) orelse return analyzer.reporter.fail(.type_mismatch, span, "integer literal is outside the supported range");
        const scalar = analyzer.types.items.view().at(@backingInt(type_id)).scalar;

        const maximum: u64 = switch (scalar) {
            .u8 => std.math.maxInt(u8),
            .u16 => std.math.maxInt(u16),
            .u32 => std.math.maxInt(u32),
            .u64 => std.math.maxInt(u64),
            .i32 => @as(u64, std.math.maxInt(i32)) + @intFromBool(negative),
            .i64 => @as(u64, std.math.maxInt(i64)) + @intFromBool(negative),
            else => unreachable,
        };

        if (value > maximum or (negative and !Types.isSigned(type_id))) return analyzer.reporter.fail(.type_mismatch, span, "integer literal does not fit its type");

        return analyzer.append(.{ .span = span, .type_id = type_id, .value = if (negative) .{ .negative_integer = value } else .{ .integer = value } });
    }
    fn captureError(self: *Analyzer, child: anytype, span: zx.Span) zx.Error!ir.ExprId {
        const operand = try self.expression(child, null);
        const members = try zx.error_effects.expression(self.allocator, self.types.items.view(), self.functions, self.nodes.view(), operand) orelse return self.reporter.fail(.type_mismatch, span, "try requires a finite error contract; declare the native function's throws members");
        const errors = try self.types.wrap(.optional, try self.types.errorSet(members));
        const payload = self.node(operand).type_id;
        const result = if (payload == Types.scalarId(.void)) payload else try self.types.wrap(.optional, payload);

        return self.append(.{ .span = span, .type_id = try self.types.tuple(&.{ errors, result }), .value = .{ .capture = operand } });
    }
    fn propagateError(self: *Analyzer, child: anytype, span: zx.Span, expected: ?ir.TypeId) zx.Error!ir.ExprId {
        const operand = try self.expression(child, expected);

        _ = try zx.error_effects.expression(self.allocator, self.types.items.view(), self.functions, self.nodes.view(), operand) orelse return self.reporter.fail(.type_mismatch, span, "try requires a finite error contract; declare the native function's throws members");

        return operand;
    }
    fn errorMember(self: *Analyzer, name: zx.ast.Name, span: zx.Span, expected: ?ir.TypeId) zx.Error!ir.ExprId {
        const type_id = expected orelse return self.reporter.fail(.type_mismatch, span, "an error member requires a finite error-set context");
        const target = self.types.get(type_id);

        if (target != .error_set) return self.reporter.fail(.type_mismatch, span, "an error member requires a finite error-set context");

        for (target.error_set, 0..) |value, index| {
            if (std.mem.eql(u8, value, name.text)) return self.append(.{ .span = span, .type_id = type_id, .value = .{ .error_value = @intCast(index) } });
        }

        return self.reporter.fail(.name, name.span, "error is not a member of this expression's finite error set");
    }
};

const ListOperations = struct {
    const Analyzer = Self;
    const aggregates = Aggregates;
    const text_method = "concatText";
    const text_element = "concatText requires a byte list";

    pub fn analyze(self: *Analyzer, syntax_expression: anytype, target: ir.ExprId) zx.Error!ir.ExprId {
        const call = syntax.value(syntax_expression).call;

        if (std.mem.eql(u8, syntax.value(call.callee).field.name.text, "with")) return replaceAt(self, syntax_expression, target);

        const text = std.mem.eql(u8, syntax.value(call.callee).field.name.text, text_method);
        const kind = if (text) ir.ListOperation.concat else std.meta.stringToEnum(ir.ListOperation, syntax.value(call.callee).field.name.text) orelse return self.reporter.fail(.name, syntax_expression.span, "unknown list operation");
        const list_type = self.node(target).type_id;
        const element_type = self.types.get(list_type).list;

        if (text and element_type != Types.scalarId(.u8)) return self.reporter.fail(.type_mismatch, syntax_expression.span, text_element);

        const count: usize = switch (kind) {
            .push, .concat => 1,
            .pop, .sort, .reverse, .slice => 0,
            .splice => 3,
        };

        if (call.arguments.len != count) return self.reporter.fail(.type_mismatch, syntax_expression.span, "list operation argument count mismatch");
        if (kind == .sort and !Types.isInteger(element_type) and !Types.isFloat(element_type) and element_type != Types.scalarId(.string)) return self.reporter.fail(.type_mismatch, syntax_expression.span, "sort requires numeric or string elements");

        const arguments = try self.allocator.alloc(ir.ExprId, count);

        for (0..call.arguments.len) |index| {
            const argument = syntax.item(call.arguments, index);

            const hint = switch (kind) {
                .push => element_type,
                .concat => if (text) Types.scalarId(.string) else list_type,
                .splice => if (index < 2) Types.scalarId(.u64) else list_type,
                else => unreachable,
            };

            arguments[index] = try self.expression(argument, hint);
        }

        const result_type = if (kind == .slice) list_type else try self.types.tuple(&.{ list_type, switch (kind) {
            .pop => try self.types.wrap(.optional, element_type),
            .splice => list_type,
            else => Types.scalarId(.void),
        } });

        return self.append(.{ .span = syntax_expression.span, .type_id = result_type, .value = .{ .list_operation = .{ .kind = kind, .target = target, .arguments = arguments } } });
    }
    fn replaceAt(self: *Analyzer, syntax_expression: anytype, target: ir.ExprId) zx.Error!ir.ExprId {
        const call = syntax.value(syntax_expression).call;
        const list_type = self.node(target).type_id;

        if (call.arguments.len != 2) return self.reporter.fail(.type_mismatch, syntax_expression.span, "with requires an index and replacement value");

        const index = try self.expression(syntax.item(call.arguments, 0), Types.scalarId(.u64));
        const value = try self.expression(syntax.item(call.arguments, 1), self.types.get(list_type).list);

        return self.append(.{ .span = syntax_expression.span, .type_id = list_type, .value = .{ .list_update = .{ .target = target, .index = index, .value = value } } });
    }
    pub fn transformProjected(self: *Analyzer, syntax_expression: anytype, target: ir.ExprId, kind: @FieldType(ir.Transform, "kind"), expected: ?ir.TypeId, projection: ?u64) zx.Error!ir.ExprId {
        const tuple_result = kind == .map or kind == .filter or kind == .reduce or kind == .sort;
        const result_slot: u64 = if (kind == .reduce) 1 else 0;
        const hint = if (!tuple_result) aggregates.payload(self, expected) else if (projection) |slot| (if (slot == result_slot) aggregates.payload(self, expected) else null) else resultHint(self, expected, result_slot);
        const arguments = syntax.value(syntax_expression).call.arguments;
        const count = arguments.len;

        if (count < 1 or count > 2 or (kind == .sort and count != 1)) return self.reporter.fail(.type_mismatch, syntax_expression.span, "collection operations require a callback and at most one optional method argument");

        const source_type = self.node(target).type_id;
        const element_type = self.types.get(source_type).list;
        const reducing = kind == .reduce;
        const second = if (count == 2) try self.expression(syntax.item(arguments, 1), if (reducing) hint else null) else null;
        const accumulator_type = if (reducing and second != null) self.node(second.?).type_id else element_type;

        const parameters: []const ir.TypeId = if (kind == .sort) &.{ element_type, element_type } else if (reducing)
            &.{ accumulator_type, element_type, Types.scalarId(.u64), source_type }

        else
            &.{ element_type, Types.scalarId(.u64), source_type };

        const body_hint: ?ir.TypeId = switch (kind) {
            .filter, .every, .some => Types.scalarId(.bool),
            .sort => null,
            .reduce => accumulator_type,
            .map => if (hint != null and self.types.get(hint.?) == .list) self.types.get(hint.?).list else null,
        };

        const callback = try CollectionCaptures.analyzeCallback(self, syntax.item(arguments, 0), parameters, body_hint);

        if (kind == .sort and !Types.isInteger(self.node(callback.body).type_id) and !Types.isFloat(self.node(callback.body).type_id)) return self.reporter.fail(.type_mismatch, syntax_expression.span, "sort comparator must return a number");

        const type_id = switch (kind) {
            .filter, .sort => source_type,
            .every, .some => Types.scalarId(.bool),
            .reduce => accumulator_type,
            .map => try self.types.wrap(.list, self.node(callback.body).type_id),
        };

        return CollectionLowering.lower(self, .{
            .span = syntax_expression.span,
            .tuple_result = tuple_result,
            .projection = projection,
            .kind = kind,
            .target = target,
            .initial = if (reducing) second else null,
            .ignored = if (reducing) null else second,
            .callback = callback,
            .result_type = type_id,
        });
    }
    fn resultHint(self: *const Analyzer, expected: ?ir.TypeId, slot: u64) ?ir.TypeId {
        const hint = aggregates.payload(self, expected) orelse return null;
        const value = self.types.get(hint);

        return if (value == .tuple and value.tuple.len == 2) value.tuple.at(@intCast(slot)) else null;
    }
};

const MatchAnalysis = struct {
    const Analyzer = Self;

    pub fn analyze(self: *Analyzer, syntax_expression: anytype, expected: ?ir.TypeId) zx.Error!ir.ExprId {
        const selection = syntax.value(syntax_expression).match_expr;
        const subject = if (selection.subject) |value| try self.expression(value, null) else null;
        const condition_type = if (subject) |id| self.node(id).type_id else Types.scalarId(.bool);

        if (subject != null) {
            const target = self.types.get(condition_type);

            if ((target != .scalar and target != .enumeration and target != .error_set) or condition_type == Types.scalarId(.void)) return self.reporter.fail(.type_mismatch, syntax_expression.span, "match subject must be a scalar, enum or finite error");
        }

        const facts = self.refinement.mark();

        defer self.refinement.restore(facts);

        var result_type = expected orelse hint(self, selection);
        const arms = try self.allocator.alloc(ir.MatchArm, selection.arms.len);

        for (0..selection.arms.len) |index| {
            const arm = syntax.item(selection.arms, index);
            const condition = try self.expression(arm.condition, condition_type);
            const before = self.refinement.mark();

            if (subject == null) try self.refinement.assume(self.allocator, self.nodes.view(), condition, true);

            const result = try self.expression(arm.result, result_type);

            self.refinement.restore(before);

            if (subject == null) try self.refinement.assume(self.allocator, self.nodes.view(), condition, false);

            result_type = self.node(result).type_id;
            arms[index] = .{ .condition = condition, .result = result };
        }

        const fallback = try self.expression(selection.fallback, result_type);

        if (subject == null) {
            var result = fallback;
            var index = arms.len;

            while (index != 0) {
                index -= 1;

                result = try self.append(.{ .span = syntax_expression.span, .type_id = self.node(fallback).type_id, .value = .{ .conditional = .{
                    .condition = arms[index].condition,
                    .yes = arms[index].result,
                    .no = result,
                } } });
            }

            return result;
        }

        return self.append(.{ .span = syntax_expression.span, .type_id = self.node(fallback).type_id, .value = .{ .match_expr = .{ .subject = subject, .arms = arms, .fallback = fallback } } });
    }
    pub fn hint(self: *const Analyzer, selection: anytype) ?ir.TypeId {
        for (0..selection.arms.len) |index| {
            const arm = syntax.item(selection.arms, index);

            if (expressions.knownType(self, arm.result)) |type_id| return type_id;
        }

        if (expressions.knownType(self, selection.fallback)) |type_id| return type_id;

        var result: ?ir.TypeId = null;

        for (0..selection.arms.len) |index| {
            const arm = syntax.item(selection.arms, index);

            if (expressions.literalHint(arm.result, selection.fallback)) |type_id| {
                if (type_id == Types.scalarId(.f64)) return type_id;

                result = type_id;
            }
        }

        return result;
    }
};

const ObjectSelection = struct {
    const Analyzer = Self;
    const Builder = CollectionBuilder;
    const selection = @import("../frontend/object_selection.zig");

    pub fn analyze(self: *Analyzer, syntax_expression: anytype, source: ir.ExprId) zx.Error!ir.ExprId {
        const omit = std.mem.eql(u8, syntax.value(syntax.value(syntax_expression).call.callee).field.name.text, "omit");

        return analyzeAt(self, syntax_expression, source, omit, 0);
    }
    pub fn analyzeAt(self: *Analyzer, syntax_expression: anytype, source: ir.ExprId, omit: bool, offset: usize) zx.Error!ir.ExprId {
        const keys = try selection.keysAt(self.allocator, syntax_expression, self.reporter, offset);
        const fields = self.types.get(self.node(source).type_id).object;
        var indices: std.ArrayList(u32) = .empty;

        for (keys) |key| {
            const found = for (0..fields.len) |index| {
                if (std.mem.eql(u8, fields.at(index).name, key)) break true;
            } else false;

            if (!found) return self.reporter.fail(.name, syntax_expression.span, "unknown object selection field");
        }

        for (0..fields.len) |index| {
            const requested = for (keys) |key| {
                if (std.mem.eql(u8, fields.at(index).name, key)) break true;
            } else false;

            if (requested != omit) try indices.append(self.allocator, @intCast(index));
        }

        if (indices.items.len == fields.len) return source;

        const builder = Builder{ .analyzer = self, .span = syntax_expression.span };
        const reusable = reusableSource(self, source);
        const symbol = if (reusable) null else try builder.symbol("$object_selection", self.node(source).type_id);
        const reference = if (symbol) |id| try builder.reference(id) else source;
        const values = try self.allocator.alloc(Builder.Field, indices.items.len);

        for (indices.items, values) |index, *field| {
            const original = fields.at(index);

            field.* = .{ .name = original.name, .value = try builder.expression(original.type_id, .{ .field = .{ .target = reference, .index = index } }) };
        }

        const result = try builder.object(values);
        const type_id = self.node(result).type_id;

        if (reusable) return result;

        const bindings = try self.allocator.alloc(ir.ScopeBinding, 1);

        const borrow = switch (self.node(source).value) {
            .reference, .field, .tuple_field, .index, .optional_value => true,
            else => false,
        };

        bindings[0] = .{ .symbol = symbol, .value = source, .borrow = borrow };

        return builder.expression(type_id, .{ .scope = .{ .bindings = bindings, .result = result } });
    }
    fn reusableSource(self: *const Analyzer, source: ir.ExprId) bool {
        return switch (self.node(source).value) {
            .reference => true,
            .field, .tuple_field => |field| reusableSource(self, field.target),
            .optional_value => |value| reusableSource(self, value),
            else => false,
        };
    }
};

pub const Refinement = struct {
    const Analyzer = Self;

    pub fn reference(self: *Analyzer, symbol: ir.SymbolId, span: zx.Span) zx.Error!ir.ExprId {
        const original = self.symbols.at(@backingInt(symbol)).type_id;
        const value = try self.append(.{ .span = span, .type_id = original, .value = .{ .reference = symbol } });
        const refined = typeOf(self, symbol);

        return if (refined == original) value else self.append(.{ .span = span, .type_id = refined, .value = .{ .optional_value = value } });
    }

    pub fn typeOf(self: *const Analyzer, symbol: ir.SymbolId) ir.TypeId {
        const id = self.symbols.at(@backingInt(symbol)).type_id;

        return self.refinement.typeOf(self.types.items.view(), id, symbol);
    }
    pub fn project(self: *Analyzer, id: ir.ExprId) zx.Error!ir.ExprId {
        const syntax_expression = self.node(id);
        const target = self.types.get(syntax_expression.type_id);

        if (target != .optional or !self.refinement.containsValue(self.nodes.view(), id)) return id;

        return self.append(.{ .span = syntax_expression.span, .type_id = target.optional, .value = .{ .optional_value = id } });
    }

    pub fn containsField(self: *const Analyzer, syntax_expression: anytype) bool {
        for (0..self.refinement.projectionCount()) |index| {
            const projection = self.refinement.projectionAt(index) orelse continue;

            if (matches(self, syntax_expression, projection)) return true;
        }

        return false;
    }
    fn matches(self: *const Analyzer, syntax_expression: anytype, projection: ir.ExprId) bool {
        var source = syntax_expression;
        var value = projection;
        var remaining = self.nodes.view().count();

        while (remaining != 0) : (remaining -= 1) {
            const row = self.node(value).value;

            switch (row) {
                .optional_value => |child| value = child,
                .reference => |symbol| {
                    const binding = ExpressionBindings.probeSymbol(self, source) orelse return false;

                    return binding == symbol;
                },
                .field => |field| {
                    const source_value = syntax.value(source);

                    if (source_value != .field) return false;

                    const target = self.types.get(self.node(field.target).type_id);

                    if (target != .object or field.index >= target.object.len) return false;
                    if (!std.mem.eql(u8, target.object.at(field.index).name, source_value.field.name.text)) return false;

                    source = source_value.field.target;
                    value = field.target;
                },
                else => return false,
            }
        }

        return false;
    }
    pub fn addFact(analyzer: *Analyzer, options: @import("expression.zig").Options, name: []const u8, span: zx.Span) zx.Error!void {
        var selected: ?zx.ir.SymbolId = null;
        var prefix: usize = 0;

        for (analyzer.expression_bindings.items, 0..) |symbol, index| {
            const binding = options.bindingAt(index);
            const length = binding.name.len;

            if (length < prefix or length > name.len or !std.mem.startsWith(u8, name, binding.name)) continue;
            if (length != name.len and name[length] != '.') continue;

            selected = symbol;
            prefix = length;
        }

        const symbol = selected orelse return analyzer.reporter.fail(.contract, span, "branch fact requires a visible binding");

        if (prefix == name.len) return analyzer.refinement.add(analyzer.allocator, symbol);

        var value = try reference(analyzer, symbol, span);
        var parts = std.mem.splitScalar(u8, name[prefix + 1 ..], '.');

        while (parts.next()) |part| {
            const target = analyzer.types.get(analyzer.node(value).type_id);

            if (target != .object) return analyzer.reporter.fail(.contract, span, "branch fact requires a valid field path");

            for (0..target.object.len) |index| {
                const field = target.object.at(index);

                if (!std.mem.eql(u8, field.name, part)) continue;

                const projection = try analyzer.append(.{
                    .span = span,
                    .type_id = field.type_id,
                    .value = .{ .field = .{ .target = value, .index = @intCast(index) } },
                });

                value = try project(analyzer, projection);

                break;
            } else return analyzer.reporter.fail(.contract, span, "branch fact requires a valid field path");
        }

        try analyzer.refinement.addValue(analyzer.allocator, analyzer.nodes.view(), value);
    }
};

pub const Statements = struct {
    const Analyzer = Self;

    pub fn block(self: *Analyzer, value: anytype) zx.Error!ir.BlockId {
        const scope_start = self.active.items.len;
        const facts = self.refinement.mark();

        defer self.active.shrinkRetainingCapacity(scope_start);
        defer self.refinement.restore(facts);

        var result: std.ArrayList(ir.Statement) = .empty;

        defer result.deinit(self.allocator);

        for (0..value.statements.len) |statement_index| {
            const statement = syntax.item(value.statements, statement_index);

            if (self.control.terminates(result.items)) return self.reporter.fail(.return_path, statement.span, "unreachable statement after a terminating branch or return");

            switch (statement.value) {
                .state_update => return self.reporter.fail(.unsupported, statement.span, "state updates are only allowed in loop"),
                .evaluate => |source| {
                    const id = try evaluate(self, source);

                    try result.append(self.allocator, .{ .evaluate = id });
                },
                .constant => |binding| {
                    try bindingName(self, binding.name);

                    const annotation = if (binding.annotation) |type_node| try self.types.resolve(type_node) else null;
                    const initializer = try self.expression(binding.value, annotation);

                    if (self.types.get(self.node(initializer).type_id) == .task and self.node(initializer).value != .task) return self.reporter.fail(.ownership, binding.name.span, "a task binding must create its own task; task handles cannot be copied");
                    if (self.node(initializer).type_id == Types.scalarId(.void)) return self.reporter.fail(.type_mismatch, binding.name.span, "void results cannot be bound to a value");

                    const symbol = try self.bind(binding.name, self.node(initializer).type_id, scope_start);

                    if (self.node(initializer).type_id == Types.scalarId(.bool)) try self.refinement.alias(self.allocator, self.nodes.view(), symbol, initializer);
                    try result.append(self.allocator, .{ .constant = .{ .symbol = symbol, .value = initializer } });
                },
                .destructure => |binding| {
                    const initializer = try self.expression(binding.value, null);
                    const value_type = self.types.get(self.node(initializer).type_id);

                    if (binding.pattern) |pattern| {
                        const patterns = BindingPattern;
                        const is_flat = patterns.flat(pattern);

                        if (self.node(initializer).value == .capture and !is_flat) return self.reporter.fail(.type_mismatch, statement.span, "try destructuring requires a flat complete tuple binding");

                        if (self.node(initializer).value != .capture and !(is_flat and value_type == .tuple and binding.names.len <= value_type.tuple.len)) {
                            try patterns.statements(self, &result, pattern, initializer, scope_start);

                            continue;
                        }
                    }

                    const strict = self.node(initializer).value == .capture or binding.pattern == null;

                    if (value_type != .tuple or (strict and value_type.tuple.len != binding.names.len)) return self.reporter.fail(.type_mismatch, statement.span, "tuple destructuring must match every result slot; use _ to discard a slot");

                    const symbols = try self.allocator.alloc(?ir.SymbolId, value_type.tuple.len);

                    @memset(symbols, null);

                    for (0..binding.names.len, 0..) |view_index, index| {
                        const type_id = value_type.tuple.at(view_index);
                        const name = syntax.item(binding.names, index);

                        if (std.mem.eql(u8, name.text, "_")) {
                            symbols[index] = null;
                        } else {
                            try bindingName(self, name);
                            if (type_id == Types.scalarId(.void)) return self.reporter.fail(.type_mismatch, name.span, "void tuple results must be discarded with _");

                            symbols[index] = try self.bind(name, type_id, scope_start);
                        }
                    }

                    try result.append(self.allocator, .{ .destructure = .{ .symbols = symbols, .value = initializer } });
                    try self.refinement.bind(self.allocator, self.nodes.view(), initializer, symbols);
                },
                .result => |source| {
                    const id = if (source) |syntax_expression| try self.expression(syntax_expression, self.output_type) else null;

                    if (id == null and self.output_type != Types.scalarId(.void)) return self.reporter.fail(.type_mismatch, statement.span, "return must provide Output");
                    try result.append(self.allocator, .{ .result = id });
                },
                .branch => |branch| {
                    const condition = try self.expression(branch.condition, Types.scalarId(.bool));
                    const before = self.refinement.mark();

                    try self.refinement.assume(self.allocator, self.nodes.view(), condition, true);

                    const yes = try Statements.block(self, branch.yes);

                    self.refinement.restore(before);

                    try self.refinement.assume(self.allocator, self.nodes.view(), condition, false);

                    const no = if (branch.no) |body| try Statements.block(self, body) else try self.control.appendBlock(self.allocator, &.{});

                    self.refinement.restore(before);

                    if (self.control.returns(yes)) try self.refinement.assume(self.allocator, self.nodes.view(), condition, false);
                    if (self.control.returns(no)) try self.refinement.assume(self.allocator, self.nodes.view(), condition, true);
                    try result.append(self.allocator, .{ .branch = .{ .condition = condition, .yes = yes, .no = no } });
                },
                .switch_stmt => |selection| try result.append(self.allocator, try analyzeSwitch(self, selection.subject, selection.cases)),
                .store_set => |setter| {
                    if (!self.allow_store or self.lambda_depth != 0) return self.reporter.fail(.capability, statement.span, "Store writes require the explicit setter parameter and cannot occur in a lambda");

                    const authorized = try Stores.writeSlot(self, setter.target);
                    const value_id = try self.expression(setter.value, self.stores.at(authorized).type_id);

                    try result.append(self.allocator, .{ .store_set = .{ .slot = authorized, .value = value_id } });
                },
            }
        }

        return self.control.appendBlock(self.allocator, result.items);
    }
    pub fn bindingName(self: *Analyzer, name: zx.ast.Name) zx.Error!void {
        if (std.mem.startsWith(u8, name.text, "$") or std.mem.eql(u8, name.text, "in") or std.mem.eql(u8, name.text, "_")) {
            return self.reporter.fail(.name, name.span, "reserved bindings cannot be redeclared; _ is only a tuple discard pattern");
        }
    }

    pub fn evaluate(self: *Analyzer, source: anytype) zx.Error!ir.ExprId {
        const id = try self.expression(source, null);

        if (self.node(id).value == .iteration) return id;

        return self.coerce(id, Types.scalarId(.void), source.span);
    }
    fn analyzeSwitch(self: *Analyzer, subject: anytype, source_cases: anytype) zx.Error!ir.Statement {
        const value = try self.expression(subject, null);
        const type_id = self.node(value).type_id;
        const value_type = self.types.get(type_id);

        if (!isSwitchSubject(type_id, value_type)) {
            return self.reporter.fail(.type_mismatch, subject.span, "switch requires an enum, finite error, integer, bool or string");
        }

        var cases: std.ArrayList(ir.SwitchCase) = .empty;
        var has_default = false;

        for (0..source_cases.len) |index| {
            const source_case = syntax.item(source_cases, index);
            var label: ?ir.ExprId = null;

            if (source_case.value) |source_label| {
                label = try self.expression(source_label, type_id);

                if (!isCaseConstant(self.node(label.?).value)) return self.reporter.fail(.type_mismatch, source_label.span, "case labels must be literals, enum members or finite errors");

                for (cases.items) |previous| {
                    if (previous.value) |previous_label| {
                        if (equalCaseConstants(self.node(label.?).value, self.node(previous_label).value)) return self.reporter.fail(.name, source_label.span, "duplicate switch case");
                    }
                }
            } else {
                if (has_default) return self.reporter.fail(.name, source_case.span, "duplicate switch default");

                has_default = true;
            }

            try cases.append(self.allocator, .{ .value = label, .body = try self.block(source_case.body) });
        }

        const exhaustive = has_default or (value_type == .enumeration and cases.items.len == value_type.enumeration.members.len) or (value_type == .error_set and cases.items.len == value_type.error_set.len) or (type_id == Types.scalarId(.bool) and cases.items.len == 2);

        return .{ .switch_stmt = .{ .subject = value, .cases = try cases.toOwnedSlice(self.allocator), .exhaustive = exhaustive } };
    }

    pub fn isCaseConstant(value: @FieldType(ir.ExpressionRow, "value")) bool {
        return switch (value) {
            .integer, .negative_integer, .boolean, .string, .enum_value, .error_value => true,
            else => false,
        };
    }

    pub fn equalCaseConstants(left: @FieldType(ir.ExpressionRow, "value"), right: @FieldType(ir.ExpressionRow, "value")) bool {
        if (std.meta.activeTag(left) != std.meta.activeTag(right)) {
            return (left == .integer and left.integer == 0 and right == .negative_integer and right.negative_integer == 0) or
                (right == .integer and right.integer == 0 and left == .negative_integer and left.negative_integer == 0);
        }

        return switch (left) {
            .integer => |value| value == right.integer,
            .negative_integer => |value| value == right.negative_integer,
            .boolean => |value| value == right.boolean,
            .enum_value => |value| value == right.enum_value,
            .error_value => |value| value == right.error_value,
            .string => |value| std.mem.eql(u8, value, right.string),
            else => false,
        };
    }

    pub fn isSwitchSubject(type_id: ir.TypeId, value_type: ir.Type) bool {
        return value_type == .enumeration or value_type == .error_set or Types.isInteger(type_id) or
            type_id == Types.scalarId(.bool) or type_id == Types.scalarId(.string);
    }
};

const Stores = struct {
    const Analyzer = Self;
    const StoreBinding = @import("analyze.zig").StoreBinding;

    pub fn resolve(self: *Analyzer, bindings: []const StoreBinding, span: zx.Span) zx.Error!ir.StoreTable {
        var result: ir.StoreStorage = .{};

        errdefer result.deinit(self.allocator);

        for (bindings, 0..) |binding, index| {
            if (binding.handle.len < 2 or binding.handle[0] != '$') return self.reporter.fail(.capability, span, "injected Store handles must start with $");

            for (bindings[0..index]) |previous| {
                if (std.mem.eql(u8, previous.handle, binding.handle) or std.mem.eql(u8, previous.path, binding.path)) return self.reporter.fail(.capability, span, "Store handle and Object path must be unique in a Call");
            }

            if ((binding.type_name == null) == (binding.type_id == null)) return self.reporter.fail(.capability, span, "Store bindings require exactly one named type or shared type ID");

            const type_id = if (binding.type_id) |id| typed: {
                if (@backingInt(id) >= self.store_type_count) return self.reporter.fail(.capability, span, "Store type ID must belong to the supplied shared type table");

                break :typed id;
            } else try self.types.named(.{ .text = binding.type_name.?, .span = span });

            if (try ir.containsNativeReference(self.allocator, self.types.items.view(), type_id)) return self.reporter.fail(.capability, span, "Store cannot retain host references");
            if (self.types.get(type_id) != .object) return self.reporter.fail(.capability, span, "a Store handle must refer to a complete Object type");
            try result.append(self.allocator, .{ .handle = try self.allocator.dupe(u8, binding.handle), .path = try self.allocator.dupe(u8, binding.path), .type_id = type_id, .readable = binding.readable, .writable = binding.writable });
        }

        return result.finish(self.allocator);
    }
    fn handleSlot(self: *Analyzer, target: anytype) zx.Error!u32 {
        const row = syntax.value(target);

        if (row != .field) return self.reporter.fail(.capability, target.span, "Store handles only expose the value getter and setter");

        const owner = syntax.value(row.field.target);

        if (owner != .identifier or !std.mem.eql(u8, row.field.name.text, "value")) return self.reporter.fail(.capability, target.span, "Store handles only expose the value getter and setter");
        if (self.lambda_depth != 0) return self.reporter.fail(.capability, target.span, "a callback cannot capture an injected Store handle");

        const name = owner.identifier.text;

        for (self.stores.handles, 0..) |handle, index| if (std.mem.eql(u8, handle, name)) {
            return @intCast(index);
        };

        return self.reporter.fail(.capability, target.span, "this Store handle was not injected by the Call");
    }
    pub fn read(self: *Analyzer, target: anytype) zx.Error!ir.ExprId {
        const slot = try handleSlot(self, target);

        if (!self.stores.at(slot).readable) return self.reporter.fail(.capability, target.span, "the Call did not grant read access to this Store handle");

        return self.append(.{ .span = target.span, .type_id = self.stores.at(slot).type_id, .value = .{ .store_get = slot } });
    }
    pub fn writeSlot(self: *Analyzer, target: anytype) zx.Error!u32 {
        const row = syntax.value(target);

        const slot = if (row == .field and syntax.value(row.field.target) == .identifier) try handleSlot(self, target) else blk: {
            const message = "a Store setter must replace a complete Object";

            if (row != .field) return self.reporter.fail(.capability, target.span, message);

            const object = syntax.value(row.field.target);

            if (object != .field) return self.reporter.fail(.capability, target.span, message);

            const root = syntax.value(object.field.target);

            if (root != .identifier or !std.mem.eql(u8, root.identifier.text, "$store")) return self.reporter.fail(.capability, target.span, message);

            const path = try std.fmt.allocPrint(self.allocator, "$store.{s}.{s}", .{ object.field.name.text, row.field.name.text });

            for (self.stores.paths, 0..) |store_path, index| if (std.mem.eql(u8, store_path, path)) {
                break :blk @as(u32, @intCast(index));
            };

            return self.reporter.fail(.capability, target.span, "Store Object is not authorized by this Call");
        };

        if (!self.stores.at(slot).writable) return self.reporter.fail(.capability, target.span, "the Call did not grant write access to this Store handle");

        return slot;
    }
};

const Tasks = struct {
    const Analyzer = Self;

    pub fn start(self: *Analyzer, child: anytype, span: zx.Span) zx.Error!ir.ExprId {
        const pipeline = self.pipeline;
        self.pipeline = null;
        defer self.pipeline = pipeline;

        const first = self.nodes.count();
        const symbol_count = self.symbols.count();
        const body = try self.expression(child, null);
        var captures: std.ArrayList(ir.SymbolId) = .empty;

        for (first..self.nodes.count()) |index| {
            const row = self.nodes.at(index);

            switch (row.value) {
                .reference => |symbol| {
                    if (@backingInt(symbol) >= symbol_count) continue;
                    if (try ir.containsNativeReference(self.allocator, self.types.items.view(), self.symbols.at(@backingInt(symbol)).type_id)) return self.reporter.fail(.capability, span, "tasks cannot capture host references");
                    if (self.types.get(self.symbols.at(@backingInt(symbol)).type_id) == .task) return self.reporter.fail(.ownership, span, "tasks cannot capture other task handles");
                    if (std.mem.indexOfScalar(ir.SymbolId, captures.items, symbol) == null) try captures.append(self.allocator, symbol);
                },
                .store_get => return self.reporter.fail(.capability, span, "tasks cannot access Store state"),
                .call => |call| {
                    if (!try @import("../ir/seed_tasks.zig").callSafe(self.allocator, self.functions, call.function)) return self.reporter.fail(.capability, span, "task calls require Store-free functions and an explicit native concurrency contract");
                },
                else => {},
            }
        }

        const errors = try zx.error_effects.expression(self.allocator, self.types.items.view(), self.functions, self.nodes.view(), body) orelse return self.reporter.fail(.type_mismatch, span, "a task requires a finite error contract");
        const error_type = try self.types.errorSet(errors);
        const type_id = try self.types.task(self.node(body).type_id, error_type);

        return self.append(.{ .span = span, .type_id = type_id, .value = .{ .task = .{ .body = body, .captures = try captures.toOwnedSlice(self.allocator) } } });
    }
    pub fn wait(self: *Analyzer, child: anytype, span: zx.Span) zx.Error!ir.ExprId {
        const operand = try self.expression(child, null);
        const target = self.types.get(self.node(operand).type_id);

        if (target != .task) return self.reporter.fail(.type_mismatch, span, "await requires a task");

        return self.append(.{ .span = span, .type_id = target.task.result, .value = .{ .await_task = operand } });
    }
    pub fn parallel(self: *Analyzer, syntax_expression: anytype) zx.Error!ir.ExprId {
        const arguments = syntax.value(syntax_expression).call.arguments;

        if (arguments.len != 1 or syntax.value(syntax.item(arguments, 0)) != .object) return self.reporter.fail(.type_mismatch, syntax_expression.span, "parallel requires an object of zero-argument callbacks");

        const source = syntax.value(syntax.item(arguments, 0)).object;
        const branches = try self.allocator.alloc(ir.ParallelBranch, source.len);
        const fields = try Types.Fields.init(self.allocator, source.len);
        var field_count: usize = 0;

        for (0..source.len) |index| {
            const field = syntax.item(source, index);

            if (field.spread or syntax.value(field.value) != .lambda or syntax.value(field.value).lambda.parameters.len != 0) return self.reporter.fail(.type_mismatch, field.value.span, "parallel branches must be zero-argument callbacks");

            for (0..index) |previous_index| {
                const previous = syntax.item(source, previous_index);

                if (std.mem.eql(u8, previous.name.text, field.name.text)) return self.reporter.fail(.name, field.name.span, "duplicate parallel branch name");
            }

            const task = try start(self, syntax.value(field.value).lambda.body, field.value.span);
            const result = self.types.get(self.node(task).type_id).task.result;

            branches[index] = .{ .task = task, .field = null };

            if (result != Types.scalarId(.void)) {
                fields.set(field_count, try self.types.allocator.dupe(u8, field.name.text), result);

                field_count += 1;
            }
        }

        const result_type = if (field_count == 0) Types.scalarId(.void) else try self.types.object(fields.prefix(field_count));

        if (result_type != Types.scalarId(.void)) {
            for (branches, 0..) |*branch, source_index| {
                const field = syntax.item(source, source_index);

                for (0..self.types.get(result_type).object.len, 0..) |view_index, index| {
                    const result = self.types.get(result_type).object.at(view_index);

                    if (std.mem.eql(u8, result.name, field.name.text)) branch.field = @intCast(index);
                }
            }
        }

        return self.append(.{ .span = syntax_expression.span, .type_id = result_type, .value = .{ .parallel = branches } });
    }
    pub fn cancel(self: *Analyzer, child: anytype, span: zx.Span) zx.Error!ir.ExprId {
        const operand = try self.expression(child, null);

        if (self.types.get(self.node(operand).type_id) != .task) return self.reporter.fail(.type_mismatch, span, "cancel requires a task");

        return self.append(.{ .span = span, .type_id = Types.scalarId(.void), .value = .{ .cancel_task = operand } });
    }
};

const Utilities = struct {
    const Analyzer = Self;
    const Builder = CollectionBuilder;
    pub const Operation = @import("../modules/function_import.zig").Intrinsic.Operation;

    pub fn arity(operation: Operation) usize {
        return switch (operation) {
            .pick, .omit, .take, .takeRight, .drop, .dropRight => 2,
            .clamp, .inRange => 3,
            else => 1,
        };
    }
    pub fn analyze(self: *Analyzer, syntax_expression: anytype, operation: Operation, _: ?ir.TypeId) zx.Error!ir.ExprId {
        const call = syntax.value(syntax_expression).call;

        if (call.arguments.len != arity(operation)) return self.reporter.fail(.type_mismatch, syntax_expression.span, "utility argument count mismatch");
        if ((operation == .isNil or operation == .isNotNil) and syntax.value(syntax.item(call.arguments, 0)) == .null_value) return self.append(.{ .type_id = Types.scalarId(.bool), .span = syntax_expression.span, .value = .{ .boolean = operation == .isNil } });

        const first = try self.expression(syntax.item(call.arguments, 0), null);
        const first_type = self.node(first).type_id;

        if (operation == .identity) return first;

        if (operation == .pick or operation == .omit) {
            if (self.types.get(first_type) != .object) return self.reporter.fail(.type_mismatch, syntax_expression.span, "object selection requires an object");

            return ObjectSelection.analyzeAt(self, syntax_expression, first, operation == .omit, 1);
        }

        const builder = Builder{ .analyzer = self, .span = syntax_expression.span };
        var values: std.ArrayList(ir.ExprId) = .empty;
        var bindings: std.ArrayList(ir.ScopeBinding) = .empty;

        for (0..call.arguments.len) |index| {
            const hint = if (operation == .clamp or operation == .inRange) first_type else Types.scalarId(.u64);
            const value = if (index == 0) first else try self.expression(syntax.item(call.arguments, index), hint);
            const symbol = if (self.node(value).type_id == Types.scalarId(.void)) null else try builder.symbol("$utils_argument", self.node(value).type_id);

            try bindings.append(self.allocator, .{ .symbol = symbol, .value = value, .borrow = true });
            try values.append(self.allocator, if (symbol) |id| try builder.reference(id) else value);
        }

        const result = try lowerValue(builder, operation, values.items);

        return builder.expression(self.node(result).type_id, .{ .scope = .{ .bindings = try bindings.toOwnedSlice(self.allocator), .result = result } });
    }
    pub fn binary(builder: Builder, operator: ir.Operator, left: ir.ExprId, right: ir.ExprId) zx.Error!ir.ExprId {
        const type_id = switch (operator) {
            .add, .subtract => builder.analyzer.node(left).type_id,
            else => Types.scalarId(.bool),
        };

        return builder.expression(type_id, .{ .binary = .{ .operator = operator, .left = left, .right = right } });
    }

    pub fn choice(builder: Builder, condition: ir.ExprId, yes: ir.ExprId, no: ir.ExprId) zx.Error!ir.ExprId {
        return builder.expression(builder.analyzer.node(yes).type_id, .{ .conditional = .{ .condition = condition, .yes = yes, .no = no } });
    }

    fn lowerValue(builder: Builder, operation: Operation, values: []const ir.ExprId) zx.Error!ir.ExprId {
        const first = values[0];
        const type_id = builder.analyzer.node(first).type_id;

        if (operation == .identity) return first;

        if (operation == .isNil or operation == .isNotNil) {
            if (builder.analyzer.types.get(type_id) != .optional) return builder.expression(Types.scalarId(.bool), .{ .boolean = operation == .isNotNil });

            const none = try builder.expression(type_id, .none);

            return binary(builder, if (operation == .isNil) .equal else .not_equal, first, none);
        }

        if (operation == .clamp or operation == .inRange) {
            if (!Types.isInteger(type_id) and !Types.isFloat(type_id)) return builder.analyzer.reporter.fail(.type_mismatch, builder.span, "numeric utility requires numeric values of the same type");

            const lower_bound = values[1];
            const upper_bound = values[2];

            if (operation == .inRange) {
                const ordered = try binary(builder, .less_equal, lower_bound, upper_bound);
                const start = try choice(builder, ordered, lower_bound, upper_bound);
                const end = try choice(builder, ordered, upper_bound, lower_bound);

                return binary(builder, .logical_and, try binary(builder, .greater_equal, first, start), try binary(builder, .less, first, end));
            }

            const bounded = try choice(builder, try binary(builder, .less, first, lower_bound), lower_bound, first);

            return choice(builder, try binary(builder, .greater, bounded, upper_bound), upper_bound, bounded);
        }

        if (builder.analyzer.types.get(type_id) != .list) return builder.analyzer.reporter.fail(.type_mismatch, builder.span, "array utility requires a list");

        return lowerList(builder, operation, values);
    }

    fn lowerList(builder: Builder, operation: Operation, values: []const ir.ExprId) zx.Error!ir.ExprId {
        const analyzer = builder.analyzer;
        const source = values[0];
        const list_type = analyzer.node(source).type_id;
        const element_type = analyzer.types.get(list_type).list;
        const length = try builder.expression(Types.scalarId(.u64), .{ .length = source });

        if (operation == .take or operation == .takeRight or operation == .drop or operation == .dropRight) {
            return lowerRange(builder, operation, values, list_type, element_type, length);
        }

        const zero = try builder.integer(0);
        const present = try binary(builder, .greater, length, zero);

        if (operation == .head or operation == .last) {
            const optional = try analyzer.types.wrap(.optional, element_type);
            const index = if (operation == .head) zero else try binary(builder, .subtract, length, try builder.integer(1));
            const element = try builder.expression(element_type, .{ .index = .{ .target = source, .index = index } });

            return choice(builder, present, try builder.expression(optional, .{ .some = element }), try builder.expression(optional, .none));
        }

        if (!Types.isInteger(element_type) and !Types.isFloat(element_type)) return analyzer.reporter.fail(.type_mismatch, builder.span, "numeric array utility requires numeric elements");

        const parameters = [_]ir.SymbolId{
            try builder.symbol("$utils_item", element_type),
            try builder.symbol("$utils_index", element_type),
        };

        const first = try builder.reference(parameters[0]);
        const second = try builder.reference(parameters[1]);

        const initial = if (operation == .sum)
            try builder.expression(element_type, if (Types.isFloat(element_type)) .{ .float = 0 } else .{ .integer = 0 })
        else
            try builder.expression(element_type, .{ .index = .{ .target = source, .index = zero } });

        const body = if (operation == .sum)
            try binary(builder, .add, first, second)
        else
            try choice(builder, try binary(builder, if (operation == .min) .less else .greater, first, second), first, second);

        const result = try CollectionLowering.lower(analyzer, .{
            .span = builder.span,
            .kind = .reduce,
            .target = source,
            .initial = initial,
            .ignored = null,
            .callback = .{ .parameters = try analyzer.allocator.dupe(ir.SymbolId, &parameters), .captures = &.{}, .body = body },
            .result_type = element_type,
        });

        if (operation != .min and operation != .max) return result;

        const optional = try analyzer.types.wrap(.optional, element_type);

        return choice(builder, present, try builder.expression(optional, .{ .some = result }), try builder.expression(optional, .none));
    }
    fn lowerRange(builder: Builder, operation: Operation, values: []const ir.ExprId, list_type: ir.TypeId, element_type: ir.TypeId, length: ir.ExprId) zx.Error!ir.ExprId {
        const analyzer = builder.analyzer;
        const source = values[0];
        const count = values[1];
        const bounded = try choice(builder, try binary(builder, .less, count, length), count, length);
        const remaining = try binary(builder, .subtract, length, bounded);
        const zero = try builder.integer(0);

        const start = switch (operation) {
            .take, .dropRight => zero,
            .takeRight => remaining,
            else => bounded,
        };

        const end = switch (operation) {
            .take => bounded,
            .dropRight => remaining,
            else => length,
        };

        const initial = try builder.object(&.{
            .{ .name = "source", .value = source },
            .{ .name = "index", .value = start },
            .{ .name = "end", .value = end },
            .{ .name = "result", .value = try builder.expression(list_type, .{ .list = &.{} }) },
        });

        const state_type = analyzer.node(initial).type_id;
        const condition_parameter = try builder.symbol("$collection_condition", state_type);
        const parameter = try builder.symbol("$collection_state", state_type);

        analyzer.symbols.ownership.items[@backingInt(condition_parameter)] = .Borrowed;
        analyzer.symbols.ownership.items[@backingInt(parameter)] = .Borrowed;

        const condition_state = try builder.reference(condition_parameter);
        const condition = try binary(builder, .less, try builder.field(condition_state, "index"), try builder.field(condition_state, "end"));
        const current = try builder.reference(parameter);
        const original = try builder.field(current, "source");
        const index = try builder.field(current, "index");
        const element = try builder.expression(element_type, .{ .index = .{ .target = original, .index = index } });

        const body = try builder.object(&.{
            .{ .name = "source", .value = original },
            .{ .name = "index", .value = try binary(builder, .add, index, try builder.integer(1)) },
            .{ .name = "end", .value = try builder.field(current, "end") },
            .{ .name = "result", .value = try builder.push(try builder.field(current, "result"), element) },
        });

        const iteration = try builder.expression(state_type, .{ .iteration = .{
            .initial = initial,
            .condition_parameter = condition_parameter,
            .parameter = parameter,
            .condition = condition,
            .body = body,
            .postcondition = false,
        } });

        const result = try builder.symbol("$collection_result", state_type);

        return builder.expression(list_type, .{ .scope = .{
            .bindings = try analyzer.allocator.dupe(ir.ScopeBinding, &.{.{ .symbol = result, .value = iteration }}),
            .result = try builder.field(try builder.reference(result), "result"),
        } });
    }
};

const CollectionBuilder = struct {
    pub const Field = struct { name: []const u8, value: ir.ExprId };
    analyzer: *AnalyzerOwner,
    span: zx.Span,
    pub fn expression(self: CollectionBuilder, type_id: ir.TypeId, value: @FieldType(ir.Expression, "value")) zx.Error!ir.ExprId {
        return self.analyzer.append(.{ .span = self.span, .type_id = type_id, .value = value });
    }
    pub fn symbol(self: CollectionBuilder, name: []const u8, type_id: ir.TypeId) zx.Error!ir.SymbolId {
        const id: ir.SymbolId = @fromBackingInt(@intCast(self.analyzer.symbols.count()));

        try self.analyzer.symbols.append(self.analyzer.allocator, .{ .name = name, .type_id = type_id, .span = self.span });

        return id;
    }

    pub fn reference(self: CollectionBuilder, id: ir.SymbolId) zx.Error!ir.ExprId {
        return self.expression(self.analyzer.symbols.at(@backingInt(id)).type_id, .{ .reference = id });
    }

    pub fn integer(self: CollectionBuilder, value: u64) zx.Error!ir.ExprId {
        return self.expression(Types.scalarId(.u64), .{ .integer = value });
    }

    pub fn field(self: CollectionBuilder, target: ir.ExprId, name: []const u8) zx.Error!ir.ExprId {
        const fields = self.analyzer.types.get(self.analyzer.node(target).type_id).object;

        for (0..fields.len) |index| {
            const selected = fields.at(index);

            if (std.mem.eql(u8, selected.name, name)) return self.expression(selected.type_id, .{ .field = .{ .target = target, .index = @intCast(index) } });
        }

        unreachable;
    }

    pub fn object(self: CollectionBuilder, values: []const Field) zx.Error!ir.ExprId {
        const fields = try Types.Fields.init(self.analyzer.allocator, values.len);
        const evaluation = try self.analyzer.allocator.alloc(ir.ExprId, values.len);

        for (values, evaluation, 0..) |value, *evaluated, index| {
            fields.set(index, value.name, self.analyzer.node(value.value).type_id);

            evaluated.* = value.value;
        }

        const type_id = try self.analyzer.types.object(fields);
        const ordered = self.analyzer.types.get(type_id).object;
        const result = try self.analyzer.allocator.alloc(ir.ObjectField, values.len);

        for (result, 0..) |*field_value, index| {
            for (values) |value| {
                if (std.mem.eql(u8, value.name, ordered.at(index).name)) {
                    field_value.* = .{ .index = @intCast(index), .value = value.value };

                    break;
                }
            }
        }

        return self.expression(type_id, .{ .object = .{ .fields = result, .evaluation = evaluation } });
    }

    pub fn tuple(self: CollectionBuilder, values: []const ir.ExprId) zx.Error!ir.ExprId {
        const types = try self.analyzer.allocator.alloc(ir.TypeId, values.len);

        for (values, types) |value, *type_id| type_id.* = self.analyzer.node(value).type_id;

        return self.expression(try self.analyzer.types.tuple(types), .{ .tuple = values });
    }

    pub fn push(self: CollectionBuilder, target: ir.ExprId, value: ir.ExprId) zx.Error!ir.ExprId {
        const type_id = self.analyzer.node(target).type_id;
        const operation = try self.expression(try self.analyzer.types.tuple(&.{ type_id, Types.scalarId(.void) }), .{ .list_operation = .{ .kind = .push, .target = target, .arguments = try self.analyzer.allocator.dupe(ir.ExprId, &.{value}) } });

        return self.expression(type_id, .{ .tuple_field = .{ .target = operation, .index = 0 } });
    }
};

const CollectionCaptures = struct {
    pub const Binding = struct { source: ir.SymbolId, target: ir.SymbolId, value: ir.ExprId };
    start: usize,
    floor: usize,
    parent: ?*CollectionCaptures,
    bindings: std.ArrayList(Binding) = .empty,
    pub fn resolve(self: *CollectionCaptures, analyzer: *AnalyzerOwner, name: zx.ast.Name) zx.Error!?ir.SymbolId {
        var index = self.start;

        while (index > self.floor) {
            index -= 1;
            const source = analyzer.active.items[index];

            if (std.mem.eql(u8, analyzer.symbols.at(@backingInt(source)).name, name.text)) return try self.capture(analyzer, source, name.span);
        }

        if (self.parent) |parent| {
            if (try parent.resolve(analyzer, name)) |source| return try self.capture(analyzer, source, name.span);
        }

        return null;
    }
    pub fn bySymbol(self: *CollectionCaptures, analyzer: *AnalyzerOwner, owner: ?*CollectionCaptures, source: ir.SymbolId, span: zx.Span) zx.Error!?ir.SymbolId {
        if (self == owner) return source;

        const parent_symbol = if (self.parent) |parent| try parent.bySymbol(analyzer, owner, source, span) else if (owner == null) source else null;

        return if (parent_symbol) |symbol| try self.capture(analyzer, symbol, span) else null;
    }

    pub fn cachedSymbol(self: *const CollectionCaptures, owner: ?*CollectionCaptures, source: ir.SymbolId) ?ir.SymbolId {
        if (self == owner) return source;

        const parent_symbol = if (self.parent) |parent| parent.cachedSymbol(owner, source) else if (owner == null) source else null;
        const symbol = parent_symbol orelse return null;

        for (self.bindings.items) |binding| if (binding.source == symbol) return binding.target;

        return null;
    }

    fn capture(self: *CollectionCaptures, analyzer: *AnalyzerOwner, source: ir.SymbolId, span: zx.Span) zx.Error!ir.SymbolId {
        for (self.bindings.items) |binding| if (binding.source == source) return binding.target;

        const value = try AnalyzerOwner.Refinement.reference(analyzer, source, span);
        const type_id = analyzer.node(value).type_id;

        if (analyzer.types.get(type_id) == .task) return analyzer.reporter.fail(.ownership, span, "collection callbacks cannot repeatedly consume a captured task handle");

        const target: ir.SymbolId = @fromBackingInt(@intCast(analyzer.symbols.count()));

        try analyzer.symbols.append(analyzer.allocator, .{ .name = try analyzer.allocator.dupe(u8, analyzer.symbols.at(@backingInt(source)).name), .type_id = type_id, .span = span, .ownership = .borrowed });
        try self.bindings.append(analyzer.allocator, .{ .source = source, .target = target, .value = value });

        return target;
    }

    pub const Callback = struct { parameters: []const ir.SymbolId, captures: []const Binding, body: ir.ExprId };

    pub fn analyzeCallback(analyzer: *AnalyzerOwner, source: anytype, parameter_types: []const ir.TypeId, expected: ?ir.TypeId) zx.Error!Callback {
        if (syntax.value(source) != .lambda) return analyzer.reporter.fail(.type_mismatch, source.span, "collection callback must be an inline lambda");

        const lambda = syntax.value(source).lambda;

        if (lambda.parameters.len > parameter_types.len) return analyzer.reporter.fail(.type_mismatch, source.span, "too many collection callback parameters");

        const start = analyzer.active.items.len;
        const floor = analyzer.scope_floor;
        const parent = analyzer.collection_captures;
        var captures = CollectionCaptures{ .start = start, .floor = floor, .parent = parent };

        analyzer.scope_floor = start;
        analyzer.collection_captures = &captures;
        analyzer.lambda_depth += 1;

        defer {
            analyzer.active.shrinkRetainingCapacity(start);

            analyzer.scope_floor = floor;
            analyzer.collection_captures = parent;
            analyzer.lambda_depth -= 1;
        }

        const parameters = try analyzer.allocator.alloc(ir.SymbolId, lambda.parameters.len);

        for (parameters, 0..) |*parameter, index| {
            parameter.* = try analyzer.bind(syntax.item(lambda.parameters, index), parameter_types[index], start);

            const contains_list = @import("types/construct_seed.zig").containsList(&analyzer.types, parameter_types[index]);

            analyzer.symbols.ownership.items[@backingInt(parameter.*)] = if (contains_list) .Borrowed else .Copy;
        }

        const body = try analyzer.expression(lambda.body, expected);

        return .{ .parameters = parameters, .captures = try captures.bindings.toOwnedSlice(analyzer.allocator), .body = body };
    }
};

const CollectionLowering = struct {
    const Builder = CollectionBuilder;
    const Callback = CollectionCaptures.Callback;
    pub const Options = struct { tuple_result: bool = false, projection: ?u64 = null, span: zx.Span, kind: @FieldType(ir.Transform, "kind"), target: ir.ExprId, initial: ?ir.ExprId, ignored: ?ir.ExprId, callback: Callback, result_type: ir.TypeId };

    pub fn lower(analyzer: *AnalyzerOwner, options: Options) zx.Error!ir.ExprId {
        if (options.kind == .sort) return lowerSort(analyzer, options);

        const builder = Builder{ .analyzer = analyzer, .span = options.span };
        const source_symbol = try builder.symbol("$collection_source", analyzer.node(options.target).type_id);
        const source = try builder.reference(source_symbol);
        var bindings: std.ArrayList(ir.ScopeBinding) = .empty;

        try bindings.append(analyzer.allocator, .{ .symbol = source_symbol, .value = options.target, .borrow = true });

        if (options.ignored) |ignored| {
            const type_id = analyzer.node(ignored).type_id;
            const symbol = if (type_id == Types.scalarId(.void)) null else try builder.symbol("$collection_argument", type_id);

            try bindings.append(analyzer.allocator, .{ .symbol = symbol, .value = ignored, .borrow = true });
        }

        const initial_result = switch (options.kind) {
            .sort => unreachable,
            .map, .filter => try builder.expression(options.result_type, .{ .list = &.{} }),
            .every, .some => try builder.expression(Types.scalarId(.bool), .{ .boolean = options.kind == .every }),
            .reduce => options.initial orelse try builder.expression(options.result_type, .{ .index = .{ .target = source, .index = try builder.integer(0) } }),
        };

        var fields: std.ArrayList(Builder.Field) = .empty;

        try fields.appendSlice(analyzer.allocator, &.{
            .{ .name = "source", .value = source },
            .{ .name = "index", .value = try builder.integer(@intFromBool(options.kind == .reduce and options.initial == null)) },
            .{ .name = "result", .value = initial_result },
        });

        if (options.callback.captures.len != 0) {
            const values = try analyzer.allocator.alloc(ir.ExprId, options.callback.captures.len);

            for (options.callback.captures, values) |capture, *value| value.* = capture.value;
            try fields.append(analyzer.allocator, .{ .name = "captures", .value = try builder.tuple(values) });
        }

        const initial = try builder.object(fields.items);
        const state_type = analyzer.node(initial).type_id;
        const condition_parameter = try builder.symbol("$collection_condition", state_type);
        const parameter = try builder.symbol("$collection_state", state_type);

        analyzer.symbols.ownership.items[@backingInt(condition_parameter)] = .Borrowed;
        analyzer.symbols.ownership.items[@backingInt(parameter)] = .Borrowed;

        const iteration = try builder.expression(state_type, .{ .iteration = .{
            .initial = initial,
            .condition_parameter = condition_parameter,
            .parameter = parameter,
            .condition = try condition(builder, options.kind, condition_parameter),
            .body = try lowerStep(builder, options.kind, parameter, options.callback),
            .postcondition = false,
        } });

        const result_symbol = try builder.symbol("$collection_result", state_type);

        try bindings.append(analyzer.allocator, .{ .symbol = result_symbol, .value = iteration });

        var result = try builder.field(try builder.reference(result_symbol), "result");

        if (options.tuple_result) {
            if (options.projection) |slot| {
                if (options.kind == .reduce) {
                    if (slot == 0) result = source;
                } else if (slot == 1) result = try builder.expression(Types.scalarId(.void), .unit);
            } else if (options.kind == .reduce) {
                result = try builder.tuple(&.{ source, result });
            } else {
                result = try builder.tuple(&.{ result, try builder.expression(Types.scalarId(.void), .unit) });
            }
        }

        return builder.expression(analyzer.node(result).type_id, .{ .scope = .{
            .bindings = try bindings.toOwnedSlice(analyzer.allocator),
            .result = result,
        } });
    }

    fn condition(builder: Builder, kind: @FieldType(ir.Transform, "kind"), parameter: ir.SymbolId) zx.Error!ir.ExprId {
        const current = try builder.reference(parameter);
        const length = try builder.expression(Types.scalarId(.u64), .{ .length = try builder.field(current, "source") });
        const bound = try builder.expression(Types.scalarId(.bool), .{ .binary = .{ .operator = .less, .left = try builder.field(current, "index"), .right = length } });

        if (kind != .every and kind != .some) return bound;

        const result = try builder.field(current, "result");
        const continuing = if (kind == .every) result else try builder.expression(Types.scalarId(.bool), .{ .unary = .{ .operator = .not, .operand = result } });

        return builder.expression(Types.scalarId(.bool), .{ .binary = .{ .operator = .logical_and, .left = bound, .right = continuing } });
    }
    fn lowerSort(analyzer: *AnalyzerOwner, options: Options) zx.Error!ir.ExprId {
        const builder = Builder{ .analyzer = analyzer, .span = options.span };
        const list_type = analyzer.node(options.target).type_id;
        const element_type = analyzer.types.get(list_type).list;
        const values = try analyzer.allocator.alloc(ir.ExprId, options.callback.captures.len);

        for (values, options.callback.captures) |*value, capture| value.* = capture.value;

        const environment = try builder.tuple(values);
        const parameter = try builder.symbol("$sort_context", analyzer.node(environment).type_id);
        const context = try builder.reference(parameter);
        const bindings = try analyzer.allocator.alloc(ir.ScopeBinding, values.len);

        for (bindings, options.callback.captures, 0..) |*binding, capture, index| {
            const value = try builder.expression(analyzer.symbols.at(@backingInt(capture.target)).type_id, .{ .tuple_field = .{ .target = context, .index = @intCast(index) } });

            binding.* = .{ .symbol = capture.target, .value = value, .borrow = true };
        }

        const body = try builder.expression(analyzer.node(options.callback.body).type_id, .{ .scope = .{ .bindings = bindings, .result = options.callback.body } });
        const parameters = try analyzer.allocator.alloc(ir.SymbolId, 3);

        for (parameters[0..2], 0..) |*symbol, index| symbol.* = if (index < options.callback.parameters.len) options.callback.parameters[index] else try builder.symbol(if (index == 0) "$sort_left" else "$sort_right", element_type);

        parameters[2] = parameter;

        const sorted = try builder.expression(list_type, .{ .transform = .{ .kind = .sort, .target = options.target, .parameters = parameters, .body = body, .initial = environment } });
        const result_symbol = try builder.symbol("$sort_result", list_type);
        const value = try builder.reference(result_symbol);
        const unit = try builder.expression(Types.scalarId(.void), .unit);
        const result = if (options.projection) |slot| (if (slot == 0) value else unit) else try builder.tuple(&.{ value, unit });

        return builder.expression(analyzer.node(result).type_id, .{ .scope = .{ .bindings = try analyzer.allocator.dupe(ir.ScopeBinding, &.{.{ .symbol = result_symbol, .value = sorted }}), .result = result } });
    }

    fn lowerStep(builder: Builder, kind: @FieldType(ir.Transform, "kind"), parameter: ir.SymbolId, callback: Callback) zx.Error!ir.ExprId {
        const analyzer = builder.analyzer;
        const current = try builder.reference(parameter);
        const source = try builder.field(current, "source");
        const index = try builder.field(current, "index");
        const previous = try builder.field(current, "result");
        const element_type = analyzer.types.get(analyzer.node(source).type_id).list;
        const element = try builder.expression(element_type, .{ .index = .{ .target = source, .index = index } });
        const item_symbol = try builder.symbol("$collection_item", element_type);
        const item = try builder.reference(item_symbol);
        var bindings: std.ArrayList(ir.ScopeBinding) = .empty;

        try bindings.append(analyzer.allocator, .{ .symbol = item_symbol, .value = element, .borrow = true });

        if (callback.captures.len != 0) {
            const context = try builder.field(current, "captures");

            for (callback.captures, 0..) |capture, position| {
                const type_id = analyzer.symbols.at(@backingInt(capture.target)).type_id;
                const value = try builder.expression(type_id, .{ .tuple_field = .{ .target = context, .index = @intCast(position) } });

                try bindings.append(analyzer.allocator, .{ .symbol = capture.target, .value = value, .borrow = true });
            }
        }

        const parameters: []const ir.ExprId = if (kind == .reduce) &.{ previous, item, index, source } else &.{ item, index, source };

        for (callback.parameters, 0..) |symbol, position| try bindings.append(analyzer.allocator, .{
            .symbol = symbol,
            .value = parameters[position],
            .borrow = kind != .reduce or position != 0,
        });

        const computed = try builder.symbol("$collection_value", analyzer.node(callback.body).type_id);

        try bindings.append(analyzer.allocator, .{ .symbol = computed, .value = callback.body });

        const value = try builder.reference(computed);

        const result = switch (kind) {
            .sort => unreachable,
            .map => try builder.push(previous, value),
            .filter => try builder.expression(analyzer.node(previous).type_id, .{ .conditional = .{ .condition = value, .yes = try builder.push(previous, item), .no = previous } }),
            .reduce, .every, .some => value,
        };

        const next_index = try builder.expression(Types.scalarId(.u64), .{ .binary = .{ .operator = .add, .left = index, .right = try builder.integer(1) } });
        var fields: std.ArrayList(Builder.Field) = .empty;

        try fields.appendSlice(analyzer.allocator, &.{ .{ .name = "source", .value = source }, .{ .name = "index", .value = next_index }, .{ .name = "result", .value = result } });
        if (callback.captures.len != 0) try fields.append(analyzer.allocator, .{ .name = "captures", .value = try builder.field(current, "captures") });

        const next = try builder.object(fields.items);

        return builder.expression(analyzer.node(current).type_id, .{ .scope = .{ .bindings = try bindings.toOwnedSlice(analyzer.allocator), .result = next } });
    }
};

const IterationBlock = struct {
    const statements = AnalyzerOwner.Statements;

    analyzer: *AnalyzerOwner,
    state: ir.SymbolId,
    scope_start: usize,
    bindings: std.ArrayList(ir.ScopeBinding) = .empty,
    pub fn analyze(analyzer: *AnalyzerOwner, source: anytype, parameter: ir.SymbolId) zx.Error!ir.ExprId {
        const start = analyzer.active.items.len;
        const facts = analyzer.refinement.mark();

        defer analyzer.active.shrinkRetainingCapacity(start);
        defer analyzer.refinement.restore(facts);

        var self = IterationBlock{ .analyzer = analyzer, .state = parameter, .scope_start = start };

        for (0..source.statements.len) |index| try self.statement(syntax.item(source.statements, index));

        const result = try self.reference(self.state, source.span);

        return analyzer.append(.{ .span = source.span, .type_id = analyzer.node(result).type_id, .value = .{ .scope = .{
            .bindings = try self.bindings.toOwnedSlice(analyzer.allocator),
            .result = result,
        } } });
    }
    pub fn analyzeValue(analyzer: *AnalyzerOwner, source: anytype, expected: ?ir.TypeId) zx.Error!ir.ExprId {
        const start = analyzer.active.items.len;
        const facts = analyzer.refinement.mark();

        defer analyzer.active.shrinkRetainingCapacity(start);
        defer analyzer.refinement.restore(facts);

        var self = IterationBlock{ .analyzer = analyzer, .state = @fromBackingInt(0), .scope_start = analyzer.scope_floor };

        for (0..source.statements.len) |index| {
            const item = syntax.item(source.statements, index);

            if (item.value == .result) {
                if (index + 1 != source.statements.len or item.value.result == null) return analyzer.reporter.fail(.return_path, item.span, "callback blocks require a final return value");

                const result = try analyzer.expression(item.value.result.?, expected);

                return analyzer.append(.{ .span = source.span, .type_id = analyzer.node(result).type_id, .value = .{ .scope = .{
                    .bindings = try self.bindings.toOwnedSlice(analyzer.allocator),
                    .result = result,
                } } });
            }

            switch (item.value) {
                .constant, .destructure, .evaluate => try self.statement(item),
                else => return analyzer.reporter.fail(.unsupported, item.span, "value callback blocks support local bindings and a final return"),
            }
        }

        return analyzer.reporter.fail(.return_path, source.span, "callback blocks require a final return value");
    }
    fn statement(self: *IterationBlock, source: anytype) zx.Error!void {
        const analyzer = self.analyzer;

        switch (source.value) {
            .evaluate => |value| try self.bindings.append(analyzer.allocator, .{ .symbol = null, .value = try AnalyzerOwner.Statements.evaluate(analyzer, value) }),
            .constant => |binding| {
                try self.bindingName(binding.name);

                const annotation = if (binding.annotation) |value| try analyzer.types.resolve(value) else null;
                const value = try analyzer.expression(binding.value, annotation);
                _ = try self.bind(binding.name, value, self.scope_start);
            },
            .destructure => |binding| {
                const value = try analyzer.expression(binding.value, null);
                const target = analyzer.types.get(analyzer.node(value).type_id);

                if (binding.pattern) |pattern| {
                    const patterns = AnalyzerOwner.BindingPattern;
                    const is_flat = patterns.flat(pattern);

                    if (analyzer.node(value).value == .capture and !is_flat) return analyzer.reporter.fail(.type_mismatch, source.span, "try destructuring requires a flat complete tuple binding");
                    if (analyzer.node(value).value != .capture and !(is_flat and target == .tuple and binding.names.len <= target.tuple.len)) return patterns.scope(self, pattern, value);
                }

                const strict = analyzer.node(value).value == .capture or binding.pattern == null;

                if (target != .tuple or (strict and target.tuple.len != binding.names.len)) return analyzer.reporter.fail(.type_mismatch, source.span, "tuple destructuring must match every result slot");

                const saved = try self.temporary(value);
                const symbols = try analyzer.allocator.alloc(?ir.SymbolId, target.tuple.len);

                @memset(symbols, null);

                for (0..binding.names.len, 0..) |view_index, index| {
                    const type_id = target.tuple.at(view_index);
                    const name = syntax.item(binding.names, index);

                    if (std.mem.eql(u8, name.text, "_")) continue;
                    try self.bindingName(name);

                    const item = try analyzer.append(.{ .span = name.span, .type_id = type_id, .value = .{ .tuple_field = .{ .target = saved, .index = @intCast(index) } } });
                    symbols[index] = try self.bind(name, item, self.scope_start);
                }

                try analyzer.refinement.bind(analyzer.allocator, analyzer.nodes.view(), value, symbols);
            },
            .state_update => |update| {
                const location = try analyzer.expression(update.target, null);

                if (update.operator == null and analyzer.node(location).value == .reference and analyzer.node(location).value.reference == self.state) {
                    const value = try analyzer.expression(update.value, analyzer.node(location).type_id);

                    try self.advance(value, source.span);

                    return;
                }

                const place = try prepareUpdate(self, location, update.operator != null);
                const target = place.value;
                const type_id = analyzer.node(target).type_id;
                var value = try analyzer.expression(update.value, type_id);

                if (update.operator) |operator| {
                    if (!Types.isInteger(type_id) and !Types.isFloat(type_id)) return analyzer.reporter.fail(.type_mismatch, source.span, "compound updates require numeric state values");

                    value = try analyzer.append(.{ .span = source.span, .type_id = type_id, .value = .{ .binary = .{ .operator = operator, .left = target, .right = value } } });
                }

                try self.advance(try replaceUpdate(analyzer, place, value), source.span);
            },
            .branch => |branch| {
                const condition = try analyzer.expression(branch.condition, Types.scalarId(.bool));
                const facts = analyzer.refinement.mark();

                try analyzer.refinement.assume(analyzer.allocator, analyzer.nodes.view(), condition, true);

                const yes = try analyze(analyzer, branch.yes, self.state);

                analyzer.refinement.restore(facts);

                try analyzer.refinement.assume(analyzer.allocator, analyzer.nodes.view(), condition, false);

                const no = if (branch.no) |body| try analyze(analyzer, body, self.state) else try self.reference(self.state, source.span);

                analyzer.refinement.restore(facts);

                const value = try analyzer.append(.{ .span = source.span, .type_id = analyzer.node(yes).type_id, .value = .{ .conditional = .{ .condition = condition, .yes = yes, .no = no } } });

                try self.advance(value, source.span);
            },
            .switch_stmt => |switch_value| try self.switchStatement(switch_value, source.span),
            .result => return analyzer.reporter.fail(.return_path, source.span, "loop steps yield state at the block end; return is not allowed"),
            .store_set => return analyzer.reporter.fail(.capability, source.span, "Store writes are not allowed in loop callbacks"),
        }
    }

    fn switchStatement(self: *IterationBlock, source: anytype, span: zx.Span) zx.Error!void {
        const analyzer = self.analyzer;
        const subject = try analyzer.expression(source.subject, null);
        const type_id = analyzer.node(subject).type_id;
        const target = analyzer.types.get(type_id);

        if (!statements.isSwitchSubject(type_id, target)) return analyzer.reporter.fail(.type_mismatch, source.subject.span, "switch requires an enum, finite error, integer, bool or string");

        var arms: std.ArrayList(ir.MatchArm) = .empty;
        var fallback: ?ir.ExprId = null;

        for (0..source.cases.len) |index| {
            const case = syntax.item(source.cases, index);

            if (case.value) |label_source| {
                const label = try analyzer.expression(label_source, type_id);

                if (!statements.isCaseConstant(analyzer.node(label).value)) return analyzer.reporter.fail(.type_mismatch, label_source.span, "case labels must be literals, enum members or finite errors");
                for (arms.items) |arm| if (statements.equalCaseConstants(analyzer.node(arm.condition).value, analyzer.node(label).value)) return analyzer.reporter.fail(.name, label_source.span, "duplicate switch case");
                try arms.append(analyzer.allocator, .{ .condition = label, .result = try analyze(analyzer, case.body, self.state) });
            } else {
                if (fallback != null) return analyzer.reporter.fail(.name, case.span, "duplicate switch default");

                fallback = try analyze(analyzer, case.body, self.state);
            }
        }

        const result = try analyzer.append(.{ .span = span, .type_id = analyzer.symbols.at(@backingInt(self.state)).type_id, .value = .{ .match_expr = .{
            .subject = subject,
            .arms = try arms.toOwnedSlice(analyzer.allocator),
            .fallback = fallback orelse try self.reference(self.state, span),
        } } });

        try self.advance(result, span);
    }
    pub fn bindingName(self: *IterationBlock, name: zx.ast.Name) zx.Error!void {
        try AnalyzerOwner.Statements.bindingName(self.analyzer, name);
        if (std.mem.eql(u8, name.text, self.analyzer.symbols.at(@backingInt(self.state)).name)) return self.analyzer.reporter.fail(.name, name.span, "the loop state parameter cannot be redeclared");
    }

    pub fn bind(self: *IterationBlock, name: zx.ast.Name, value: ir.ExprId, scope_start: usize) zx.Error!ir.SymbolId {
        const analyzer = self.analyzer;
        const type_id = analyzer.node(value).type_id;

        if (type_id == Types.scalarId(.void)) return analyzer.reporter.fail(.type_mismatch, name.span, "void results cannot be bound to a value");

        const symbol = try analyzer.bind(name, type_id, scope_start);

        const borrow = switch (analyzer.node(value).value) {
            .reference, .field, .tuple_field, .index, .optional_value => true,
            else => false,
        };

        if (type_id == Types.scalarId(.bool)) try analyzer.refinement.alias(analyzer.allocator, analyzer.nodes.view(), symbol, value);
        try self.bindings.append(analyzer.allocator, .{ .symbol = symbol, .value = value, .borrow = borrow });

        return symbol;
    }
    fn reference(self: *IterationBlock, symbol: ir.SymbolId, span: zx.Span) zx.Error!ir.ExprId {
        return self.analyzer.append(.{ .span = span, .type_id = self.analyzer.symbols.at(@backingInt(symbol)).type_id, .value = .{ .reference = symbol } });
    }
    pub fn temporary(self: *IterationBlock, value: ir.ExprId) zx.Error!ir.ExprId {
        const span = self.analyzer.node(value).span;
        const symbol = try self.bind(.{ .text = "iteration_value", .span = span }, value, self.analyzer.active.items.len);

        _ = self.analyzer.active.pop();

        return self.reference(symbol, span);
    }
    fn advance(self: *IterationBlock, value: ir.ExprId, span: zx.Span) zx.Error!void {
        const name = self.analyzer.symbols.at(@backingInt(self.state)).name;

        self.state = try self.bind(.{ .text = name, .span = span }, value, self.analyzer.active.items.len);
    }

    const Place = struct {
        value: ir.ExprId,
        parent: ?*const Place,
        projection: union(enum) { root, field: u32, tuple_field: u32, index: ir.ExprId },
    };
    fn prepareUpdate(loop_block: *IterationBlock, target: ir.ExprId, read_value: bool) zx.Error!*const Place {
        const analyzer = loop_block.analyzer;
        const source = analyzer.node(target);
        var place: Place = undefined;

        switch (source.value) {
            .reference => |symbol| {
                if (symbol != loop_block.state) return analyzer.reporter.fail(.ownership, source.span, "only the loop state parameter can be updated");

                place = .{ .value = target, .parent = null, .projection = .root };
            },
            .field, .tuple_field => |field| {
                const parent = try prepareUpdate(loop_block, field.target, analyzer.node(field.target).value == .index);
                const projected = ir.Projection{ .target = parent.value, .index = field.index };
                const value = try analyzer.append(.{ .span = source.span, .type_id = source.type_id, .value = if (source.value == .field) .{ .field = projected } else .{ .tuple_field = projected } });

                place = .{ .value = value, .parent = parent, .projection = if (source.value == .field) .{ .field = field.index } else .{ .tuple_field = field.index } };
            },
            .index => |item| {
                if (analyzer.types.get(analyzer.node(item.target).type_id) != .list) return analyzer.reporter.fail(.ownership, source.span, "string bytes are immutable");

                const parent = try prepareUpdate(loop_block, item.target, true);
                const index = try loop_block.temporary(item.index);
                const value = try analyzer.append(.{ .span = source.span, .type_id = source.type_id, .value = .{ .index = .{ .target = parent.value, .index = index } } });

                place = .{ .value = value, .parent = parent, .projection = .{ .index = index } };
            },
            else => return analyzer.reporter.fail(.ownership, source.span, "state updates require a field, index or the state parameter"),
        }

        if (read_value) place.value = try loop_block.temporary(place.value);

        const result = try analyzer.allocator.create(Place);

        result.* = place;

        return result;
    }
    fn replaceUpdate(self: *AnalyzerOwner, place: *const Place, value: ir.ExprId) zx.Error!ir.ExprId {
        const parent = place.parent orelse return value;
        const container = self.node(parent.value);

        const replacement = switch (place.projection) {
            .root => unreachable,
            .index => |index| try self.append(.{ .span = container.span, .type_id = container.type_id, .value = .{ .list_update = .{ .target = parent.value, .index = index, .value = value } } }),
            .field => |selected| result: {
                const fields = self.types.get(container.type_id).object;
                const updated = try self.allocator.alloc(ir.ObjectField, fields.len);

                for (updated, 0..) |*entry, index| entry.* = .{
                    .index = @intCast(index),
                    .value = if (index == selected) value else try self.append(.{
                        .span = container.span,
                        .type_id = fields.at(index).type_id,
                        .value = .{ .field = .{ .target = parent.value, .index = @intCast(index) } },
                    }),
                };

                break :result try self.append(.{ .span = container.span, .type_id = container.type_id, .value = .{ .object = .{ .fields = updated, .evaluation = &.{} } } });
            },
            .tuple_field => |selected| result: {
                const elements = self.types.get(container.type_id).tuple;
                const updated = try self.allocator.alloc(ir.ExprId, elements.len);

                for (updated, 0..) |*entry, index| entry.* = if (index == selected) value else try self.append(.{
                    .span = container.span,
                    .type_id = elements.at(index),
                    .value = .{ .tuple_field = .{ .target = parent.value, .index = @intCast(index) } },
                });

                break :result try self.append(.{ .span = container.span, .type_id = container.type_id, .value = .{ .tuple = updated } });
            },
        };

        return replaceUpdate(self, parent, replacement);
    }
};

const Iteration = struct {
    const Captures = CollectionCaptures;
    const Builder = CollectionBuilder;

    pub fn analyze(self: *AnalyzerOwner, syntax_expression: anytype, expected: ?ir.TypeId) zx.Error!ir.ExprId {
        const arguments = syntax.value(syntax_expression).call.arguments;

        if (arguments.len != 2) return self.reporter.fail(.type_mismatch, syntax_expression.span, "loop requires an initial state and a rule literal");

        const rules = syntax.item(arguments, 1);
        const rule_value = syntax.value(rules);

        if (rule_value != .object) return self.reporter.fail(.type_mismatch, rules.span, "loop rules must be an inline literal");

        const fields = rule_value.object;
        var condition: ?@TypeOf(syntax_expression) = null;
        var step: ?@TypeOf(syntax_expression) = null;
        var output: ?@TypeOf(syntax_expression) = null;
        var postcondition = false;

        for (0..fields.len) |index| {
            const field = syntax.item(fields, index);

            if (field.spread) return self.reporter.fail(.type_mismatch, field.value.span, "loop rules cannot use spread");

            if (std.mem.eql(u8, field.name.text, "while")) {
                if (condition != null) return self.reporter.fail(.name, field.name.span, "duplicate loop condition");

                condition = field.value;
            } else if (std.mem.eql(u8, field.name.text, "next") or std.mem.eql(u8, field.name.text, "do")) {
                if (step != null) return self.reporter.fail(.name, field.name.span, "loop requires exactly one next or do step");

                step = field.value;
                postcondition = std.mem.eql(u8, field.name.text, "do");
            } else if (std.mem.eql(u8, field.name.text, "return")) {
                if (output != null) return self.reporter.fail(.name, field.name.span, "duplicate loop return");
                if (step == null) return self.reporter.fail(.name, field.name.span, "loop return must follow next or do");

                output = field.value;
            } else return self.reporter.fail(.name, field.name.span, "unknown loop rule; expected while, next or do, and optional return");
        }

        if (condition == null or step == null) return self.reporter.fail(.type_mismatch, rules.span, "loop requires while and exactly one next or do step");

        const initial_value = try self.expression(syntax.item(arguments, 0), if (output != null) null else AnalyzerOwner.Aggregates.payload(self, expected));
        const type_id = self.node(initial_value).type_id;

        if (type_id == Types.scalarId(.void)) return self.reporter.fail(.type_mismatch, syntax.item(arguments, 0).span, "loop state cannot be void");

        var predicate = try callback(self, condition.?, type_id, false, Types.scalarId(.bool));
        var next = try callback(self, step.?, type_id, true, null);
        var selected = if (output) |source| try callback(self, source, type_id, false, expected) else null;
        const builder = Builder{ .analyzer = self, .span = syntax_expression.span };
        var shared: std.ArrayList(Captures.Binding) = .empty;

        for ([_][]const Captures.Binding{ predicate.captures, next.captures, if (selected) |item| item.captures else &.{} }) |bindings| {
            for (bindings) |binding| {
                for (shared.items) |present| {
                    if (present.source == binding.source and self.node(present.value).type_id == self.node(binding.value).type_id) break;
                } else try shared.append(self.allocator, binding);
            }
        }

        const lexical = if (shared.items.len != 0) lexical: {
            const values = try self.allocator.alloc(ir.ExprId, shared.items.len);

            for (values, shared.items) |*value, binding| value.* = binding.value;

            const environment = if (values.len == 1) values[0] else try builder.tuple(values);

            break :lexical .{ .value = environment, .saved = try save(self, environment, "loop_scope") };
        } else null;

        const saved_initial = if (lexical != null) try save(self, initial_value, "loop_initial") else null;

        if (lexical) |scope| {
            predicate.body = try bindScope(self, builder, predicate, shared.items, scope.saved.reference);
            next.body = try bindScope(self, builder, next, shared.items, scope.saved.reference);

            if (selected) |*item| item.body = try bindScope(self, builder, item.*, shared.items, scope.saved.reference);
        }

        const result = try self.append(.{ .span = syntax_expression.span, .type_id = type_id, .value = .{ .iteration = .{
            .initial = if (saved_initial) |saved| saved.reference else initial_value,
            .condition_parameter = predicate.parameter,
            .parameter = next.parameter,
            .environment_symbol = if (lexical) |scope| scope.saved.symbol else null,
            .condition = predicate.body,
            .body = next.body,
            .postcondition = postcondition,
        } } });

        const projected = if (selected) |projection| try self.append(.{
            .span = syntax_expression.span,
            .type_id = self.node(projection.body).type_id,
            .value = .{ .scope = .{
                .bindings = try self.allocator.dupe(ir.ScopeBinding, &.{.{ .symbol = projection.parameter, .value = result }}),
                .result = projection.body,
            } },
        }) else result;

        if (lexical) |scope| return builder.expression(self.node(projected).type_id, .{ .scope = .{
            .bindings = try self.allocator.dupe(ir.ScopeBinding, &.{ .{ .symbol = saved_initial.?.symbol, .value = initial_value }, .{ .symbol = scope.saved.symbol, .value = scope.value, .borrow = true } }),
            .result = projected,
        } });

        return projected;
    }

    const Callback = struct { parameter: ir.SymbolId, body: ir.ExprId, captures: []const Captures.Binding };
    const Saved = struct { symbol: ir.SymbolId, reference: ir.ExprId };

    fn save(self: *AnalyzerOwner, value: ir.ExprId, name: []const u8) zx.Error!Saved {
        const row = self.node(value);
        const symbol: ir.SymbolId = @fromBackingInt(@intCast(self.symbols.count()));

        try self.symbols.append(self.allocator, .{ .name = name, .type_id = row.type_id, .span = row.span });

        return .{ .symbol = symbol, .reference = try self.append(.{ .span = row.span, .type_id = row.type_id, .value = .{ .reference = symbol } }) };
    }
    fn callback(self: *AnalyzerOwner, source: anytype, type_id: ir.TypeId, updating: bool, expected: ?ir.TypeId) zx.Error!Callback {
        const message = "loop callbacks require one inline state parameter";

        if (syntax.value(source) != .lambda) return self.reporter.fail(.type_mismatch, source.span, message);

        const lambda = syntax.value(source).lambda;

        if (lambda.parameters.len != 1) return self.reporter.fail(.type_mismatch, source.span, message);
        if (updating and syntax.value(lambda.body) != .state_block) return self.reporter.fail(.type_mismatch, lambda.body.span, "loop next and do require a state update block");

        const start = self.active.items.len;
        const floor = self.scope_floor;
        const captures = self.collection_captures;
        var lexical = Captures{ .start = start, .floor = floor, .parent = captures };

        self.collection_captures = &lexical;
        self.scope_floor = start;
        self.lambda_depth += 1;

        defer {
            self.active.shrinkRetainingCapacity(start);

            self.scope_floor = floor;
            self.collection_captures = captures;
            self.lambda_depth -= 1;
        }

        const parameter = try self.bind(syntax.item(lambda.parameters, 0), type_id, start);

        self.symbols.ownership.items[@backingInt(parameter)] = .Borrowed;

        const body = if (updating)
            try IterationBlock.analyze(self, syntax.value(lambda.body).state_block, parameter)
        else
            try self.expression(lambda.body, expected);

        return .{ .parameter = parameter, .captures = lexical.bindings.items, .body = body };
    }

    fn bindScope(self: *AnalyzerOwner, builder: Builder, callback_value: Callback, shared: []const Captures.Binding, context: ir.ExprId) zx.Error!ir.ExprId {
        if (callback_value.captures.len == 0) return callback_value.body;

        const bindings = try self.allocator.alloc(ir.ScopeBinding, callback_value.captures.len);

        for (bindings, callback_value.captures) |*binding, capture| {
            for (shared, 0..) |source, index| {
                if (source.source != capture.source or self.node(source.value).type_id != self.node(capture.value).type_id) continue;

                binding.* = .{
                    .symbol = capture.target,
                    .value = if (shared.len == 1) context else try builder.expression(self.node(capture.value).type_id, .{ .tuple_field = .{ .target = context, .index = @intCast(index) } }),
                    .borrow = true,
                };

                break;
            } else unreachable;
        }

        return builder.expression(self.node(callback_value.body).type_id, .{ .scope = .{ .bindings = bindings, .result = callback_value.body } });
    }
};
