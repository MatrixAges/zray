comptime {
    _ = @import("intrinsic_test.zig");
    _ = @import("app_state_test.zig");
    _ = @import("rx_state_test.zig");
    _ = @import("zx_state_hooks_test.zig");
    _ = @import("zx_dispatch_selector_test.zig");
    _ = @import("driver_equivalence_test.zig");
    _ = @import("capability_hooks_test.zig");
    _ = @import("effect_rows_test.zig");
    _ = @import("custom_hooks_and_std_caps_test.zig");
    _ = @import("context_provider_test.zig");
    _ = @import("capability_provider_test.zig");
    _ = @import("multi_root_test.zig");
    _ = @import("ref_declaration_test.zig");
    _ = @import("create_ref_test.zig");
    _ = @import("use_ref_test.zig");
    _ = @import("effect_module_direct_test.zig");
    _ = @import("slice_reclamation_test.zig");
    _ = @import("local_state_hooks_test.zig");
    _ = @import("parallel_concurrency_test.zig");
    _ = @import("effect_hooks_test.zig");
    _ = @import("listener_hooks_test.zig");
    _ = @import("request_hooks_test.zig");
    _ = @import("scoped_ref_lifecycle_test.zig");
}
