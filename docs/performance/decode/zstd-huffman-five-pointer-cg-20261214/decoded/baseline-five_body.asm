
/tmp/vort-zstd-native-generic-grouped.EokMTQ/baseline/bin/vort-decode-compare:     file format elf64-x86-64


Disassembly of section .vort_zstd_huffman_only_decode:

00000000012b2c40 <zstd.decodeFourStreamHuffmanReservoirNative+0x7c0>:
 12b2c40:	cmp    r13,0x7
 12b2c44:	mov    QWORD PTR [rbp-0x30],rbx
 12b2c48:	jb     12b2f49 <zstd.decodeFourStreamHuffmanReservoirNative+0xac9>
 12b2c4e:	cmp    r10,0x7
 12b2c52:	jb     12b2f49 <zstd.decodeFourStreamHuffmanReservoirNative+0xac9>
 12b2c58:	cmp    r11,0x7
 12b2c5c:	jb     12b2f49 <zstd.decodeFourStreamHuffmanReservoirNative+0xac9>
 12b2c62:	cmp    rbx,0x7
 12b2c66:	jb     12b2f49 <zstd.decodeFourStreamHuffmanReservoirNative+0xac9>
 12b2c6c:	mov    rsi,rcx
 12b2c6f:	shr    rsi,0x35
 12b2c73:	movzx  esi,WORD PTR [r8+rsi*2]
 12b2c78:	mov    BYTE PTR [r12+rax*1-0x4],sil
 12b2c7d:	shr    esi,0x8
 12b2c80:	shlx   rcx,rcx,rsi
 12b2c85:	mov    r9,QWORD PTR [rbp-0x38]
 12b2c89:	mov    rsi,r9
 12b2c8c:	shr    rsi,0x35
 12b2c90:	movzx  esi,WORD PTR [r8+rsi*2]
 12b2c95:	mov    BYTE PTR [r15+rax*1-0x4],sil
 12b2c9a:	shr    esi,0x8
 12b2c9d:	shlx   rsi,r9,rsi
 12b2ca2:	mov    r9,rdi
 12b2ca5:	shr    r9,0x35
 12b2ca9:	movzx  r9d,WORD PTR [r8+r9*2]
 12b2cae:	mov    BYTE PTR [rdx+rax*1-0x4],r9b
 12b2cb3:	shr    r9d,0x8
 12b2cb7:	shlx   r9,rdi,r9
 12b2cbc:	mov    rbx,r10
 12b2cbf:	mov    rdi,QWORD PTR [rbp-0x78]
 12b2cc3:	mov    r10,rdi
 12b2cc6:	shr    r10,0x35
 12b2cca:	movzx  r10d,WORD PTR [r8+r10*2]
 12b2ccf:	mov    BYTE PTR [r14+rax*1-0x4],r10b
 12b2cd4:	shr    r10d,0x8
 12b2cd8:	shlx   r10,rdi,r10
 12b2cdd:	mov    QWORD PTR [rbp-0x70],r11
 12b2ce1:	mov    r11,rcx
 12b2ce4:	shr    r11,0x35
 12b2ce8:	movzx  r11d,WORD PTR [r8+r11*2]
 12b2ced:	mov    BYTE PTR [r12+rax*1-0x3],r11b
 12b2cf2:	shr    r11d,0x8
 12b2cf6:	shlx   rcx,rcx,r11
 12b2cfb:	mov    r11,rsi
 12b2cfe:	shr    r11,0x35
 12b2d02:	movzx  r11d,WORD PTR [r8+r11*2]
 12b2d07:	mov    BYTE PTR [r15+rax*1-0x3],r11b
 12b2d0c:	shr    r11d,0x8
 12b2d10:	shlx   rsi,rsi,r11
 12b2d15:	mov    r11,r9
 12b2d18:	shr    r11,0x35
 12b2d1c:	movzx  r11d,WORD PTR [r8+r11*2]
 12b2d21:	mov    BYTE PTR [rdx+rax*1-0x3],r11b
 12b2d26:	shr    r11d,0x8
 12b2d2a:	shlx   r9,r9,r11
 12b2d2f:	mov    r11,r10
 12b2d32:	shr    r11,0x35
 12b2d36:	movzx  r11d,WORD PTR [r8+r11*2]
 12b2d3b:	mov    BYTE PTR [r14+rax*1-0x3],r11b
 12b2d40:	shr    r11d,0x8
 12b2d44:	shlx   r10,r10,r11
 12b2d49:	mov    r11,rcx
 12b2d4c:	shr    r11,0x35
 12b2d50:	movzx  r11d,WORD PTR [r8+r11*2]
 12b2d55:	mov    BYTE PTR [r12+rax*1-0x2],r11b
 12b2d5a:	shr    r11d,0x8
 12b2d5e:	shlx   rcx,rcx,r11
 12b2d63:	mov    r11,rsi
 12b2d66:	shr    r11,0x35
 12b2d6a:	movzx  r11d,WORD PTR [r8+r11*2]
 12b2d6f:	mov    BYTE PTR [r15+rax*1-0x2],r11b
 12b2d74:	shr    r11d,0x8
 12b2d78:	shlx   rsi,rsi,r11
 12b2d7d:	mov    r11,r9
 12b2d80:	shr    r11,0x35
 12b2d84:	movzx  r11d,WORD PTR [r8+r11*2]
 12b2d89:	mov    BYTE PTR [rdx+rax*1-0x2],r11b
 12b2d8e:	shr    r11d,0x8
 12b2d92:	shlx   r9,r9,r11
 12b2d97:	mov    r11,r10
 12b2d9a:	shr    r11,0x35
 12b2d9e:	movzx  r11d,WORD PTR [r8+r11*2]
 12b2da3:	mov    BYTE PTR [r14+rax*1-0x2],r11b
 12b2da8:	shr    r11d,0x8
 12b2dac:	shlx   r10,r10,r11
 12b2db1:	mov    r11,rcx
 12b2db4:	shr    r11,0x35
 12b2db8:	movzx  r11d,WORD PTR [r8+r11*2]
 12b2dbd:	mov    BYTE PTR [r12+rax*1-0x1],r11b
 12b2dc2:	shr    r11d,0x8
 12b2dc6:	shlx   rcx,rcx,r11
 12b2dcb:	mov    r11,rsi
 12b2dce:	shr    r11,0x35
 12b2dd2:	movzx  r11d,WORD PTR [r8+r11*2]
 12b2dd7:	mov    BYTE PTR [r15+rax*1-0x1],r11b
 12b2ddc:	shr    r11d,0x8
 12b2de0:	shlx   rsi,rsi,r11
 12b2de5:	mov    r11,r9
 12b2de8:	shr    r11,0x35
 12b2dec:	movzx  r11d,WORD PTR [r8+r11*2]
 12b2df1:	mov    BYTE PTR [rdx+rax*1-0x1],r11b
 12b2df6:	shr    r11d,0x8
 12b2dfa:	shlx   r9,r9,r11
 12b2dff:	mov    r11,r10
 12b2e02:	shr    r11,0x35
 12b2e06:	movzx  r11d,WORD PTR [r8+r11*2]
 12b2e0b:	mov    BYTE PTR [r14+rax*1-0x1],r11b
 12b2e10:	shr    r11d,0x8
 12b2e14:	shlx   r11,r10,r11
 12b2e19:	mov    r10,rcx
 12b2e1c:	shr    r10,0x35
 12b2e20:	movzx  r10d,WORD PTR [r8+r10*2]
 12b2e25:	mov    BYTE PTR [r12+rax*1],r10b
 12b2e29:	shr    r10d,0x8
 12b2e2d:	shlx   rcx,rcx,r10
 12b2e32:	mov    r10,rsi
 12b2e35:	shr    r10,0x35
 12b2e39:	movzx  r10d,WORD PTR [r8+r10*2]
 12b2e3e:	mov    BYTE PTR [r15+rax*1],r10b
 12b2e42:	shr    r10d,0x8
 12b2e46:	shlx   rsi,rsi,r10
 12b2e4b:	mov    r10,r9
 12b2e4e:	shr    r10,0x35
 12b2e52:	movzx  r10d,WORD PTR [r8+r10*2]
 12b2e57:	mov    BYTE PTR [rdx+rax*1],r10b
 12b2e5b:	shr    r10d,0x8
 12b2e5f:	shlx   r10,r9,r10
 12b2e64:	mov    r9,r11
 12b2e67:	shr    r9,0x35
 12b2e6b:	movzx  r9d,WORD PTR [r8+r9*2]
 12b2e70:	mov    BYTE PTR [r14+rax*1],r9b
 12b2e74:	shr    r9d,0x8
 12b2e78:	shlx   r9,r11,r9
 12b2e7d:	tzcnt  rcx,rcx
 12b2e82:	mov    r11d,ecx
 12b2e85:	shr    r11d,0x3
 12b2e89:	sub    r13,r11
 12b2e8c:	mov    r11,QWORD PTR [rbp-0xa0]
 12b2e93:	mov    r11,QWORD PTR [r11+r13*1]
 12b2e97:	or     r11,0x1
 12b2e9b:	and    cl,0x7
 12b2e9e:	shlx   rcx,r11,rcx
 12b2ea3:	tzcnt  rsi,rsi
 12b2ea8:	mov    r11d,esi
 12b2eab:	shr    r11d,0x3
 12b2eaf:	sub    rbx,r11
 12b2eb2:	mov    r11,QWORD PTR [rbp-0x98]
 12b2eb9:	mov    r11,QWORD PTR [r11+rbx*1]
 12b2ebd:	or     r11,0x1
 12b2ec1:	and    sil,0x7
 12b2ec5:	shlx   rsi,r11,rsi
 12b2eca:	mov    QWORD PTR [rbp-0x38],rsi
 12b2ece:	mov    r11,QWORD PTR [rbp-0x70]
 12b2ed2:	tzcnt  rsi,r10
 12b2ed7:	mov    r10d,esi
 12b2eda:	shr    r10d,0x3
 12b2ede:	sub    r11,r10
 12b2ee1:	mov    r10,QWORD PTR [rbp-0x90]
 12b2ee8:	mov    r10,QWORD PTR [r10+r11*1]
 12b2eec:	or     r10,0x1
 12b2ef0:	and    sil,0x7
 12b2ef4:	shlx   rdi,r10,rsi
 12b2ef9:	mov    r10,rbx
 12b2efc:	mov    rbx,QWORD PTR [rbp-0x30]
 12b2f00:	tzcnt  rsi,r9
 12b2f05:	mov    r9d,esi
 12b2f08:	shr    r9d,0x3
 12b2f0c:	sub    rbx,r9
 12b2f0f:	mov    r9,QWORD PTR [rbp-0x88]
 12b2f16:	mov    r9,QWORD PTR [r9+rbx*1]
 12b2f1a:	or     r9,0x1
 12b2f1e:	and    sil,0x7
 12b2f22:	shlx   rsi,r9,rsi
 12b2f27:	mov    QWORD PTR [rbp-0x78],rsi
 12b2f2b:	add    rax,0x5
 12b2f2f:	mov    rsi,QWORD PTR [rbp-0x68]
 12b2f33:	add    rsi,0xfffffffffffffffb
 12b2f37:	mov    QWORD PTR [rbp-0x68],rsi
 12b2f3b:	cmp    rsi,0x4
 12b2f3f:	ja     12b2c40 <zstd.decodeFourStreamHuffmanReservoirNative+0x7c0>
