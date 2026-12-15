const std = @import("std");
const frontend = @import("frontend");
const rx = @import("rx");
const zx = @import("zx");
const State = @import("state.zig");

pub fn resolveTypeName(name: []const u8, aliases: []const zx.ir.Export) ?zx.ir.TypeId {
    if (std.meta.stringToEnum(zx.ir.Scalar, name)) |sc| return frontend.types.scalarId(sc);
    for (aliases) |a| if (std.mem.eql(u8, a.name, name)) return a.type_id;

    return null;
}

pub fn finalize(state: *State, raw: zx.ir.Program, loc: rx.ast.Location) State.Error!zx.ir.Program {
    var prog = raw;
    const k: zx.ir.TypeTable.Rows.Kind = @fromBackingInt(state.types.items.kinds.items[@backingInt(prog.output_type)]);
    const is_atomic_scalar = k == .scalar and prog.output_type != frontend.types.scalarId(.void) and prog.output_type != frontend.types.scalarId(.string);
    const valid_kind = is_atomic_scalar or k == .enumeration or k == .native_reference;

    if (!valid_kind or prog.stores.count() != 0 or prog.contracts.kinds.len != 0 or hasIoOrProc(state.functions.view(), prog.expressions)) {
        return state.reject(loc, "contract", "Local useRef<T> only supports pure scalar, enum, or ref initializers");
    }

    prog.types = state.types.items.view();

    return prog;
}

pub fn hasIoOrProc(fns: zx.ir.FunctionTable, exprs: anytype) bool {
    for (exprs.kinds, exprs.lhs) |ek, l| {
        if (ek != .Call) continue;

        const fid = exprs.extra[l];

        if (fid >= fns.count()) continue;

        if (fns.readExternal(fid)) |ext| {
            if (ext.io_argument or ext.process_argument) return true;
        } else if (hasIoOrProc(fns, fns.expressions[fid])) return true;
    }

    return false;
}
