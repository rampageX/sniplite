//
// config.zig
//
// Complete INI configuration model matching original sniplite's config.h.
//

const std = @import("std");
const types = @import("../platform/platform.zig");
const editor_tools = @import("../editor/tools.zig");

pub const version = "2.0.2";
pub const product = "sniplite " ++ version;

pub const Language = enum(i32) {
    system = 0,
    en = 1,
    zh_cn = 2,
    zh_tw = 3,
    ja = 4,
    ko = 5,
    fr = 6,
    de = 7,
    es = 8,
};

pub const Theme = enum(i32) {
    auto = 0,
    light = 1,
    dark = 2,
};

pub const DetectMode = enum(i32) {
    controls = 0,
    windows = 1,
    elements = 2,
};

pub const ExitAskMode = enum(i32) {
    never = 0,
    esc_only = 1,
    right_only = 2,
    both = 3,
};

const record_settings = @import("../record/settings.zig");
pub const RecFormat = record_settings.RecFormat;
pub const RecQuality = record_settings.RecQuality;
pub const RECORD_FPS = record_settings.RECORD_FPS;
pub const FPS_IDS = record_settings.FPS_IDS;

const actions = @import("action.zig");
pub const HOTKEY_COUNT = actions.HOTKEY_COUNT;
pub const TemporaryKeys = actions.TemporaryKeys;
pub const HotkeySlot = actions.HotkeySlot;
pub const DEFAULT_HOTKEYS = actions.DEFAULT_HOTKEYS;
pub const Hotkey = actions.Hotkey;
pub const EditorAction = actions.EditorAction;
pub const EDITOR_NAMES = actions.EDITOR_NAMES;
pub const EDITOR_COUNT = actions.EDITOR_COUNT;
pub const DEFAULT_EDITOR_KEYS = actions.DEFAULT_EDITOR_KEYS;
pub const editor_key = actions.editor_key;

// All user-configurable settings shared across platforms (1:1 with original sniplite).
pub const Config = struct {
    // General
    language: Language = .system,
    theme: Theme = .auto,
    system_dark: bool = false,
    system_language: Language = .en,
    show_tray_icon: bool = true,
    autostart: bool = false,
    auto_update: bool = false,
    open_capture_on_launch: bool = false,

    // Capture
    also_save_on_copy: bool = false,
    auto_copy_on_double_click: bool = true,
    file_name_rule: i32 = 0,
    app_name_prefix: bool = false,
    app_title_mode: i32 = 0,
    exit_ask: ExitAskMode = .esc_only,
    detect_mode: DetectMode = .controls,
    rotate_selection: bool = true,
    remember_tools: bool = true,
    // Multi-selection toolbar position in logical pixels relative to a display.
    multi_bar_position: ?types.Point = null,
    shape_tool: u8 = 1,
    brush_tool: u8 = 5,
    stroke_choice: u8 = 0,
    text_style: u8 = editor_tools.TEXT_SHADOW,
    text_outline_color: u32 = 0,
    capture_gdi: bool = false,
    hdr_output: bool = false,
    uniform_arrow: bool = false,
    default_format: types.ImageFormat = .png,

    // Pin
    pin_always_on_top: bool = true,
    pin_text_enabled: bool = true,
    pin_border: bool = true,
    pin_shadow: bool = true,

    // Record
    rec_follow_save_dir: bool = true,
    rec_format: RecFormat = .mp4,
    rec_fps_index: usize = 4,
    rec_quality: RecQuality = .auto,
    rec_kbps: i32 = 8000,
    rec_countdown: i32 = 3,
    rec_border: bool = true,
    rec_cursor: bool = true,
    rec_click_fx: bool = false,
    rec_toolbar: bool = true,
    rec_audio: i32 = 0,

    // Color Picker
    picker_hex_default: bool = true,
    picker_live: bool = false,

    // OCR
    ocr_enabled: bool = true,
    ocr_preserve_table: bool = true,

    // Hotkeys & Exclusions
    hotkey_priority: bool = true,
    yield_hotkey_fullscreen: bool = false,
    block_apps: [1024]u8 = @splat(0),

    // Fixed-capacity UTF-8 buffers for paths and custom hotkeys
    pictures: [1024]u8 = @splat(0),
    last_dir: [1024]u8 = @splat(0),
    save_dir: [1024]u8 = @splat(0),
    save_dir_len: usize = 0,
    rec_dir: [1024]u8 = @splat(0),
    rec_dir_len: usize = 0,
    hotkeys: [HOTKEY_COUNT][32]u8 = init_default_hotkeys(),
    hotkey_lens: [HOTKEY_COUNT]usize = init_default_hotkey_lens(),
    editor_keys: [EDITOR_COUNT]Hotkey = DEFAULT_EDITOR_KEYS,
    palette: [types.PALETTE_SIZE]u32 = editor_tools.DEFAULT_PALETTE,

    pub fn editor_binding(self: *const Config, event: *const types.KeyEvent) EditorAction {
        return actions.editor_binding(&self.editor_keys, event);
    }

    pub fn editor_label(self: *const Config, action: EditorAction, buf: *[32]u8) []const u8 {
        if (action == .none) return "";
        var hk = self.editor_keys[@backingInt(action) - 1];
        if (hk.key == 0) return "";
        if (@import("builtin").os.tag == .macos and hk.modifiers & types.MOD_CTRL != 0)
            hk.modifiers = (hk.modifiers & ~types.MOD_CTRL) | types.MOD_SUPER;
        return hk.label(buf) orelse "";
    }

    pub fn is_dark(self: *const Config) bool {
        return self.theme == .dark or (self.theme == .auto and self.system_dark);
    }

    pub fn active_language(self: *const Config) Language {
        return if (self.language == .system) self.system_language else self.language;
    }

    fn init_default_hotkeys() [HOTKEY_COUNT][32]u8 {
        var out: [HOTKEY_COUNT][32]u8 = @splat(@splat(0));
        for (0..HOTKEY_COUNT) |i| {
            const s = DEFAULT_HOTKEYS[i];
            @memcpy(out[i][0..s.len], s);
        }
        return out;
    }

    fn init_default_hotkey_lens() [HOTKEY_COUNT]usize {
        var out: [HOTKEY_COUNT]usize = @splat(0);
        for (0..HOTKEY_COUNT) |i| {
            out[i] = DEFAULT_HOTKEYS[i].len;
        }
        return out;
    }

    // A process override must never leak into the INI. The preferences
    // view and the editor see the same shortcut as the host registration.
    pub fn effective_key(self: *const Config, overrides: ?*const TemporaryKeys, idx: usize) []const u8 {
        if (overrides) |keys| {
            if (idx < keys.len and keys[idx][0] != 0) return std.mem.sliceTo(&keys[idx], 0);
        }
        return self.hotkey_slice(idx);
    }

    // Return the saved shortcut even if a temporary binding is active.
    pub fn hotkey_slice(self: *const Config, idx: usize) []const u8 {
        if (idx >= HOTKEY_COUNT) return "None";
        const n = @min(self.hotkey_lens[idx], self.hotkeys[idx].len);
        return if (n > 0) self.hotkeys[idx][0..n] else "None";
    }

    // Set a hotkey string into slot idx.
    pub fn set_hotkey(self: *Config, idx: usize, text: []const u8) void {
        if (idx >= HOTKEY_COUNT) return;
        const n = @min(text.len, self.hotkeys[idx].len - 1);
        @memset(&self.hotkeys[idx], 0);
        @memcpy(self.hotkeys[idx][0..n], text[0..n]);
        self.hotkey_lens[idx] = n;
    }

    // Restore settings for one page index back to original sniplite defaults.
    pub fn restore_page_defaults(self: *Config, page_index: u32) void {
        const def = Config{};
        switch (page_index) {
            0 => {
                self.language = def.language;
                self.theme = def.theme;
                self.show_tray_icon = def.show_tray_icon;
                self.autostart = def.autostart;
                self.open_capture_on_launch = def.open_capture_on_launch;
            },
            1 => {
                _ = self.set_dir(false, "");
                self.also_save_on_copy = def.also_save_on_copy;
                self.auto_copy_on_double_click = def.auto_copy_on_double_click;
                self.file_name_rule = def.file_name_rule;
                self.app_name_prefix = def.app_name_prefix;
                self.app_title_mode = def.app_title_mode;
                self.exit_ask = def.exit_ask;
                self.detect_mode = def.detect_mode;
                self.rotate_selection = def.rotate_selection;
                self.remember_tools = def.remember_tools;
                self.shape_tool = def.shape_tool;
                self.brush_tool = def.brush_tool;
                self.stroke_choice = def.stroke_choice;
                self.text_style = def.text_style;
                self.text_outline_color = def.text_outline_color;
                self.palette = def.palette;
                self.capture_gdi = def.capture_gdi;
                self.hdr_output = def.hdr_output;
                self.default_format = def.default_format;
                self.uniform_arrow = def.uniform_arrow;
            },
            2 => {
                self.pin_always_on_top = def.pin_always_on_top;
                self.pin_text_enabled = def.pin_text_enabled;
                self.pin_border = def.pin_border;
                self.pin_shadow = def.pin_shadow;
            },
            3 => {
                self.rec_follow_save_dir = def.rec_follow_save_dir;
                _ = self.set_dir(true, "");
                self.rec_format = def.rec_format;
                self.rec_fps_index = def.rec_fps_index;
                self.rec_quality = def.rec_quality;
                self.rec_kbps = def.rec_kbps;
                self.rec_countdown = def.rec_countdown;
                self.rec_border = def.rec_border;
                self.rec_cursor = def.rec_cursor;
                self.rec_click_fx = def.rec_click_fx;
                self.rec_toolbar = def.rec_toolbar;
                self.rec_audio = def.rec_audio;
            },
            4 => {
                self.picker_hex_default = def.picker_hex_default;
                self.picker_live = def.picker_live;
            },
            5 => {
                self.ocr_enabled = def.ocr_enabled;
                self.ocr_preserve_table = def.ocr_preserve_table;
            },
            6 => {
                self.hotkey_priority = def.hotkey_priority;
                self.yield_hotkey_fullscreen = def.yield_hotkey_fullscreen;
                self.block_apps[0] = 0;
                self.hotkeys = def.hotkeys;
                self.hotkey_lens = def.hotkey_lens;
                self.editor_keys = def.editor_keys;
            },
            8 => self.auto_update = def.auto_update,
            else => {},
        }
    }

    // Reject overlong UTF-8 paths instead of storing a partial folder name.
    pub fn set_text(buf: *[1024]u8, path: []const u8) bool {
        if (path.len >= buf.len or !std.unicode.utf8ValidateSlice(path) or std.mem.indexOfAny(u8, path, "\x00\r\n") != null) return false;
        @memcpy(buf[0..path.len], path);
        buf[path.len] = 0;
        return true;
    }

    pub fn set_dir(self: *Config, recording: bool, path: []const u8) bool {
        if (!set_text(if (recording) &self.rec_dir else &self.save_dir, path)) return false;
        if (recording) self.rec_dir_len = path.len else self.save_dir_len = path.len;
        return true;
    }

    pub fn output_dir(self: *const Config, recording: bool) [:0]const u8 {
        if (recording and !self.rec_follow_save_dir and self.rec_dir_len != 0) return self.rec_dir[0..self.rec_dir_len :0];
        if (self.save_dir_len != 0) return self.save_dir[0..self.save_dir_len :0];
        return self.pictures[0..std.mem.sliceTo(&self.pictures, 0).len :0];
    }

    // Match the seven timestamp formats shown in the capture settings.
    pub fn file_stem(self: *const Config, date: *const [6]u16, buf: []u8) ![]const u8 {
        const rule = self.file_name_rule;
        const prefix = if (rule < 2) "sniplite_" else if (rule < 4) "Screenshot_" else "";
        const dash = if (rule & 1 == 0 and rule < 6) "-" else "";
        var out = std.Io.Writer.fixed(buf);
        try out.print("{s}{d:0>4}", .{ prefix, date[0] });
        for (date[1..], 1..) |part, i| {
            const sep = if (i == 3) (if (rule == 6) "" else "_") else dash;
            try out.print("{s}{d:0>2}", .{ sep, part });
        }
        return out.buffered();
    }

    // Only these settings can change in the overlay. Keep paths and hotkeys
    // out of the snapshot taken after each successful preference change.
    pub const Tools = struct {
        palette: [types.PALETTE_SIZE]u32,
        picker_hex_default: bool,
        multi_bar_position: ?types.Point,
        uniform_arrow: bool,
        shape_tool: u8,
        brush_tool: u8,
        stroke_choice: u8,
        text_style: u8,
        text_outline_color: u32,
    };

    pub fn tools(self: *const Config) Tools {
        var result: Tools = undefined;
        inline for (comptime std.meta.fieldNames(Tools)) |name| {
            @field(result, name) = @field(self, name);
        }
        result.uniform_arrow = self.arrow_uniform();
        return result;
    }

    pub fn arrow_uniform(self: *const Config) bool {
        return if (self.stroke_choice >= 3) self.stroke_choice >= 6 else self.uniform_arrow;
    }

    // Only cache the last-used variants when the user opts in.
    pub fn tool_settings_changed(self: *const Config, saved: *const Tools) bool {
        return self.picker_hex_default != saved.picker_hex_default or !std.meta.eql(self.multi_bar_position, saved.multi_bar_position) or
            self.arrow_uniform() != saved.uniform_arrow or
            self.text_outline_color != saved.text_outline_color or !std.mem.eql(u32, &self.palette, &saved.palette) or
            (self.remember_tools and (self.shape_tool != saved.shape_tool or
                self.brush_tool != saved.brush_tool or self.stroke_choice != saved.stroke_choice or self.text_style != saved.text_style));
    }

    // GIF stores hundredths of a second, so use the nearest supported rate.
    pub fn frame_rate_index(self: *const Config) usize {
        return self.rec_format.rate_index(self.rec_fps_index);
    }
};
