const std = @import("std");
const allocation_testing = @import("allocation_testing");
const compiler = @import("compiler");
const supported = "export type Input = { value: u8\n enabled: bool }\n export type Output = { value: u8\n enabled: bool }\n export default function (in: Input): Output { return { value: in.enabled ? in.value + 1 : in.value, enabled: !in.enabled } }";
const unsupported = "export type Input = f64\n export type Output = f64\n export default function (in: Input): Output { return in }";

test "hardware generation and both RTL emitters release failed allocations" {
    try allocation_testing.checkAllAllocationFailures(std.testing.allocator, checkAllocation, .{ supported, false });
}

test "unsupported hardware input reports diagnostic and releases allocations" {
    try allocation_testing.checkAllAllocationFailures(std.testing.allocator, checkAllocation, .{ unsupported, true });
}

fn checkAllocation(allocator: std.mem.Allocator, source: []const u8, rejected: bool) !void {
    var parsed = try compiler.parse(allocator, source, "hardware.zx");

    defer parsed.deinit();

    try std.testing.expect(parsed.value == .parsed);

    var analyzed = try compiler.analyze(allocator, parsed.value.parsed);

    defer analyzed.deinit();

    try std.testing.expect(analyzed.value == .ir);

    var result = try compiler.hardware.generate(allocator, analyzed.value.ir);

    defer result.deinit();

    if (rejected) {
        try std.testing.expect(result.value == .diagnostic);
        try std.testing.expectEqual(.unsupported, result.value.diagnostic.code);

        return;
    }

    try std.testing.expect(result.value == .module);

    const module = result.value.module;

    try std.testing.expect(compiler.hardware.validate(module));
    try std.testing.expectEqual(@as(usize, 2), module.inputs.len);
    try std.testing.expectEqual(@as(usize, 2), module.outputs.len);

    for ([_]bool{ false, true }) |clocked| {
        const source_code = try compiler.verilog.emit(allocator, module, clocked);

        defer allocator.free(source_code);

        try std.testing.expect(source_code.len > 0);
    }
}

test "hardware rejects malformed frontend IR before symbolic lowering" {
    var parsed = try compiler.parse(std.testing.allocator, supported, "hardware.zx");

    defer parsed.deinit();

    try std.testing.expect(parsed.value == .parsed);

    var analyzed = try compiler.analyze(std.testing.allocator, parsed.value.parsed);

    defer analyzed.deinit();

    try std.testing.expect(analyzed.value == .ir);

    var program = analyzed.value.ir;
    program.version = 0;

    var result = try compiler.hardware.generate(std.testing.allocator, program);

    defer result.deinit();

    try std.testing.expect(result.value == .diagnostic);
    try std.testing.expectEqual(.contract, result.value.diagnostic.code);
}

test "direct ZX/RX HardwareGraphBuilder performs CSE hash-consing, constant folding, and algebraic simplification" {
    // 1. CSE + commutative deduplication: (in.x + in.y) == (in.y + in.x) should produce the exact same output node ID!
    const cse_src =
        \\export type Input = { x: u32, y: u32 }
        \\export type Output = { a: u32, b: u32, id_add: u32, id_mul: u32, zero_sub: u32, pow2_mul: u32, pow2_div: u32, pow2_rem: u32, eq_self: bool, lt_self: bool }
        \\export default function (in: Input): Output {
        \\    return {
        \\        a: in.x + in.y,
        \\        b: in.y + in.x,
        \\        id_add: in.x + 0,
        \\        id_mul: in.x * 1,
        \\        zero_sub: in.x - in.x,
        \\        pow2_mul: in.x * 8,
        \\        pow2_div: in.x / 4,
        \\        pow2_rem: in.x % 8,
        \\        eq_self: in.x == in.x,
        \\        lt_self: in.x < in.x
        \\    }
        \\}
    ;

    var parsed = try compiler.parse(std.testing.allocator, cse_src, "cse.zx");

    defer parsed.deinit();

    try std.testing.expect(parsed.value == .parsed);

    var analyzed = try compiler.analyze(std.testing.allocator, parsed.value.parsed);

    defer analyzed.deinit();

    try std.testing.expect(analyzed.value == .ir);

    var generated = try compiler.hardware.generate(std.testing.allocator, analyzed.value.ir);

    defer generated.deinit();

    try std.testing.expect(generated.value == .module);

    const module = generated.value.module;

    try std.testing.expect(compiler.hardware.validate(module));
    try std.testing.expectEqual(@as(usize, 10), module.outputs.len);

    const findPort = struct {
        fn byPath(ports: []const compiler.hardware.ir.Port, path: []const u8) !compiler.hardware.ir.Id {
            for (ports) |p| if (std.mem.eql(u8, p.path, path)) return p.node;

            return error.TestUnexpectedResult;
        }
    }.byPath;

    const in_x = try findPort(module.inputs, "in.x");
    const out_a = try findPort(module.outputs, "out.a");
    const out_b = try findPort(module.outputs, "out.b");
    const out_id_add = try findPort(module.outputs, "out.id_add");
    const out_id_mul = try findPort(module.outputs, "out.id_mul");
    const out_zero_sub = try findPort(module.outputs, "out.zero_sub");
    const out_pow2_mul = try findPort(module.outputs, "out.pow2_mul");
    const out_pow2_div = try findPort(module.outputs, "out.pow2_div");
    const out_pow2_rem = try findPort(module.outputs, "out.pow2_rem");
    const out_eq_self = try findPort(module.outputs, "out.eq_self");
    const out_lt_self = try findPort(module.outputs, "out.lt_self");

    // a (in.x + in.y) and b (in.y + in.x) hash-cons to the EXACT same node!
    try std.testing.expectEqual(out_a, out_b);

    // id_add (in.x + 0) and id_mul (in.x * 1) simplify directly to in.x!
    try std.testing.expectEqual(in_x, out_id_add);
    try std.testing.expectEqual(in_x, out_id_mul);

    // zero_sub (in.x - in.x) folds to constant 0!
    try std.testing.expectEqual(@as(u64, 0), module.nodes[@intFromEnum(out_zero_sub)].value.constant);
    // pow2_mul -> shift_left, pow2_div -> unsigned_shift_right, pow2_rem -> bit_and!
    try std.testing.expectEqual(.shift_left, module.nodes[@intFromEnum(out_pow2_mul)].value.binary.operator);
    try std.testing.expectEqual(.unsigned_shift_right, module.nodes[@intFromEnum(out_pow2_div)].value.binary.operator);
    try std.testing.expectEqual(.bit_and, module.nodes[@intFromEnum(out_pow2_rem)].value.binary.operator);
    // eq_self -> true (1), lt_self -> false (0)!
    try std.testing.expectEqual(@as(u64, 1), module.nodes[@intFromEnum(out_eq_self)].value.constant);
    try std.testing.expectEqual(@as(u64, 0), module.nodes[@intFromEnum(out_lt_self)].value.constant);
}

test "Verilog RTL emits safe divider clamp, wide signed remainder slice, fault gating, custom names, skid buffer, and 64-bit radix-4 divider FSM" {
    const div_rem_src =
        \\export type Input = { left: i32, right: i32, division: bool }
        \\export type Output = i32
        \\export default function (in: Input): Output {
        \\    if (in.division) { return in.left / in.right }
        \\    return in.left % in.right
        \\}
    ;

    var parsed = try compiler.parse(std.testing.allocator, div_rem_src, "divrem.zx");

    defer parsed.deinit();

    try std.testing.expect(parsed.value == .parsed);

    var analyzed = try compiler.analyze(std.testing.allocator, parsed.value.parsed);

    defer analyzed.deinit();

    try std.testing.expect(analyzed.value == .ir);

    var generated = try compiler.hardware.generate(std.testing.allocator, analyzed.value.ir);

    defer generated.deinit();

    try std.testing.expect(generated.value == .module);

    const module = generated.value.module;

    try std.testing.expect(compiler.hardware.validate(module));

    // 1. Default ZX/RX Verilog emitter: safe rhs clamp, wide_rem slice, fault gating
    const comb = try compiler.verilog.emit(std.testing.allocator, module, false);

    defer std.testing.allocator.free(comb);

    try std.testing.expect(std.mem.indexOf(u8, comb, "_safe_rhs = (|n_") != null);
    try std.testing.expect(std.mem.indexOf(u8, comb, "_wide_rem = $signed(") != null);
    try std.testing.expect(std.mem.indexOf(u8, comb, "_wide_rem[31:0];") != null);

    const clocked = try compiler.verilog.emit(std.testing.allocator, module, true);

    defer std.testing.allocator.free(clocked);

    try std.testing.expect(std.mem.indexOf(u8, clocked, "if (!core_fault) begin") != null);
    try std.testing.expect(std.mem.indexOf(u8, clocked, "module zxc_core(") != null);
    try std.testing.expect(std.mem.indexOf(u8, clocked, "module zxc_kernel(") != null);

    // 2. Parameterized module naming + 2-register AXI4-Stream Skid Buffer (through ZX/RX RenderVerilog!)
    const named_skid = try compiler.hardware.emitNamed(std.testing.allocator, module, .{
        .clocked = true,
        .module_name = "dsp-div.v1",
        .skid_buffer = true,
    });

    defer std.testing.allocator.free(named_skid);

    try std.testing.expect(std.mem.indexOf(u8, named_skid, "module dsp_div_v1_core(") != null);
    try std.testing.expect(std.mem.indexOf(u8, named_skid, "module dsp_div_v1(") != null);
    try std.testing.expect(std.mem.indexOf(u8, named_skid, "output reg input_ready") != null);
    try std.testing.expect(std.mem.indexOf(u8, named_skid, "reg skid_valid;") != null);
    try std.testing.expect(std.mem.indexOf(u8, named_skid, "input_ready <= !skid_valid;") != null);

    // 3. Multi-cycle radix-4 restoring divider FSM triggered on 64-bit division (through ZX/RX RenderVerilog!)
    const div64_src =
        \\export type Input = { a: u64, b: u64 }
        \\export type Output = u64
        \\export default function (in: Input): Output { return in.a / in.b }
    ;
    var p64 = try compiler.parse(std.testing.allocator, div64_src, "div64.zx");

    defer p64.deinit();

    var a64 = try compiler.analyze(std.testing.allocator, p64.value.parsed);

    defer a64.deinit();

    var g64 = try compiler.hardware.generate(std.testing.allocator, a64.value.ir);

    defer g64.deinit();

    try std.testing.expect(g64.value == .module);

    const fsm_rtl = try compiler.hardware.emitNamed(std.testing.allocator, g64.value.module, .{
        .clocked = true,
        .module_name = "div64_unit",
    });

    defer std.testing.allocator.free(fsm_rtl);

    try std.testing.expect(std.mem.indexOf(u8, fsm_rtl, "module div64_unit_core(") != null);
    try std.testing.expect(std.mem.indexOf(u8, fsm_rtl, "module div64_unit(") != null);
    try std.testing.expect(std.mem.indexOf(u8, fsm_rtl, "ST_IDLE") != null);
    try std.testing.expect(std.mem.indexOf(u8, fsm_rtl, "ST_BUSY") != null);
    try std.testing.expect(std.mem.indexOf(u8, fsm_rtl, "ST_DONE") != null);
    try std.testing.expect(std.mem.indexOf(u8, fsm_rtl, "radix4_step") != null);
}
