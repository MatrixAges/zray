const host = @import("execution_host");
const scoped = @import("zxc_bridge").Scoped("exec_", false);

pub const exportAs = scoped.exportAs;
pub const import = scoped.import;
pub const importComptime = scoped.importComptime;
pub const Panic = scoped.Panic;

pub fn exportPanic() void {
    host.exportTable();
}
