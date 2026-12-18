// Compact controls shown while choosing an incremental capture.
const std = @import("std");
const types = @import("../../platform/platform.zig");
const config = @import("../../core/config.zig");
const Locale = @import("../../core/i18n.zig").Locale;
const theme = @import("../theme.zig");
const draw = @import("../../graphics/draw.zig");
const text = @import("../../graphics/text.zig");
const icon = @import("../controls/button.zig").icon;
const icons = @import("../icons.zig");
const Rect = types.Rect;

pub const Action = enum { mode, undo, done, cancel };

fn label(a: Action, cfg: *const config.Config) []const u8 {
    const l = Locale{ .language = cfg.active_language() };
    return switch (a) {
        .mode => l.tr(.multi_select),
        .undo => l.tr(.undo),
        .done => l.tr(.done_enter),
        .cancel => l.tr(.cancel_esc),
    };
}

pub const Layout = struct {
    rect: Rect = .{},
    grip: Rect = .{},
    items: [4]Rect = @splat(.{}),
    actions: [4]Action = .{ .mode, .undo, .done, .cancel },
    count: usize = 0,
    scale: f32 = 1,
    icon_size: i32 = 0,
    padding: i32 = 0,
    gap: i32 = 0,
    show_labels: bool = true,
    text_sizes: [4]types.Size = @splat(.{}),

    pub fn pixels_from_logical(pos: types.Point, scale: f32) types.Point {
        return .{
            .x = @intFromFloat(@round(@as(f32, @floatFromInt(pos.x)) * scale)),
            .y = @intFromFloat(@round(@as(f32, @floatFromInt(pos.y)) * scale)),
        };
    }

    pub fn logical_from_pixels(pos: types.Point, scale: f32) types.Point {
        return .{
            .x = @intFromFloat(@round(@as(f32, @floatFromInt(pos.x)) / scale)),
            .y = @intFromFloat(@round(@as(f32, @floatFromInt(pos.y)) / scale)),
        };
    }

    pub fn clamp_position(pos: types.Point, display: *const types.Display, width: i32, height: i32) types.Point {
        return .{
            .x = @max(0, @min(pos.x, @max(0, display.pixel_width - width))),
            .y = @max(0, @min(pos.y, @max(0, display.pixel_height - height))),
        };
    }

    pub fn compute(display: *const types.Display, active: bool, cfg: *const config.Config, host: *const types.Platform, drag_position: ?types.Point) Layout {
        var out = Layout{ .count = if (active) 4 else 1, .scale = display.scale_factor };
        const scale = out.scale;
        const outer = @max(2, @as(i32, @intFromFloat(@round(4 * scale))));
        out.padding = @max(3, @as(i32, @intFromFloat(@round(8 * scale))));
        out.gap = @max(2, @as(i32, @intFromFloat(@round(6 * scale))));
        out.icon_size = @max(12, @as(i32, @intFromFloat(@round(20 * scale))));
        const font = types.Font{ .pixel_size = 13 * scale };
        var height = @max(22, @as(i32, @intFromFloat(@round(32 * scale))));
        const grip_width = @max(10, @as(i32, @intFromFloat(@round(16 * scale))));
        var widths: [4]i32 = undefined;
        var total: i32 = outer * 2 + grip_width;
        for (out.actions[0..out.count], 0..) |a, i| {
            const name = label(a, cfg);
            const measured = if (host.text_measure) |measure| measure(host.context, &font, name.ptr, name.len) else types.Size{};
            out.text_sizes[i] = measured;
            const tw = if (measured.width > 0) measured.width else @as(i32, @intFromFloat(@as(f32, @floatFromInt(name.len)) * 8 * scale));
            const th = if (measured.height > 0) measured.height else @as(i32, @intFromFloat(@round(18 * scale)));
            height = @max(height, th + outer * 2);
            widths[i] = out.padding * 2 + out.icon_size + out.gap + tw;
            total += widths[i];
        }

        // On very narrow displays keep the controls in one row. Never
        // squeeze the measured text into a smaller button.
        if (total > display.pixel_width) {
            out.show_labels = false;
            const available = @max(0, display.pixel_width - outer * 2 - grip_width);
            const each = @divTrunc(available, @as(i32, @intCast(out.count)));
            out.padding = @max(0, @min(out.padding, @divTrunc(each - @min(each, out.icon_size), 2)));
            out.icon_size = @max(1, @min(out.icon_size, each - out.padding * 2));
            total = outer * 2 + grip_width;
            for (widths[0..out.count]) |*w| {
                w.* = @min(each, out.icon_size + out.padding * 2);
                total += w.*;
            }
        }
        const bar_height = outer * 2 + height;
        const preferred = drag_position orelse blk: {
            if (cfg.multi_bar_position) |pos| {
                if (pos.x >= 0 and pos.y >= 0) break :blk pixels_from_logical(pos, scale);
            }
            break :blk types.Point{ .x = @max(0, @divTrunc(display.pixel_width - total, 2)), .y = outer };
        };
        const at = clamp_position(preferred, display, total, bar_height);
        out.rect = .{ .left = at.x, .top = at.y, .right = at.x + total, .bottom = at.y + bar_height };
        out.grip = .{ .left = at.x + outer, .top = at.y, .right = at.x + outer + grip_width, .bottom = at.y + bar_height };
        var left: i32 = out.grip.right;
        for (widths[0..out.count], 0..) |w, i| {
            out.items[i] = .{ .left = left, .top = at.y + outer, .right = left + w, .bottom = at.y + outer + height };
            left += w;
        }
        return out;
    }

    pub fn hit(self: Layout, p: types.Point) ?Action {
        for (self.items[0..self.count], self.actions[0..self.count]) |r, a| {
            if (r.contains(p.x, p.y)) return a;
        }
        return null;
    }

    pub fn render(self: Layout, pixels: []u32, cfg: *const config.Config, host: *const types.Platform, pal: *const theme.UiPalette, hovered: ?Action, pressed: ?Action, can_undo: bool) void {
        const surf = theme.surface(pixels, self.rect, pal);
        const font = types.Font{ .pixel_size = 13 * self.scale };
        // A two-column handle makes the toolbar draggable without taking
        // clicks away from the action buttons.
        const dot = @max(1, @as(i32, @intFromFloat(@round(2 * self.scale))));
        const step = @max(dot + 1, @as(i32, @intFromFloat(@round(4 * self.scale))));
        const gx = @divTrunc(self.grip.left + self.grip.right - step - dot, 2);
        const gy = @divTrunc(self.grip.top + self.grip.bottom - 2 * step - dot, 2);
        for (0..3) |row| {
            for (0..2) |col| {
                const x = gx + @as(i32, @intCast(col)) * step;
                const y = gy + @as(i32, @intCast(row)) * step;
                draw.fill_rect(&surf, .{ .left = x, .top = y, .right = x + dot, .bottom = y + dot }, pal.button_ink(true, false));
            }
        }
        for (self.items[0..self.count], self.actions[0..self.count], 0..) |r, a, i| {
            const disabled = a == .undo and !can_undo;
            if (!disabled and (hovered == a or pressed == a)) {
                draw.fill_rect(&surf, r, pal.button_bg(.{ .hovered = true, .pressed = pressed == a }) orelse pal.bg);
            }
            const ink = pal.button_ink(disabled, false);
            const icon_left = if (self.show_labels) r.left + self.padding else r.left + @divTrunc(r.width() - self.icon_size, 2);
            const ir = Rect{ .left = icon_left, .top = r.top, .right = icon_left + self.icon_size, .bottom = r.bottom };
            const kind: icons.IconKind = switch (a) {
                .mode => .multi,
                .undo => .undo,
                .done => .ok,
                .cancel => .close,
            };
            icon(&surf, ir, @floatFromInt(self.icon_size), kind, ink);
            if (self.show_labels) {
                const name = label(a, cfg);
                const measured = self.text_sizes[i];
                // Text drawing takes a top coordinate. Center its measured
                // height alongside the icon instead of starting at mid-row.
                const y = if (measured.height > 0) r.top + @divTrunc(r.height() - measured.height, 2) else r.top;
                text.render_styled_text(&surf, host, ir.right + self.gap, y, &font, measured, name, ink, 255, false, .{});
            }
        }
    }
};

test "multi bar keeps measured labels beside icons" {
    const Mock = struct {
        fn measure(_: ?*anyopaque, _: *const types.Font, _: [*]const u8, _: usize) callconv(.c) types.Size {
            return .{ .width = 80, .height = 24 };
        }
    };
    const host = types.Platform{ .text_measure = Mock.measure };
    const cfg = config.Config{};
    var display = types.Display{ .pixel_width = 800, .pixel_height = 600, .scale_factor = 1.5 };
    const layout = Layout.compute(&display, true, &cfg, &host, null);
    try std.testing.expect(layout.show_labels);
    for (layout.items[0..layout.count], 0..) |r, i| {
        try std.testing.expect(r.height() >= layout.text_sizes[i].height);
        try std.testing.expect(r.width() >= layout.padding * 2 + layout.icon_size + layout.gap + layout.text_sizes[i].width);
        try std.testing.expectEqual(layout.actions[i], layout.hit(.{ .x = r.left, .y = r.top }).?);
    }
    display.pixel_width = 90;
    const compact = Layout.compute(&display, true, &cfg, &host, null);
    try std.testing.expect(!compact.show_labels);
    try std.testing.expect(compact.rect.right <= display.pixel_width);
}
