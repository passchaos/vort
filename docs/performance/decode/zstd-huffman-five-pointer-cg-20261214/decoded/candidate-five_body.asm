
/dev/shm/vort-zstd-five-pointer-validation.fu453_4p/install/bin/vort-decode-compare:     file format elf64-x86-64


Disassembly of section .vort_zstd_huffman_only_decode:

00000000012b2c60 <zstd.decodeFourStreamHuffmanReservoirNativeFivePointer+0x7e0>:
 12b2c60:	cmp    r14,0x7
 12b2c64:	jb     12b2f48 <zstd.decodeFourStreamHuffmanReservoirNativeFivePointer+0xac8>
 12b2c6a:	cmp    r13,0x7
 12b2c6e:	jb     12b2f48 <zstd.decodeFourStreamHuffmanReservoirNativeFivePointer+0xac8>
 12b2c74:	cmp    r10,0x7
 12b2c78:	jb     12b2f48 <zstd.decodeFourStreamHuffmanReservoirNativeFivePointer+0xac8>
 12b2c7e:	cmp    QWORD PTR [rbp-0x38],0x7
 12b2c83:	jb     12b2f48 <zstd.decodeFourStreamHuffmanReservoirNativeFivePointer+0xac8>
 12b2c89:	mov    rax,r9
 12b2c8c:	shr    rax,0x35
 12b2c90:	movzx  eax,WORD PTR [r8+rax*2]
 12b2c95:	mov    BYTE PTR [rcx+rdi*1],al
 12b2c98:	shr    eax,0x8
 12b2c9b:	shlx   rax,r9,rax
 12b2ca0:	mov    rdx,r15
 12b2ca3:	shr    rdx,0x35
 12b2ca7:	movzx  edx,WORD PTR [r8+rdx*2]
 12b2cac:	mov    r9,r15
 12b2caf:	mov    r15,QWORD PTR [rbp-0x40]
 12b2cb3:	mov    BYTE PTR [rcx+r15*1],dl
 12b2cb7:	shr    edx,0x8
 12b2cba:	shlx   rdx,r9,rdx
 12b2cbf:	mov    r9,rsi
 12b2cc2:	shr    r9,0x35
 12b2cc6:	movzx  r9d,WORD PTR [r8+r9*2]
 12b2ccb:	mov    rbx,rsi
 12b2cce:	mov    rsi,QWORD PTR [rbp-0x48]
 12b2cd2:	mov    BYTE PTR [rcx+rsi*1],r9b
 12b2cd6:	shr    r9d,0x8
 12b2cda:	shlx   rbx,rbx,r9
 12b2cdf:	mov    r9,r11
 12b2ce2:	shr    r9,0x35
 12b2ce6:	movzx  r9d,WORD PTR [r8+r9*2]
 12b2ceb:	mov    BYTE PTR [rcx+r12*1],r9b
 12b2cef:	shr    r9d,0x8
 12b2cf3:	shlx   r9,r11,r9
 12b2cf8:	mov    r11,r10
 12b2cfb:	mov    r10,rax
 12b2cfe:	shr    r10,0x35
 12b2d02:	movzx  r10d,WORD PTR [r8+r10*2]
 12b2d07:	mov    BYTE PTR [rcx+rdi*1+0x1],r10b
 12b2d0c:	shr    r10d,0x8
 12b2d10:	shlx   rax,rax,r10
 12b2d15:	mov    r10,rdx
 12b2d18:	shr    r10,0x35
 12b2d1c:	movzx  r10d,WORD PTR [r8+r10*2]
 12b2d21:	mov    BYTE PTR [rcx+r15*1+0x1],r10b
 12b2d26:	shr    r10d,0x8
 12b2d2a:	shlx   rdx,rdx,r10
 12b2d2f:	mov    r10,rbx
 12b2d32:	shr    r10,0x35
 12b2d36:	movzx  r10d,WORD PTR [r8+r10*2]
 12b2d3b:	mov    BYTE PTR [rcx+rsi*1+0x1],r10b
 12b2d40:	shr    r10d,0x8
 12b2d44:	shlx   rbx,rbx,r10
 12b2d49:	mov    r10,r9
 12b2d4c:	shr    r10,0x35
 12b2d50:	movzx  r10d,WORD PTR [r8+r10*2]
 12b2d55:	mov    BYTE PTR [rcx+r12*1+0x1],r10b
 12b2d5a:	shr    r10d,0x8
 12b2d5e:	shlx   r9,r9,r10
 12b2d63:	mov    r10,rax
 12b2d66:	shr    r10,0x35
 12b2d6a:	movzx  r10d,WORD PTR [r8+r10*2]
 12b2d6f:	mov    BYTE PTR [rcx+rdi*1+0x2],r10b
 12b2d74:	shr    r10d,0x8
 12b2d78:	shlx   rax,rax,r10
 12b2d7d:	mov    r10,rdx
 12b2d80:	shr    r10,0x35
 12b2d84:	movzx  r10d,WORD PTR [r8+r10*2]
 12b2d89:	mov    BYTE PTR [rcx+r15*1+0x2],r10b
 12b2d8e:	shr    r10d,0x8
 12b2d92:	shlx   rdx,rdx,r10
 12b2d97:	mov    r10,rbx
 12b2d9a:	shr    r10,0x35
 12b2d9e:	movzx  r10d,WORD PTR [r8+r10*2]
 12b2da3:	mov    BYTE PTR [rcx+rsi*1+0x2],r10b
 12b2da8:	shr    r10d,0x8
 12b2dac:	shlx   rbx,rbx,r10
 12b2db1:	mov    r10,r9
 12b2db4:	shr    r10,0x35
 12b2db8:	movzx  r10d,WORD PTR [r8+r10*2]
 12b2dbd:	mov    BYTE PTR [rcx+r12*1+0x2],r10b
 12b2dc2:	shr    r10d,0x8
 12b2dc6:	shlx   r9,r9,r10
 12b2dcb:	mov    r10,rax
 12b2dce:	shr    r10,0x35
 12b2dd2:	movzx  r10d,WORD PTR [r8+r10*2]
 12b2dd7:	mov    BYTE PTR [rcx+rdi*1+0x3],r10b
 12b2ddc:	shr    r10d,0x8
 12b2de0:	shlx   rax,rax,r10
 12b2de5:	mov    r10,rdx
 12b2de8:	shr    r10,0x35
 12b2dec:	movzx  r10d,WORD PTR [r8+r10*2]
 12b2df1:	mov    BYTE PTR [rcx+r15*1+0x3],r10b
 12b2df6:	shr    r10d,0x8
 12b2dfa:	shlx   rdx,rdx,r10
 12b2dff:	mov    r10,rbx
 12b2e02:	shr    r10,0x35
 12b2e06:	movzx  r10d,WORD PTR [r8+r10*2]
 12b2e0b:	mov    BYTE PTR [rcx+rsi*1+0x3],r10b
 12b2e10:	shr    r10d,0x8
 12b2e14:	shlx   rbx,rbx,r10
 12b2e19:	mov    r10,r9
 12b2e1c:	shr    r10,0x35
 12b2e20:	movzx  r10d,WORD PTR [r8+r10*2]
 12b2e25:	mov    BYTE PTR [rcx+r12*1+0x3],r10b
 12b2e2a:	shr    r10d,0x8
 12b2e2e:	shlx   r9,r9,r10
 12b2e33:	mov    r10,rax
 12b2e36:	shr    r10,0x35
 12b2e3a:	movzx  r10d,WORD PTR [r8+r10*2]
 12b2e3f:	mov    BYTE PTR [rcx+rdi*1+0x4],r10b
 12b2e44:	shr    r10d,0x8
 12b2e48:	shlx   r10,rax,r10
 12b2e4d:	mov    rax,rdx
 12b2e50:	shr    rax,0x35
 12b2e54:	movzx  eax,WORD PTR [r8+rax*2]
 12b2e59:	mov    BYTE PTR [rcx+r15*1+0x4],al
 12b2e5e:	shr    eax,0x8
 12b2e61:	shlx   rdx,rdx,rax
 12b2e66:	mov    rax,rbx
 12b2e69:	shr    rax,0x35
 12b2e6d:	movzx  eax,WORD PTR [r8+rax*2]
 12b2e72:	mov    BYTE PTR [rcx+rsi*1+0x4],al
 12b2e76:	shr    eax,0x8
 12b2e79:	shlx   rbx,rbx,rax
 12b2e7e:	mov    rax,r9
 12b2e81:	shr    rax,0x35
 12b2e85:	movzx  eax,WORD PTR [r8+rax*2]
 12b2e8a:	mov    BYTE PTR [rcx+r12*1+0x4],al
 12b2e8f:	shr    eax,0x8
 12b2e92:	shlx   rax,r9,rax
 12b2e97:	tzcnt  r9,r10
 12b2e9c:	mov    r10d,r9d
 12b2e9f:	shr    r10d,0x3
 12b2ea3:	sub    r14,r10
 12b2ea6:	mov    r10,QWORD PTR [rbp-0x98]
 12b2ead:	mov    r10,QWORD PTR [r10+r14*1]
 12b2eb1:	or     r10,0x1
 12b2eb5:	and    r9b,0x7
 12b2eb9:	shlx   r9,r10,r9
 12b2ebe:	tzcnt  rdx,rdx
 12b2ec3:	mov    r10d,edx
 12b2ec6:	shr    r10d,0x3
 12b2eca:	sub    r13,r10
 12b2ecd:	mov    rsi,QWORD PTR [rbp-0x80]
 12b2ed1:	mov    r10,QWORD PTR [rsi+r13*1]
 12b2ed5:	or     r10,0x1
 12b2ed9:	and    dl,0x7
 12b2edc:	shlx   r15,r10,rdx
 12b2ee1:	tzcnt  rdx,rbx
 12b2ee6:	mov    r10d,edx
 12b2ee9:	shr    r10d,0x3
 12b2eed:	sub    r11,r10
 12b2ef0:	mov    rsi,QWORD PTR [rbp-0x78]
 12b2ef4:	mov    r10,QWORD PTR [rsi+r11*1]
 12b2ef8:	or     r10,0x1
 12b2efc:	and    dl,0x7
 12b2eff:	shlx   rsi,r10,rdx
 12b2f04:	mov    r10,r11
 12b2f07:	tzcnt  rax,rax
 12b2f0c:	mov    edx,eax
 12b2f0e:	shr    edx,0x3
 12b2f11:	mov    rbx,QWORD PTR [rbp-0x38]
 12b2f15:	sub    rbx,rdx
 12b2f18:	mov    QWORD PTR [rbp-0x38],rbx
 12b2f1c:	mov    rdx,QWORD PTR [rbp-0x70]
 12b2f20:	mov    rdx,QWORD PTR [rdx+rbx*1]
 12b2f24:	or     rdx,0x1
 12b2f28:	and    al,0x7
 12b2f2a:	shlx   r11,rdx,rax
 12b2f2f:	lea    rax,[rcx+r12*1]
 12b2f33:	add    rax,0x5
 12b2f37:	add    rcx,0x5
 12b2f3b:	cmp    rax,QWORD PTR [rbp-0x88]
 12b2f42:	jbe    12b2c60 <zstd.decodeFourStreamHuffmanReservoirNativeFivePointer+0x7e0>
