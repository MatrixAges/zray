const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;

pub fn remapSymbols(b: anytype, alloc: std.mem.Allocator, src: ir.SymbolTable) std.mem.Allocator.Error!ir.SymbolTable {
    var out = src;
    const types = try alloc.alloc(u32, src.types.len);

    for (src.types, types) |t, *d| d.* = b.types.map[t];

    out.types = types;

    return out;
}

pub fn remapExprs(b: anytype, alloc: std.mem.Allocator, src: ir.ExpressionTable) std.mem.Allocator.Error!ir.ExpressionTable {
    var out = src;
    const types = try alloc.alloc(u32, src.types.len);

    for (src.types, types) |t, *d| d.* = b.types.map[t];

    out.types = types;

    const extra = try alloc.dupe(u32, src.extra);

    for (src.kinds, src.lhs) |tag, lhs| if (tag == .Call) { extra[lhs] = b.funcs.map[extra[lhs]]; };

    out.extra = extra;

    return out;
}

pub fn remapContracts(b: anytype, alloc: std.mem.Allocator, src: ir.ContractTable) std.mem.Allocator.Error!ir.ContractTable {
    var out = src;
    const syms = try alloc.alloc(*const ir.SymbolTable, src.symbols.len);
    const exprs = try alloc.alloc(*const ir.ExpressionTable, src.expressions.len);

    for (src.symbols, syms) |s, *d| {
        const ptr = try alloc.create(ir.SymbolTable);
        ptr.* = try remapSymbols(b, alloc, s.*);
        d.* = ptr;
    }

    for (src.expressions, exprs) |e, *d| {
        const ptr = try alloc.create(ir.ExpressionTable);
        ptr.* = try remapExprs(b, alloc, e.*);
        d.* = ptr;
    }

    out.symbols, out.expressions = .{ syms, exprs };

    return out;
}

pub fn remapStores(b: anytype, alloc: std.mem.Allocator, src: ir.StoreTable) std.mem.Allocator.Error!ir.StoreTable {
    var out = src;
    const types = try alloc.alloc(u32, src.types.len);

    for (src.types, types) |t, *d| d.* = b.types.map[t];

    out.types = types;

    return out;
}
