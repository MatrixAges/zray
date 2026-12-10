//! Calls between separately compiled partitions of generated functions. A partition exports a C-callable
//! entry for each function other partitions use; callers reach it through a forwarder with the original
//! signature. Arguments and results travel by pointer, errors as their position in the declared error set.
const std = @import("std");

pub fn Scoped(comptime prefix: []const u8, comptime owns_panic: bool) type {
    return struct {
        pub fn exportAs(comptime function: anytype, comptime symbol: []const u8) void {
            @setEvalBranchQuota(std.math.maxInt(u32));
            @export(thunk(function), .{ .name = prefix ++ symbol, .visibility = .hidden });
        }

        pub fn import(comptime F: type, comptime symbol: []const u8) ForwardType(F) {
            return forwarder(F, prefix ++ symbol, null);
        }

        pub fn importComptime(comptime function: anytype, comptime symbol: []const u8) ForwardType(@TypeOf(function)) {
            return forwarder(@TypeOf(function), prefix ++ symbol, function);
        }

        pub const Panic = std.debug.FullPanic(forwardPanic);

        pub fn exportPanic() void {
            if (owns_panic) @export(&handlePanic, .{ .name = "zxc_partition_panic" });
        }
    };
}

const default_scope = Scoped("", true);
pub const exportAs = default_scope.exportAs;
pub const import = default_scope.import;
pub const importComptime = default_scope.importComptime;
/// The panic handler of a partition's root. Each partition is its own compilation unit, and Zig's default handler
/// would compile its stack trace support (DWARF and Mach-O symbol loading, threaded I/O) into every one; this one
/// hands the message to the executable's handler, which `exportPanic` defines once.
pub const Panic = default_scope.Panic;
/// Defines the handler partitions forward their panics to; the shared top level of the generated tree calls it,
/// so the executable linking the partitions has it exactly once.
pub const exportPanic = default_scope.exportPanic;

pub fn CallFn(comptime F: type) type {
    return *const fn (*const Arguments(F), *Payload(F)) callconv(.c) u16;
}

pub fn thunk(comptime function: anytype) CallFn(@TypeOf(function)) {
    const F = @TypeOf(function);

    const Entry = struct {
        fn call(arguments: *const Arguments(F), result: *Payload(F)) callconv(.c) u16 {
            const value = invoke(function, arguments);

            switch (@typeInfo(Return(F))) {
                .error_union => |union_info| {
                    result.* = value catch |err| return code(union_info.error_set, err);

                    return 0;
                },
                else => {
                    result.* = value;

                    return 0;
                },
            }
        }
    };

    return &Entry.call;
}

pub fn forwardIndirect(comptime F: type, comptime load: fn () CallFn(F)) ForwardType(F) {
    const Target = struct {
        fn dispatch(arguments: *const Arguments(F), result: *Payload(F)) callconv(.c) u16 {
            return load()(arguments, result);
        }
    };

    return selectTake(F, Forward(F, Target.dispatch, null));
}

fn Forward(comptime F: type, comptime target: anytype, comptime implementation: anytype) type {
    const parameters = @typeInfo(F).@"fn".param_types;

    return struct {
        inline fn forward(arguments: *const Arguments(F)) Return(F) {
            if (@inComptime()) {
                if (comptime @TypeOf(implementation) == @TypeOf(null)) @compileError("runtime partition entry used at comptime");

                return invoke(implementation, arguments);
            }

            switch (@typeInfo(Return(F))) {
                .error_union => |union_info| {
                    var result: Return(F) = @as(Payload(F), undefined);
                    const payload = if (result) |*value| value else |_| unreachable;
                    const status = target(arguments, payload);

                    if (status != 0) result = failure(union_info.error_set, status);

                    return result;
                },
                else => {
                    var result: Payload(F) = undefined;
                    _ = target(arguments, &result);

                    return result;
                },
            }
        }

        inline fn take0() Return(F) { return forward(&Arguments(F){}); }
        inline fn take1(a0: parameters[0].?) Return(F) { return forward(&Arguments(F){&a0}); }
        inline fn take2(a0: parameters[0].?, a1: parameters[1].?) Return(F) { return forward(&Arguments(F){ &a0, &a1 }); }
        inline fn take3(a0: parameters[0].?, a1: parameters[1].?, a2: parameters[2].?) Return(F) { return forward(&Arguments(F){ &a0, &a1, &a2 }); }
        inline fn take4(a0: parameters[0].?, a1: parameters[1].?, a2: parameters[2].?, a3: parameters[3].?) Return(F) { return forward(&Arguments(F){ &a0, &a1, &a2, &a3 }); }
        inline fn take5(a0: parameters[0].?, a1: parameters[1].?, a2: parameters[2].?, a3: parameters[3].?, a4: parameters[4].?) Return(F) { return forward(&Arguments(F){ &a0, &a1, &a2, &a3, &a4 }); }
        inline fn take6(a0: parameters[0].?, a1: parameters[1].?, a2: parameters[2].?, a3: parameters[3].?, a4: parameters[4].?, a5: parameters[5].?) Return(F) { return forward(&Arguments(F){ &a0, &a1, &a2, &a3, &a4, &a5 }); }
        inline fn take7(a0: parameters[0].?, a1: parameters[1].?, a2: parameters[2].?, a3: parameters[3].?, a4: parameters[4].?, a5: parameters[5].?, a6: parameters[6].?) Return(F) { return forward(&Arguments(F){ &a0, &a1, &a2, &a3, &a4, &a5, &a6 }); }
        inline fn take8(a0: parameters[0].?, a1: parameters[1].?, a2: parameters[2].?, a3: parameters[3].?, a4: parameters[4].?, a5: parameters[5].?, a6: parameters[6].?, a7: parameters[7].?) Return(F) { return forward(&Arguments(F){ &a0, &a1, &a2, &a3, &a4, &a5, &a6, &a7 }); }
        inline fn take9(a0: parameters[0].?, a1: parameters[1].?, a2: parameters[2].?, a3: parameters[3].?, a4: parameters[4].?, a5: parameters[5].?, a6: parameters[6].?, a7: parameters[7].?, a8: parameters[8].?) Return(F) { return forward(&Arguments(F){ &a0, &a1, &a2, &a3, &a4, &a5, &a6, &a7, &a8 }); }
        inline fn take10(a0: parameters[0].?, a1: parameters[1].?, a2: parameters[2].?, a3: parameters[3].?, a4: parameters[4].?, a5: parameters[5].?, a6: parameters[6].?, a7: parameters[7].?, a8: parameters[8].?, a9: parameters[9].?) Return(F) { return forward(&Arguments(F){ &a0, &a1, &a2, &a3, &a4, &a5, &a6, &a7, &a8, &a9 }); }

        inline fn take11(a0: parameters[0].?, a1: parameters[1].?, a2: parameters[2].?, a3: parameters[3].?, a4: parameters[4].?, a5: parameters[5].?, a6: parameters[6].?, a7: parameters[7].?, a8: parameters[8].?, a9: parameters[9].?, a10: parameters[10].?) Return(F) { return forward(&Arguments(F){ &a0, &a1, &a2, &a3, &a4, &a5, &a6, &a7, &a8, &a9, &a10 }); }

        inline fn take12(a0: parameters[0].?, a1: parameters[1].?, a2: parameters[2].?, a3: parameters[3].?, a4: parameters[4].?, a5: parameters[5].?, a6: parameters[6].?, a7: parameters[7].?, a8: parameters[8].?, a9: parameters[9].?, a10: parameters[10].?, a11: parameters[11].?) Return(F) { return forward(&Arguments(F){ &a0, &a1, &a2, &a3, &a4, &a5, &a6, &a7, &a8, &a9, &a10, &a11 }); }

        inline fn take13(a0: parameters[0].?, a1: parameters[1].?, a2: parameters[2].?, a3: parameters[3].?, a4: parameters[4].?, a5: parameters[5].?, a6: parameters[6].?, a7: parameters[7].?, a8: parameters[8].?, a9: parameters[9].?, a10: parameters[10].?, a11: parameters[11].?, a12: parameters[12].?) Return(F) { return forward(&Arguments(F){ &a0, &a1, &a2, &a3, &a4, &a5, &a6, &a7, &a8, &a9, &a10, &a11, &a12 }); }

        inline fn take14(a0: parameters[0].?, a1: parameters[1].?, a2: parameters[2].?, a3: parameters[3].?, a4: parameters[4].?, a5: parameters[5].?, a6: parameters[6].?, a7: parameters[7].?, a8: parameters[8].?, a9: parameters[9].?, a10: parameters[10].?, a11: parameters[11].?, a12: parameters[12].?, a13: parameters[13].?) Return(F) { return forward(&Arguments(F){ &a0, &a1, &a2, &a3, &a4, &a5, &a6, &a7, &a8, &a9, &a10, &a11, &a12, &a13 }); }
        inline fn take15(a0: parameters[0].?, a1: parameters[1].?, a2: parameters[2].?, a3: parameters[3].?, a4: parameters[4].?, a5: parameters[5].?, a6: parameters[6].?, a7: parameters[7].?, a8: parameters[8].?, a9: parameters[9].?, a10: parameters[10].?, a11: parameters[11].?, a12: parameters[12].?, a13: parameters[13].?, a14: parameters[14].?) Return(F) { return forward(&Arguments(F){ &a0, &a1, &a2, &a3, &a4, &a5, &a6, &a7, &a8, &a9, &a10, &a11, &a12, &a13, &a14 }); }
        inline fn take16(a0: parameters[0].?, a1: parameters[1].?, a2: parameters[2].?, a3: parameters[3].?, a4: parameters[4].?, a5: parameters[5].?, a6: parameters[6].?, a7: parameters[7].?, a8: parameters[8].?, a9: parameters[9].?, a10: parameters[10].?, a11: parameters[11].?, a12: parameters[12].?, a13: parameters[13].?, a14: parameters[14].?, a15: parameters[15].?) Return(F) { return forward(&Arguments(F){ &a0, &a1, &a2, &a3, &a4, &a5, &a6, &a7, &a8, &a9, &a10, &a11, &a12, &a13, &a14, &a15 }); }
    };
}

fn selectTake(comptime F: type, comptime forward: type) ForwardType(F) {
    return switch (@typeInfo(F).@"fn".param_types.len) {
        0 => forward.take0,
        1 => forward.take1,
        2 => forward.take2,
        3 => forward.take3,
        4 => forward.take4,
        5 => forward.take5,
        6 => forward.take6,
        7 => forward.take7,
        8 => forward.take8,
        9 => forward.take9,
        10 => forward.take10,
        11 => forward.take11,
        12 => forward.take12,
        13 => forward.take13,
        14 => forward.take14,
        15 => forward.take15,
        16 => forward.take16,
        else => @compileError("partition forwarders take at most sixteen parameters"),
    };
}

fn dummyDispatch(comptime F: type) fn (*const Arguments(F), *Payload(F)) callconv(.c) u16 {
    return struct {
        fn unused(_: *const Arguments(F), _: *Payload(F)) callconv(.c) u16 {
            unreachable;
        }
    }.unused;
}

fn ForwardType(comptime F: type) type {
    const forward = Forward(F, dummyDispatch(F), null);

    return @TypeOf(switch (@typeInfo(F).@"fn".param_types.len) {
        0 => forward.take0,
        1 => forward.take1,
        2 => forward.take2,
        3 => forward.take3,
        4 => forward.take4,
        5 => forward.take5,
        6 => forward.take6,
        7 => forward.take7,
        8 => forward.take8,
        9 => forward.take9,
        10 => forward.take10,
        11 => forward.take11,
        12 => forward.take12,
        13 => forward.take13,
        14 => forward.take14,
        15 => forward.take15,
        16 => forward.take16,
        else => @compileError("partition forwarders take at most sixteen parameters"),
    });
}

fn forwarder(comptime F: type, comptime symbol: []const u8, comptime implementation: anytype) ForwardType(F) {
    const entry = @extern(CallFn(F), .{ .name = symbol, .visibility = .hidden });

    return selectTake(F, Forward(F, entry, implementation));
}

/// The bridge borrows each existing parameter for the synchronous call. Packing parameter values here
/// would duplicate large value-layout descriptors before crossing the compilation-unit boundary.
fn Arguments(comptime F: type) type {
    const parameters = @typeInfo(F).@"fn".param_types;
    var fields: [parameters.len]type = undefined;

    for (parameters, &fields) |parameter, *field| field.* = *const parameter.?;

    return @Tuple(&fields);
}

fn Values(comptime F: type) type {
    const parameters = @typeInfo(F).@"fn".param_types;
    var fields: [parameters.len]type = undefined;

    for (parameters, &fields) |parameter, *field| field.* = parameter.?;

    return @Tuple(&fields);
}

inline fn invoke(comptime function: anytype, arguments: *const Arguments(@TypeOf(function))) Return(@TypeOf(function)) {
    const F = @TypeOf(function);
    var values: Values(F) = undefined;

    inline for (0..@typeInfo(F).@"fn".param_types.len) |index| {
        values[index] = arguments.*[index].*;
    }

    return @call(.auto, function, values);
}

fn forwardPanic(message: []const u8, first_trace_address: ?usize) noreturn {
    @branchHint(.cold);
    zxc_partition_panic(message.ptr, message.len, first_trace_address orelse @returnAddress());
}

extern fn zxc_partition_panic(message: [*]const u8, length: usize, first_trace_address: usize) callconv(.c) noreturn;

fn handlePanic(message: [*]const u8, length: usize, first_trace_address: usize) callconv(.c) noreturn {
    std.lang.panic.call(message[0..length], first_trace_address);
}

fn Return(comptime F: type) type {
    return @typeInfo(F).@"fn".return_type.?;
}

fn Payload(comptime F: type) type {
    return switch (@typeInfo(Return(F))) {
        .error_union => |union_info| union_info.payload,
        else => Return(F),
    };
}

fn code(comptime E: type, err: E) u16 {
    inline for (comptime orderedErrors(E), 1..) |name, index| {
        if (err == @field(E, name)) return index;
    }

    unreachable;
}

fn failure(comptime E: type, status: u16) E {
    inline for (comptime orderedErrors(E), 1..) |name, index| {
        if (status == index) return @field(E, name);
    }

    unreachable;
}

fn orderedErrors(comptime E: type) [@typeInfo(E).error_set.error_names.?.len][]const u8 {
    @setEvalBranchQuota(std.math.maxInt(u32));

    const source = @typeInfo(E).error_set.error_names.?;
    var names: [source.len][]const u8 = undefined;

    for (source, &names) |name, *target| target.* = name;

    std.mem.sort([]const u8, &names, {}, struct {
        fn lessThan(_: void, left: []const u8, right: []const u8) bool {
            return std.mem.lessThan(u8, left, right);
        }
    }.lessThan);

    return names;
}
