pub const table_11_len: usize = 1 << 11;
pub const Table11Storage = [table_11_len]u32;

pub const Status = enum(c_int) {
    success = 0,
    unsupported = 1,
    truncated = 2,
    corrupt = 3,
};

pub const OneStreamRequest = extern struct {
    tree: *const anyopaque,
    stream_ptr: [*]const u8,
    stream_len: usize,
    dest_ptr: [*]u8,
    dest_len: usize,
    x1_table_ptr: ?[*]const u16 = null,
    x1_table_log: u8 = 0,
};

pub const Request = extern struct {
    tree: *const anyopaque,
    stream_ptrs: [4][*]const u8,
    stream_lens: [4]usize,
    dest_ptr: [*]u8,
    dest_len: usize,
};
