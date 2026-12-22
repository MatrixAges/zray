const std = @import("std");
const compiler = @import("compiler");
const rx = @import("rx");
const rx_analysis = @import("rx_analysis");

fn compileRxLoop(
    allocator: std.mem.Allocator,
    main_rx: []const u8,
    sources: []const compiler.project.Source,
) !compiler.zig.ModuleBundle {
    var parsed = try rx.parseXml(allocator, main_rx);

    defer parsed.deinit();

    try std.testing.expect(parsed.value == .node);

    var inferred = try rx_analysis.project.infer(allocator, .{
        .entry = "main.rx",
        .modules = &.{
            .{ .path = "main.rx", .node = parsed.value.node },
        },
        .sources = sources,
    });

    defer inferred.deinit();

    if (inferred.value == .diagnostic) {
        std.debug.print("unexpected rx diagnostic: {s}: {s}\n", .{
            inferred.value.diagnostic.path,
            inferred.value.diagnostic.message,
        });

        return error.TestUnexpectedCompileFailure;
    }

    const contract = inferred.value.contract;

    try std.testing.expect(try compiler.validateIr(allocator, contract.program) == null);

    const analysis_view: compiler.AnalysisResult = .{
        .arena = std.heap.ArenaAllocator.init(allocator),
        .value = .{ .ir = contract.program },
        .nominal_types = contract.nominal_types,
    };

    return compiler.zig.emitModules(allocator, &analysis_view);
}

fn findCallThreadBody(bundle: *const compiler.zig.ModuleBundle) ?[]const u8 {
    for (bundle.modules) |mod| {
        if (std.mem.indexOf(u8, mod.source, "fn callThread(")) |start| {
            const tail = mod.source[start..];

            if (std.mem.indexOfPos(u8, tail, 1, "\npub fn ")) |end| {
                return tail[0..end];
            }

            return tail;
        }
    }

    return null;
}

fn runModulesBundleTest(
    allocator: std.mem.Allocator,
    bundle: *const compiler.zig.ModuleBundle,
    runner_code: []const u8,
) !void {
    var tmp = std.testing.tmpDir(.{});

    defer tmp.cleanup();

    const dir_path = try tmp.dir.realPathFileAlloc(std.testing.io, ".", allocator);

    defer allocator.free(dir_path);

    var arg_arena = std.heap.ArenaAllocator.init(allocator);

    defer arg_arena.deinit();

    const scratch = arg_arena.allocator();

    const entry_file = if (std.mem.endsWith(u8, bundle.entry.name, ".zig"))
        bundle.entry.name
    else
        try std.fmt.allocPrint(scratch, "{s}.zig", .{bundle.entry.name});
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "zxc_abi.zig", .data = bundle.types });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = entry_file, .data = bundle.entry.source });

    const ModuleSpec = struct {
        stem: []const u8,
        path: []const u8,
        source: []const u8,
    };

    var mod_specs = try scratch.alloc(ModuleSpec, bundle.modules.len);

    for (bundle.modules, 0..) |mod, i| {
        const stem = if (std.mem.endsWith(u8, mod.name, ".zig"))
            mod.name[0 .. mod.name.len - 4]

        else
            mod.name;

        const file = if (std.mem.endsWith(u8, mod.name, ".zig"))
            mod.name

        else
            try std.fmt.allocPrint(scratch, "{s}.zig", .{stem});
        try tmp.dir.writeFile(std.testing.io, .{ .sub_path = file, .data = mod.source });

        mod_specs[i] = .{
            .stem = stem,
            .path = try std.fs.path.join(scratch, &.{ dir_path, file }),
            .source = mod.source,
        };
    }

    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "runner.zig", .data = runner_code });

    const runner_path = try std.fs.path.join(scratch, &.{ dir_path, "runner.zig" });
    const entry_path = try std.fs.path.join(scratch, &.{ dir_path, entry_file });
    const abi_path = try std.fs.path.join(scratch, &.{ dir_path, "zxc_abi.zig" });
    var argv: std.ArrayList([]const u8) = .empty;
    const root_arg = try std.fmt.allocPrint(scratch, "-Mroot={s}", .{runner_path});
    const app_arg = try std.fmt.allocPrint(scratch, "-Mapplication={s}", .{entry_path});
    const abi_arg = try std.fmt.allocPrint(scratch, "-Mzxc_abi={s}", .{abi_path});

    try argv.appendSlice(scratch, &.{ "zig", "test", "--dep", "application", "--dep", "zxc_abi", root_arg, "--dep", "zxc_abi" });

    for (mod_specs) |spec| {
        if (std.mem.indexOf(u8, bundle.entry.source, spec.stem) != null) {
            try argv.appendSlice(scratch, &.{ "--dep", spec.stem });
        }
    }

    try argv.append(scratch, app_arg);

    for (mod_specs) |spec| {
        try argv.appendSlice(scratch, &.{ "--dep", "zxc_abi" });

        for (mod_specs) |other| {
            if (!std.mem.eql(u8, other.stem, spec.stem) and std.mem.indexOf(u8, spec.source, other.stem) != null) {
                try argv.appendSlice(scratch, &.{ "--dep", other.stem });
            }
        }

        const mod_arg = try std.fmt.allocPrint(scratch, "-M{s}={s}", .{ spec.stem, spec.path });

        try argv.append(scratch, mod_arg);
    }

    try argv.append(scratch, abi_arg);

    const proc = try std.process.run(allocator, std.testing.io, .{
        .argv = argv.items,
        .timeout = .{ .duration = .{ .raw = .fromSeconds(60), .clock = .awake } },
    });

    defer {
        allocator.free(proc.stdout);
        allocator.free(proc.stderr);
    }

    if (proc.term != .exited or proc.term.exited != 0) {
        std.debug.print("emitted runner failed:\n{s}\n{s}\n--- entry ---\n{s}\n--- types ---\n{s}\n", .{
            proc.stdout,
            proc.stderr,
            bundle.entry.source,
            bundle.types,
        });

        return error.ChildProcessFailed;
    }
}

const nested_init_src =
    \\export type Nested = {
    \\    x: u64,
    \\    y: u64,
    \\    z: u64,
    \\    w: u64
    \\}
    \\
    \\export type State = {
    \\    count: u64,
    \\    limit: u64,
    \\    nested: Nested,
    \\    a: u64,
    \\    b: u64,
    \\    c: u64,
    \\    d: u64,
    \\    e: u64,
    \\    f: u64,
    \\    kept: u64[]
    \\}
    \\
    \\export type Input = u64
    \\
    \\export type Output = State
    \\
    \\export default function (in: Input): Output {
    \\    const empty: u64[] = []
    \\
    \\    return {
    \\        count: 0,
    \\        limit: in,
    \\        nested: {
    \\            x: 1,
    \\            y: 2,
    \\            z: 30,
    \\            w: 40
    \\        },
    \\        a: 1,
    \\        b: 2,
    \\        c: 3,
    \\        d: 4,
    \\        e: 5,
    \\        f: 6,
    \\        kept: empty
    \\    }
    \\}
;

const nested_main_rx =
    \\<Module>
    \\    <Type from="init" as="Init" />
    \\
    \\    <Args in={u64} out={Init.State} />
    \\
    \\    <Call fn="init" in={$in} />
    \\
    \\    <Loop on={$in.count < $in.limit}>
    \\        <Call fn="step" />
    \\    </Loop>
    \\
    \\    <Return value={$ctx.step} />
    \\</Module>
;

test "ZC-3: nested in-place callThread field update writes subfields directly and executes" {
    const allocator = std.testing.allocator;

    const step_src =
        \\import type { State } from "./init"
        \\
        \\export type Input = State
        \\
        \\export type Output = State
        \\
        \\export default function (in: Input): Output {
        \\    return {
        \\        ...in,
        \\        count: in.count + 1,
        \\        nested: {
        \\            ...in.nested,
        \\            x: in.nested.y,
        \\            y: in.nested.x + 10
        \\        }
        \\    }
        \\}
    ;

    var bundle = try compileRxLoop(allocator, nested_main_rx, &.{
        .{ .path = "init.zx", .source = nested_init_src },
        .{ .path = "step.zx", .source = step_src },
    });

    defer bundle.deinit();

    const step_body = findCallThreadBody(&bundle) orelse return error.MissingCallThread;

    errdefer std.debug.print("--- nested callThread ---\n{s}\n", .{step_body});

    try std.testing.expect(std.mem.indexOf(u8, step_body, "var z_upd_") == null);
    try std.testing.expect(std.mem.indexOf(u8, step_body, "(in).nested =") == null);
    try std.testing.expect(std.mem.indexOf(u8, step_body, ".nested).x =") != null);
    try std.testing.expect(std.mem.indexOf(u8, step_body, ".nested).y =") != null);

    const runner =
        \\const std = @import("std");
        \\const app = @import("application");
        \\
        \\test "nested in-place callThread execution" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\    const out = try app.executeValue(arena.allocator(), 3);
        \\    try std.testing.expectEqual(@as(u64, 3), out.count);
        \\    try std.testing.expectEqual(@as(u64, 12), out.nested.x);
        \\    try std.testing.expectEqual(@as(u64, 21), out.nested.y);
        \\    try std.testing.expectEqual(@as(u64, 30), out.nested.z);
        \\    try std.testing.expectEqual(@as(u64, 40), out.nested.w);
        \\}
    ;

    try runModulesBundleTest(allocator, &bundle, runner);
}

test "ZC-3: single outer nested dotted update in callThread flattens and executes" {
    const allocator = std.testing.allocator;

    const single_outer_step_src =
        \\import type { State } from "./init"
        \\
        \\export type Input = State
        \\
        \\export type Output = State
        \\
        \\export default function (in: Input): Output {
        \\    return {
        \\        ...in,
        \\        nested.x: in.nested.x + 1,
        \\        nested.y: in.nested.y + 2
        \\    }
        \\}
    ;

    const single_outer_main_rx =
        \\<Module>
        \\    <Type from="init" as="Init" />
        \\
        \\    <Args in={u64} out={Init.State} />
        \\
        \\    <Call fn="init" in={$in} />
        \\
        \\    <Loop on={$in.nested.x < $in.limit}>
        \\        <Call fn="step" />
        \\    </Loop>
        \\
        \\    <Return value={$ctx.step} />
        \\</Module>
    ;

    var bundle = try compileRxLoop(allocator, single_outer_main_rx, &.{
        .{ .path = "init.zx", .source = nested_init_src },
        .{ .path = "step.zx", .source = single_outer_step_src },
    });

    defer bundle.deinit();

    const step_body = findCallThreadBody(&bundle) orelse return error.MissingCallThread;

    errdefer std.debug.print("--- single outer nested callThread ---\n{s}\n", .{step_body});

    try std.testing.expect(std.mem.indexOf(u8, step_body, "var z_upd_") == null);
    try std.testing.expect(std.mem.indexOf(u8, step_body, "(in).nested =") == null);
    try std.testing.expect(std.mem.indexOf(u8, step_body, ".nested).x =") != null);
    try std.testing.expect(std.mem.indexOf(u8, step_body, ".nested).y =") != null);

    const runner =
        \\const std = @import("std");
        \\const app = @import("application");
        \\
        \\test "single outer nested in-place execution" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\    const out = try app.executeValue(arena.allocator(), 5);
        \\    try std.testing.expectEqual(@as(u64, 5), out.nested.x);
        \\    try std.testing.expectEqual(@as(u64, 10), out.nested.y);
        \\    try std.testing.expectEqual(@as(u64, 30), out.nested.z);
        \\    try std.testing.expectEqual(@as(u64, 40), out.nested.w);
        \\}
    ;

    try runModulesBundleTest(allocator, &bundle, runner);
}

test "ZC-3: RX step nested 3-field EmitState spread update flattens in callThread and executes" {
    const allocator = std.testing.allocator;

    const init_src =
        \\export type AstLog = {
        \\    expr_count: u64,
        \\    stmt_count: u64
        \\}
        \\
        \\export type TypeCache = {
        \\    ids: u32[],
        \\    valid: bool
        \\}
        \\
        \\export type LowerState = {
        \\    serial: u64,
        \\    active: bool
        \\}
        \\
        \\export type EmitState = {
        \\    log: AstLog,
        \\    cache: TypeCache,
        \\    lower: LowerState
        \\}
        \\
        \\export type LoopState = {
        \\    emit: EmitState,
        \\    expr_frames: u64[],
        \\    expr_next: u64,
        \\    a: u64,
        \\    b: u64,
        \\    c: u64,
        \\    d: u64,
        \\    e: u64,
        \\    f: u64
        \\}
        \\
        \\export type Input = u64
        \\
        \\export type Output = LoopState
        \\
        \\export default function (in: Input): Output {
        \\    return {
        \\        emit: {
        \\            log: {
        \\                expr_count: 10,
        \\                stmt_count: 20
        \\            },
        \\            cache: {
        \\                ids: [1, 2],
        \\                valid: true
        \\            },
        \\            lower: {
        \\                serial: 0,
        \\                active: true
        \\            }
        \\        },
        \\        expr_frames: [in],
        \\        expr_next: 0,
        \\        a: 1,
        \\        b: 2,
        \\        c: 3,
        \\        d: 4,
        \\        e: 5,
        \\        f: 6
        \\    }
        \\}
    ;

    const handle_src =
        \\import type { LowerState } from "./init"
        \\
        \\export type Input = {
        \\    lower: LowerState,
        \\    frames: u64[],
        \\    next: u64
        \\}
        \\
        \\export type Output = {
        \\    lower: LowerState,
        \\    frames: u64[],
        \\    next: u64
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    return {
        \\        lower: {
        \\            serial: in.lower.serial + 1,
        \\            active: in.lower.active
        \\        },
        \\        frames: copy(in.frames).push(in.next + 10).value,
        \\        next: in.next + 1
        \\    }
        \\}
    ;

    const step_rx =
        \\<Module>
        \\    <Type from="init" as="Init" />
        \\
        \\    <Args in={Init.LoopState} out={Init.LoopState} />
        \\
        \\    <Call
        \\        fn="handle_return_fast"
        \\        in={{
        \\            lower: $in.emit.lower,
        \\            frames: $in.expr_frames,
        \\            next: $in.expr_next
        \\        }}
        \\    />
        \\
        \\    <Return
        \\        value={{
        \\            ...$in,
        \\            emit: {
        \\                ...$in.emit,
        \\                lower: $ctx.handle_return_fast.lower
        \\            },
        \\            expr_frames: $ctx.handle_return_fast.frames,
        \\            expr_next: $ctx.handle_return_fast.next
        \\        }}
        \\    />
        \\</Module>
    ;

    const main_rx =
        \\<Module>
        \\    <Type from="init" as="Init" />
        \\
        \\    <Args in={u64} out={Init.LoopState} />
        \\
        \\    <Call fn="init" in={$in} />
        \\
        \\    <Loop on={$in.expr_next < 3}>
        \\        <Call module="step" />
        \\    </Loop>
        \\
        \\    <Return value={$ctx.step} />
        \\</Module>
    ;

    var parsed_main = try rx.parseXml(allocator, main_rx);

    defer parsed_main.deinit();

    try std.testing.expect(parsed_main.value == .node);

    var parsed_step = try rx.parseXml(allocator, step_rx);

    defer parsed_step.deinit();

    try std.testing.expect(parsed_step.value == .node);

    var inferred = try rx_analysis.project.infer(allocator, .{
        .entry = "main.rx",
        .modules = &.{
            .{ .path = "main.rx", .node = parsed_main.value.node },
            .{ .path = "step.rx", .node = parsed_step.value.node },
        },
        .sources = &.{
            .{ .path = "init.zx", .source = init_src },
            .{ .path = "handle_return_fast.zx", .source = handle_src },
        },
    });

    defer inferred.deinit();

    if (inferred.value == .diagnostic) {
        std.debug.print("unexpected rx diagnostic: {s}: {s}\n", .{
            inferred.value.diagnostic.path,
            inferred.value.diagnostic.message,
        });

        return error.TestUnexpectedCompileFailure;
    }

    const contract = inferred.value.contract;

    try std.testing.expect(try compiler.validateIr(allocator, contract.program) == null);

    const analysis_view: compiler.AnalysisResult = .{
        .arena = std.heap.ArenaAllocator.init(allocator),
        .value = .{ .ir = contract.program },
        .nominal_types = contract.nominal_types,
    };

    var bundle = try compiler.zig.emitModules(allocator, &analysis_view);

    defer bundle.deinit();

    const step_body = findCallThreadBody(&bundle) orelse return error.MissingCallThread;

    errdefer std.debug.print("--- rx emit nested callThread ---\n{s}\n", .{step_body});

    try std.testing.expect(std.mem.indexOf(u8, step_body, "var z_upd_") == null);
    try std.testing.expect(std.mem.indexOf(u8, step_body, "(in).emit =") == null);
    try std.testing.expect(std.mem.indexOf(u8, step_body, ".emit).lower =") != null);

    const runner =
        \\const std = @import("std");
        \\const app = @import("application");
        \\
        \\test "rx emit nested in-place execution" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\    const out = try app.executeValue(arena.allocator(), 7);
        \\    try std.testing.expectEqual(@as(u64, 3), out.emit.lower.serial);
        \\    try std.testing.expectEqual(@as(u64, 10), out.emit.log.expr_count);
        \\    try std.testing.expectEqual(@as(u64, 20), out.emit.log.stmt_count);
        \\    try std.testing.expectEqual(@as(usize, 2), out.emit.cache.ids.len);
        \\    try std.testing.expectEqual(@as(u64, 3), out.expr_next);
        \\    try std.testing.expectEqual(@as(usize, 4), out.expr_frames.len);
        \\    try std.testing.expectEqual(@as(u64, 7), out.expr_frames[0]);
        \\    try std.testing.expectEqual(@as(u64, 10), out.expr_frames[1]);
        \\    try std.testing.expectEqual(@as(u64, 11), out.expr_frames[2]);
        \\    try std.testing.expectEqual(@as(u64, 12), out.expr_frames[3]);
        \\}
    ;

    try runModulesBundleTest(allocator, &bundle, runner);
}
