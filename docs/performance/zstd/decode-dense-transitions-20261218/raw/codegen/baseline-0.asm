
/home/passchaos/project-z/vort-zstd-binaries-20261218/candidate8:     file format elf64-x86-64


Disassembly of section .vort_zstd_split_dense_literal_decode:

00000000012c0dc0 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448>:
 12c0dc0:	push   %rbp
 12c0dc1:	mov    %rsp,%rbp
 12c0dc4:	push   %r15
 12c0dc6:	push   %r14
 12c0dc8:	push   %r13
 12c0dca:	push   %r12
 12c0dcc:	push   %rbx
 12c0dcd:	sub    $0x4138,%rsp
 12c0dd4:	mov    %r9,-0x98(%rbp)
 12c0ddb:	mov    %rcx,-0x90(%rbp)
 12c0de2:	mov    %rdx,-0x88(%rbp)
 12c0de9:	movzbl 0x18(%rbp),%ecx
 12c0ded:	mov    (%rsi),%r12
 12c0df0:	movzbl 0x58(%rsi),%eax
 12c0df4:	and    $0x1,%cl
 12c0df7:	mov    %cl,-0x29(%rbp)
 12c0dfa:	lea    -0x142b81(%rip),%rbx        # 117e280 <__anon_16636>
 12c0e01:	cmp    $0x4000,%r12
 12c0e08:	ja     12c13d8 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x618>
 12c0e0e:	and    $0x3,%al
 12c0e10:	cmp    $0x2,%al
 12c0e12:	jne    12c13d8 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x618>
 12c0e18:	lea    -0x142b5f(%rip),%rax        # 117e2c0 <__anon_55079>
 12c0e1f:	mov    -0x98(%rbp),%rcx
 12c0e26:	cmp    (%r8),%rcx
 12c0e29:	jbe    12c0e33 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x73>
 12c0e2b:	mov    %rax,%rbx
 12c0e2e:	jmp    12c13d8 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x618>
 12c0e33:	mov    %r8,%r15
 12c0e36:	mov    %rdi,%r14
 12c0e39:	lea    -0x74(%rbp),%rdi
 12c0e3d:	lea    -0x4160(%rbp),%rdx
 12c0e44:	mov    %r12,%rcx
 12c0e47:	call   12b83c0 <zstd.decodeLargeFourStreamHuffmanNative>
 12c0e4c:	movzwl -0x74(%rbp),%eax
 12c0e50:	test   %ax,%ax
 12c0e53:	jne    12c1409 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x649>
 12c0e59:	cmpb   $0x1,-0x72(%rbp)
 12c0e5d:	mov    %r14,%rdi
 12c0e60:	jne    12c13d8 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x618>
 12c0e66:	mov    %rdi,-0x60(%rbp)
 12c0e6a:	mov    0x20(%rbp),%rdx
 12c0e6e:	vxorps %xmm0,%xmm0,%xmm0
 12c0e72:	mov    %r12,-0x80(%rbp)
 12c0e76:	vmovups %xmm0,-0x4160(%rbp,%r12,1)
 12c0e80:	mov    %r15,%rcx
 12c0e83:	mov    (%rdx),%r12
 12c0e86:	lea    0x38(%rdx),%rax
 12c0e8a:	mov    %rax,-0xe0(%rbp)
 12c0e91:	mov    0x48(%rdx),%rax
 12c0e95:	mov    %rax,-0x40(%rbp)
 12c0e99:	vmovups 0x38(%rdx),%xmm0
 12c0e9e:	vmovaps %xmm0,-0x50(%rbp)
 12c0ea3:	vmovups 0x8(%rdx),%xmm0
 12c0ea8:	vmovaps %xmm0,-0xd0(%rbp)
 12c0eb0:	lea    0x8(%rdx),%rax
 12c0eb4:	mov    %rax,-0xd8(%rbp)
 12c0ebb:	mov    0x18(%rdx),%rax
 12c0ebf:	mov    %rax,-0xc0(%rbp)
 12c0ec6:	mov    0x50(%rdx),%rsi
 12c0eca:	mov    0x20(%rdx),%r14
 12c0ece:	mov    0x28(%rdx),%r15
 12c0ed2:	mov    0x30(%rdx),%r13
 12c0ed6:	mov    %rcx,-0x58(%rbp)
 12c0eda:	mov    (%rcx),%rax
 12c0edd:	mov    %rax,-0x38(%rbp)
 12c0ee1:	movq   $0x0,-0xa0(%rbp)
 12c0eec:	mov    %rsi,-0xe8(%rbp)
 12c0ef3:	lea    0x1(%rsi),%rcx
 12c0ef7:	jmp    12c0f7a <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x1ba>
 12c0efc:	nopl   0x0(%rax)
 12c0f00:	add    %rcx,%r10
 12c0f03:	vmovaps -0x50(%rbp),%xmm0
 12c0f08:	mov    %r10,-0x50(%rbp)
 12c0f0c:	vmovups %xmm0,-0x48(%rbp)
 12c0f11:	add    %rdi,%r9
 12c0f14:	mov    -0x70(%rbp),%r13
 12c0f18:	add    %rsi,%r13
 12c0f1b:	mov    -0x68(%rbp),%r15
 12c0f1f:	add    %rdx,%r15
 12c0f22:	add    %r8,%r11
 12c0f25:	sub    $0x8,%rsp
 12c0f29:	mov    $0x4010,%esi
 12c0f2e:	lea    -0x4160(%rbp),%rdi
 12c0f35:	mov    -0x80(%rbp),%rdx
 12c0f39:	mov    -0x88(%rbp),%rcx
 12c0f40:	mov    -0x90(%rbp),%r8
 12c0f47:	mov    %r9,%r14
 12c0f4a:	lea    -0x38(%rbp),%r9
 12c0f4e:	push   %r11
 12c0f50:	push   %r10
 12c0f52:	push   %rax
 12c0f53:	lea    -0xa0(%rbp),%rax
 12c0f5a:	push   %rax
 12c0f5b:	push   -0x98(%rbp)
 12c0f61:	call   1256ad0 <zstd.executeSplitHuffmanSequenceCold>
 12c0f66:	add    $0x30,%rsp
 12c0f6a:	test   %ax,%ax
 12c0f6d:	mov    -0xf0(%rbp),%rcx
 12c0f74:	jne    12c13ee <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x62e>
 12c0f7a:	dec    %rcx
 12c0f7d:	cmp    $0x2,%rcx
 12c0f81:	jb     12c1246 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x486>
 12c0f87:	mov    %rcx,-0xf0(%rbp)
 12c0f8e:	movzbl 0xe(%r12,%r14,8),%r8d
 12c0f94:	movzbl 0x101e(%r12,%r15,8),%ebx
 12c0f9d:	movzbl 0x202e(%r12,%r13,8),%ecx
 12c0fa6:	movzbl 0xf(%r12,%r14,8),%r9d
 12c0fac:	movzbl 0x202f(%r12,%r13,8),%edx
 12c0fb5:	movzbl 0x101f(%r12,%r15,8),%eax
 12c0fbe:	mov    %rdx,-0x70(%rbp)
 12c0fc2:	add    %rax,%rdx
 12c0fc5:	lea    (%rdx,%r9,1),%esi
 12c0fc9:	lea    (%rbx,%r8,1),%r10d
 12c0fcd:	add    %cl,%r10b
 12c0fd0:	add    %sil,%r10b
 12c0fd3:	cmp    $0x38,%r10b
 12c0fd7:	ja     12c11e0 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x420>
 12c0fdd:	mov    -0xc0(%rbp),%r11
 12c0fe4:	cmp    $0x3f,%r11
 12c0fe8:	jbe    12c11e0 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x420>
 12c0fee:	mov    %rdx,-0xf8(%rbp)
 12c0ff5:	mov    %r13,-0x68(%rbp)
 12c0ff9:	mov    %r15,%r13
 12c0ffc:	mov    %r14,%r15
 12c0fff:	mov    %r9,%r14
 12c1002:	lea    0x7(%r11),%rdi
 12c1006:	mov    %rdi,%rdx
 12c1009:	shr    $0x3,%rdx
 12c100d:	and    $0xf8,%edi
 12c1013:	sub    %r11d,%edi
 12c1016:	mov    -0xd0(%rbp),%r9
 12c101d:	shlx   %rdi,-0x8(%r9,%rdx,1),%rdi
 12c1024:	movzbl %r10b,%edx
 12c1028:	sub    %rdx,%r11
 12c102b:	mov    %r11,-0xc0(%rbp)
 12c1032:	test   %rbx,%rbx
 12c1035:	je     12c1080 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x2c0>
 12c1037:	mov    %ebx,%edx
 12c1039:	neg    %dl
 12c103b:	shrx   %rdx,%rdi,%r10
 12c1040:	shlx   %rbx,%rdi,%rdi
 12c1045:	test   %rcx,%rcx
 12c1048:	mov    %r14,%r9
 12c104b:	je     12c108b <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x2cb>
 12c104d:	mov    %ecx,%edx
 12c104f:	neg    %dl
 12c1051:	shrx   %rdx,%rdi,%r11
 12c1056:	shlx   %rcx,%rdi,%rdi
 12c105b:	mov    %r15,%r14
 12c105e:	test   %r8,%r8
 12c1061:	mov    %r13,%r15
 12c1064:	je     12c1099 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x2d9>
 12c1066:	mov    %r8d,%ecx
 12c1069:	neg    %cl
 12c106b:	shrx   %rcx,%rdi,%rcx
 12c1070:	shlx   %r8,%rdi,%rdi
 12c1075:	jmp    12c109b <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x2db>
 12c1077:	nopw   0x0(%rax,%rax,1)
 12c1080:	xor    %r10d,%r10d
 12c1083:	test   %rcx,%rcx
 12c1086:	mov    %r14,%r9
 12c1089:	jne    12c104d <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x28d>
 12c108b:	xor    %r11d,%r11d
 12c108e:	mov    %r15,%r14
 12c1091:	test   %r8,%r8
 12c1094:	mov    %r13,%r15
 12c1097:	jne    12c1066 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x2a6>
 12c1099:	xor    %ecx,%ecx
 12c109b:	mov    -0x68(%rbp),%r13
 12c109f:	neg    %sil
 12c10a2:	shrx   %rsi,%rdi,%rdx
 12c10a7:	mov    $0x0,%esi
 12c10ac:	cmovb  %rdx,%rsi
 12c10b0:	mov    -0xf8(%rbp),%rdx
 12c10b7:	shrx   %rdx,%rsi,%rdx
 12c10bc:	bzhi   %r9,%rdx,%r9
 12c10c1:	shrx   %rax,%rsi,%rdx
 12c10c6:	mov    -0x70(%rbp),%rdi
 12c10ca:	bzhi   %rdi,%rdx,%rdx
 12c10cf:	mov    %rdx,-0x70(%rbp)
 12c10d3:	bzhi   %rax,%rsi,%rax
 12c10d8:	mov    %rax,-0x68(%rbp)
 12c10dc:	movzwl 0xc(%r12,%r14,8),%edi
 12c10e2:	movzwl 0x202c(%r12,%r13,8),%esi
 12c10eb:	movzwl 0x101c(%r12,%r15,8),%edx
 12c10f4:	mov    0x2028(%r12,%r13,8),%r8d
 12c10fc:	mov    0x8(%r12,%r14,8),%eax
 12c1101:	add    %rcx,%rax
 12c1104:	mov    0x1018(%r12,%r15,8),%ecx
 12c110c:	cmp    $0x1,%bl
 12c110f:	ja     12c0f00 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x140>
 12c1115:	test   %rbx,%rbx
 12c1118:	je     12c1161 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x3a1>
 12c111a:	mov    %r9,%rbx
 12c111d:	cmp    $0x1,%rax
 12c1121:	adc    %rcx,%r10
 12c1124:	cmp    $0x3,%r10
 12c1128:	jne    12c1168 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x3a8>
 12c112a:	mov    -0x50(%rbp),%r9
 12c112e:	lea    -0x142f85(%rip),%rcx        # 117e1b0 <__anon_36148>
 12c1135:	test   %r9,%r9
 12c1138:	je     12c1171 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x3b1>
 12c113a:	mov    %r9,%r10
 12c113d:	lea    -0x142f94(%rip),%rcx        # 117e1b0 <__anon_36148>
 12c1144:	dec    %r10
 12c1147:	je     12c1171 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x3b1>
 12c1149:	mov    -0x48(%rbp),%rcx
 12c114d:	mov    %r10,-0x50(%rbp)
 12c1151:	mov    %r9,-0x48(%rbp)
 12c1155:	mov    %rcx,-0x40(%rbp)
 12c1159:	mov    %rbx,%r9
 12c115c:	jmp    12c0f11 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x151>
 12c1161:	test   %rax,%rax
 12c1164:	jne    12c11a5 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x3e5>
 12c1166:	jmp    12c1199 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x3d9>
 12c1168:	lea    -0x14334f(%rip),%rcx        # 117de20 <__anon_56152>
 12c116f:	jb     12c118b <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x3cb>
 12c1171:	movzwl 0x8(%rcx),%r9d
 12c1176:	test   %r9w,%r9w
 12c117a:	jne    12c1317 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x557>
 12c1180:	mov    (%rcx),%r10
 12c1183:	mov    %rbx,%r9
 12c1186:	jmp    12c0f11 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x151>
 12c118b:	test   %r10,%r10
 12c118e:	mov    %rbx,%r9
 12c1191:	je     12c11a5 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x3e5>
 12c1193:	cmp    $0x1,%r10
 12c1197:	jne    12c11b7 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x3f7>
 12c1199:	vpermilps $0x4e,-0x50(%rbp),%xmm0
 12c11a0:	vmovaps %xmm0,-0x50(%rbp)
 12c11a5:	mov    -0x50(%rbp),%r10
 12c11a9:	test   %r10,%r10
 12c11ac:	jne    12c0f11 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x151>
 12c11b2:	jmp    12c1312 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x552>
 12c11b7:	vmovaps -0x40(%rbp),%xmm0
 12c11bc:	vunpcklpd -0x50(%rbp),%xmm0,%xmm0
 12c11c1:	mov    -0x48(%rbp),%rcx
 12c11c5:	vmovaps %xmm0,-0x50(%rbp)
 12c11ca:	mov    %rcx,-0x40(%rbp)
 12c11ce:	mov    -0x50(%rbp),%r10
 12c11d2:	test   %r10,%r10
 12c11d5:	jne    12c0f11 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x151>
 12c11db:	jmp    12c1312 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x552>
 12c11e0:	sub    $0x8,%rsp
 12c11e4:	lea    -0x150(%rbp),%rdi
 12c11eb:	lea    -0xd0(%rbp),%rsi
 12c11f2:	mov    %ebx,%edx
 12c11f4:	push   $0x1
 12c11f6:	push   %rax
 12c11f7:	push   -0x70(%rbp)
 12c11fa:	call   1253aa0 <zstd.readUngroupedSequenceFields>
 12c11ff:	add    $0x20,%rsp
 12c1203:	movzwl -0x120(%rbp),%eax
 12c120a:	test   %ax,%ax
 12c120d:	jne    12c1437 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x677>
 12c1213:	mov    -0x150(%rbp),%r10
 12c121a:	mov    -0x148(%rbp),%r11
 12c1221:	mov    -0x140(%rbp),%rcx
 12c1228:	mov    -0x138(%rbp),%r9
 12c122f:	mov    -0x130(%rbp),%rax
 12c1236:	mov    %rax,-0x70(%rbp)
 12c123a:	mov    -0x128(%rbp),%rax
 12c1241:	jmp    12c10d8 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x318>
 12c1246:	cmpq   $0x0,-0xe8(%rbp)
 12c124e:	je     12c12c5 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x505>
 12c1250:	lea    -0x50(%rbp),%rax
 12c1254:	lea    -0x118(%rbp),%rdi
 12c125b:	lea    -0x4160(%rbp),%rsi
 12c1262:	lea    -0x38(%rbp),%r9
 12c1266:	mov    -0x80(%rbp),%rdx
 12c126a:	mov    -0x88(%rbp),%rcx
 12c1271:	mov    -0x90(%rbp),%r8
 12c1278:	push   %r15
 12c127a:	push   %r13
 12c127c:	push   %r14
 12c127e:	push   %rax
 12c127f:	push   %r12
 12c1281:	lea    -0xd0(%rbp),%rax
 12c1288:	push   %rax
 12c1289:	lea    -0xa0(%rbp),%rax
 12c1290:	push   %rax
 12c1291:	push   -0x98(%rbp)
 12c1297:	call   1256250 <zstd.executeDenseSplitLastSequence>
 12c129c:	add    $0x40,%rsp
 12c12a0:	movzwl -0x100(%rbp),%eax
 12c12a7:	test   %ax,%ax
 12c12aa:	jne    12c141c <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x65c>
 12c12b0:	mov    -0x118(%rbp),%r14
 12c12b7:	mov    -0x110(%rbp),%r13
 12c12be:	mov    -0x108(%rbp),%r15
 12c12c5:	mov    -0x60(%rbp),%rdi
 12c12c9:	mov    -0x58(%rbp),%rcx
 12c12cd:	mov    -0x80(%rbp),%r12
 12c12d1:	mov    -0xa0(%rbp),%rax
 12c12d8:	sub    %rax,%r12
 12c12db:	jae    12c12f0 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x530>
 12c12dd:	mov    -0x38(%rbp),%rax
 12c12e1:	mov    %rax,(%rcx)
 12c12e4:	lea    -0x14302b(%rip),%rbx        # 117e2c0 <__anon_55079>
 12c12eb:	jmp    12c13d8 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x618>
 12c12f0:	mov    -0x38(%rbp),%rbx
 12c12f4:	mov    -0x90(%rbp),%rdx
 12c12fb:	sub    %rbx,%rdx
 12c12fe:	cmp    %r12,%rdx
 12c1301:	jae    12c1336 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x576>
 12c1303:	mov    %rbx,(%rcx)
 12c1306:	lea    -0x14305d(%rip),%rbx        # 117e2b0 <__anon_56161>
 12c130d:	jmp    12c13d8 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x618>
 12c1312:	mov    $0x75,%r9w
 12c1317:	mov    -0x38(%rbp),%rax
 12c131b:	mov    -0x58(%rbp),%rcx
 12c131f:	mov    %rax,(%rcx)
 12c1322:	mov    %r9w,-0xac(%rbp)
 12c132a:	lea    -0xac(%rbp),%rbx
 12c1331:	jmp    12c13d4 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x614>
 12c1336:	mov    -0x88(%rbp),%rdi
 12c133d:	add    %rbx,%rdi
 12c1340:	lea    (%rax,%rbp,1),%rsi
 12c1344:	add    $0xffffffffffffbea0,%rsi
 12c134b:	mov    %r12,%rdx
 12c134e:	call   12a6580 <compiler_rt.memcpy.memcpyFast>
 12c1353:	add    %r12,%rbx
 12c1356:	mov    0x20(%rbp),%rcx
 12c135a:	movq   $0x0,0x50(%rcx)
 12c1362:	vmovaps -0xd0(%rbp),%xmm0
 12c136a:	mov    -0xd8(%rbp),%rdx
 12c1371:	vmovups %xmm0,(%rdx)
 12c1375:	mov    -0xc0(%rbp),%rax
 12c137c:	mov    %rax,0x10(%rdx)
 12c1380:	mov    %r14,0x20(%rcx)
 12c1384:	mov    %r13,0x30(%rcx)
 12c1388:	mov    %r15,0x28(%rcx)
 12c138c:	mov    -0x40(%rbp),%rax
 12c1390:	mov    -0xe0(%rbp),%rcx
 12c1397:	mov    %rax,0x10(%rcx)
 12c139b:	vmovaps -0x50(%rbp),%xmm0
 12c13a0:	vmovups %xmm0,(%rcx)
 12c13a4:	testb  $0x1,-0x29(%rbp)
 12c13a8:	je     12c13c6 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x606>
 12c13aa:	mov    -0x40(%rbp),%rax
 12c13ae:	mov    0x10(%rbp),%rcx
 12c13b2:	mov    %rax,0x3070(%rcx)
 12c13b9:	vmovaps -0x50(%rbp),%xmm0
 12c13be:	vmovups %xmm0,0x3060(%rcx)
 12c13c6:	mov    -0x58(%rbp),%rax
 12c13ca:	mov    %rbx,(%rax)
 12c13cd:	lea    -0x143110(%rip),%rbx        # 117e2c4 <__anon_114270>
 12c13d4:	mov    -0x60(%rbp),%rdi
 12c13d8:	mov    (%rbx),%eax
 12c13da:	mov    %eax,(%rdi)
 12c13dc:	add    $0x4138,%rsp
 12c13e3:	pop    %rbx
 12c13e4:	pop    %r12
 12c13e6:	pop    %r13
 12c13e8:	pop    %r14
 12c13ea:	pop    %r15
 12c13ec:	pop    %rbp
 12c13ed:	ret    
 12c13ee:	mov    -0x38(%rbp),%rcx
 12c13f2:	mov    -0x58(%rbp),%rdx
 12c13f6:	mov    %rcx,(%rdx)
 12c13f9:	mov    %ax,-0xb0(%rbp)
 12c1400:	lea    -0xb0(%rbp),%rbx
 12c1407:	jmp    12c13d4 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x614>
 12c1409:	mov    %ax,-0xa4(%rbp)
 12c1410:	lea    -0xa4(%rbp),%rbx
 12c1417:	mov    %r14,%rdi
 12c141a:	jmp    12c13d8 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x618>
 12c141c:	mov    -0x38(%rbp),%rcx
 12c1420:	mov    -0x58(%rbp),%rdx
 12c1424:	mov    %rcx,(%rdx)
 12c1427:	mov    %ax,-0xb4(%rbp)
 12c142e:	lea    -0xb4(%rbp),%rbx
 12c1435:	jmp    12c13d4 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x614>
 12c1437:	mov    -0x38(%rbp),%rcx
 12c143b:	mov    -0x58(%rbp),%rdx
 12c143f:	mov    %rcx,(%rdx)
 12c1442:	mov    %ax,-0xa8(%rbp)
 12c1449:	lea    -0xa8(%rbp),%rbx
 12c1450:	jmp    12c13d4 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_55448+0x614>
