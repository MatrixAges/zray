const ir = @import("zx").ir;

pub fn validateHeader(program: *const ir.Program, public_count: usize) error{InvalidLibrary}!void {
    if (!program.type_only or program.exports.len != 0 or program.constant_exports.len != 0 or program.stores.count() != 0 or public_count == 0) return error.InvalidLibrary;
}
