
/home/passchaos/project-z/.vort-zstd-round-20261218b/late-module-final/bin/vort-decode-compare:     file format elf64-x86-64


Disassembly of section .vort_zstd_split_dense_literal_decode:

00000000012c0dc0 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448>:
 12c0dc0:	push   %rbp
 12c0dc1:	mov    %rsp,%rbp
 12c0dc4:	push   %r15
 12c0dc6:	push   %r14
 12c0dc8:	push   %r13
 12c0dca:	push   %r12
 12c0dcc:	push   %rbx
 12c0dcd:	sub    $0x40f8,%rsp
 12c0dd4:	mov    (%rsi),%r12
 12c0dd7:	lea    -0x142b5e(%rip),%rbx        # 117e280 <__anon_16636>
 12c0dde:	cmp    $0x4001,%r12
 12c0de5:	jae    12c136d <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x5ad>
 12c0deb:	movzbl 0x58(%rsi),%eax
 12c0def:	and    $0x3,%al
 12c0df1:	cmp    $0x2,%al
 12c0df3:	jne    12c136d <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x5ad>
 12c0df9:	cmp    (%r8),%r9
 12c0dfc:	jbe    12c0e0a <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x4a>
 12c0dfe:	lea    -0x142b45(%rip),%rbx        # 117e2c0 <__anon_55079>
 12c0e05:	jmp    12c136d <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x5ad>
 12c0e0a:	mov    %r9,-0xb8(%rbp)
 12c0e11:	mov    %rcx,-0x58(%rbp)
 12c0e15:	mov    %rdx,%r13
 12c0e18:	mov    %r8,%r15
 12c0e1b:	mov    %rdi,%r14
 12c0e1e:	lea    -0x5c(%rbp),%rdi
 12c0e22:	lea    -0x4120(%rbp),%rdx
 12c0e29:	mov    %r12,%rcx
 12c0e2c:	call   12b83c0 <zstd.decodeLargeFourStreamHuffmanNative>
 12c0e31:	movzwl -0x5c(%rbp),%eax
 12c0e35:	test   %ax,%ax
 12c0e38:	jne    12c138c <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x5cc>
 12c0e3e:	cmpb   $0x1,-0x5a(%rbp)
 12c0e42:	mov    %r14,%rdi
 12c0e45:	jne    12c136d <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x5ad>
 12c0e4b:	mov    %r15,%rcx
 12c0e4e:	mov    %r13,-0x68(%rbp)
 12c0e52:	mov    %rdi,-0xb0(%rbp)
 12c0e59:	mov    0x20(%rbp),%rdx
 12c0e5d:	movzbl 0x18(%rbp),%eax
 12c0e61:	vxorps %xmm0,%xmm0,%xmm0
 12c0e65:	mov    %r12,-0x70(%rbp)
 12c0e69:	vmovups %xmm0,-0x4120(%rbp,%r12,1)
 12c0e73:	and    $0x1,%al
 12c0e75:	mov    %al,-0x29(%rbp)
 12c0e78:	mov    (%rdx),%r15
 12c0e7b:	mov    0x48(%rdx),%rax
 12c0e7f:	mov    %rax,-0x40(%rbp)
 12c0e83:	vmovups 0x38(%rdx),%xmm0
 12c0e88:	vmovaps %xmm0,-0x50(%rbp)
 12c0e8d:	vmovups 0x8(%rdx),%xmm0
 12c0e92:	vmovaps %xmm0,-0xa0(%rbp)
 12c0e9a:	mov    0x18(%rdx),%rax
 12c0e9e:	mov    %rax,-0x90(%rbp)
 12c0ea5:	mov    0x50(%rdx),%rdi
 12c0ea9:	mov    0x20(%rdx),%r12
 12c0ead:	mov    0x28(%rdx),%r13
 12c0eb1:	mov    0x30(%rdx),%r14
 12c0eb5:	mov    %rcx,-0xa8(%rbp)
 12c0ebc:	mov    (%rcx),%rax
 12c0ebf:	mov    %rax,-0x38(%rbp)
 12c0ec3:	movq   $0x0,-0x80(%rbp)
 12c0ecb:	cmp    $0x2,%rdi
 12c0ecf:	jb     12c1203 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x443>
 12c0ed5:	data16 cs nopw 0x0(%rax,%rax,1)
 12c0ee0:	mov    %rdi,-0x78(%rbp)
 12c0ee4:	movzbl 0xe(%r15,%r12,8),%r8d
 12c0eea:	movzbl 0x101e(%r15,%r13,8),%ebx
 12c0ef3:	movzbl 0x202e(%r15,%r14,8),%ecx
 12c0efc:	movzbl 0xf(%r15,%r12,8),%eax
 12c0f02:	movzbl 0x202f(%r15,%r14,8),%esi
 12c0f0b:	lea    (%rsi,%rax,1),%edx
 12c0f0e:	movzbl 0x101f(%r15,%r13,8),%r9d
 12c0f17:	add    %r9b,%dl
 12c0f1a:	lea    (%rbx,%r8,1),%edi
 12c0f1e:	add    %cl,%dil
 12c0f21:	add    %dl,%dil
 12c0f24:	cmp    $0x38,%dil
 12c0f28:	ja     12c117a <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x3ba>
 12c0f2e:	mov    -0x90(%rbp),%r10
 12c0f35:	cmp    $0x3f,%r10
 12c0f39:	jbe    12c117a <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x3ba>
 12c0f3f:	lea    0x7(%r10),%rax
 12c0f43:	mov    %rax,%rsi
 12c0f46:	shr    $0x3,%rsi
 12c0f4a:	and    $0xf8,%eax
 12c0f4f:	sub    %r10d,%eax
 12c0f52:	mov    -0xa0(%rbp),%r9
 12c0f59:	shlx   %rax,-0x8(%r9,%rsi,1),%rsi
 12c0f60:	movzbl %dil,%eax
 12c0f64:	sub    %rax,%r10
 12c0f67:	mov    %r10,-0x90(%rbp)
 12c0f6e:	test   %rbx,%rbx
 12c0f71:	je     12c0fc0 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x200>
 12c0f73:	mov    %ebx,%eax
 12c0f75:	neg    %al
 12c0f77:	shrx   %rax,%rsi,%rax
 12c0f7c:	shlx   %rbx,%rsi,%rsi
 12c0f81:	test   %rcx,%rcx
 12c0f84:	je     12c0fc7 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x207>
 12c0f86:	mov    %ecx,%edi
 12c0f88:	neg    %dil
 12c0f8b:	shrx   %rdi,%rsi,%r10
 12c0f90:	shlx   %rcx,%rsi,%rsi
 12c0f95:	test   %r8,%r8
 12c0f98:	je     12c0fcf <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x20f>
 12c0f9a:	mov    %r8d,%ecx
 12c0f9d:	neg    %cl
 12c0f9f:	shrx   %rcx,%rsi,%rdi
 12c0fa4:	shlx   %r8,%rsi,%rsi
 12c0fa9:	test   %dl,%dl
 12c0fab:	je     12c0fd5 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x215>
 12c0fad:	neg    %dl
 12c0faf:	shrx   %rdx,%rsi,%r8
 12c0fb4:	jmp    12c0fd8 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x218>
 12c0fb6:	cs nopw 0x0(%rax,%rax,1)
 12c0fc0:	xor    %eax,%eax
 12c0fc2:	test   %rcx,%rcx
 12c0fc5:	jne    12c0f86 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x1c6>
 12c0fc7:	xor    %r10d,%r10d
 12c0fca:	test   %r8,%r8
 12c0fcd:	jne    12c0f9a <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x1da>
 12c0fcf:	xor    %edi,%edi
 12c0fd1:	test   %dl,%dl
 12c0fd3:	jne    12c0fad <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x1ed>
 12c0fd5:	xor    %r8d,%r8d
 12c0fd8:	mov    0x2028(%r15,%r14,8),%ecx
 12c0fe0:	mov    0x8(%r15,%r12,8),%r11d
 12c0fe5:	add    %rdi,%r11
 12c0fe8:	mov    0x1018(%r15,%r13,8),%edx
 12c0ff0:	cmp    $0x1,%bl
 12c0ff3:	jbe    12c1010 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x250>
 12c0ff5:	mov    %r8,%rbx
 12c0ff8:	add    %rdx,%rax
 12c0ffb:	vmovaps -0x50(%rbp),%xmm0
 12c1000:	mov    %rax,-0x50(%rbp)
 12c1004:	vmovups %xmm0,-0x48(%rbp)
 12c1009:	jmp    12c10ca <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x30a>
 12c100e:	xchg   %ax,%ax
 12c1010:	test   %rbx,%rbx
 12c1013:	je     12c1056 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x296>
 12c1015:	cmp    $0x1,%r11
 12c1019:	adc    %rdx,%rax
 12c101c:	cmp    $0x3,%rax
 12c1020:	jne    12c106c <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x2ac>
 12c1022:	mov    -0x50(%rbp),%rsi
 12c1026:	lea    -0x142e7d(%rip),%rdx        # 117e1b0 <__anon_36148>
 12c102d:	test   %rsi,%rsi
 12c1030:	je     12c1075 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x2b5>
 12c1032:	mov    %rsi,%rax
 12c1035:	lea    -0x142e8c(%rip),%rdx        # 117e1b0 <__anon_36148>
 12c103c:	dec    %rax
 12c103f:	je     12c1075 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x2b5>
 12c1041:	mov    %r8,%rbx
 12c1044:	mov    -0x48(%rbp),%rdx
 12c1048:	mov    %rax,-0x50(%rbp)
 12c104c:	mov    %rsi,-0x48(%rbp)
 12c1050:	mov    %rdx,-0x40(%rbp)
 12c1054:	jmp    12c10ca <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x30a>
 12c1056:	mov    %r8,%rbx
 12c1059:	test   %r11,%r11
 12c105c:	jne    12c10bd <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x2fd>
 12c105e:	vpermilps $0x4e,-0x50(%rbp),%xmm0
 12c1065:	vmovaps %xmm0,-0x50(%rbp)
 12c106a:	jmp    12c10bd <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x2fd>
 12c106c:	lea    -0x143253(%rip),%rdx        # 117de20 <__anon_56156>
 12c1073:	jb     12c108a <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x2ca>
 12c1075:	movzwl 0x8(%rdx),%eax
 12c1079:	test   %ax,%ax
 12c107c:	jne    12c1283 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x4c3>
 12c1082:	mov    %r8,%rbx
 12c1085:	mov    (%rdx),%rax
 12c1088:	jmp    12c10ca <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x30a>
 12c108a:	test   %rax,%rax
 12c108d:	je     12c10ba <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x2fa>
 12c108f:	cmp    $0x1,%rax
 12c1093:	jne    12c10a3 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x2e3>
 12c1095:	vpermilps $0x4e,-0x50(%rbp),%xmm0
 12c109c:	vmovaps %xmm0,-0x50(%rbp)
 12c10a1:	jmp    12c10ba <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x2fa>
 12c10a3:	vmovaps -0x40(%rbp),%xmm0
 12c10a8:	vunpcklpd -0x50(%rbp),%xmm0,%xmm0
 12c10ad:	mov    -0x48(%rbp),%rax
 12c10b1:	vmovaps %xmm0,-0x50(%rbp)
 12c10b6:	mov    %rax,-0x40(%rbp)
 12c10ba:	mov    %r8,%rbx
 12c10bd:	mov    -0x50(%rbp),%rax
 12c10c1:	test   %rax,%rax
 12c10c4:	je     12c1383 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x5c3>
 12c10ca:	add    %rcx,%r10
 12c10cd:	sub    $0x8,%rsp
 12c10d1:	mov    $0x4010,%esi
 12c10d6:	lea    -0x4120(%rbp),%rdi
 12c10dd:	mov    -0x70(%rbp),%rdx
 12c10e1:	mov    -0x68(%rbp),%rcx
 12c10e5:	mov    -0x58(%rbp),%r8
 12c10e9:	lea    -0x38(%rbp),%r9
 12c10ed:	push   %r10
 12c10ef:	push   %rax
 12c10f0:	push   %r11
 12c10f2:	lea    -0x80(%rbp),%rax
 12c10f6:	push   %rax
 12c10f7:	push   -0xb8(%rbp)
 12c10fd:	call   1256ad0 <zstd.executeSplitHuffmanSequenceCold>
 12c1102:	add    $0x30,%rsp
 12c1106:	test   %ax,%ax
 12c1109:	jne    12c1283 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x4c3>
 12c110f:	mov    -0x78(%rbp),%rdi
 12c1113:	dec    %rdi
 12c1116:	movzbl 0xf(%r15,%r12,8),%eax
 12c111c:	movzbl 0x202f(%r15,%r14,8),%ecx
 12c1125:	movzbl 0x101f(%r15,%r13,8),%edx
 12c112e:	lea    (%rdx,%rcx,1),%esi
 12c1131:	shrx   %rsi,%rbx,%rsi
 12c1136:	bzhi   %rax,%rsi,%rax
 12c113b:	shrx   %rdx,%rbx,%rsi
 12c1140:	bzhi   %rcx,%rsi,%rcx
 12c1145:	bzhi   %rdx,%rbx,%rdx
 12c114a:	movzwl 0xc(%r15,%r12,8),%r12d
 12c1150:	add    %rax,%r12
 12c1153:	movzwl 0x202c(%r15,%r14,8),%r14d
 12c115c:	add    %rcx,%r14
 12c115f:	movzwl 0x101c(%r15,%r13,8),%r13d
 12c1168:	add    %rdx,%r13
 12c116b:	cmp    $0x1,%rdi
 12c116f:	ja     12c0ee0 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x120>
 12c1175:	jmp    12c1208 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x448>
 12c117a:	sub    $0x8,%rsp
 12c117e:	movzbl %r9b,%r10d
 12c1182:	movzbl %sil,%r11d
 12c1186:	movzbl %al,%r9d
 12c118a:	lea    -0x110(%rbp),%rdi
 12c1191:	lea    -0xa0(%rbp),%rsi
 12c1198:	mov    %ebx,%edx
 12c119a:	push   $0x1
 12c119c:	push   %r10
 12c119e:	push   %r11
 12c11a0:	call   1253aa0 <zstd.readUngroupedSequenceFields>
 12c11a5:	add    $0x20,%rsp
 12c11a9:	movzwl -0xe0(%rbp),%eax
 12c11b0:	test   %ax,%ax
 12c11b3:	jne    12c1283 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x4c3>
 12c11b9:	mov    -0x110(%rbp),%rax
 12c11c0:	mov    -0x108(%rbp),%r10
 12c11c7:	movzbl 0x101f(%r15,%r13,8),%ecx
 12c11d0:	movzbl 0x202f(%r15,%r14,8),%edx
 12c11d9:	add    %ecx,%edx
 12c11db:	shlx   %rdx,-0xf8(%rbp),%rdx
 12c11e4:	mov    -0x100(%rbp),%rdi
 12c11eb:	shlx   %rcx,-0xf0(%rbp),%r8
 12c11f4:	or     -0xe8(%rbp),%r8
 12c11fb:	or     %rdx,%r8
 12c11fe:	jmp    12c0fd8 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x218>
 12c1203:	test   %rdi,%rdi
 12c1206:	je     12c1272 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x4b2>
 12c1208:	lea    -0x50(%rbp),%rax
 12c120c:	lea    -0xa0(%rbp),%r10
 12c1213:	lea    -0x80(%rbp),%r11
 12c1217:	lea    -0xd8(%rbp),%rdi
 12c121e:	lea    -0x4120(%rbp),%rsi
 12c1225:	lea    -0x38(%rbp),%r9
 12c1229:	mov    -0x70(%rbp),%rdx
 12c122d:	mov    -0x68(%rbp),%rcx
 12c1231:	mov    -0x58(%rbp),%r8
 12c1235:	push   %r13
 12c1237:	push   %r14
 12c1239:	push   %r12
 12c123b:	push   %rax
 12c123c:	push   %r15
 12c123e:	push   %r10
 12c1240:	push   %r11
 12c1242:	push   -0xb8(%rbp)
 12c1248:	call   1256250 <zstd.executeDenseSplitLastSequence>
 12c124d:	add    $0x40,%rsp
 12c1251:	movzwl -0xc0(%rbp),%eax
 12c1258:	test   %ax,%ax
 12c125b:	jne    12c1283 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x4c3>
 12c125d:	mov    -0xd8(%rbp),%r12
 12c1264:	mov    -0xd0(%rbp),%r14
 12c126b:	mov    -0xc8(%rbp),%r13
 12c1272:	mov    -0x80(%rbp),%rcx
 12c1276:	mov    -0x70(%rbp),%r15
 12c127a:	sub    %rcx,%r15
 12c127d:	jae    12c1289 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x4c9>
 12c127f:	mov    $0x65,%ax
 12c1283:	mov    -0x38(%rbp),%rbx
 12c1287:	jmp    12c129d <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x4dd>
 12c1289:	mov    -0x38(%rbp),%rbx
 12c128d:	mov    -0x58(%rbp),%rdx
 12c1291:	sub    %rbx,%rdx
 12c1294:	mov    $0x60,%ax
 12c1298:	cmp    %r15,%rdx
 12c129b:	jae    12c12ba <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x4fa>
 12c129d:	mov    -0xa8(%rbp),%rcx
 12c12a4:	mov    %rbx,(%rcx)
 12c12a7:	mov    %ax,-0x88(%rbp)
 12c12ae:	lea    -0x88(%rbp),%rbx
 12c12b5:	jmp    12c1366 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x5a6>
 12c12ba:	mov    0x20(%rbp),%rdx
 12c12be:	lea    0x38(%rdx),%rax
 12c12c2:	mov    %rax,-0x78(%rbp)
 12c12c6:	lea    0x8(%rdx),%rax
 12c12ca:	mov    %rax,-0x58(%rbp)
 12c12ce:	mov    -0x68(%rbp),%rdi
 12c12d2:	add    %rbx,%rdi
 12c12d5:	lea    (%rcx,%rbp,1),%rsi
 12c12d9:	add    $0xffffffffffffbee0,%rsi
 12c12e0:	mov    %r15,%rdx
 12c12e3:	call   12a6580 <compiler_rt.memcpy.memcpyFast>
 12c12e8:	add    %r15,%rbx
 12c12eb:	mov    0x20(%rbp),%rcx
 12c12ef:	movq   $0x0,0x50(%rcx)
 12c12f7:	vmovaps -0xa0(%rbp),%xmm0
 12c12ff:	mov    -0x58(%rbp),%rdx
 12c1303:	vmovups %xmm0,(%rdx)
 12c1307:	mov    -0x90(%rbp),%rax
 12c130e:	mov    %rax,0x10(%rdx)
 12c1312:	mov    %r12,0x20(%rcx)
 12c1316:	mov    %r14,0x30(%rcx)
 12c131a:	mov    %r13,0x28(%rcx)
 12c131e:	mov    -0x40(%rbp),%rax
 12c1322:	mov    -0x78(%rbp),%rcx
 12c1326:	mov    %rax,0x10(%rcx)
 12c132a:	vmovaps -0x50(%rbp),%xmm0
 12c132f:	vmovups %xmm0,(%rcx)
 12c1333:	testb  $0x1,-0x29(%rbp)
 12c1337:	je     12c1355 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x595>
 12c1339:	mov    0x10(%rbp),%rax
 12c133d:	mov    -0x40(%rbp),%rcx
 12c1341:	mov    %rcx,0x3070(%rax)
 12c1348:	vmovaps -0x50(%rbp),%xmm0
 12c134d:	vmovups %xmm0,0x3060(%rax)
 12c1355:	mov    -0xa8(%rbp),%rax
 12c135c:	mov    %rbx,(%rax)
 12c135f:	lea    -0x1430a2(%rip),%rbx        # 117e2c4 <__anon_114297>
 12c1366:	mov    -0xb0(%rbp),%rdi
 12c136d:	mov    (%rbx),%eax
 12c136f:	mov    %eax,(%rdi)
 12c1371:	add    $0x40f8,%rsp
 12c1378:	pop    %rbx
 12c1379:	pop    %r12
 12c137b:	pop    %r13
 12c137d:	pop    %r14
 12c137f:	pop    %r15
 12c1381:	pop    %rbp
 12c1382:	ret    
 12c1383:	mov    $0x75,%ax
 12c1387:	jmp    12c1283 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x4c3>
 12c138c:	mov    %ax,-0x84(%rbp)
 12c1393:	lea    -0x84(%rbp),%rbx
 12c139a:	mov    %r14,%rdi
 12c139d:	jmp    12c136d <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x5ad>
