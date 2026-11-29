const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const expressions = @import("seed_expression_rules.zig");
const native_modules = @import("seed_native_modules.zig");

pub fn validate(allocator: std.mem.Allocator, program: ir.Program, verified: usize) std.mem.Allocator.Error!?zx.Diagnostic {
    if (program.version != zx.ir_version or !program.functions.validStructure() or !@import("seed_type_rules.zig").validate(program.types)) return invalid();
    if (!@import("../analysis/constants/input.zig").nativeValid(program.types, program.constant_exports)) return invalid();
    if (!try bodyStructure(allocator, program) or !SeedContracts.tables(program.contracts)) return invalid();

    for (verified..program.functions.count()) |item_row| {
        const item = program.functions.at(item_row);

        if (!try bodyStructure(allocator, item) or !SeedContracts.tables(item.contracts)) return invalid();
    }

    if (!native_modules.validate(program)) return invalid();
    if (!try function(allocator, program)) return invalid();

    for (verified..program.functions.count()) |function_index| {
        const item = program.functions.at(function_index);

        if (!item.symbols.validStructure()) return invalid();

        for (0..item.expressions.count()) |expression_index| {
            const expression = item.expressions.at(expression_index);

            if (expression.value == .call and @backingInt(expression.value.call.function) > function_index) return invalid();
        }

        if (item.external) |external| {
            if (item.stores.count() != 0 or item.store_mode != .transaction or item.contracts.count() != 0 or item.output_ownership != .borrowed) return invalid();
            if (@backingInt(external.module) >= program.native_modules.count() or external.member.len == 0 or item.symbols.count() != 0 or item.expressions.count() != 0 or item.body.root != null or @backingInt(item.input_type) >= program.types.count() or @backingInt(item.output_type) >= program.types.count()) return invalid();

            for (external.member) |part| {
                if (part.len == 0 or std.mem.indexOfScalar(u8, part, 0) != null or !std.unicode.utf8ValidateSlice(part)) return invalid();
            }

            if (!native_modules.validateExport(program, function_index)) return invalid();
            if (program.typeOf(item.input_type) == .task or program.typeOf(item.output_type) == .task) return invalid();
            if (try ir.containsNativeReference(allocator, program.types, item.output_type) and !(try ir.containsNativeReference(allocator, program.types, item.input_type))) return invalid();
            if (external.concurrent and (try ir.containsNativeReference(allocator, program.types, item.input_type) or try ir.containsNativeReference(allocator, program.types, item.output_type))) return invalid();
            if (external.expand_tuple and program.typeOf(item.input_type) != .tuple) return invalid();

            if (external.input) |shape| {
                if (!SeedNativeType.validate(program, external.module, item.input_type, shape, 0)) return invalid();
            }

            continue;
        }

        var child = program;
        child.file_name = item.file_name;
        child.input_type = item.input_type;
        child.output_type = item.output_type;
        child.output_ownership = item.output_ownership;
        child.symbols = item.symbols;
        child.expressions = item.expressions;
        child.body = item.body;
        child.type_only = false;
        child.stores = item.stores;
        child.store_mode = item.store_mode;
        child.contracts = item.contracts;

        if (!try function(allocator, child)) return invalid();
    }

    for (program.exports, 0..) |item, index| {
        if (@backingInt(item.type_id) >= program.types.count() or item.name.len == 0) return invalid();
        if (program.typeOf(item.type_id) == .task) return invalid();

        for (program.exports[0..index]) |previous| {
            if (std.mem.eql(u8, item.name, previous.name)) return invalid();
        }
    }

    if (!try validateErrorContracts(allocator, program, verified)) return invalid();

    return null;
}

fn bodyStructure(allocator: std.mem.Allocator, value: anytype) std.mem.Allocator.Error!bool {
    return value.stores.validStructure() and
        try value.body.validStructure(allocator) and

        value.expressions.validStructure() and
        value.symbols.validStructure();
}

fn function(allocator: std.mem.Allocator, program: ir.Program) std.mem.Allocator.Error!bool {
    if (!program.symbols.validStructure()) return false;
    if (!try @import("seed_stores.zig").validate(allocator, program)) return false;
    if (@backingInt(program.input_type) >= program.types.count() or @backingInt(program.output_type) >= program.types.count()) return false;
    if (program.type_only) return @backingInt(program.input_type) == 0 and @backingInt(program.output_type) == 0 and program.symbols.count() == 0 and program.expressions.count() == 0 and program.body.root == null and program.contracts.count() == 0;
    if (!SeedContracts.validate(program)) return false;
    if (program.symbols.count() == 0 or program.symbols.at(0).type_id != program.input_type) return false;

    for (0..program.symbols.count()) |symbol_index| {
        const symbol = program.symbols.at(symbol_index);

        if (@backingInt(symbol.type_id) >= program.types.count() or symbol.name.len == 0) return false;
    }

    for (0..program.expressions.count()) |index| {
        if (!expressions.validate(program, program.expressions.at(index), index)) return false;
    }

    if (!try SeedScopes.validate(allocator, program)) return false;
    if (!try @import("seed_tasks.zig").validate(allocator, program)) return false;

    var reporter: zx.Reporter = .{};

    const ownership = @import("../ownership/check.zig").analyze(allocator, program, &reporter) catch |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;

        return false;
    };

    if (program.output_ownership != .borrowed and program.output_ownership != ownership) return false;

    return true;
}

fn invalid() zx.Diagnostic {
    return .{ .code = .contract, .span = .{ .start = 0, .end = 0 }, .message = "invalid ZX IR version, structure, types or bindings" };
}

fn validateErrorContracts(allocator: std.mem.Allocator, program: ir.Program, verified: usize) std.mem.Allocator.Error!bool {
    if (!try expressionErrorContracts(allocator, program, program.expressions)) return false;

    for (verified..program.functions.count()) |function_row| {
        const item = program.functions.at(function_row);

        if (!try expressionErrorContracts(allocator, program, item.expressions)) return false;
    }

    return true;
}

fn expressionErrorContracts(allocator: std.mem.Allocator, program: ir.Program, values: ir.ExpressionTable) std.mem.Allocator.Error!bool {
    for (0..values.count()) |index| {
        const value = values.at(index);

        if (value.value != .capture and value.value != .task) continue;

        const members = try zx.error_effects.expression(allocator, program.types, program.functions, values, if (value.value == .task) value.value.task.body else value.value.capture) orelse return false;

        defer allocator.free(members);

        const errors = if (value.value == .task) program.typeOf(program.typeOf(value.type_id).task.errors).error_set else program.typeOf(program.typeOf(program.typeOf(value.type_id).tuple.at(0)).optional).error_set;

        if (members.len != errors.len) return false;

        for (members, errors) |actual, declared| {
            if (!std.mem.eql(u8, actual, declared)) return false;
        }
    }

    return true;
}

const SeedContracts = struct {
    const Types = @import("../analysis/types.zig");

    pub fn validate(program: ir.Program) bool {
        if (!program.contracts.validStructure()) return false;

        var has_ensures = false;

        for (0..program.contracts.count()) |contract_index| {
            const contract = program.contracts.at(contract_index);

            if (!contract.symbols.validStructure() or !contract.expressions.validStructure()) return false;
            if (contract.kind == .requires and has_ensures) return false;

            has_ensures = has_ensures or contract.kind == .ensures;

            const parameter_count: usize = if (contract.kind == .requires) 1 else 2;

            if (contract.symbols.count() != parameter_count or @backingInt(contract.predicate) >= contract.expressions.count()) return false;
            if (!std.mem.eql(u8, contract.symbols.at(0).name, "in") or contract.symbols.at(0).type_id != program.input_type) return false;
            if (parameter_count == 2 and (!std.mem.eql(u8, contract.symbols.at(1).name, "out") or contract.symbols.at(1).type_id != program.output_type)) return false;
            if (contract.expressions.at(@backingInt(contract.predicate)).type_id != Types.scalarId(.bool)) return false;

            var view = program;

            view.symbols = contract.symbols;
            view.expressions = contract.expressions;
            view.stores = .{};
            view.functions = .{};

            for (0..contract.expressions.count()) |index| {
                const expression = contract.expressions.at(index);

                switch (expression.value) {
                    .call, .store_get, .list_operation, .transform, .scope, .iteration, .list_update, .capture, .optional_value, .task, .await_task, .cancel_task, .parallel => return false,
                    else => {},
                }

                if (!@import("seed_expression_rules.zig").validate(view, view.expressions.at(index), index)) return false;
            }
        }

        return true;
    }
    pub fn tables(contracts: ir.ContractTable) bool {
        if (!contracts.validStructure()) return false;

        for (0..contracts.count()) |index| {
            const contract = contracts.at(index);

            if (!contract.expressions.validStructure() or !contract.symbols.validStructure()) return false;
        }

        return true;
    }
};

const SeedNativeType = struct {
    pub fn validate(program: ir.Program, module_id: ir.NativeModuleId, type_id: ir.TypeId, shape: ir.NativeType, depth: usize) bool {
        var position: usize = 0;

        return visit(program, module_id, type_id, shape.names, &position, depth) and position == shape.names.len;
    }
    fn visit(program: ir.Program, module_id: ir.NativeModuleId, type_id: ir.TypeId, names: []const ?[]const u8, position: *usize, depth: usize) bool {
        if (depth >= 256 or position.* == names.len) return false;

        const name = names[position.*];

        position.* += 1;

        if (name) |text| {
            var found = false;
            const bindings = program.native_modules.at(@backingInt(module_id)).types;

            for (0..bindings.count()) |index| {
                const binding = bindings.at(index);

                if (binding.type_id == type_id and std.mem.eql(u8, binding.name, text)) found = true;
            }

            if (!found) return false;
        }

        return switch (program.typeOf(type_id)) {
            .task => false,
            .native_reference => name != null,
            .scalar, .enumeration, .error_set => true,
            .optional, .list => |child| visit(program, module_id, child, names, position, depth + 1),
            .tuple => |children| blk: {
                for (0..children.len) |index| {
                    if (!visit(program, module_id, children.at(index), names, position, depth + 1)) break :blk false;
                }

                break :blk true;
            },
            .object => |fields| blk: {
                for (0..fields.len) |index| {
                    if (!visit(program, module_id, fields.at(index).type_id, names, position, depth + 1)) break :blk false;
                }

                break :blk true;
            },
        };
    }
};

pub const SeedScopes = struct {
    const Types = @import("../analysis/types.zig");
    const Analyzer = @import("../analysis/analyzer.zig");
    const Self = @This();
    allocator: std.mem.Allocator,
    program: ir.Program,
    active: []bool,
    declared: []bool,
    declaration_owner: []?ir.ExprId,
    pure_functions: ?[]const bool = null,
    callback_depth: usize = 0,
    pure_callback_depth: usize = 0,
    task_depth: usize = 0,
    refinement: zx.Refinement = .{},
    pub fn validate(allocator: std.mem.Allocator, program: ir.Program) std.mem.Allocator.Error!bool {
        const active = try allocator.alloc(bool, program.symbols.count());

        defer allocator.free(active);

        const declared = try allocator.alloc(bool, program.symbols.count());

        defer allocator.free(declared);

        const declaration_owner = try allocator.alloc(?ir.ExprId, program.symbols.count());

        defer allocator.free(declaration_owner);
        @memset(active, false);
        @memset(declared, false);
        @memset(declaration_owner, null);

        active[0] = true;
        declared[0] = true;
        var self = Self{ .allocator = allocator, .program = program, .active = active, .declared = declared, .declaration_owner = declaration_owner };

        defer if (self.pure_functions) |pure| allocator.free(pure);
        defer self.refinement.deinit(allocator);

        if (!try self.block(program.body.block(), 0)) return false;

        for (declared) |item| if (!item) {
            return false;
        };

        return program.output_type == Types.scalarId(.void) or Analyzer.returns(program.body.block());
    }
    fn declare(self: *Self, symbol: ir.SymbolId, type_id: ir.TypeId) bool {
        const index = @backingInt(symbol);

        if (index >= self.active.len or self.declared[index] or self.program.symbols.at(index).type_id != type_id or type_id == Types.scalarId(.void)) return false;

        self.declared[index] = true;
        self.active[index] = true;

        return true;
    }
    fn block(self: *Self, statements: ir.Block, depth: usize) std.mem.Allocator.Error!bool {
        if (depth > 256) return false;

        const facts = self.refinement.mark();

        defer self.refinement.restore(facts);

        const saved = try self.allocator.dupe(bool, self.active);

        defer self.allocator.free(saved);
        defer @memcpy(self.active, saved);

        for (0..statements.len) |index| {
            const statement = statements.at(index);

            if (Analyzer.returns(statements.prefix(index))) return false;

            switch (statement) {
                .evaluate => |id| if (!try self.expression(id, 0)) return false,
                .constant => |binding| {
                    if (!try self.expression(binding.value, 0) or !self.declare(binding.symbol, self.program.expression(binding.value).type_id)) return false;
                    if (self.program.expression(binding.value).type_id == Types.scalarId(.bool)) try self.refinement.alias(self.allocator, binding.symbol, binding.value);
                },
                .parallel => |invocations| {
                    if (invocations.len == 0) return false;
                    if (self.pure_functions == null) self.pure_functions = try @import("seed_parallel.zig").functions(self.allocator, self.program);

                    for (0..invocations.len) |invocation_index| {
                        const invocation = invocations.at(invocation_index);

                        if (!try self.expression(invocation.value, 0)) return false;

                        const value = self.program.expression(invocation.value).value;

                        if (value != .call or !self.pure_functions.?[@backingInt(value.call.function)]) return false;
                    }

                    for (0..invocations.len) |invocation_index| {
                        const invocation = invocations.at(invocation_index);

                        if (invocation.symbol) |symbol| if (!self.declare(symbol, self.program.expression(invocation.value).type_id)) return false;
                    }
                },
                .destructure => |binding| {
                    if (!try self.expression(binding.value, 0)) return false;

                    const target = self.program.typeOf(self.program.expression(binding.value).type_id);

                    if (target != .tuple or target.tuple.len != binding.symbols.len) return false;

                    for (0..binding.symbols.len, 0..target.tuple.len) |symbol_index, view_index| {
                        const symbol = binding.symbols.at(symbol_index);
                        const type_id = target.tuple.at(view_index);

                        if (symbol) |id| if (!self.declare(id, type_id)) {
                            return false;
                        };
                    }

                    if (binding.symbols.len == 2) try self.refinement.bind(self.allocator, self.program.expression(binding.value), &.{ binding.symbols.at(0), binding.symbols.at(1) });
                },
                .result => |value| {
                    if (value) |id| {
                        if (!try self.expression(id, 0) or self.program.expression(id).type_id != self.program.output_type) return false;
                    } else if (self.program.output_type != Types.scalarId(.void)) return false;
                },
                .branch => |branch| {
                    if (!try self.expression(branch.condition, 0) or self.program.expression(branch.condition).type_id != Types.scalarId(.bool)) return false;

                    const before = self.refinement.mark();

                    try self.refinement.assume(self.allocator, self.program.expressions, branch.condition, true);

                    if (!try self.block(branch.yes, depth + 1)) return false;

                    self.refinement.restore(before);
                    try self.refinement.assume(self.allocator, self.program.expressions, branch.condition, false);
                    if (!try self.block(branch.no, depth + 1)) return false;

                    self.refinement.restore(before);
                    if (Analyzer.returns(branch.yes)) try self.refinement.assume(self.allocator, self.program.expressions, branch.condition, false);
                    if (Analyzer.returns(branch.no)) try self.refinement.assume(self.allocator, self.program.expressions, branch.condition, true);
                },
                .switch_stmt => |selection| {
                    if (!try self.expression(selection.subject, 0) or !self.switchCases(selection)) return false;

                    for (0..selection.cases.len) |case_index| {
                        const case = selection.cases.at(case_index);

                        if (case.value) |id| if (!try self.expression(id, 0)) {
                            return false;
                        };

                        const before = self.refinement.mark();

                        if (switchTruth(self.program, selection, case.value)) |truth| try self.refinement.assume(self.allocator, self.program.expressions, selection.subject, truth);
                        if (!try self.block(case.body, depth + 1)) return false;

                        self.refinement.restore(before);
                    }
                },
                .store_set => |setter| {
                    if (self.program.store_mode != .transaction or setter.slot >= self.program.stores.count() or !self.program.stores.at(setter.slot).writable or !try self.expression(setter.value, 0) or self.program.expression(setter.value).type_id != self.program.stores.at(setter.slot).type_id) return false;
                },
            }
        }

        return true;
    }
    fn expression(self: *Self, id: ir.ExprId, depth: usize) std.mem.Allocator.Error!bool {
        if (@backingInt(id) >= self.program.expressions.count() or depth > 256) return false;

        return switch (self.program.expression(id).value) {
            .store_get => self.callback_depth == 0 and self.task_depth == 0,
            .list_update => |update| try self.expression(update.target, depth + 1) and try self.expression(update.index, depth + 1) and try self.expression(update.value, depth + 1),
            .iteration => |iteration| blk: {
                if (!try self.expression(iteration.initial, depth + 1)) break :blk false;

                if (iteration.environment_symbol) |symbol| {
                    const environment = @backingInt(symbol);

                    if (environment >= self.active.len or !self.active[environment]) break :blk false;
                }

                const saved = try self.allocator.dupe(bool, self.active);

                defer self.allocator.free(saved);
                defer @memcpy(self.active, saved);

                self.callback_depth += 1;
                defer self.callback_depth -= 1;
                const parameters = [_]ir.SymbolId{ iteration.condition_parameter, iteration.parameter };
                const callbacks = [_]ir.ExprId{ iteration.condition, iteration.body };

                for (parameters, callbacks, 0..) |parameter, callback, step| {
                    const pure = step == 0 or self.program.store_mode == .transaction;

                    if (pure) self.pure_callback_depth += 1;

                    defer if (pure) {
                        self.pure_callback_depth -= 1;
                    };

                    @memset(self.active, false);

                    if (iteration.environment_symbol) |symbol| self.active[@backingInt(symbol)] = true;

                    const index = @backingInt(parameter);

                    if (index >= self.active.len or (self.declared[index] and self.declaration_owner[index] != id)) break :blk false;

                    self.declared[index] = true;
                    self.active[index] = true;
                    self.declaration_owner[index] = id;

                    if (!try self.expression(callback, depth + 1)) break :blk false;
                }

                break :blk true;
            },
            .scope => |scope| blk: {
                const facts = self.refinement.mark();

                defer self.refinement.restore(facts);

                try self.refinement.scope(self.allocator, self.program.expressions, scope.bindings);

                const saved = try self.allocator.dupe(bool, self.active);

                defer self.allocator.free(saved);
                defer @memcpy(self.active, saved);

                for (0..scope.bindings.len) |record_index| {
                    const binding = scope.bindings.at(record_index);

                    if (!try self.expression(binding.value, depth + 1)) break :blk false;

                    if (binding.symbol) |symbol| {
                        const index = @backingInt(symbol);

                        if (index >= self.active.len or self.active[index]) break :blk false;
                        if (self.declared[index] and self.declaration_owner[index] != id) break :blk false;
                        if (self.program.symbols.at(index).type_id == Types.scalarId(.void)) break :blk false;

                        self.declared[index] = true;
                        self.active[index] = true;
                        self.declaration_owner[index] = id;

                        if (self.program.expression(binding.value).type_id == Types.scalarId(.bool)) try self.refinement.alias(self.allocator, symbol, binding.value);
                    }
                }

                break :blk try self.expression(scope.result, depth + 1);
            },
            .reference => |symbol| self.active[@backingInt(symbol)],
            .field, .tuple_field => |field| self.expression(field.target, depth + 1),
            .index => |item| try self.expression(item.target, depth + 1) and try self.expression(item.index, depth + 1),
            .length, .some => |child| self.expression(child, depth + 1),
            .capture => |child| self.expression(child, depth + 1),
            .await_task, .cancel_task => |child| self.expression(child, depth + 1),
            .task => |task| blk: {
                const saved = try self.allocator.dupe(bool, self.active);

                defer self.allocator.free(saved);
                defer @memcpy(self.active, saved);
                @memset(self.active, false);

                for (task.captures) |symbol| {
                    if (!saved[@backingInt(symbol)]) break :blk false;

                    self.active[@backingInt(symbol)] = true;
                }

                self.task_depth += 1;
                defer self.task_depth -= 1;

                break :blk try self.expression(task.body, depth + 1);
            },
            .parallel => |branches| blk: {
                for (0..branches.len) |record_index| {
                    const branch = branches.at(record_index);

                    if (!try self.expression(branch.task, depth + 1)) break :blk false;
                }

                break :blk true;
            },
            .optional_value => |child| blk: {
                break :blk self.refinement.containsValue(self.program.expressions, child) and try self.expression(child, depth + 1);
            },
            .unary => |unary| self.expression(unary.operand, depth + 1),
            .binary => |binary| blk: {
                if (!try self.expression(binary.left, depth + 1)) break :blk false;

                const facts = self.refinement.mark();

                defer self.refinement.restore(facts);

                if (binary.operator == .logical_and or binary.operator == .logical_or) try self.refinement.assume(self.allocator, self.program.expressions, binary.left, binary.operator == .logical_and);

                break :blk try self.expression(binary.right, depth + 1);
            },
            .conditional => |value| blk: {
                if (!try self.expression(value.condition, depth + 1)) break :blk false;

                const facts = self.refinement.mark();

                defer self.refinement.restore(facts);

                try self.refinement.assume(self.allocator, self.program.expressions, value.condition, true);
                if (!try self.expression(value.yes, depth + 1)) break :blk false;

                self.refinement.restore(facts);

                try self.refinement.assume(self.allocator, self.program.expressions, value.condition, false);

                break :blk try self.expression(value.no, depth + 1);
            },
            .match_expr => |selection| blk: {
                if (selection.subject) |subject| if (!try self.expression(subject, depth + 1)) {
                    break :blk false;
                };

                for (0..selection.arms.len) |record_index| {
                    const arm = selection.arms.at(record_index);

                    if (!try self.expression(arm.condition, depth + 1) or !try self.expression(arm.result, depth + 1)) break :blk false;
                }

                break :blk try self.expression(selection.fallback, depth + 1);
            },
            .list, .tuple, .template => |items| self.sequence(items, depth + 1),
            .object => |object| blk: {
                if (!try self.sequence(object.evaluation, depth + 1)) break :blk false;

                for (0..object.fields.len) |record_index| {
                    const field = object.fields.at(record_index);

                    if (!try self.expression(field.value, depth + 1)) {
                        break :blk false;
                    }
                }

                break :blk true;
            },
            .call => |call| (self.pure_callback_depth == 0 or call.stores.len == 0) and (self.task_depth == 0 or try @import("seed_tasks.zig").callSafe(self.allocator, self.program.functions, call.function)) and try self.expression(call.argument, depth + 1),
            .list_operation => |operation| try self.expression(operation.target, depth + 1) and try self.sequence(operation.arguments, depth + 1),
            .transform => |transform| blk: {
                if (!try self.expression(transform.target, depth + 1)) break :blk false;

                if (transform.initial) |initial| if (!try self.expression(initial, depth + 1)) {
                    break :blk false;
                };

                const saved = try self.allocator.dupe(bool, self.active);

                defer self.allocator.free(saved);
                defer @memcpy(self.active, saved);
                @memset(self.active, false);

                self.callback_depth += 1;
                defer self.callback_depth -= 1;
                self.pure_callback_depth += 1;
                defer self.pure_callback_depth -= 1;

                for (transform.parameters) |symbol| {
                    const index = @backingInt(symbol);

                    if (self.active[index]) break :blk false;
                    if (self.declared[index] and self.declaration_owner[index] != id) break :blk false;

                    self.declared[index] = true;
                    self.active[index] = true;
                    self.declaration_owner[index] = id;
                }

                break :blk try self.expression(transform.body, depth + 1);
            },
            else => true,
        };
    }
    fn sequence(self: *Self, items: []const ir.ExprId, depth: usize) std.mem.Allocator.Error!bool {
        for (items) |item| if (!try self.expression(item, depth)) {
            return false;
        };

        return true;
    }
    fn switchCases(self: *Self, selection: @FieldType(ir.StatementRow, "switch_stmt")) bool {
        const type_id = self.program.expression(selection.subject).type_id;
        const target = self.program.typeOf(type_id);

        if (target != .enumeration and target != .error_set and !Types.isInteger(type_id) and type_id != Types.scalarId(.bool) and type_id != Types.scalarId(.string)) return false;

        var has_default = false;

        for (0..selection.cases.len) |index| {
            const case = selection.cases.at(index);

            if (case.value) |id| {
                if (@backingInt(id) >= self.program.expressions.count() or self.program.expression(id).type_id != type_id) return false;

                const value = self.program.expression(id).value;

                switch (value) {
                    .integer, .negative_integer, .string, .boolean, .enum_value, .error_value => {},
                    else => return false,
                }

                for (0..index) |previous_index| {
                    const previous = selection.cases.at(previous_index);

                    if (previous.value) |previous_id| if (same(value, self.program.expression(previous_id).value)) {
                        return false;
                    };
                }
            } else {
                if (has_default) return false;

                has_default = true;
            }
        }

        const exhaustive = has_default or (target == .enumeration and selection.cases.len == target.enumeration.members.len) or (target == .error_set and selection.cases.len == target.error_set.len) or (type_id == Types.scalarId(.bool) and selection.cases.len == 2);

        return selection.exhaustive == exhaustive;
    }

    fn same(left: @FieldType(ir.ExpressionRow, "value"), right: @FieldType(ir.ExpressionRow, "value")) bool {
        if (std.meta.activeTag(left) != std.meta.activeTag(right)) {
            return (left == .integer and left.integer == 0 and right == .negative_integer and right.negative_integer == 0) or (right == .integer and right.integer == 0 and left == .negative_integer and left.negative_integer == 0);
        }

        return switch (left) {
            .integer => |value| value == right.integer,
            .negative_integer => |value| value == right.negative_integer,
            .boolean => |value| value == right.boolean,
            .string => |value| std.mem.eql(u8, value, right.string),
            .enum_value => |value| value == right.enum_value,
            .error_value => |value| value == right.error_value,
            else => false,
        };
    }

    fn switchTruth(program: ir.Program, selection: @FieldType(ir.StatementRow, "switch_stmt"), value: ?ir.ExprId) ?bool {
        if (program.expression(selection.subject).type_id != Types.scalarId(.bool)) return null;

        if (value) |id| {
            const expression_value = program.expression(id).value;

            return if (expression_value == .boolean) expression_value.boolean else null;
        }

        var yes = false;
        var no = false;

        for (0..selection.cases.len) |index| {
            const id = selection.cases.at(index).value orelse continue;
            const expression_value = program.expression(id).value;

            if (expression_value != .boolean) return null;

            const truth = expression_value.boolean;
            yes = yes or truth;
            no = no or !truth;
        }

        return if (yes != no) !yes else null;
    }
};
