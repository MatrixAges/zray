const h = @import("check.zig");

test "RX text rejects removed Store element and setter attribute in Module" {
    try h.rejectModule("<Module><Store from='state'/></Module>", .unexpected_element, null);
    try h.rejectModule("<Module><Call fn='advance' in={1} setter={[$store.jobs.counter]}/></Module>", .unknown_attribute, "setter");
}
