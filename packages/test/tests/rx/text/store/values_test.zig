const h = @import("check.zig");

test "RX text rejects removed .store.rx files with State migration hint" {
    try h.rejectStoreFile("<Store name='scheduler' version={1}><Object name='state'><Field name='x' type={u64} value={0}/></Object></Store>", ".store.rx has been removed");
}
