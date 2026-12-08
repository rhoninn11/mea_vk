const std = @import("std");

const glfw = @import("third_party/glfw.zig");
const sdl = @import("sdl3");

const motion = @import("motion.zig");
const Trigger = motion.Trigger;

pub var time_trig: Trigger = .{};

pub const HoldAxis = motion.msdl.HoldAxis;

pub var glass_input: HoldAxis = undefined;
pub var plr_input: HoldAxis = undefined;
pub var pan_input: HoldAxis = undefined;

const KeyActionSdl = motion.msdl.KeyAction;
const Tied = struct {
    key: sdl.keycode.Keycode,
    trig: *Trigger,
};

pub fn setupControls() !void {
    glass_input = try HoldAxis.init(&.{
        &.{
            sdl.keycode.Keycode.a, sdl.keycode.Keycode.d, //
            sdl.keycode.Keycode.w, sdl.keycode.Keycode.s,
        },
        &.{
            sdl.keycode.Keycode.h, sdl.keycode.Keycode.l, //
            sdl.keycode.Keycode.k, sdl.keycode.Keycode.j,
        },
        &.{
            sdl.keycode.Keycode.left, sdl.keycode.Keycode.right, //
            sdl.keycode.Keycode.down, sdl.keycode.Keycode.up,
        },
    });
    const todo_key = sdl.keycode.Keycode.p;
    plr_input = try HoldAxis.init(&.{
        &.{
            todo_key, todo_key, //
            todo_key, todo_key,
            todo_key, todo_key,
        },
    });
    pan_input = try HoldAxis.init(&.{
        // TODO: mouse hold for dragging
        &.{
            sdl.keycode.Keycode.space, todo_key,
            sdl.keycode.Keycode.y,     todo_key,
        },
    });
}

pub var ok_vis_trigger: Trigger = .{};
pub var shader_reset_trigger: Trigger = .{};
pub var slide_l_trig: Trigger = .{};
pub var slide_r_trig: Trigger = .{};
pub var zero_trig: Trigger = .{};

pub var dbg_trig: Trigger = .{};
pub var sample_tirg: Trigger = .{};
pub var inverse_tirg: Trigger = .{};
pub var persp_switch: Trigger = .{};

pub var exit_trig: Trigger = .{};
pub var gamepad_trig: Trigger = .{};

const KCode = sdl.keycode.Keycode;
fn tiedToTriger(code: KCode, with: *Trigger) Tied {
    return .{ .key = code, .trig = with };
}
const sdl_inputs: []const Tied = &.{
    tiedToTriger(KCode.y, &ok_vis_trigger),
    tiedToTriger(KCode.q, &shader_reset_trigger),

    tiedToTriger(KCode.v, &slide_l_trig),
    tiedToTriger(KCode.b, &slide_r_trig),
    tiedToTriger(KCode.z, &zero_trig),

    tiedToTriger(KCode.one, &gamepad_trig),
    tiedToTriger(KCode.two, &dbg_trig),
    tiedToTriger(KCode.three, &time_trig),
    tiedToTriger(KCode.four, &inverse_tirg),

    tiedToTriger(KCode.tab, &persp_switch),
    tiedToTriger(KCode.escape, &exit_trig),
};

const module_axes = [_]*HoldAxis{
    &glass_input,
    &plr_input,
    &pan_input,
};
pub fn updateAxes() void {
    for (module_axes) |ax| ax.update();
}

pub fn sdlKeyDown(key: sdl.keycode.Keycode) void {
    const x: KeyActionSdl = .{ .key = key, .action = glfw.Press };
    for (sdl_inputs) |bind| {
        if (x.down(bind.key)) bind.trig.activated = true;
    }

    for (module_axes) |hld_ax| hld_ax.reciveInput(&x);
}

pub fn sdlKeyUp(key: sdl.keycode.Keycode) void {
    const x: KeyActionSdl = .{ .key = key, .action = glfw.Release };
    for (module_axes) |hld_ax| hld_ax.reciveInput(&x);
}
