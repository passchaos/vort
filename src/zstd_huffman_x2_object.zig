const huffman_x2 = @import("zstd/literals/huffman_x2.zig");
const abi = @import("zstd/literals/huffman_x2_abi.zig");

export fn vortZstdHuffmanX2Decode(request: *const abi.Request) callconv(.c) c_int {
    return @intFromEnum(huffman_x2.decodeRequest(request));
}

export fn vortZstdHuffmanX2Build(tree: *const anyopaque, table_out: *abi.Table11Storage) callconv(.c) c_int {
    return if (huffman_x2.buildTable11Request(tree, table_out)) 1 else 0;
}

export fn vortZstdHuffmanX2DecodeWithTable(
    request: *const abi.Request,
    table_in: *const abi.Table11Storage,
) callconv(.c) c_int {
    return @intFromEnum(huffman_x2.decodeWithTable11Request(request, table_in));
}

export fn vortZstdHuffmanX2DecodeOneStreamWithTable(
    request: *const abi.OneStreamRequest,
    table_in: *const abi.Table11Storage,
) callconv(.c) c_int {
    return @intFromEnum(huffman_x2.decodeOneStreamWithTable11Request(request, table_in));
}

export fn vortZstdHuffmanWideX2Decode(request: *const abi.Request) linksection(huffman_x2.wide_text_section) callconv(.c) c_int {
    return @intFromEnum(huffman_x2.decodeWideRequest(request));
}
