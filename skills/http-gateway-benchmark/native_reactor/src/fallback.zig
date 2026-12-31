const std = @import("std");
const native = @import("zxc_gateway");

// Run the shared HTTP loopback suite with the portable socket backend.
pub const gateway = struct {
    pub const types = native.types;
    pub const Header = native.Header;
    pub const HttpRequest = native.HttpRequest;
    pub const HttpResponse = native.HttpResponse;

    pub fn serveHttp(allocator: std.mem.Allocator, listen: native.ListenConfig, http: native.Http1Config) !void {
        var config = listen;
        config.backend_mode = .fallback;

        try native.serveHttp(allocator, config, http);
    }
};
