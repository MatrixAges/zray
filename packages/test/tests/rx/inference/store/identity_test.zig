const h = @import("check.zig");

test "RX Store normalized aliases share one slot" {
    try h.run(.{ .source = "<Module><State from='state' as='jobs'/><State from='./state.state.zx' as='other'/><Call fn='write' in={1}/><Call fn='read' in={$state.other.value}/><Return value={$ctx.read}/></Module>", .slots = 1 });
}

test "RX Store default namespace uses State name" {
    try h.run(.{ .source = "<Module><State from='state'/><Call fn='read' in={$state.counter.value}/><Return value={$ctx.read}/></Module>", .slots = 1 });
}

test "RX Store missing definition" {
    try h.run(.{ .source = "<Module><State from='missing' as='jobs'/></Module>", .code = "capability", .marker = "missing" });
}

test "RX Store invalid namespace identifier" {
    try h.run(.{ .source = "<Module><State from='state' as='bad.name'/></Module>", .code = "capability", .marker = "bad.name" });
}

test "RX Store duplicate explicit namespace" {
    try h.run(.{ .source = "<Module><State from='state' as='jobs'/><State from='./state.state.zx' as='jobs'/></Module>", .code = "context", .marker = "jobs", .last = true });
}

test "RX Store same display name needs aliases" {
    try h.run(.{ .source = "<Module><State from='state'/><State from='sub/state'/></Module>", .code = "capability", .marker = "sub/state", .other_store = true, .other_state_path = "sub/state.state.zx" });
}

test "RX Store different paths remain distinct slots" {
    try h.run(.{ .source = "<Module><State from='state' as='left'/><State from='other' as='right'/><Call fn='read' in={$state.left.value}/><Call fn='read_other' in={$state.right.value}/><Return value={{left: $ctx.read, right: $ctx.read_other}}/></Module>", .slots = 2, .other_store = true });
}
