const std = @import("std");
const compiler = @import("compiler");
const rx = @import("rx");
const analysis = @import("rx_analysis");
const ir = compiler.ir;

pub fn main(init: std.process.Init) !void {
    const allocator = init.arena.allocator();
    const args = try init.minimal.args.toSlice(allocator);
    const module_paths = [_][]const u8{ "main.rx", "bridge.rx", "step.rx", "sparse_main.rx", "sparse_bridge.rx", "sparse_step.rx", "batch_main.rx" };
    const store_paths = [_][]const u8{ "left.store.rx", "right.store.rx", "batch_state.store.rx" };
    const source_paths = [_][]const u8{ "advance.zx", "snapshot.zx", "after.zx", "candidates.zx", "should_scan.zx", "borrowed_tail.zx", "sparse_write.zx", "sparse_append.zx", "sparse_read.zx", "batch_model.zx", "batch_snapshot.zx", "batch_seed.zx", "batch_edit.zx", "batch_buffered.zx" };

    var parsed: [module_paths.len + store_paths.len]rx.XmlResult = undefined;
    var initialized: usize = 0;

    defer for (parsed[0..initialized]) |*document| document.deinit();

    inline for (module_paths ++ store_paths, 0..) |path, index| {
        const document = &parsed[index];
        document.* = try rx.parseXml(allocator, @embedFile("fixtures/" ++ path));
        initialized += 1;

        if (document.value != .node) return error.InvalidXml;
    }

    var modules: [module_paths.len]rx.ModuleSource = undefined;
    var stores: [store_paths.len]rx.ModuleSource = undefined;
    var sources: [source_paths.len]std.meta.Elem(@FieldType(analysis.project.Options, "sources")) = undefined;

    for (&modules, module_paths, parsed[0..module_paths.len]) |*module, path, document| {
        module.* = .{ .path = path, .node = document.value.node };
    }

    for (&stores, store_paths, parsed[module_paths.len..]) |*store, path, document| {
        store.* = .{ .path = path, .node = document.value.node };
    }

    inline for (source_paths, 0..) |path, index| {
        sources[index] = .{ .path = path, .source = @embedFile("fixtures/" ++ path) };
    }

    const entry = if (args.len <= 2)
        "main.rx"

    else if (std.mem.eql(u8, args[2], "batch"))
        "batch_main.rx"
    else
        "sparse_main.rx";

    var result = try analysis.project.infer(allocator, .{ .entry = entry, .modules = &modules, .stores = &stores, .sources = &sources });

    defer result.deinit();

    if (result.value == .diagnostic) {
        const issue = result.value.diagnostic;

        std.debug.print("{s}:{d}:{d}: {s}: {s}\n", .{ issue.path, issue.location.line, issue.location.column, issue.code, issue.message });

        return error.InvalidContract;
    }

    const contract = result.value.contract;

    if (try compiler.validateIr(allocator, contract.program) != null) return error.InvalidIr;
    if (args.len <= 2) try checkLoop(contract.program);
    try @import("emit_state").write(init, contract, args[1]);
}

fn checkLoop(program: ir.Program) !void {
    const expressions = program.expressions;

    for (0..expressions.count()) |index| {
        const expression = expressions.at(index);

        if (expression.value != .iteration) continue;

        const body = program.expression(expression.value.iteration.body).value.scope;
        const call = program.expression(body.bindings.at(0).value).value.call;
        const bridge = try checkMapping(program.functions, program.stores, call);

        for (0..bridge.expressions.count()) |row| {
            const step = bridge.expressions.at(row);

            if (step.value == .call) {
                const target = try checkMapping(program.functions, bridge.stores, step.value.call);

                try checkPredicate(program.functions, target);

                return;
            }
        }

        return error.MissingBridgeCall;
    }

    return error.MissingLoop;
}

fn checkPredicate(functions: ir.FunctionTable, step: ir.Function) !void {
    const steps = step.expressions;

    for (steps.kinds, steps.lhs) |kind, first| {
        if (kind != .Call) continue;

        const callee = functions.at(steps.extra[first]);

        if (callee.stores.count() == 0) continue;

        const expressions = callee.expressions;

        for (0..expressions.count()) |row| {
            const loop = expressions.at(row);

            if (loop.value != .iteration) continue;

            const condition = expressions.at(@backingInt(loop.value.iteration.condition));

            const predicate_call = if (condition.value == .scope)
                expressions.at(@backingInt(condition.value.scope.result))
            else
                condition;

            if (predicate_call.value != .call or predicate_call.value.call.stores.len != 0) continue;

            const predicate = functions.at(@backingInt(predicate_call.value.call.function));

            if (@backingInt(predicate.output_type) == @backingInt(ir.Scalar.bool)) return;
        }
    }

    return error.MissingHelperPredicate;
}

fn checkMapping(functions: ir.FunctionTable, caller: ir.StoreTable, call: @FieldType(@FieldType(ir.ExpressionRow, "value"), "call")) !ir.Function {
    const callee = functions.at(@backingInt(call.function));

    if (call.stores.len != 2 or callee.stores.count() != 2) return error.UnexpectedStoreCount;

    var writes_left = false;

    for (call.stores, 0..) |mapped, index| {
        const expected = callee.stores.at(index);
        const actual = caller.at(mapped);

        if (!std.mem.eql(u8, expected.path, actual.path)) return error.IncorrectStoreMapping;

        if (expected.writable) {
            if (!std.mem.eql(u8, expected.path, "$store.left.store.rx:table")) return error.IncorrectWritableStore;

            writes_left = true;
        }
    }

    if (!writes_left) return error.MissingWritableStore;

    return callee;
}
