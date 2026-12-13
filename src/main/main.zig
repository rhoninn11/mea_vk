const std = @import("std");

const fonts = @import("../fonts.zig");
const files = @import("../files.zig");
const host = @import("../host.zig");

const m = @import("../math.zig");
const phys = @import("../phys.zig");
const mathdebug = @import("../math_debug.zig");

const sdlh = @import("../sdlh.zig");
const swch = @import("../swapchain.zig");
const gm = @import("../graphics_context.zig");
const descriptors = @import("../dset.zig");
const pipe = @import("../pipe.zig");

const vertex = @import("../vertex.zig");
const oklab = @import("../oklab.zig");
const map = @import("../map.zig");
const refils = @import("../refills.zig");
const devui = @import("../devui.zig");
const input = @import("../input.zig");
const debug = @import("../debug.zig");

const imgs = @import("../imgs/imgs.zig");
const proto = @import("../proto/proto.zig");

// PROPOSAL: const shader = @import("../shaders");

const utils_s = @import("../shaders/utils.zig");
const types_s = @import("../shaders/types.zig");
const utils = @import("../utils.zig");
const types = @import("../types.zig");
const addons = @import("../addons.zig");

//local
const frame = @import("frame.zig");
const vk_bits = @import("vk_bits.zig");
const vk = vk_bits.vk;

const OK_SWEEP: u8 = 128;
const OK_TEX_BASE: u8 = 32;

pub var time_glob: ?*addons.Timeline = null;
const Io = std.Io;
const Allocator = std.mem.Allocator;

//&&&

fn loadManyForm(access: host.EasyAcces, prefix: []const u8) !proto.ManyLayers {
    const io = access.io;
    const gpa = access.gpa;
    try files.ensureExists(io, prefix);

    if (access.opts.clear) {
        try std.Io.Dir.cwd().deleteTree(io, prefix);
        try files.ensureExists(io, prefix);
    }

    return proto.loadMany(io, gpa, prefix) catch |err| blk: {
        if (err == proto.cases.justRestart) {
            break :blk try proto.loadMany(io, gpa, prefix);
        }
        return error.manyLayersFailed;
    };
}

fn getAlphabet(easy: host.EasyAcces, cache_loc: []const u8) !fonts.Alphabet {
    const io = easy.io;
    const gpa = easy.gpa;
    // font
    var font: fonts.FontRendering = try fonts.FontRendering.init(io, gpa, "fs/opensans.ttf");
    defer font.deinit(gpa);

    return fonts.Alphabet.init(
        io,
        gpa,
        &font,
        cache_loc,
    );
}

pub fn theDeepest(access: host.EasyAcces) !void {
    const store_font_there = "fs/opensans.serdes";
    const load_layer_from = "fs/serdes";

    var abc = try getAlphabet(access, store_font_there);
    defer abc.deinit(access.gpa);

    var manyBsl = try loadManyForm(access, load_layer_from);
    defer manyBsl.deinit(access.gpa);

    const grid = types_s.GridSize.g64;
    // var glass = proto.LookingGlass.init(&many.layers[0], grid);
    std.debug.print("+++ are we here\n", .{});
    var glass = proto.LookingGlass.initFromMany(&manyBsl, grid, 0);

    var navig = glass.getNavig();
    const gpa = access.gpa;
    const gc = access.gm;
    var window = access.sdlh;

    // ^ without addons
    // SWAPCHAIN ZONE
    const a = addons;
    const sht = types_s;
    const swap = swch;
    const swap_ctx: swap.SwapchainContext = .{
        .gc = access.gm,
        .imga = access.imga,
    };

    var inflight_num: u8 = undefined;
    var resolution_extent = try window.winExtent();
    var swapchain = try swap.Swapchain.init(&swap_ctx, gpa, resolution_extent);
    defer swapchain.deinit() catch std.debug.print("... well swag chain deinit failed\n", .{});

    inflight_num = @intCast(swapchain.swap_images.len);
    std.debug.print("+++ Serial frames {}\n", .{inflight_num});

    const general_cpool = try vk_bits.mainCommandQueue(gc);
    defer gc.dev_api.destroyCommandPool(general_cpool, null);
    const pic = gm.CmdsCtx{ .gc = gc, .pool = general_cpool };

    // DESCRIPTOR SET ZONE
    const dset = descriptors;
    {
        const _64kb = 1 << 16;
        var stack_dset: [_64kb]u8 = undefined;
        var stalloc: std.heap.FixedBufferAllocator = .init(stack_dset[0..]);
        const dsa = stalloc.allocator();
        _ = dsa;
    }

    var desets_arena: std.heap.ArenaAllocator = .init(gpa);
    defer desets_arena.deinit();
    const aa = desets_arena.allocator();

    const _8k = 1 << 13;
    std.debug.assert(grid.total * 2 == _8k);

    const instpool_num = grid.total * 2;

    const storage_b_sz = @sizeOf(sht.SmolInst) * instpool_num;
    _ = storage_b_sz;

    const lazy_opt: dset.ShadyGroup.Options = .{
        .swapchain_lan = inflight_num,
        .atlas_size = dset.ATLAS_MAX,
        .ubo_size = @sizeOf(sht.GroupData),
        .storag_size = @sizeOf(sht.PerInstance) * instpool_num,
    };
    const ctx = dset.DsetCtx{
        .gc = gc,
        .gpa = aa,
    };
    var lazy_shady: dset.ShadyGroup = try .init(ctx, lazy_opt);
    defer lazy_shady.deinit(ctx);

    // PIPLINE ZONE
    const render_pass = try pipe.createRenderPass(
        gc,
        swapchain.surface_format.format,
        swapchain.depth_images[0].vk_format,
    );
    defer gc.dev_api.destroyRenderPass(render_pass, null);

    const desc_sets = lazy_shady.layout();
    const push_const_ranges = gm.PushConstant.Ranges();
    const pipeline_layout = try gc.dev_api.createPipelineLayout(&.{
        .flags = .{},
        .p_set_layouts = &desc_sets,
        .set_layout_count = desc_sets.len,
        .p_push_constant_ranges = push_const_ranges.ptr,
        .push_constant_range_count = @intCast(push_const_ranges.len),
    }, null);
    defer gc.dev_api.destroyPipelineLayout(pipeline_layout, null);

    var framebuffers = try vk_bits.createFramebuffers(
        gc,
        gpa,
        render_pass,
        swapchain,
    );
    defer vk_bits.destroyFramebuffers(gc, gpa, framebuffers);

    // pipelines
    const pipe_mod: pipe.Moduler = .{
        .gc = gc,
        .layout = pipeline_layout,
    };

    var num: u8 = 0;
    const all_brush = std.enums.values(pipe.EBrush);
    var pipelines: [all_brush.len]vk.Pipeline = undefined;
    for (0.., all_brush) |i, pencil| {
        pipelines[i] = try pipe_mod.createPipeline(render_pass, pencil);
        num += 1;
    }
    defer for (0..num) |i| {
        pipe_mod.destroyPipelin(pipelines[i]);
    };

    var repo = try vertex.repoSpawn(gpa, &pic);
    defer repo.deinit(gc);
    std.debug.print("+++ Verts on gpu: {d}\n", .{repo.total});

    var state: frame.FrameState = .{
        .model_idx = 0,
        .persp = .graphView,
        .alt_shader = false,
        .ok_tex_base = oklab.OK_TEX_BASE,
        .ok_group = .{ .base = map.instablo.get(.okg).beg, .num = oklab.OK_SWEEP },
        .char_group = .{ .base = map.instablo.get(.text).beg, .num = 0 },
        .layer_group = .{ .base = map.instablo.get(.layer).beg, .num = 0 },
        .grig_group = .{ .base = map.instablo.get(.cubes).beg, .num = 0 },
        .nav = &navig,
        .img_draw_data = null,
    };

    state.grig_group.num = grid.total;

    const draw_instanced_attempt: gm.DrawInfo = .{
        .pipeline = pipelines,
        .pipeline_layout = pipeline_layout,
        .uniform_dsets = lazy_shady.uniforms.d_set_arr,
        .storage_dsets = lazy_shady.storage.d_set_arr,
        .texture_dset = lazy_shady.omnitex.d_set_arr.items[0],
        .models = &repo,
    };

    // grid saved
    const spacing = 0.1;
    const size = 0.04;
    try refils.gridPrefil(lazy_shady.storage, grid, spacing);

    // textures
    const g64 = sht.GridSize.g64;

    var all_imgs: imgs.ManyImages = try .init(access.gpa, access.imga);
    defer all_imgs.deinit();

    const imga = access.imga;
    const tex_info = imgs.TexInfo{
        .pic = &pic,
        .imga = imga,
        .staga = access.staga,
    };
    const tex_prepers: imgs.PrepBy = .{
        .pic = &pic,
        .staga = access.staga,
    };
    {
        // TEXMAP: 0 - 3 few, mostly test textures
        const basic_tex_set: [3]anyerror!imgs.VkImage = .{
            imgs.vulkanTexture(&tex_info, g64, &imgs.tex_rgb, .default),
            imgs.vulkanTexture(&tex_info, g64, &imgs.tex_focus_frame, .nearest),
            imgs.vulkanTexture(&tex_info, g64, &imgs.tex_r, .default),
        };
        const basic_idx = 0;
        inline for (0.., basic_tex_set) |i, risky_rgba| {
            const rgba = try risky_rgba;
            try all_imgs.append(&rgba);
            lazy_shady.omnitex.updateTexture(0, &rgba, basic_idx + i);
        }
        // NOT EVEN USED?
    }
    // TEXMAP: 4 for atlas
    const atlas_sz = fonts.font_g;
    var vki_glyph_atlas = try imgs.U8Image.init(access.gm, imga, atlas_sz);
    errdefer vki_glyph_atlas.deinit(imga);
    try vki_glyph_atlas.imgCompleate(pic.gc, .font);
    lazy_shady.omnitex.updateTexture(0, &vki_glyph_atlas, 4);
    try vki_glyph_atlas.texPrep(tex_prepers, atlas_sz, abc.char_atlas);
    try all_imgs.append(&vki_glyph_atlas);

    // TEXMAP: 5 scan raw data
    // TEXMAP: 6 scan raw data
    var to_update: [2]imgs.VkImage = blk: {
        const glass_g = glass.img_sz;
        var mono = try imgs.U16Image.init(access.gm, imga, glass_g);
        errdefer mono.deinit(imga);
        var borders = try imgs.U8Image.init(access.gm, imga, glass_g);
        errdefer borders.deinit(imga);

        try mono.imgCompleate(pic.gc, .nearest);
        try borders.imgCompleate(pic.gc, .nearest);

        try all_imgs.append(&mono);
        try all_imgs.append(&borders);

        lazy_shady.omnitex.updateTexture(0, &mono, 5);
        lazy_shady.omnitex.updateTexture(0, &borders, 6);

        try mono.texPrep(tex_prepers, glass_g, glass.scan_raw.pixels);
        try borders.texPrep(tex_prepers, glass_g, glass.scan_lyr.pixels);

        break :blk [2]imgs.VkImage{ mono, borders };
    };
    // ----------

    const ok_snake = try oklab.OkUnderstanding.init(
        gpa,
        &tex_info,
        &lazy_shady.omnitex,
        &all_imgs,
        sht.GridSize.g128,
    );

    // For frame recording
    const max_in_flight_slots = 4;
    std.debug.assert(inflight_num <= max_in_flight_slots);

    // recorders
    var inflight_stack: [1024]u8 = undefined;
    var loc_stack: std.heap.FixedBufferAllocator = .init(inflight_stack[0..1024]);
    var loc_fba = loc_stack.allocator();

    const cmdbufs: []vk.CommandBuffer = try loc_fba.alloc(vk.CommandBuffer, inflight_num);
    const pools: []vk.CommandPool = try loc_fba.alloc(vk.CommandPool, inflight_num);
    const recorders: []gm.FrameRecorder = try loc_fba.alloc(gm.FrameRecorder, inflight_num);
    const frame_cmd_pool_cfg: vk.CommandPoolCreateInfo = .{
        .queue_family_index = gc.graphics_queue.family,
        .flags = .{ .transient = true },
    };

    var slot: u8 = 0;
    for (0..inflight_num) |_| {
        pools[slot] = try gc.dev_api.createCommandPool(&frame_cmd_pool_cfg, null);
        recorders[slot] = gm.FrameRecorder{
            .id = @intCast(slot),
            .gm = pic.gc,
            .pool = pools[slot],
            .cmds = &cmdbufs[slot],
        };
        slot += 1;
    }
    defer for (0..slot) |i| gc.dev_api.destroyCommandPool(pools[i], null);

    try devui.integrate(
        &access.sdlh.ctx.window.?,
        access.gm,
        inflight_num,
        render_pass,
    );
    defer devui.shutdown();

    // Related to scene
    var timeline = a.Timeline.init(access.io);
    var timeline1 = a.Timeline.init(access.io);
    time_glob = &timeline;
    var perf_stats = a.PerfStats.init(access.io);
    var vk_state: swap.Swapchain.PresentState = .optimal;

    const s_interval = std.time.us_per_s;
    timeline1.arm(s_interval * 0.5);

    var freefly: utils.Freeflyer = .def;
    _ = &freefly;
    var orbital: utils.Orbiter = .default;
    orbital.inertia.phx = .default;

    const IVec3 = phys.InertiaPack(m.vec3);
    var inertia = IVec3.Inertia.init(.{ orbital.phi_raw, 0, 0 });
    inertia.phx = .default;

    var dbgmonit = debug.DbgMonitor{};

    //state
    var ok_phi: f32 = 0;
    var glyph_phi: f32 = 0;
    var tracker_phi: f32 = 0;
    var font_x_phi: f32 = 0;
    var ok_slider: utils.Slider = .initMid(0, OK_SWEEP - 1);

    sdlh.wheel.up = .{ .a = &ok_slider, .f = utils.Slider.incX5 };
    sdlh.wheel.down = .{ .a = &ok_slider, .f = utils.Slider.decX5 };
    var smooth_scale: utils.Smooth = .{};

    var last_mouse_pos: m.ivec2 = .{ 0, 0 };
    var panner = proto.GlassPan.init(&glass);

    // main loop
    const text_sz_base: fonts.TextSz = .{};
    const screen_info_size = a.Consolet.char_len;
    var text_scratch: [screen_info_size]u8 = undefined;
    var layer_select_window: bool = true;
    var slider_val: c_int = 15;

    while (!window.shoudClose()) {
        errdefer std.debug.print("!?! problem in main loop\n", .{});
        var fca: std.heap.FixedBufferAllocator = .init(text_scratch[0..]);
        var screan_text: a.Consolet = try .init(fca.allocator());
        try screan_text.print("\n\n", .{}); //young blit space

        access.sdlh.pollEvents();
        const win_sz = try access.sdlh.winExtent();
        const win_sz_v2 = m.vec2{ m.floaty(win_sz.width), m.floaty(win_sz.height) };

        if (!a.visible(win_sz)) {
            // while minimalized.
            try access.io.sleep(.fromMilliseconds(50), .real);
            continue;
        }

        layer_slider: {
            devui.newFrame();
            defer state.img_draw_data = devui.finalizeFrame();
            _ = devui.beginWindow("layer selection window", &layer_select_window, 0);
            devui.text("Scan slices selection:");
            _ = devui.intSlider("slide", &slider_val, 0, proto.ManyLayers.TEST_LIMIT - 1);
            devui.endWindow();

            const in_sync = glass.selectionRefresh(@intCast(slider_val));
            if (in_sync) break :layer_slider;

            const glass_g = glass.img_sz;
            const monopix = glass.scan_raw.pixels;
            const borderpix = glass.scan_lyr.pixels;
            try to_update[0].texPrep(tex_prepers, glass_g, monopix);
            try to_update[1].texPrep(tex_prepers, glass_g, borderpix);
        }

        var coords: a.Coords = .init(win_sz_v2);
        const ptr_loc = sdlh.peekPointer();
        coords.update(ptr_loc);

        navig.screan = win_sz_v2;
        navig.cursor = ptr_loc;
        navig.cursor_tex = OK_TEX_BASE + ok_slider.curr;

        input.updateAxes();

        perf_stats.messure(access.io);
        timeline.update(access.io);
        timeline1.update(access.io);

        const td = timeline.deltaS();
        const td1 = timeline1.deltaS();

        ok_phi += td1 * 0.1;
        glyph_phi += td1 * 0.13;
        tracker_phi += td1 * 3;
        font_x_phi += td1 * 0.67;

        if (input.exit_trig.fired()) window.closeWindow();
        if (input.time_trig.fired()) timeline1.passageToggle();

        if (input.shader_reset_trigger.fired()) state.alt_shader = true;
        switch (state.persp) {
            .graphView => {
                const refresh_cond = glass.update(&input.glass_input, td);
                if (refresh_cond) state.alt_shader = false;
                panner.update(&input.pan_input, last_mouse_pos);
                try screan_text.print("+++ mouse x {d}, mouse y {d}\n", .{ last_mouse_pos[0], last_mouse_pos[1] });
            },
            .omni => {
                freefly.update(td, &input.glass_input);
            },
        }
        glass.swiperUpdate(td);

        // orbit control
        smooth_scale.update(td, ok_slider.frac());

        const shu = utils_s;
        const zoom_scale = smooth_scale.out() * 0.95 + 0.05;
        navig.update(&glass, zoom_scale);
        try navig.log(&screan_text);

        const dbg_data = debug.DbgMonitor.DbgVals{
            .phi = orbital.p.phi,
            .inst_num = state.layer_group.num,
            .observer_pos = orbital.pos(),
            .win_size = win_sz,
        };

        const debug_on_console = false;
        var dbg_scratch: [2048]u8 = undefined;
        var dbg_write = std.Io.Writer.fixed(&dbg_scratch);
        try dbgmonit.update(access.io, &dbg_data, &dbg_write, debug_on_console);

        { // simple trigger actions
            if (input.slide_r_trig.fired()) {
                state.model_idx = a.wrapUp(state.model_idx, repo.head);
            }

            if (input.slide_l_trig.fired()) {
                state.model_idx = a.wrapDown(state.model_idx, repo.head);
            }

            if (input.dbg_trig.fired()) {
                dbgmonit.enabled = a.toggle(dbgmonit.enabled);
            }

            if (input.inverse_tirg.fired()) {
                glass.inverse = a.toggle(glass.inverse);
            }

            if (input.persp_switch.fired()) {
                state.persp = switch (state.persp) {
                    .omni => .graphView,
                    .graphView => .omni,
                };
            }

            if (input.zero_trig.fired()) {
                std.debug.print("+++ zeroing looking glass\n", .{});
                glass.zero();
            }

            if (input.swipe_trig.fired()) {
                std.debug.print("+++ layer swipe starts\n", .{});
                glass.swiper.begin();
            }
        }

        const px, const py = glass.pos;
        try screan_text.print("looking_glass pos x:{d:>6}|y:{d:>6}\n", .{ px, py });
        // try dyn_text.print(txta, "blit info x:{d:>6.2}|y:{d:>6.2}\n", .{ blit_x.w, blit_x.h });

        {
            const ppos = freefly.p.head;
            const mdbg = mathdebug;
            var line: [128]u8 = undefined;
            var writer = std.Io.Writer.fixed(&line);
            try mdbg.basicV3(ppos, &writer);
            try writer.flush();
            try screan_text.print("{s}\n", .{writer.buffered()});
        }

        const hit = coords.hit();
        if (hit.hit) {
            // when mouse inside area
            const scale_frac = navig.uv_map.mult * hit.at;
            last_mouse_pos = shu.asScaledIvec2(glass.img_sz, scale_frac);

            const pd = panner.delta;
            try screan_text.print("{s:<16} | x:{d:>6} y:{d:>6}\n", .{ "pan delta", pd[0], pd[1] });
            // try dyn_text.print(txta, "{s:<16} | x:{d:>6.2} y:{d:>6.2}\n", .{ "cursor at", x, y });
        } else {
            _ = input.sample_tirg.fired();
        }

        try swapchain.waitCurrentFrame();
        const img_idx = swapchain.image_index;
        const storage_mapping = lazy_shady.storage.buff_arr.items[img_idx].?.mapping.?;
        const uniform_mapping = lazy_shady.uniforms.buff_arr.items[img_idx].?.mapping.?;
        const instances: [*]sht.PerInstance = @ptrCast(@alignCast(storage_mapping));
        const uniforms: [*]sht.GroupData = @ptrCast(@alignCast(uniform_mapping));

        const virt_ray: types.Ray = switch (state.persp) {
            .omni => freefly.viewRay(),
            .graphView => a.graphView(tracker_phi),
        };

        { // instance data manip
            try refils.unifomRefil(
                uniforms,
                timeline1.total_s,
                size,
                win_sz,
                virt_ray,
            );
            _ = map.instablo;

            if (state.alt_shader) {
                try glass.recoverKinecticDefault(instances);
            } else {
                try glass.bakeScannData(instances);
                try glass.bakePeaks(instances, &state.layer_group);
            }

            try ok_snake.display(instances, state.ok_group, ok_phi);

            // text content selection
            const dyna_dyna_text = switch (dbgmonit.enabled) {
                true => dbg_write.buffered(),
                false => screan_text.buffer.items,
            };
            try fonts.TextBlitter //
                .init(&abc, &state, text_sz_base)
                .contentBlit(instances, win_sz_v2, dyna_dyna_text);
        }

        try frame.recordFrame(
            &recorders[img_idx],
            swapchain.extent,
            render_pass,
            framebuffers,
            &draw_instanced_attempt,
            &state,
        );
        if (vk_state == .suboptimal or a.extentDiffer(resolution_extent, win_sz)) {
            resolution_extent = win_sz;
            try gc.dev_api.deviceWaitIdle();
            swapchain.recreate(resolution_extent) catch |err| {
                std.debug.print("!!! hit error at recreate |> {s}\n", .{@errorName(err)});
                std.debug.print("!!! prev win_size w:{d} h:{d}\n", .{ win_sz.width, win_sz.height });
                try access.io.sleep(std.Io.Duration.fromMilliseconds(2000), .real);

                access.sdlh.pollEvents();
                const new_win_size = try access.sdlh.winExtent();
                std.debug.print("!!! new win_size w:{d} h:{d}\n", .{ new_win_size.width, new_win_size.height });
                return;
            };

            vk_bits.destroyFramebuffers(gc, gpa, framebuffers);
            framebuffers = try vk_bits.createFramebuffers(
                gc,
                gpa,
                render_pass,
                swapchain,
            );

            // with new resolution for all
            for (recorders) |*recorder| {
                try frame.recordFrame(
                    recorder,
                    swapchain.extent,
                    render_pass,
                    framebuffers,
                    &draw_instanced_attempt,
                    &state,
                );
            }
        }

        const cmdbuf = cmdbufs[swapchain.image_index];
        vk_state = swapchain.present(cmdbuf) catch |err| switch (err) {
            error.OutOfDateKHR => swap.Swapchain.PresentState.suboptimal,
            else => |narrow| {
                std.debug.print("+++ some other presentation error {s}\n", .{@errorName(narrow)});
                return narrow;
            },
        };
    }
    const nothing_to_save = true;
    if (window.shoudClose() and nothing_to_save) {
        std.debug.print("+++ Fast exit, no cleanups:D\n", .{});
        std.process.exit(0);
    }
    try swapchain.waitForAllFences();
    try gc.dev_api.deviceWaitIdle();
}
