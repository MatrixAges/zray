const h = @import("check.zig");

test "RX Store Call input getter" {
    try h.run(.{ .source = "<Module><State from='state' as='jobs'/><Call fn='read' in={$state.jobs.value}/><Return value={$ctx.read}/></Module>", .slots = 1 });
}

test "RX Store Return cannot access getter" {
    try h.run(.{ .source = "<Module><State from='state' as='jobs'/><Return value={$state.jobs.value}/></Module>", .code = "name", .marker = "$state.jobs.value" });
}

test "RX Store Switch cannot access getter" {
    try h.run(.{ .source = "<Module><State from='state' as='jobs'/><Switch on={$state.jobs.value}><Case value={0}><Return value={1}/></Case><Default><Return value={2}/></Default></Switch></Module>", .code = "name", .marker = "$state.jobs.value" });
}

test "RX Store Call getter does not leak into Return" {
    try h.run(.{ .source = "<Module><State from='state' as='jobs'/><Call fn='read' in={$state.jobs.value}/><Return value={$state.jobs.value}/></Module>", .code = "name", .marker = "$state.jobs.value", .last = true });
}

test "RX Store-like result name is isolated in context" {
    try h.run(.{ .source = "<Module><State from='state' as='jobs'/><Call fn='store' in={1}/><Call fn='read' in={$ctx.store + $state.jobs.value}/><Return value={$ctx.read}/></Module>", .slots = 1 });
}

test "RX Store result binds the filename suffix alongside the Store alias" {
    try h.run(.{ .source = "<Module><State from='state' as='jobs'/><Call fn='store.jobs.zx' in={1}/><Call fn='read' in={$ctx.jobs + $state.jobs.value}/><Return value={$ctx.read}/></Module>", .slots = 1 });
}

test "RX Store result keeps a multi-dot filename separate from Store access" {
    try h.run(.{ .source = "<Module><State from='state' as='jobs'/><Call fn='store.jobs.counter.zx' in={1}/><Call fn='read' in={$ctx.counter + $state.jobs.value}/><Return value={$ctx.read}/></Module>", .slots = 1 });
}

test "RX Store result allows similar namespace prefix" {
    try h.run(.{ .source = "<Module><State from='state' as='jobs'/><Call fn='storehouse_value' in={1}/><Return value={$ctx.storehouse_value}/></Module>" });
}
