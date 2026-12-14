const std = @import("std");
const meagen = @import("../gen/meagen.pb.zig");

pub const MaxTraceLen = 4096;
pub const Layers = [8][MaxTraceLen][2]u16;
pub const Empty: Layers = @splat(@splat(@splat(0)));

pub inline fn imgShape(_img: *const meagen.Image) [2]u32 {
    const info = _img.info.?;
    return .{
        info.width,
        info.height,
    };
}

pub fn grabFrom(target: *const meagen.Image, verbose: bool) Layers {
    const shape = imgShape(target);
    const a_samples = shape[0];
    const b_samples = shape[1];
    std.debug.assert(b_samples < MaxTraceLen);

    var trace: Layers = @splat(@splat(@splat(0)));

    const masks: []const u8 = &.{ 0x01, 0x02, 0x04, 0x08 };
    for (0..masks.len) |idx_trace| {
        var present: u32 = 0;
        defer if (present == b_samples and verbose)
            std.debug.print("+++ full trace for layer: {d}\n", .{idx_trace});

        for (0..b_samples) |bb| { // a-scan
            var first = true;
            var a_spot: u8 = 0;
            for (0..a_samples) |a| {
                const mask = masks[idx_trace];
                const at = bb * a_samples + a;
                const val = target.pixels[at];
                if (val & mask == mask) {
                    if (first) {
                        first = false;
                        present += 1;
                        a_spot = @intCast(a);
                        continue;
                    }
                }
            }
            const coord: [2]u16 = .{ a_spot, @intCast(bb) };
            trace[idx_trace][bb] = coord;
        }
    }
    return trace;
}

pub fn printLayers(trace: *const Layers, shape: [2]f32) void {
    for (0..shape[1]) |b| {
        const cord = trace[0][b];
        std.debug.print("+++  {d} - {d}\n", .{ cord[1], cord[0] });
    }
}

pub const Swiper = struct {
    const Self = @This();
    const UnitsPerS: f32 = 90;
    const UnitTime: f32 = 1 / UnitsPerS;
    in_swipe: bool = false,
    since_last: f32 = 0,
    pos: u16 = 0,

    const State = struct {
        pos: u16 = 0,
        moved: bool = false,
    };

    pub fn begin(self: *Self) void {
        if (self.in_swipe) return;

        self.in_swipe = true;
        self.since_last = 0;
        self.pos = 0;
    }
    pub fn update(self: *Self, td: f32, limit: u16) State {
        if (!self.in_swipe) return .{};

        self.since_last += td;
        var state: State = .{};
        while (self.since_last > UnitTime) {
            state.moved = true;
            self.since_last -= UnitTime;
            self.pos += 1;
        }

        if (self.pos >= limit - 1) {
            std.debug.print("+++ swipe finished\n", .{});
            self.in_swipe = false;
            state.pos = 0;
            return state;
        }
        state.pos = self.pos;
        return state;
    }
};
