const std = @import("std");
const vk = @import("vulkan-zig");
const glfw = @import("third_party/glfw.zig");
const gftx = @import("graphics_context.zig");

const t = @import("types.zig");
const d = @import("debug.zig");
const sht = @import("shaders/types.zig");
const m = @import("math.zig");
const utils = @import("utils.zig");
const time = @import("time.zig");
const proto = @import("proto/proto.zig");

const Allocator = std.mem.Allocator;

pub const PerfStats = d.PerfStats;

pub const Timeline = time.Timeline;

pub const GridOps = struct {
    pub fn center(grid: *const sht.GridSize) m.vec3 {
        const mid_2d = middle(grid);
        return .{ mid_2d[0], 0, mid_2d[1] };
    }
    pub fn middle(grid: *const sht.GridSize) m.vec2 {
        const x_mid = @as(f32, @floatFromInt(grid.w - 1)) * 0.5;
        const z_mid = @as(f32, @floatFromInt(grid.h - 1)) * 0.5;
        return .{ x_mid, z_mid };
    }

    pub fn gridDelta(grid: *const sht.GridSize) m.vec3 {
        const a: f32 = 0.0;
        _ = grid;
        return .{ a, 0, 0 };
    }

    pub fn gridIdx(grid: *const sht.GridSize, i: usize) m.vec3 {
        return .{
            @as(f32, @floatFromInt(@mod(i, grid.w))),
            0,
            @as(f32, @floatFromInt(i / grid.w)),
        };
    }
};

// ------------------------------------------------

const EPersp = enum(u8) { ortho = 0, persp, orthoside };

const MatPack = sht.MatPack;
pub fn paramatricVariation(pos: m.vec3, targ: m.vec3, persp: EPersp) !MatPack {
    const persp_window = switch (persp) {
        .ortho => m.matOrthoUni(10),
        .persp => m.matPersp(1, 0.75, std.math.pi / 2.0, 0.1, 20),
        .orthoside => m.matOrthoShift(10, .{ -5, 0, 0 }),
    };

    const ref_up: m.vec3 = .{ 0, 1, 0 };
    const trans = m.matTrans(-pos);
    const rot = m.lookRotation(pos, targ, ref_up);
    const view_mat = m.matXmat(rot, trans);

    const model_mat = m.lookRotation(m.zero3(), .{ 1, 0, 0 }, .{ 0, 1, 0 });

    const interm = MatPack{
        .proj = @bitCast(persp_window),
        .view = @bitCast(view_mat),
        .model = @bitCast(model_mat),
        // .view = m.mat_translate(-pos).arr,
        // .view = m.lookRotation(.{ 0, 0, -1 }, pos).arr,
    };
    return interm;
}

pub fn guiVisor(x: f32, y: f32) MatPack {
    const interm = MatPack{
        .proj = @bitCast(m.matOrtho(x, 0, 0, -y, 16, -16)),
        .view = @bitCast(m.matIden()),
        .model = @bitCast(m.matIden()),
        // .view = m.mat_translate(-pos).arr,
        // .view = m.lookRotation(.{ 0, 0, -1 }, pos).arr,
    };
    return interm;
}
pub fn defGuiVisor() MatPack {
    return guiVisor(640, 480);
}

pub fn getWindowSize(window: *glfw.Window) vk.Extent2D {
    var w: c_int = undefined;
    var h: c_int = undefined;
    glfw.getFramebufferSize(window, &w, &h);
    return .{
        .height = @intCast(w),
        .width = @intCast(h),
    };
}

pub fn extentDiffer(a: vk.Extent2D, b: vk.Extent2D) bool {
    return a.width != b.width or a.height != b.height;
}

pub fn visible(a: vk.Extent2D) bool {
    return a.width != 0 and a.height != 0;
}

test "Hitting a cord region" {
    var coord: Coords = .init(vk.Extent2D{
        .height = 128,
        .width = 128,
    });

    const pointer_in: m.vec2 = .{ 64, 64 };
    const pointer_out: m.vec2 = .{ 64, 128 + 64 };

    coord.update(pointer_in);
    const e = coord.hit().at - m.vec2{ 0.5, 0.5 };
    try std.testing.expect(coord.hit().hit);
    try std.testing.expect(m.dot2(e, e) < 0.001);

    coord.update(pointer_out);
    try std.testing.expect(!coord.hit().hit);
}

pub const Coords = struct {
    const Self = @This();
    const HitResult = struct {
        at: m.vec2,
        hit: bool,

        const def = HitResult{ .at = m.zero(2), .hit = false };
    };

    scrn_sz: m.vec2,
    area_sz: m.vec2,
    offset: m.vec2,
    result: HitResult,

    pub fn init(screan: m.vec2) Coords {
        var base: Self = .{
            .scrn_sz = screan,
            .area_sz = undefined,
            .offset = undefined,
            .result = .def,
        };
        base.calcArea(0.9);
        return base;
    }

    fn calcArea(self: *Coords, fill: f32) void {
        const scr: [2]f32 = self.scrn_sz;
        const smin = @min(scr[0], scr[1]);
        const padding = smin * (1 - fill) / 2;
        self.area_sz = .{ smin * fill, smin * fill };
        self.offset = .{ padding, padding };
    }

    pub fn update(self: *Self, cursor: m.vec2) void {
        const axnum = 2;
        const axes: [axnum]u8 = .{ m.X, m.Y };
        var in_num: u8 = 0;
        var r: [axnum]f32 = .{ 0, 0 };
        const c: [axnum]f32 = cursor;
        const o: [axnum]f32 = self.offset;
        const a: [axnum]f32 = self.area_sz;
        for (axes) |ax| {
            const pos = @abs(c[ax]) - o[ax];
            if (pos >= 0 and pos <= a[ax]) {
                r[ax] = pos / a[ax];
                in_num += 1;
            }
        }
        const result: bool = in_num == axnum;
        self.result = HitResult{
            .at = .{ r[m.X], r[m.Y] },
            .hit = result,
        };
    }
    pub fn hit(self: *const Self) HitResult {
        return self.result;
    }
};

pub const UVMap = struct {
    offset: m.vec2 = m.v2Zero(),
    mult: m.vec2 = m.v2Zero(),
};

pub const Navig = struct {
    screan: m.vec2,
    cursor: m.vec2,

    scann_sz: m.vec2,
    scann_aspect: m.vec2 = undefined,

    uv_map: UVMap,

    cursor_tex: u16,
    pub fn aspectScale(self: *const Navig) m.vec2 {
        const w, const h = self.scann_sz;
        const hscale = h / w;
        return .{ 1, hscale };
    }

    pub fn aspectScale3(self: *const Navig) m.vec3 {
        const w, const h = self.aspectScale();
        return .{ w, h, 1 };
    }

    pub fn scanPlacement(self: *const Navig) m.mat4 {
        const ws, const hs = self.screan;

        const mmin = @min(ws, hs);

        const padding = mmin * 0.05;
        const s: m.vec3 = .{ mmin * 0.9, mmin * 0.9, 1 };

        const saled = m.matScale(s);
        const moved = m.matTrans(.{ padding, -padding, 0 });
        const combinde = m.matXmat(moved, saled);

        return combinde;
    }

    pub const default = @This(){
        .screan = .{ 128, 128 },
        .cursor = m.v2Zero(),
        .scann_sz = m.v2One(),
        .uv_map = UVMap{},
        .cursor_tex = 0,
    };

    pub fn update(self: *Navig, glass: *const proto.LookingGlass, scale_s: m.vec2) void {
        const xoff, const yoff = glass.frac();
        const scann_xoff = switch (xoff + scale_s[0] > 1) {
            true => 1.0 - scale_s[0],
            false => xoff,
        };
        const scann_yoff = switch (yoff + scale_s[1] > 1) {
            true => 1.0 - scale_s[1],
            false => yoff,
        };

        self.uv_map = UVMap{
            .mult = scale_s,
            .offset = .{ scann_xoff, scann_yoff },
        };
    }

    pub fn log(self: *const Navig, consol: *Consolet) !void {
        try consol.print("UV *  : {d:.2} {d:.2}\n", //
            .{ self.uv_map.mult[0], self.uv_map.mult[1] });
        try consol.print("UV +- : {d:.2} {d:.2}\n", //
            .{ self.uv_map.offset[0], self.uv_map.offset[1] });
    }
};

pub fn graphView(fast_phi: f32) t.Ray {
    const phi = fast_phi * 0.1;

    const lower = m.vec3{ 0, -3, 0 };

    const from = m.vec3{ -2, 5, 5 } + lower;
    const center: m.vec3 = m.zero3() + lower;
    // const delta = m.vec3{ @cos(phi), 0, -@sin(phi) } * m.splat3d(2.3);
    _ = phi;

    const test_trace = t.Ray{
        .at = from,
        .to = center,
    };
    return test_trace;
}

pub fn toggle(b: bool) bool {
    return !b;
}

pub fn wrapUp(val: u8, total: u8) u8 {
    const last = val == total - 1;
    return if (last) 0 else val + 1;
}

pub fn wrapDown(val: u8, total: u8) u8 {
    const first = val == 0;
    return if (first) total - 1 else val - 1;
}

const xy = 2;
pub fn Panning_(vtpy: type) type {
    const Panning = struct {
        const Self = @This();
        start_at: vtpy = .{ 0, 0 },
        pan_delta: vtpy = .{ 0, 0 },
        active: bool = false,

        const Delta = struct {
            active: bool,
            delta: vtpy,
        };

        pub fn getDelta(self: *Self) Delta {
            return .{
                .active = self.active,
                .delta = self.pan_delta,
            };
        }

        pub fn update(self: *Self, input_active: bool, scann_pos: vtpy) void {
            // grap
            if (!self.active and input_active) {
                self.active = true;
                self.start_at = scann_pos;
                self.pan_delta = .{ 0, 0 };
            }

            // messure
            if (self.active) {
                self.pan_delta = scann_pos - self.start_at;
            }

            // release
            if (!input_active and self.active) {
                self.pan_delta = .{ 0, 0 };
                self.active = false;
            }
        }
    };
    return Panning;
}

test "panning motion" {
    var pan: Panning_(m.vec2) = .{};

    const steps: []const m.vec2 = &.{
        .{ 0, 1 },
        .{ 1, 1 },
        .{ 0, 1 },
        .{ -1, 1 },
    };

    var len: f32 = 0;
    var sum: m.vec2 = .{ 0, 0 };
    pan.update(true, sum);
    for (steps) |delta| {
        sum += delta;
        pan.update(true, sum);

        const dist = m.len3(m.stack(pan.getDelta().delta, 0));
        std.debug.print("dist is: {d}\n", .{dist});
        try std.testing.expect(dist > len);
        len = dist;
    }

    pan.update(false, .{ 128, 199 });

    const dist = m.len3(m.stack(pan.getDelta().delta, 0));
    std.debug.print("dist is: {d}\n", .{dist});
    try std.testing.expect(dist < 0.001);
}

pub const Consolet = NConsolet(4096);
fn NConsolet(n: u16) type {
    return struct {
        const Self = @This();
        pub const char_len = n;
        textal: std.mem.Allocator,
        buffer: std.ArrayList(u8),

        pub fn init(src: std.mem.Allocator) !Self {
            var self: Self = undefined;
            self.textal = src;
            self.buffer = try .initCapacity(self.textal, char_len);
            return self;
        }
        pub fn print(self: *Self, comptime fmt: []const u8, args: anytype) !void {
            try self.buffer.print(self.textal, fmt, args); //young blit space
        }
    };
}
