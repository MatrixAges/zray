const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const Record = @import("../../module_record.zig");
const Collect = @import("collect.zig");
const Body = @import("collect_body.zig");

pub fn run(b: anytype, alloc: std.mem.Allocator, prog: *const ir.Program, rec: Record) std.mem.Allocator.Error!bool {
    for (rec.function_imports) |f| if (!try markBinding(b, alloc, prog, rec, f)) return false;
    for (rec.reexports.functions) |f| if (!try markBinding(b, alloc, prog, rec, f)) return false;

    for (rec.imports) |imp| if (imp.target.kind == .native) {
        const key = imp.identity orelse imp.specifier;

        for (prog.native_modules.specifiers, prog.native_modules.identities, 0..) |spec, ident, idx| {
            if (std.mem.eql(u8, ident orelse spec, key) or std.mem.eql(u8, spec, imp.specifier)) {
                if (!try Body.markNative(b, alloc, prog, rec, @intCast(idx))) return false;
            }
        }
    };

    if (rec.body == .function) if (!try Body.markFn(b, alloc, prog, rec, @backingInt(rec.body.function))) return false;
    if (rec.own_function) |id| if (!try Body.markFn(b, alloc, prog, rec, @backingInt(id))) return false;

    if (rec.body == .entry and rec.own_function == null) {
        if (!try Collect.markType(b, alloc, prog.types, rec, @backingInt(prog.input_type))) return false;
        if (!try Collect.markType(b, alloc, prog.types, rec, @backingInt(prog.output_type))) return false;
        if (!try Body.markBody(b, alloc, prog, rec, prog.symbols, prog.expressions, prog.contracts, prog.stores.types)) return false;
    } else if (rec.body == .entry) {
        for (prog.stores.types) |t| if (!try Collect.markType(b, alloc, prog.types, rec, t)) return false;
    }

    if (rec.body == .function or rec.own_function != null) {
        const fid: usize = if (rec.body == .function) @backingInt(rec.body.function) else @backingInt(rec.own_function.?);

        if (fid >= prog.functions.count()) return false;

        const f = prog.functions;

        if (!try Body.markBody(b, alloc, prog, rec, f.symbols[fid].*, f.expressions[fid].*, f.contracts[fid].*, f.stores[fid].types)) return false;
    }

    return true;
}

fn markBinding(b: anytype, alloc: std.mem.Allocator, prog: *const ir.Program, rec: Record, f: anytype) std.mem.Allocator.Error!bool {
    if (f.input_type) |t| if (!try Collect.markType(b, alloc, prog.types, rec, @backingInt(t))) return false;
    if (f.output_type) |t| if (!try Collect.markType(b, alloc, prog.types, rec, @backingInt(t))) return false;

    return if (f.intrinsic == null) if (f.id) |id| Body.markFn(b, alloc, prog, rec, @backingInt(id)) else true else true;
}
