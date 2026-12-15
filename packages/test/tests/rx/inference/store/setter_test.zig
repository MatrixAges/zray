const h = @import("check.zig");

test "RX Store legacy .store.rx is rejected with module diagnostic" {
    try h.run(.{ .source = "<Module><State from='state' as='jobs'/><Call fn='write' in={1}/><Return value={$ctx.write}/></Module>", .code = "module", .marker = "<Module>", .reject_store_file = true });
}

test "RX rejects legacy $store namespace expression" {
    try h.run(.{ .source = "<Module><State from='state' as='jobs'/><Call fn='read' in={$store.jobs.counter.value}/><Return value={$ctx.read}/></Module>", .code = "name", .marker = "$store.jobs.counter.value" });
}

test "RX State useState call lowers to one Store slot" {
    try h.run(.{ .source = "<Module><State from='state' as='jobs'/><Call fn='write' in={1}/><Return value={$ctx.write}/></Module>", .slots = 1 });
}
