const bridge = @import("bridge.zig");
const scoped = bridge.Scoped("exec_", false);

pub const exportAs = scoped.exportAs;
pub const import = scoped.import;
pub const importComptime = scoped.importComptime;
pub const Panic = scoped.Panic;
pub const exportPanic = scoped.exportPanic;
pub const CallFn = bridge.CallFn;
pub const thunk = bridge.thunk;
pub const forwardIndirect = bridge.forwardIndirect;
