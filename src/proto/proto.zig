const std = @import("std");
const utils = @import("../utils.zig");
const meagen = @import("../gen/meagen.pb.zig");
const addon = @import("../addons.zig");
const dset = @import("../dset.zig");
const motion = @import("../motion.zig");
const sht = @import("../shaders/types.zig");
const shu = @import("../shaders/utils.zig");

const types = @import("../types.zig");
const m = @import("../math.zig");
const input = @import("../input.zig");
const files = @import("../files.zig");
const oklab = @import("../oklab.zig");
const img = @import("../imgs/imgs.zig");

pub const uHdr = extern union {
    byte: [2]u8,
    hdr: u16,
};

inline fn imgType(_img: meagen.Image) meagen.ImgType {
    return _img.info.?.img_type;
}
inline fn imgAsVi2(_img: *const meagen.Image) [2]u32 {
    const info = _img.info.?;
    return .{
        info.width,
        info.height,
    };
}

const synth = @import("synth.zig");
const dual = @import("dual.zig");

pub const cases = dual.cases;
const DualDataImage = dual.DualImageData;
pub const ManyLayers = dual.ManyLayers;
pub const loadMany = dual.LoadMany;

const xy = 2;
pub const GlassPan = struct {
    glass: *LookingGlass,
    panner: addon.Panning_(m.ivec2),
    delta: m.ivec2 = .{ 0, 0 },

    pub fn init(glass: *LookingGlass) GlassPan {
        return .{
            .glass = glass,
            .panner = .{},
        };
    }

    pub fn update(self: *GlassPan, axes: *const input.HoldAxis, scann_pos: m.ivec2) void {
        const activation = axes.value();
        var input_active = false;
        for (0..axes.axn()) |i| {
            input_active |= activation[i].active();
        }

        self.panner.update(input_active, scann_pos);
        const pan = self.panner.getDelta();
        if (!pan.active) {
            self.delta = .{ 0, 0 };
            return;
        }

        const move_delta: m.ivec2 = pan.delta - self.delta;
        defer self.delta = pan.delta;

        inline for (0..2) |ax| { //XY
            const delta_ax = move_delta[ax];
            const move = motion.Axis.fromInt(delta_ax).invese();
            for (0..@abs(delta_ax)) |_|
                _ = self.glass.sliders[ax].drive(move);
        }
    }
};

const MaxTraceLen = 4096;
const LayerTrace = [8][MaxTraceLen][2]u16;

pub const LookingGlass = struct {
    pos: m.i32vec2,
    sliders: [2]utils.Slider,
    win_sz: sht.GridSize,

    img_sz: sht.GridSize,
    scan_raw: *const meagen.Image,
    scan_lyr: *const meagen.Image,
    inverse: bool = false,
    layers: *const ManyLayers,
    prev_idx: u8 = 255,
    trace: LayerTrace = @splat(@splat(@splat(0))),

    in_swipe: bool = false,
    in_swipe_for: f32 = 0,

    pub fn init2(from: *ManyLayers, g_sz: sht.GridSize, idx: u8) LookingGlass {
        _ = idx;
        return init(from, g_sz);
    }

    pub fn init(xd: *ManyLayers, g_sz: sht.GridSize) LookingGlass {
        const from = &xd.layers[0];

        std.debug.assert(from.raw_data.info.?.img_type == meagen.ImgType.HDR);
        std.debug.assert(from.layer_data.info.?.img_type == meagen.ImgType.MONO);

        const src = &from.raw_data.info.?;

        var self = LookingGlass{
            .pos = .{ 0, 0 },
            .win_sz = g_sz,
            .scan_raw = &from.raw_data,
            .scan_lyr = &from.layer_data,
            .img_sz = sht.shu.xyGrid(@intCast(src.width), @intCast(src.height)),
            .sliders = undefined,
            .layers = xd,
        };

        self.sliders[m.X] = .init(0, m.u16cast(self.limX(self.scan_raw)));
        self.sliders[m.Y] = .init(0, m.u16cast(self.limY(self.scan_raw)));

        return self;
    }

    pub fn selectionRefresh(self: *LookingGlass, idx: u8) bool {
        if (idx == self.prev_idx) return false;
        defer self.prev_idx = idx;

        const selected = &self.layers.layers[idx];
        self.scan_raw = &selected.raw_data;
        self.scan_lyr = &selected.layer_data;

        const target = self.scan_lyr;
        self.traceGrab(target, false);
        // self.tracePrintCheck(target);
        return true;
    }

    fn traceGrab(self: *LookingGlass, target: *const meagen.Image, vebose: bool) void {
        const shape = imgAsVi2(target);
        defer std.debug.print("+++ shape {any}\n", .{shape});

        const a_samples = shape[0];
        const b_samples = shape[1];
        std.debug.assert(b_samples < MaxTraceLen);
        const masks: []const u8 = &.{ 0x01, 0x02, 0x04, 0x08 };

        for (0..masks.len) |idx_trace| {
            var present: u32 = 0;
            defer if (present == b_samples and vebose)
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
                self.trace[idx_trace][bb] = coord;
            }
        }
    }

    fn tracePrintCheck(self: *const LookingGlass, target: *const meagen.Image) void {
        const shape = imgAsVi2(target);
        for (0..shape[1]) |b| {
            const cord = self.trace[0][b];
            std.debug.print("+++  {d} - {d}\n", .{ cord[1], cord[0] });
        }
    }

    inline fn limX(self: *const @This(), _img: *const meagen.Image) i32 {
        const src_size = _img.info.?;
        return @as(i32, @intCast(src_size.width)) - @as(i32, @intCast(self.win_sz.w)) - 1;
    }
    inline fn limY(self: *const @This(), _img: *const meagen.Image) i32 {
        const src_size = _img.info.?;
        return @as(i32, @intCast(src_size.height)) - @as(i32, @intCast(self.win_sz.h)) - 1;
    }

    pub fn zero(self: *LookingGlass) void {
        for (&self.sliders) |*lim| lim.boundMin();
        self.pos = @splat(0);
    }

    pub fn initSwipe(self: *LookingGlass) void {
        self.in_swipe = true;
        self.in_swipe_for = 0;
        self.zero();
    }
    pub fn swipeUpdate(self: *LookingGlass, td: f32) void {
        if (!self.in_swipe) return;

        self.in_swipe_for += td;
        std.debug.print("+++ in swipe motion for {d:.2} in swipe {any}\n", //
            .{ self.in_swipe_for, self.in_swipe });

        if (self.in_swipe_for > 2) {
            self.in_swipe = false;
            std.debug.print("+++ swipe finished\n", .{});
        }
    }

    pub fn update(self: *LookingGlass, input_axes: *const input.HoldAxis, td: f32) bool {
        const px_speed: f32 = 400;

        const signals = input_axes.value();
        const times = @max(1, m.uinty(px_speed * td));

        var lims = &self.sliders;
        for (0..times) |_| {
            self.pos[0] = lims[0].drive(signals[0]).curr;
            self.pos[1] = lims[1].drive(signals[1]).curr;
        }

        const is_moveing = signals[m.X] != motion.Axis.none or signals[m.Y] != motion.Axis.none;
        return is_moveing;
    }

    pub fn frac(self: *const LookingGlass) m.vec2 {
        return m.asfVec2(self.pos) / shu.asVec2(self.img_sz);
    }

    pub fn zoomAspectR(self: *const LookingGlass, zoom_scale: f32) m.vec2 {
        const aspect = m.vec2{ 1, shu.gridAspect(self.img_sz) };
        return aspect * m.splat2d(zoom_scale);
    }
    const Navig = addon.Navig;
    pub fn getNavig(self: *const LookingGlass) Navig {
        var navig = Navig.default;
        navig.scann_sz = shu.asVec2(self.img_sz);
        navig.scann_aspect = navig.aspectScale();
        return navig;
    }

    const LookingSpot = struct { x: u16, y: u16 };

    fn lookingSpot(self: *LookingGlass, i: usize) LookingSpot {
        const x = @mod(i, @as(usize, @intCast(self.win_sz.w)));
        const y = i / @as(usize, @intCast(self.win_sz.w));
        std.debug.assert(y < self.win_sz.h);

        return LookingSpot{ .x = @intCast(x), .y = @intCast(y) };
    }

    fn lookingIdx(self: *LookingGlass, i: usize) usize {
        const spot = lookingSpot(self, i);
        const img_x = @as(usize, @intCast(self.pos[0])) + spot.x;
        const img_y = @as(usize, @intCast(self.pos[1])) + spot.y;

        const _info = self.scan_raw.info.?;
        const w = _info.width;

        return w * img_y + img_x;
    }

    inline fn hdrVal(self: *const LookingGlass, lo_idx: usize) u16 {
        var hdr_val: uHdr = undefined;
        hdr_val.byte[0] = self.scan_raw.pixels[lo_idx * 2];
        hdr_val.byte[1] = self.scan_raw.pixels[lo_idx * 2 + 1];
        return hdr_val.hdr;
    }

    inline fn stdval(self: *const LookingGlass, lo_idx: usize) u8 {
        return self.scan_lyr.pixels[lo_idx];
    }

    pub fn scanValNorm(self: *LookingGlass, i: usize) f32 {
        const U16max: f32 = 1 << 16;
        const uval = self.hdrVal(self.lookingIdx(i));
        const fval = @as(f32, @floatFromInt(uval));
        const norm = fval / U16max;

        return if (self.inverse) 1 - norm else norm;
    }

    pub fn layerVal(self: *LookingGlass, i: usize) u8 {
        return self.stdval(self.lookingIdx(i));
    }

    const TRIM_FACTOR = 0.4;
    const INST_LIM = 8096 + 4096;

    pub fn bakeScannData(self: *LookingGlass, instances: [*]sht.PerInstance) !void {
        return bakeRidges(self, instances, true);
    }
    pub fn recoverKinecticDefault(self: *LookingGlass, instances: [*]sht.PerInstance) !void {
        return bakeRidges(self, instances, false);
    }

    // ----- VK Instances -----
    pub fn bakeRidges( // bakes highth map into instance data
        self: *LookingGlass,
        instances: [*]sht.PerInstance,
        enabled: bool,
    ) !void {
        const total = self.win_sz.total;

        std.debug.assert(total <= INST_LIM);
        const stack_size = INST_LIM * @sizeOf(sht.PerInstance);
        var stack_mem: [stack_size]u8 = undefined;

        var provider: std.heap.FixedBufferAllocator = .init(&stack_mem);
        const local_a = provider.allocator();

        var scratchpad = try local_a.alloc(sht.PerInstance, total);
        @memcpy(scratchpad, instances);

        for (0..total) |i| {
            var prev_one: sht.PerInstance = scratchpad[i];
            const level = self.scanValNorm(i);

            const tresholded_h = @max(0, ((level - TRIM_FACTOR) / (1 - TRIM_FACTOR)));
            // TODO: depth can be controlled by push constant mode i guess
            prev_one.depth_ctrl[0] = if (enabled) 1 else 0;
            prev_one.depth_ctrl[1] = tresholded_h;

            scratchpad[i] = prev_one;
        }

        @memcpy(instances, scratchpad);
    }

    pub fn bakePeaks( // bakes peek representation into instance data
        self: *LookingGlass,
        instances: [*]sht.PerInstance,
        group: *types.InstGroup,
    ) !void {
        const total_cells = self.win_sz.total;
        const layer_inst_total = self.win_sz.total / 2;

        const stack_size = INST_LIM * @sizeOf(sht.PerInstance);
        var stack_mem: [stack_size]u8 = undefined;

        var on_stack_alloc: std.heap.FixedBufferAllocator = .init(&stack_mem);
        const fba = on_stack_alloc.allocator();

        const src_cells_data = try fba.alloc(sht.PerInstance, total_cells);
        const scratchpad = try fba.alloc(sht.PerInstance, layer_inst_total);
        var dbg_info: std.ArrayList(u8) = try .initCapacity(fba, 4096);
        defer dbg_info.deinit(fba);

        @memcpy(src_cells_data, instances);
        var inst_idx: u16 = 0;

        for (0..total_cells) |i| {
            var src_inst: sht.PerInstance = src_cells_data[i];
            const level = self.scanValNorm(i);
            const tresholded_h = @max(0, ((level - TRIM_FACTOR) / (1 - TRIM_FACTOR)));

            const layer_val = self.layerVal(i);
            if (layer_val == 0) continue;

            const spot = self.lookingSpot(i);
            _ = spot;

            const color = selectLayerColor(layer_val);
            src_inst.depth_ctrl[1] = tresholded_h;
            src_inst.srgb = color;

            scratchpad[inst_idx] = src_inst;
            inst_idx += 1;
        }

        if (inst_idx > 0) {
            @memcpy(instances + group.base, scratchpad[0..inst_idx]);
        }
        group.num = inst_idx;
    }
    // ----- VK Instances -----

    // TODO: making some space
    const LookingOk = struct {
        grid: sht.GridSize,
        size: m.vec2,
        pix: []u8,

        pub fn deinit(self: *LookingOk, gpa: std.mem.Allocator) void {
            gpa.free(self.pix);
        }
    };

    const colors: []const [4]u8 = &.{
        .{ 255, 0, 0, 255 },
        .{ 0, 255, 0, 255 },
        .{ 0, 0, 255, 255 },
        .{ 255, 128, 0, 255 },
        .{ 255, 0, 128, 255 },
        .{ 255, 128, 128, 255 },
        .{ 128, 255, 0, 255 },
        .{ 0, 255, 128, 255 },
    };
    const discard: []const u8 = &.{ 0, 0, 0, 0 };

    pub fn selectLayerColor(layer_val: u8) m.vec4 {
        var layer_color: [4]u8 = .{ 0, 0, 0, 255 };
        for (0.., colors) |jj, color| {
            const shift: u3 = @as(u3, @intCast(jj));
            const mask: u8 = @as(u8, 1) << shift;
            if (layer_val & mask == mask) {
                layer_color = color;
            }
        }

        var outty: m.vec4 = undefined;
        inline for (0.., layer_color) |i, v| outty[i] = m.floaty(v) / 255;
        return layer_color;
    }

    inline fn isBitLIt(byte: u8, bit: usize) bool {
        return ((byte >> @intCast(bit)) & 1) == 1;
    }

    pub fn sampleLayers(self: *const LookingGlass, gpa: std.mem.Allocator) !LookingOk {
        const gsz = self.img_sz;
        const layer_num = 8;

        var depths = try gpa.alloc(u16, layer_num * gsz.h);
        defer gpa.free(depths);
        @memset(depths, 60000);

        for (0..gsz.h) |yy| {
            for (0..gsz.w) |x| {
                const pix_idx = yy * gsz.w + x;
                const phase_marker = self.stdval(pix_idx);

                for (0..8) |i| {
                    const marked = isBitLIt(phase_marker, i);
                    if (marked) {
                        depths[yy * 8 + i] = @intCast(x);
                    }
                }
            }
        }

        var sample = LookingOk{
            .grid = gsz,
            .size = shu.asVec2(gsz),
            .pix = try gpa.alloc(u8, gsz.total * @sizeOf(u32)),
        };
        errdefer sample.deinit(sample);

        const line_depth = 1;
        for (0..gsz.h) |yy| {
            for (0..gsz.w) |x| {
                const pix_idx = yy * gsz.w + x;
                const pix_mem = pix_idx * 4;
                const write_slot = sample.pix[pix_mem .. pix_mem + 4];

                var blanc = true;
                for (0..layer_num) |i| {
                    const depth_at = yy * layer_num + i;
                    const depth = depths[depth_at];
                    inline for (0..line_depth) |margin| {
                        if (depth + margin == x) {
                            @memmove(write_slot, colors[i][0..]);
                            blanc = false;
                        }
                    }
                }
                if (blanc) @memmove(write_slot, discard);
            }
        }

        return sample;
    }
};
