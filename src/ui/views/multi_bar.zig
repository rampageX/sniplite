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
    items: [4]Rect = @splat(.{}),
    actions: [4]Action = .{ .mode, .undo, .done, .cancel },
    count: usize = 0,
    scale: f32 = 1,

    pub fn compute(display: *const types.Display, active: bool, cfg: *const config.Config, host: *const types.Platform) Layout {
        var out = Layout{ .count = if (active) 4 else 1, .scale = display.scale_factor };
        const scale = out.scale;
        const pad = @max(2, @as(i32, @intFromFloat(@round(4 * scale))));
        const height = @max(22, @as(i32, @intFromFloat(@round(32 * scale))));
        const icon_w = @max(12, @as(i32, @intFromFloat(@round(20 * scale))));
        var widths: [4]i32 = undefined;
        var total: i32 = pad * 2;
        for (out.actions[0..out.count], 0..) |a, i| {
            const name = label(a, cfg);
            const font = types.Font{ .pixel_size = 13 * scale };
            const measured = if (host.text_measure) |measure| measure(host.context, &font, name.ptr, name.len) else types.Size{};
            const tw = if (measured.width > 0) measured.width else @as(i32, @intFromFloat(@as(f32, @floatFromInt(name.len)) * 8 * scale));
            widths[i] = icon_w + tw + pad * 3;
            total += widths[i];
        }
        // Scale the control widths down on unusually narrow displays.
        if (total > display.pixel_width and total > 0) {
            const available = @max(0, display.pixel_width - pad * 2);
            const original = @max(1, total - pad * 2);
            for (widths[0..out.count]) |*w| {
                w.* = @divTrunc(w.* * available, original);
            }
            total = pad * 2;
            for (widths[0..out.count]) |w| total += w;
        }
        const x = @max(0, @divTrunc(display.pixel_width - total, 2));
        const y = pad;
        out.rect = .{ .left = x, .top = y, .right = x + total, .bottom = y + height + pad * 2 };
        var left: i32 = x + pad;
        for (widths[0..out.count], 0..) |w, i| {
            out.items[i] = .{ .left = left, .top = y + pad, .right = left + w, .bottom = y + pad + height };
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
        const size = @as(i32, @intFromFloat(@round(20 * self.scale)));
        for (self.items[0..self.count], self.actions[0..self.count]) |r, a| {
            const disabled = a == .undo and !can_undo;
            if (!disabled and (hovered == a or pressed == a)) {
                draw.fill_rect(&surf, r, pal.button_bg(.{ .hovered = true, .pressed = pressed == a }) orelse pal.bg);
            }
            const ink = pal.button_ink(disabled, false);
            const ir = Rect{ .left = r.left, .top = r.top, .right = @min(r.right, r.left + size + 4), .bottom = r.bottom };
            const kind: icons.IconKind = switch (a) {
                .mode => .multi,
                .undo => .undo,
                .done => .ok,
                .cancel => .close,
            };
            icon(&surf, ir, @floatFromInt(size), kind, ink);
            const name = label(a, cfg);
            text.render_native_text(&surf, host, ir.right + 2, @divTrunc(r.top + r.bottom, 2), 13 * self.scale, false, name, ink, 255, false);
        }
    }
};
