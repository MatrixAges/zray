const h = @import("check.zig");

test "RX Store rejects inline callback capturing getter" {
    try h.run(.{ .source = "<Module><State from='state' as='jobs'/><Call fn='list' in={map([1], x => $state.jobs.value)}/><Return value={$ctx.list}/></Module>", .code = "unsupported", .marker = "map(" });
}

test "RX Store rejects nested inline callback after outer getter" {
    try h.run(.{ .source = "<Module><State from='state' as='jobs'/><Call fn='pair' in={{current: $state.jobs.value, mapped: map([1], x => $state.jobs.value)}}/><Return value={$ctx.pair}/></Module>", .code = "unsupported", .marker = "map(" });
}

test "RX Store rejects inline callback on getter receiver" {
    try h.run(.{ .source = "<Module><State from='state' as='jobs'/><Call fn='list' in={map($state.jobs.history, x => x + 1)}/><Return value={$ctx.list}/></Module>", .code = "unsupported", .marker = "map(" });
}

test "RX Store rejects inline callback with local store parameter" {
    try h.run(.{ .source = "<Module><State from='state' as='jobs'/><Call fn='list' in={map([{jobs: {value: 7}}], state => state.jobs.value)}/><Return value={$ctx.list}/></Module>", .code = "unsupported", .marker = "map(" });
}

test "RX Store rejects nested inline callback with local store parameter" {
    try h.run(.{ .source = "<Module><State from='state' as='jobs'/><Call fn='pair' in={{current: $state.jobs.value, mapped: map([{jobs: {value: 7}}], state => state.jobs.value)}}/><Return value={$ctx.pair}/></Module>", .code = "unsupported", .marker = "map(" });
}
