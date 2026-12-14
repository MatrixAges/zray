const std = @import("std");
const frontend = @import("frontend");
const rx = @import("rx");
const zx = @import("zx");
const target = @import("../call/target.zig");
const sync_rule = zx.facade.Operation(@import("generated_rx_analysis_facade"), "RxCheckNativeRefSync", "rx_check_native_ref_sync");

pub fn resolve(backing: std.mem.Allocator, source_path: []const u8, refs: []@import("../app_state.zig").StateRef, types: zx.ir.TypeTable, natives: zx.ir.NativeModuleTable, functions: zx.ir.FunctionTable, opts: frontend.project.Options) rx.HostError!?target.Diagnostic {
    if (refs.len == 0) return null;

    var arena = std.heap.ArenaAllocator.init(backing);

    defer arena.deinit();

    for (refs) |*rf| {
        if (rf.owned) {
            const fn_idx = findDisposeFn(natives, functions, rf.dispose_source.?, rf.dispose_export.?) orelse return .{ .path = source_path, .location = rf.location, .code = "contract", .message = "createRef dispose must reference a declared native dispose function" };
            const in_tid = functions.input_types[fn_idx];

            if (types.at(in_tid) != .native_reference or types.first[in_tid] != 1 or functions.output_types[fn_idx] != @backingInt(zx.ir.Scalar.void)) return .{ .path = source_path, .location = rf.location, .code = "contract", .message = "createRef dispose must take an owned ref and return void" };

            if (rf.value_type) |vt| {
                if (@backingInt(vt) != in_tid) return .{ .path = source_path, .location = rf.location, .code = "contract", .message = "createRef dispose parameter type does not match ref type argument" };
            } else rf.value_type = @fromBackingInt(in_tid);

            rf.dispose_fn_id = @fromBackingInt(@as(u32, @intCast(fn_idx)));
        }

        const vt_idx = @backingInt(rf.value_type.?);

        if (findNativeSource(natives, opts, vt_idx)) |src| {
            _ = arena.reset(.retain_capacity);

            rf.sync = sync_rule.executeCanonical(arena.allocator(), .{ .source = src, .name = types.labels[vt_idx] }) catch |err| return switch (@as(anyerror, err)) {
                error.OutOfMemory => error.OutOfMemory,
                else => error.InternalOverflow,
            };
        }
    }

    return null;
}

const ref_init_imports = @import("ref_init_imports.zig");

fn findDisposeFn(natives: zx.ir.NativeModuleTable, functions: zx.ir.FunctionTable, spec: []const u8, exp: []const u8) ?usize {
    for (0..functions.count()) |i| if (functions.readExternal(i)) |ext| {
        const m = @backingInt(ext.module);

        if (!(std.mem.eql(u8, natives.specifiers[m], spec) or (natives.identities[m] != null and std.mem.eql(u8, natives.identities[m].?, spec)))) continue;

        if (ext.export_name) |en| {
            if (std.mem.eql(u8, en, exp)) return i;
            if (ref_init_imports.stripCapMethodName(en)) |clean| if (std.mem.eql(u8, clean, exp)) return i;
        } else if (ext.member.len == 1 and std.mem.eql(u8, ext.member[0], exp)) {
            return i;
        }
    };

    return null;
}

fn findNativeSource(natives: zx.ir.NativeModuleTable, opts: frontend.project.Options, vt_idx: u32) ?[]const u8 {
    for (natives.type_ids, natives.specifiers, natives.identities) |ids, spec, id_opt| if (std.mem.indexOfScalar(u32, ids, vt_idx) != null) {
        for ([_][]const frontend.project.NativeInterface{ opts.native_interfaces, opts.internal_modules }) |list| for (list) |ni| if (std.mem.eql(u8, ni.specifier, spec) or std.mem.eql(u8, ni.key(), id_opt orelse spec)) return ni.source;
        for (opts.package_scopes) |sc| for (sc.native_interfaces) |ni| if (std.mem.eql(u8, ni.specifier, spec) or std.mem.eql(u8, ni.key(), id_opt orelse spec)) return ni.source;
    };

    return null;
}
