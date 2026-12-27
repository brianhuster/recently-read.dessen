// Recent Books plugin (Zig): recently opened books via dsn.recents() only.
// No library.idx access. Keys move selection across pages; swipes turn pages.
// Built via `zig build` (links against dessen/sdk/crt0.S + dessen/sdk/app.ld).

const std = @import("std");
const dsn = @import("dsn");
const abi = @import("abi");

const gutter: i32 = 24;
const bar_top: i32 = 8;
const max_books: usize = 32;

const Book = struct {
    path: []const u8,
    title: []const u8,
    author: []const u8,
};

const PageRow = struct {
    book: Book,
    lines: i32,
    y: i32,
    h: i32,
};

const Strings = struct {
    title: []const u8,
    empty: []const u8,
    err: []const u8,
    hints: []const u8,
};

const str_en = Strings{
    .title = "Recent Books",
    .empty = "No recent books.",
    .err = "Load failed.",
    .hints = "Back\nOpen\nUp\nDown",
};

const str_vi = Strings{
    .title = "Sách gần đây",
    .empty = "Chưa có sách gần đây.",
    .err = "Không đọc được.",
    .hints = "Quay lại\nMở\nLên\nXuống",
};

// Large buffers live in .bss (static memory), not on the small VM stack.
var raw_buf: [12 * 1024]u8 = undefined;
var app: App = undefined;

const App = struct {
    strings: *const Strings,
    screen_w: i32,
    screen_h: i32,
    bar_h: i32,
    list_top: i32,
    list_bottom: i32,
    body_lh: i32,
    small_lh: i32,

    remaining: []const u8,
    load_failed: bool,

    rows: [max_books]PageRow,
    page_start: [max_books + 1]usize,
    loaded: usize,
    loaded_pages: usize,
    cur_page: usize,
    sel: usize,

    fn init(self: *App) void {
        var loc_buf: [16]u8 = undefined;
        const loc_len = dsn.locale(&loc_buf);
        const loc = if (loc_len > 0 and loc_len <= loc_buf.len) loc_buf[0..@intCast(loc_len)] else "";
        const is_vi = std.ascii.eqlIgnoreCase(loc, "vi");

        const scr = dsn.screen();
        const body_lh = dsn.line_height(abi.DSN_FONT_BODY);
        const small_lh = dsn.line_height(abi.DSN_FONT_SMALL);
        const bar_h = body_lh + 16;
        const dev = dsn.device_info();

        self.strings = if (is_vi) &str_vi else &str_en;
        self.screen_w = @intCast(scr >> 16);
        self.screen_h = @intCast(scr & 0xffff);
        self.body_lh = body_lh;
        self.small_lh = small_lh;
        self.bar_h = bar_h;
        self.list_top = bar_top + bar_h + 4;
        self.list_bottom = self.screen_h - @as(i32, dev.hint_height) - 4;

        self.page_start[0] = 0;
        self.loaded = 0;
        self.loaded_pages = 0;
        self.cur_page = 0;
        self.sel = 0;

        if (loadRecents(&raw_buf)) |data| {
            self.remaining = data;
            self.load_failed = false;
        } else |_| {
            self.remaining = "";
            self.load_failed = true;
        }
    }

    fn visibleRows(self: *const App) []const PageRow {
        if (self.cur_page >= self.loaded_pages) return &.{};
        const start = self.page_start[self.cur_page];
        const end = self.page_start[self.cur_page + 1];
        return self.rows[start..end];
    }

    fn hasNextPage(self: *const App) bool {
        return self.cur_page < self.loaded_pages and
            self.page_start[self.cur_page + 1] < self.loaded;
    }

    // Dessen has no API for wrapped line count, so guess 1 vs 2 lines from width.
    fn titleLines(self: *const App, book: Book) i32 {
        const max_w = self.screen_w - 2 * gutter;
        const measured = dsn.measure_text(book.title, abi.DSN_FONT_BODY, abi.DSN_TEXT_BOLD);
        const text_w: i32 = @intCast(measured >> 16);
        return if (text_w > max_w) 2 else 1;
    }

    fn rowHeight(self: *const App, book: Book, lines: i32) i32 {
        const author_h: i32 = if (book.author.len > 0) 2 + self.small_lh else 0;
        return lines * self.body_lh + author_h + 20;
    }

    fn loadNextPage(self: *App) void {
        const start = self.page_start[self.loaded_pages];
        var used: i32 = if (self.loaded > start) self.rows[start].h else 0;
        const avail = self.list_bottom - self.list_top;

        while (self.loaded < max_books) {
            const line = nextBookLine(&self.remaining) orelse break;
            const book = parseBook(line);
            const lines = self.titleLines(book);
            const rh = self.rowHeight(book, lines);

            if (self.loaded > start and used + rh > avail) {
                self.rows[self.loaded] = .{ .book = book, .lines = lines, .y = self.list_top, .h = rh };
                self.loaded_pages += 1;
                self.page_start[self.loaded_pages] = self.loaded;
                self.loaded += 1;
                return;
            }

            self.rows[self.loaded] = .{ .book = book, .lines = lines, .y = self.list_top + used, .h = rh };
            self.loaded += 1;
            used += rh;
        }

        if (self.loaded > start) {
            self.loaded_pages += 1;
            self.page_start[self.loaded_pages] = self.loaded;
        }
    }

    fn draw(self: *const App) void {
        dsn.clear();

        // Top bar: back arrow + title + divider rule.
        const cy = bar_top + 8 + @divTrunc(self.body_lh, 2);
        const arm = @divTrunc(self.body_lh, 4);
        const lx = gutter + 4;
        dsn.line(lx, cy, lx + @divTrunc(self.body_lh, 2), cy, 3, abi.DSN_BLACK);
        dsn.line(lx, cy, lx + arm, cy - arm, 3, abi.DSN_BLACK);
        dsn.line(lx, cy, lx + arm, cy + arm, 3, abi.DSN_BLACK);

        _ = dsn.text_box(
            gutter + self.body_lh + 8,
            bar_top + 8,
            self.screen_w - gutter * 2 - self.body_lh - 8,
            self.body_lh,
            self.strings.title,
            abi.DSN_FONT_BODY,
            abi.DSN_ALIGN_LEFT,
            1,
            abi.DSN_TEXT_BOLD,
        );
        dsn.line(0, bar_top + self.bar_h, self.screen_w, bar_top + self.bar_h, 1, abi.DSN_LIGHT_GRAY);
        _ = dsn.back_button(gutter, bar_top, self.body_lh + 128, self.bar_h);

        const visible = self.visibleRows();
        if (visible.len == 0) {
            const msg = if (self.load_failed) self.strings.err else self.strings.empty;
            const centered_y = self.list_top + @divTrunc(self.list_bottom - self.list_top - 2 * self.body_lh, 2);
            _ = dsn.text_box(
                gutter,
                @max(centered_y, self.list_top),
                self.screen_w - 2 * gutter,
                2 * self.body_lh,
                msg,
                abi.DSN_FONT_BODY,
                abi.DSN_ALIGN_CENTER,
                2,
                0,
            );
        }

        const text_w = self.screen_w - 2 * gutter;
        for (visible, 0..) |row, idx| {
            const title_h = row.lines * self.body_lh;
            const author_h: i32 = if (row.book.author.len > 0) 2 + self.small_lh else 0;
            const block_h = title_h + author_h;
            const ty = row.y + @divTrunc(row.h - block_h, 2);

            if (idx == self.sel) {
                dsn.fill_round(
                    gutter - 10,
                    row.y + 4,
                    text_w + 20,
                    row.h - 8,
                    abi.DSN_LIGHT_GRAY,
                    12,
                    abi.DSN_CORNERS_ALL,
                );
            } else if (idx + 1 < visible.len) {
                dsn.line(gutter, row.y + row.h - 1, self.screen_w - gutter, row.y + row.h - 1, 1, abi.DSN_LIGHT_GRAY);
            }

            _ = dsn.text_box(
                gutter,
                ty,
                text_w,
                title_h,
                row.book.title,
                abi.DSN_FONT_BODY,
                abi.DSN_ALIGN_LEFT,
                row.lines,
                abi.DSN_TEXT_BOLD,
            );
            if (row.book.author.len > 0) {
                _ = dsn.text_box(
                    gutter,
                    ty + title_h + 2,
                    text_w,
                    self.small_lh,
                    row.book.author,
                    abi.DSN_FONT_SMALL,
                    abi.DSN_ALIGN_LEFT,
                    1,
                    0,
                );
            }
        }

        _ = dsn.button_hints(self.strings.hints);
        dsn.refresh();
    }

    fn run(self: *App) i32 {
        self.loadNextPage();
        self.draw();

        while (true) {
            const ev = dsn.wait_event();
            const ev_type = ev & 0xff;
            if (ev_type == abi.DSN_EV_BACK) return 0;

            const visible = self.visibleRows();
            if (visible.len == 0) continue;

            switch (ev_type) {
                abi.DSN_EV_TAP => {
                    const tap_y: i32 = @intCast((ev >> 20) & 0xfff);
                    if (tap_y >= self.list_top and tap_y < self.list_bottom) {
                        for (visible) |row| {
                            if (tap_y < row.y + row.h) {
                                _ = dsn.open_book(row.book.path);
                                break;
                            }
                        }
                    }
                    continue;
                },
                abi.DSN_EV_CONFIRM => {
                    if (self.sel < visible.len) {
                        _ = dsn.open_book(visible[self.sel].book.path);
                    }
                    continue;
                },
                abi.DSN_EV_NEXT => {
                    if (self.sel + 1 < visible.len) {
                        self.sel += 1;
                    } else if (self.hasNextPage()) {
                        self.cur_page += 1;
                        if (self.cur_page == self.loaded_pages) self.loadNextPage();
                        self.sel = 0;
                    } else continue;
                },
                abi.DSN_EV_PREV => {
                    if (self.sel > 0) {
                        self.sel -= 1;
                    } else if (self.cur_page > 0) {
                        self.cur_page -= 1;
                        self.sel = self.visibleRows().len - 1;
                    } else continue;
                },
                abi.DSN_EV_SWIPE_UP => {
                    if (!self.hasNextPage()) continue;
                    self.cur_page += 1;
                    if (self.cur_page == self.loaded_pages) self.loadNextPage();
                    self.sel = 0;
                },
                abi.DSN_EV_SWIPE_DOWN => {
                    if (self.cur_page == 0) continue;
                    self.cur_page -= 1;
                    self.sel = 0;
                },
                else => continue,
            }
            self.draw();
        }
    }
};

fn loadRecents(buf: []u8) ![]const u8 {
    const n = dsn.recents(buf);
    if (n < 0) return error.LoadFailed;
    const len: usize = @min(@as(usize, @intCast(n)), buf.len);
    return buf[0..len];
}

/// Consumes lines from `remaining` until one starting with '/' is found.
fn nextBookLine(remaining: *[]const u8) ?[]const u8 {
    while (remaining.len > 0) {
        var line = remaining.*;
        if (std.mem.indexOfScalar(u8, remaining.*, '\n')) |nl| {
            line = remaining.*[0..nl];
            remaining.* = remaining.*[nl + 1 ..];
        } else {
            remaining.* = "";
        }
        if (line.len > 0 and line[0] == '/') return line;
    }
    return null;
}

/// Parses "path\ttitle\tauthor\tprogress" into a Book (falls back to path if title is empty).
fn parseBook(line: []const u8) Book {
    var fields = std.mem.splitScalar(u8, line, '\t');
    const path = fields.next() orelse "";
    const raw_title = fields.next() orelse "";
    const author = fields.next() orelse "";
    return .{
        .path = path,
        .title = if (raw_title.len == 0) path else raw_title,
        .author = author,
    };
}

export fn main() callconv(.c) i32 {
    app.init();
    return app.run();
}
