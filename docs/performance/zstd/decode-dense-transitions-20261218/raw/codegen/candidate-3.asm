
/home/passchaos/project-z/.vort-zstd-round-20261218b/late-module-final/bin/vort-decode-compare:     file format elf64-x86-64


Disassembly of section .vort_zstd_split_dense_literal_decode:

00000000012c13c0 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57046>:
 12c13c0:	push   %rbp
 12c13c1:	mov    %rsp,%rbp
 12c13c4:	push   %r15
 12c13c6:	push   %r14
 12c13c8:	push   %r13
 12c13ca:	push   %r12
 12c13cc:	push   %rbx
 12c13cd:	sub    $0x4148,%rsp
 12c13d4:	mov    %rcx,%r12
 12c13d7:	mov    (%rsi),%rcx
 12c13da:	lea    -0x143161(%rip),%rbx        # 117e280 <__anon_16636>
 12c13e1:	cmp    $0x4001,%rcx
 12c13e8:	jae    12c1ba2 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57046+0x7e2>
 12c13ee:	movzbl 0x58(%rsi),%eax
 12c13f2:	and    $0x3,%al
 12c13f4:	cmp    $0x2,%al
 12c13f6:	jne    12c1ba2 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57046+0x7e2>
 12c13fc:	cmp    (%r8),%r9
 12c13ff:	jbe    12c140d <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57046+0x4d>
 12c1401:	lea    -0x143148(%rip),%rbx        # 117e2c0 <__anon_55079>
 12c1408:	jmp    12c1ba2 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57046+0x7e2>
 12c140d:	mov    %r9,%r13
 12c1410:	mov    %rdx,-0x40(%rbp)
 12c1414:	mov    %r8,%r15
 12c1417:	mov    %rdi,%r14
 12c141a:	lea    -0x74(%rbp),%rdi
 12c141e:	lea    -0x4170(%rbp),%rdx
 12c1425:	mov    %rcx,-0x48(%rbp)
 12c1429:	call   12b83c0 <zstd.decodeLargeFourStreamHuffmanNative>
 12c142e:	movzwl -0x74(%rbp),%eax
 12c1432:	test   %ax,%ax
 12c1435:	jne    12c1bc4 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57046+0x804>
 12c143b:	cmpb   $0x1,-0x72(%rbp)
 12c143f:	mov    %r14,%rdi
 12c1442:	jne    12c1ba2 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57046+0x7e2>
 12c1448:	mov    %r15,%rcx
 12c144b:	mov    %r13,-0x68(%rbp)
 12c144f:	mov    %rdi,-0xe0(%rbp)
 12c1456:	mov    0x20(%rbp),%rsi
 12c145a:	movzbl 0x18(%rbp),%eax
 12c145e:	vxorps %xmm0,%xmm0,%xmm0
 12c1462:	mov    -0x48(%rbp),%rdx
 12c1466:	vmovups %xmm0,-0x4170(%rbp,%rdx,1)
 12c146f:	and    $0x1,%al
 12c1471:	mov    %al,-0x29(%rbp)
 12c1474:	mov    (%rsi),%r15
 12c1477:	mov    0x48(%rsi),%rax
 12c147b:	mov    %rax,-0x50(%rbp)
 12c147f:	vmovups 0x38(%rsi),%xmm0
 12c1484:	vmovaps %xmm0,-0x60(%rbp)
 12c1489:	vmovups 0x8(%rsi),%xmm0
 12c148e:	vmovaps %xmm0,-0xc0(%rbp)
 12c1496:	mov    0x18(%rsi),%rax
 12c149a:	mov    %rax,-0xb0(%rbp)
 12c14a1:	mov    0x50(%rsi),%rdi
 12c14a5:	mov    0x20(%rsi),%r13
 12c14a9:	mov    0x28(%rsi),%r14
 12c14ad:	mov    %rcx,%rax
 12c14b0:	mov    %r12,%rcx
 12c14b3:	mov    0x30(%rsi),%r12
 12c14b7:	mov    %rax,-0xd8(%rbp)
 12c14be:	mov    (%rax),%rax
 12c14c1:	mov    %rax,-0x38(%rbp)
 12c14c5:	movq   $0x0,-0x70(%rbp)
 12c14cd:	xor    %edx,%edx
 12c14cf:	mov    %rcx,-0x90(%rbp)
 12c14d6:	mov    %rcx,%rax
 12c14d9:	sub    $0xf,%rax
 12c14dd:	cmovae %rax,%rdx
 12c14e1:	mov    %rdx,-0x108(%rbp)
 12c14e8:	cmp    $0x2,%rdi
 12c14ec:	jb     12c1a2e <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57046+0x66e>
 12c14f2:	mov    -0x40(%rbp),%rax
 12c14f6:	add    $0x10,%rax
 12c14fa:	mov    %rax,-0x100(%rbp)
 12c1501:	jmp    12c15c0 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57046+0x200>
 12c1506:	cs nopw 0x0(%rax,%rax,1)
 12c1510:	sub    $0x8,%rsp
 12c1514:	mov    $0x4010,%esi
 12c1519:	lea    -0x4170(%rbp),%rdi
 12c1520:	mov    -0x40(%rbp),%rcx
 12c1524:	mov    -0x90(%rbp),%r8
 12c152b:	mov    %r9,%rbx
 12c152e:	lea    -0x38(%rbp),%r9
 12c1532:	push   %r10
 12c1534:	push   %rax
 12c1535:	push   %r11
 12c1537:	lea    -0x70(%rbp),%rax
 12c153b:	push   %rax
 12c153c:	push   -0x68(%rbp)
 12c153f:	vzeroupper 
 12c1542:	call   1256ad0 <zstd.executeSplitHuffmanSequenceCold>
 12c1547:	mov    %rbx,%r9
 12c154a:	add    $0x30,%rsp
 12c154e:	test   %ax,%ax
 12c1551:	jne    12c1ab1 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57046+0x6f1>
 12c1557:	mov    -0x98(%rbp),%rdi
 12c155e:	dec    %rdi
 12c1561:	movzbl 0xf(%r15,%r13,8),%eax
 12c1567:	movzbl 0x202f(%r15,%r12,8),%ecx
 12c1570:	movzbl 0x101f(%r15,%r14,8),%edx
 12c1579:	lea    (%rdx,%rcx,1),%esi
 12c157c:	shrx   %rsi,%r9,%rsi
 12c1581:	bzhi   %rax,%rsi,%rax
 12c1586:	shrx   %rdx,%r9,%rsi
 12c158b:	bzhi   %rcx,%rsi,%rcx
 12c1590:	bzhi   %rdx,%r9,%rdx
 12c1595:	movzwl 0xc(%r15,%r13,8),%r13d
 12c159b:	add    %rax,%r13
 12c159e:	movzwl 0x202c(%r15,%r12,8),%r12d
 12c15a7:	add    %rcx,%r12
 12c15aa:	movzwl 0x101c(%r15,%r14,8),%r14d
 12c15b3:	add    %rdx,%r14
 12c15b6:	cmp    $0x1,%rdi
 12c15ba:	jbe    12c1a33 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57046+0x673>
 12c15c0:	mov    %rdi,-0x98(%rbp)
 12c15c7:	movzbl 0xe(%r15,%r13,8),%r8d
 12c15cd:	movzbl 0x101e(%r15,%r14,8),%ebx
 12c15d6:	movzbl 0x202e(%r15,%r12,8),%ecx
 12c15df:	movzbl 0xf(%r15,%r13,8),%eax
 12c15e5:	movzbl 0x202f(%r15,%r12,8),%esi
 12c15ee:	lea    (%rsi,%rax,1),%r11d
 12c15f2:	movzbl 0x101f(%r15,%r14,8),%r9d
 12c15fb:	add    %r9b,%r11b
 12c15fe:	lea    (%rbx,%r8,1),%edi
 12c1602:	add    %cl,%dil
 12c1605:	add    %r11b,%dil
 12c1608:	cmp    $0x38,%dil
 12c160c:	ja     12c1896 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57046+0x4d6>
 12c1612:	mov    -0xb0(%rbp),%r10
 12c1619:	cmp    $0x3f,%r10
 12c161d:	jbe    12c1896 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57046+0x4d6>
 12c1623:	lea    0x7(%r10),%rax
 12c1627:	mov    %rax,%rsi
 12c162a:	shr    $0x3,%rsi
 12c162e:	and    $0xf8,%eax
 12c1633:	sub    %r10d,%eax
 12c1636:	mov    -0xc0(%rbp),%r9
 12c163d:	shlx   %rax,-0x8(%r9,%rsi,1),%rsi
 12c1644:	movzbl %dil,%eax
 12c1648:	sub    %rax,%r10
 12c164b:	mov    %r10,-0xb0(%rbp)
 12c1652:	test   %rbx,%rbx
 12c1655:	je     12c16a0 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57046+0x2e0>
 12c1657:	mov    %ebx,%eax
 12c1659:	neg    %al
 12c165b:	shrx   %rax,%rsi,%rax
 12c1660:	shlx   %rbx,%rsi,%rsi
 12c1665:	mov    -0x48(%rbp),%rdx
 12c1669:	test   %rcx,%rcx
 12c166c:	je     12c16ab <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57046+0x2eb>
 12c166e:	mov    %ecx,%edi
 12c1670:	neg    %dil
 12c1673:	shrx   %rdi,%rsi,%r10
 12c1678:	shlx   %rcx,%rsi,%rsi
 12c167d:	test   %r8,%r8
 12c1680:	je     12c16b3 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57046+0x2f3>
 12c1682:	mov    %r8d,%ecx
 12c1685:	neg    %cl
 12c1687:	shrx   %rcx,%rsi,%rdi
 12c168c:	shlx   %r8,%rsi,%rsi
 12c1691:	test   %r11b,%r11b
 12c1694:	je     12c16ba <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57046+0x2fa>
 12c1696:	neg    %r11b
 12c1699:	shrx   %r11,%rsi,%r9
 12c169e:	jmp    12c16bd <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57046+0x2fd>
 12c16a0:	xor    %eax,%eax
 12c16a2:	mov    -0x48(%rbp),%rdx
 12c16a6:	test   %rcx,%rcx
 12c16a9:	jne    12c166e <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57046+0x2ae>
 12c16ab:	xor    %r10d,%r10d
 12c16ae:	test   %r8,%r8
 12c16b1:	jne    12c1682 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57046+0x2c2>
 12c16b3:	xor    %edi,%edi
 12c16b5:	test   %r11b,%r11b
 12c16b8:	jne    12c1696 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57046+0x2d6>
 12c16ba:	xor    %r9d,%r9d
 12c16bd:	mov    0x2028(%r15,%r12,8),%ecx
 12c16c5:	mov    0x8(%r15,%r13,8),%r11d
 12c16ca:	add    %rdi,%r11
 12c16cd:	mov    0x1018(%r15,%r14,8),%esi
 12c16d5:	cmp    $0x1,%bl
 12c16d8:	jbe    12c16f0 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57046+0x330>
 12c16da:	add    %rsi,%rax
 12c16dd:	vmovaps -0x60(%rbp),%xmm0
 12c16e2:	mov    %rax,-0x60(%rbp)
 12c16e6:	vmovups %xmm0,-0x58(%rbp)
 12c16eb:	jmp    12c177d <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57046+0x3bd>
 12c16f0:	test   %rbx,%rbx
 12c16f3:	je     12c1733 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57046+0x373>
 12c16f5:	cmp    $0x1,%r11
 12c16f9:	adc    %rsi,%rax
 12c16fc:	cmp    $0x3,%rax
 12c1700:	jne    12c173a <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57046+0x37a>
 12c1702:	mov    -0x60(%rbp),%rsi
 12c1706:	lea    -0x14355d(%rip),%rdi        # 117e1b0 <__anon_36148>
 12c170d:	test   %rsi,%rsi
 12c1710:	je     12c1743 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57046+0x383>
 12c1712:	mov    %rsi,%rax
 12c1715:	lea    -0x14356c(%rip),%rdi        # 117e1b0 <__anon_36148>
 12c171c:	dec    %rax
 12c171f:	je     12c1743 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57046+0x383>
 12c1721:	mov    -0x58(%rbp),%rdi
 12c1725:	mov    %rax,-0x60(%rbp)
 12c1729:	mov    %rsi,-0x58(%rbp)
 12c172d:	mov    %rdi,-0x50(%rbp)
 12c1731:	jmp    12c177d <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57046+0x3bd>
 12c1733:	test   %r11,%r11
 12c1736:	jne    12c1770 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57046+0x3b0>
 12c1738:	jmp    12c1764 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57046+0x3a4>
 12c173a:	lea    -0x143921(%rip),%rdi        # 117de20 <__anon_56156>
 12c1741:	jb     12c1755 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57046+0x395>
 12c1743:	movzwl 0x8(%rdi),%eax
 12c1747:	test   %ax,%ax
 12c174a:	jne    12c1ab1 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57046+0x6f1>
 12c1750:	mov    (%rdi),%rax
 12c1753:	jmp    12c177d <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57046+0x3bd>
 12c1755:	test   %rax,%rax
 12c1758:	je     12c1770 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57046+0x3b0>
 12c175a:	cmp    $0x1,%rax
 12c175e:	jne    12c186d <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57046+0x4ad>
 12c1764:	vpermilps $0x4e,-0x60(%rbp),%xmm0
 12c176b:	vmovaps %xmm0,-0x60(%rbp)
 12c1770:	mov    -0x60(%rbp),%rax
 12c1774:	test   %rax,%rax
 12c1777:	je     12c1bbb <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57046+0x7fb>
 12c177d:	add    %rcx,%r10
 12c1780:	mov    -0x70(%rbp),%rdi
 12c1784:	lea    (%rdi,%r11,1),%rsi
 12c1788:	cmp    %rdx,%rsi
 12c178b:	ja     12c1510 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57046+0x150>
 12c1791:	cmp    $0xf,%rax
 12c1795:	jbe    12c1510 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57046+0x150>
 12c179b:	mov    -0x38(%rbp),%r8
 12c179f:	mov    %r11,%rcx
 12c17a2:	sub    -0x68(%rbp),%rcx
 12c17a6:	add    %r8,%rcx
 12c17a9:	cmp    %rcx,%rax
 12c17ac:	ja     12c1510 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57046+0x150>
 12c17b2:	lea    (%r8,%r11,1),%rbx
 12c17b6:	lea    (%rbx,%r10,1),%rcx
 12c17ba:	cmp    -0x108(%rbp),%rcx
 12c17c1:	ja     12c1510 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57046+0x150>
 12c17c7:	cmp    $0x11,%r11
 12c17cb:	jae    12c1926 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57046+0x566>
 12c17d1:	vmovups -0x4170(%rbp,%rdi,1),%xmm0
 12c17da:	mov    -0x40(%rbp),%rdx
 12c17de:	vmovups %xmm0,(%rdx,%r8,1)
 12c17e4:	mov    %rsi,-0x70(%rbp)
 12c17e8:	cmp    $0x11,%r10
 12c17ec:	jae    12c17f6 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57046+0x436>
 12c17ee:	mov    %rbx,%rsi
 12c17f1:	sub    %rax,%rsi
 12c17f4:	jmp    12c185a <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57046+0x49a>
 12c17f6:	mov    %r9,%r11
 12c17f9:	add    $0xf,%r10
 12c17fd:	mov    %r10,%rdi
 12c1800:	and    $0xfffffffffffffff0,%rdi
 12c1804:	mov    %rbx,%rsi
 12c1807:	sub    %rax,%rsi
 12c180a:	mov    -0x100(%rbp),%rax
 12c1811:	lea    (%rax,%rbx,1),%r8
 12c1815:	lea    (%rax,%rsi,1),%r9
 12c1819:	xor    %eax,%eax
 12c181b:	nopl   0x0(%rax,%rax,1)
 12c1820:	vmovups -0x10(%r9,%rax,1),%xmm0
 12c1827:	vmovups %xmm0,-0x10(%r8,%rax,1)
 12c182e:	vmovups (%r9,%rax,1),%xmm0
 12c1834:	vmovups %xmm0,(%r8,%rax,1)
 12c183a:	add    $0xffffffffffffffe0,%rdi
 12c183e:	add    $0x20,%rax
 12c1842:	cmp    $0x1f,%rdi
 12c1846:	ja     12c1820 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57046+0x460>
 12c1848:	and    $0xfffffffffffffff0,%r10
 12c184c:	cmp    %r10,%rax
 12c184f:	mov    %r11,%r9
 12c1852:	je     12c1864 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57046+0x4a4>
 12c1854:	add    %rax,%rbx
 12c1857:	add    %rax,%rsi
 12c185a:	vmovups (%rdx,%rsi,1),%xmm0
 12c185f:	vmovups %xmm0,(%rdx,%rbx,1)
 12c1864:	mov    %rcx,-0x38(%rbp)
 12c1868:	jmp    12c1557 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57046+0x197>
 12c186d:	vmovaps -0x50(%rbp),%xmm0
 12c1872:	vunpcklpd -0x60(%rbp),%xmm0,%xmm0
 12c1877:	mov    -0x58(%rbp),%rax
 12c187b:	vmovaps %xmm0,-0x60(%rbp)
 12c1880:	mov    %rax,-0x50(%rbp)
 12c1884:	mov    -0x60(%rbp),%rax
 12c1888:	test   %rax,%rax
 12c188b:	jne    12c177d <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57046+0x3bd>
 12c1891:	jmp    12c1bbb <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57046+0x7fb>
 12c1896:	sub    $0x8,%rsp
 12c189a:	movzbl %r9b,%r10d
 12c189e:	movzbl %sil,%r11d
 12c18a2:	movzbl %al,%r9d
 12c18a6:	lea    -0x160(%rbp),%rdi
 12c18ad:	lea    -0xc0(%rbp),%rsi
 12c18b4:	mov    %ebx,%edx
 12c18b6:	push   $0x1
 12c18b8:	push   %r10
 12c18ba:	push   %r11
 12c18bc:	vzeroupper 
 12c18bf:	call   1253aa0 <zstd.readUngroupedSequenceFields>
 12c18c4:	add    $0x20,%rsp
 12c18c8:	movzwl -0x130(%rbp),%eax
 12c18cf:	test   %ax,%ax
 12c18d2:	jne    12c1ab1 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57046+0x6f1>
 12c18d8:	mov    -0x160(%rbp),%rax
 12c18df:	mov    -0x158(%rbp),%r10
 12c18e6:	movzbl 0x101f(%r15,%r14,8),%ecx
 12c18ef:	movzbl 0x202f(%r15,%r12,8),%edx
 12c18f8:	add    %ecx,%edx
 12c18fa:	shlx   %rdx,-0x148(%rbp),%rdx
 12c1903:	mov    -0x150(%rbp),%rdi
 12c190a:	shlx   %rcx,-0x140(%rbp),%r9
 12c1913:	or     -0x138(%rbp),%r9
 12c191a:	or     %rdx,%r9
 12c191d:	mov    -0x48(%rbp),%rdx
 12c1921:	jmp    12c16bd <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57046+0x2fd>
 12c1926:	mov    %r9,-0xe8(%rbp)
 12c192d:	mov    %r11,%rdx
 12c1930:	shr    $0x4,%rdx
 12c1934:	mov    %rdx,-0xc8(%rbp)
 12c193b:	cmp    $0x20,%r11
 12c193f:	jae    12c194e <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57046+0x58e>
 12c1941:	movq   $0x0,-0x80(%rbp)
 12c1949:	jmp    12c19d7 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57046+0x617>
 12c194e:	lea    (%rdi,%rbp,1),%rdx
 12c1952:	add    $0xffffffffffffbe90,%rdx
 12c1959:	mov    %rdx,-0xf8(%rbp)
 12c1960:	mov    -0x40(%rbp),%rdx
 12c1964:	add    %r8,%rdx
 12c1967:	mov    %rdx,-0xf0(%rbp)
 12c196e:	movq   $0x0,-0x88(%rbp)
 12c1979:	movq   $0x0,-0xd0(%rbp)
 12c1984:	mov    -0xf8(%rbp),%r9
 12c198b:	mov    -0x88(%rbp),%rdx
 12c1992:	vmovups (%r9,%rdx,1),%ymm0
 12c1998:	mov    -0xf0(%rbp),%r9
 12c199f:	mov    -0x88(%rbp),%rdx
 12c19a6:	vmovups %ymm0,(%r9,%rdx,1)
 12c19ac:	mov    -0xd0(%rbp),%rdx
 12c19b3:	lea    0x2(%rdx),%r9
 12c19b7:	add    $0x4,%rdx
 12c19bb:	addq   $0x20,-0x88(%rbp)
 12c19c3:	cmp    -0xc8(%rbp),%rdx
 12c19ca:	mov    %r9,-0x80(%rbp)
 12c19ce:	mov    %r9,-0xd0(%rbp)
 12c19d5:	jbe    12c1984 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57046+0x5c4>
 12c19d7:	mov    -0xc8(%rbp),%rdx
 12c19de:	cmp    %rdx,-0x80(%rbp)
 12c19e2:	jae    12c1a05 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57046+0x645>
 12c19e4:	mov    -0x80(%rbp),%rdx
 12c19e8:	shl    $0x4,%rdx
 12c19ec:	add    %rbp,%rdi
 12c19ef:	add    $0xffffffffffffbe90,%rdi
 12c19f6:	add    -0x40(%rbp),%r8
 12c19fa:	vmovups (%rdx,%rdi,1),%xmm0
 12c19ff:	vmovups %xmm0,(%rdx,%r8,1)
 12c1a05:	test   $0xf,%r11b
 12c1a09:	mov    -0x40(%rbp),%rdx
 12c1a0d:	mov    -0xe8(%rbp),%r9
 12c1a14:	je     12c17e4 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57046+0x424>
 12c1a1a:	vmovups -0x4180(%rbp,%rsi,1),%xmm0
 12c1a23:	vmovups %xmm0,-0x10(%rdx,%rbx,1)
 12c1a29:	jmp    12c17e4 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57046+0x424>
 12c1a2e:	test   %rdi,%rdi
 12c1a31:	je     12c1aa0 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57046+0x6e0>
 12c1a33:	lea    -0x60(%rbp),%rax
 12c1a37:	lea    -0xc0(%rbp),%r10
 12c1a3e:	lea    -0x70(%rbp),%r11
 12c1a42:	lea    -0x128(%rbp),%rdi
 12c1a49:	lea    -0x4170(%rbp),%rsi
 12c1a50:	lea    -0x38(%rbp),%r9
 12c1a54:	mov    -0x48(%rbp),%rdx
 12c1a58:	mov    -0x40(%rbp),%rcx
 12c1a5c:	mov    -0x90(%rbp),%r8
 12c1a63:	push   %r14
 12c1a65:	push   %r12
 12c1a67:	push   %r13
 12c1a69:	push   %rax
 12c1a6a:	push   %r15
 12c1a6c:	push   %r10
 12c1a6e:	push   %r11
 12c1a70:	push   -0x68(%rbp)
 12c1a73:	vzeroupper 
 12c1a76:	call   1256250 <zstd.executeDenseSplitLastSequence>
 12c1a7b:	add    $0x40,%rsp
 12c1a7f:	movzwl -0x110(%rbp),%eax
 12c1a86:	test   %ax,%ax
 12c1a89:	jne    12c1ab1 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57046+0x6f1>
 12c1a8b:	mov    -0x128(%rbp),%r13
 12c1a92:	mov    -0x120(%rbp),%r12
 12c1a99:	mov    -0x118(%rbp),%r14
 12c1aa0:	mov    -0x70(%rbp),%rcx
 12c1aa4:	mov    -0x48(%rbp),%rdx
 12c1aa8:	sub    %rcx,%rdx
 12c1aab:	jae    12c1ab7 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57046+0x6f7>
 12c1aad:	mov    $0x65,%ax
 12c1ab1:	mov    -0x38(%rbp),%rbx
 12c1ab5:	jmp    12c1ace <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57046+0x70e>
 12c1ab7:	mov    -0x38(%rbp),%rbx
 12c1abb:	mov    -0x90(%rbp),%rsi
 12c1ac2:	sub    %rbx,%rsi
 12c1ac5:	mov    $0x60,%ax
 12c1ac9:	cmp    %rdx,%rsi
 12c1acc:	jae    12c1aeb <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57046+0x72b>
 12c1ace:	mov    -0xd8(%rbp),%rcx
 12c1ad5:	mov    %rbx,(%rcx)
 12c1ad8:	mov    %ax,-0xa0(%rbp)
 12c1adf:	lea    -0xa0(%rbp),%rbx
 12c1ae6:	jmp    12c1b9b <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57046+0x7db>
 12c1aeb:	mov    0x20(%rbp),%r15
 12c1aef:	lea    0x38(%r15),%rax
 12c1af3:	mov    %rax,-0x98(%rbp)
 12c1afa:	lea    0x8(%r15),%rax
 12c1afe:	mov    %rax,-0x68(%rbp)
 12c1b02:	mov    -0x40(%rbp),%rdi
 12c1b06:	add    %rbx,%rdi
 12c1b09:	lea    (%rcx,%rbp,1),%rsi
 12c1b0d:	add    $0xffffffffffffbe90,%rsi
 12c1b14:	mov    %rdx,-0x48(%rbp)
 12c1b18:	call   12a6580 <compiler_rt.memcpy.memcpyFast>
 12c1b1d:	add    -0x48(%rbp),%rbx
 12c1b21:	movq   $0x0,0x50(%r15)
 12c1b29:	vmovaps -0xc0(%rbp),%xmm0
 12c1b31:	mov    -0x68(%rbp),%rcx
 12c1b35:	vmovups %xmm0,(%rcx)
 12c1b39:	mov    -0xb0(%rbp),%rax
 12c1b40:	mov    %rax,0x10(%rcx)
 12c1b44:	mov    %r13,0x20(%r15)
 12c1b48:	mov    %r12,0x30(%r15)
 12c1b4c:	mov    %r14,0x28(%r15)
 12c1b50:	mov    -0x50(%rbp),%rax
 12c1b54:	mov    -0x98(%rbp),%rcx
 12c1b5b:	mov    %rax,0x10(%rcx)
 12c1b5f:	vmovaps -0x60(%rbp),%xmm0
 12c1b64:	vmovups %xmm0,(%rcx)
 12c1b68:	testb  $0x1,-0x29(%rbp)
 12c1b6c:	je     12c1b8a <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57046+0x7ca>
 12c1b6e:	mov    0x10(%rbp),%rax
 12c1b72:	mov    -0x50(%rbp),%rcx
 12c1b76:	mov    %rcx,0x3070(%rax)
 12c1b7d:	vmovaps -0x60(%rbp),%xmm0
 12c1b82:	vmovups %xmm0,0x3060(%rax)
 12c1b8a:	mov    -0xd8(%rbp),%rax
 12c1b91:	mov    %rbx,(%rax)
 12c1b94:	lea    -0x1438d7(%rip),%rbx        # 117e2c4 <__anon_114297>
 12c1b9b:	mov    -0xe0(%rbp),%rdi
 12c1ba2:	mov    (%rbx),%eax
 12c1ba4:	mov    %eax,(%rdi)
 12c1ba6:	add    $0x4148,%rsp
 12c1bad:	pop    %rbx
 12c1bae:	pop    %r12
 12c1bb0:	pop    %r13
 12c1bb2:	pop    %r14
 12c1bb4:	pop    %r15
 12c1bb6:	pop    %rbp
 12c1bb7:	vzeroupper 
 12c1bba:	ret    
 12c1bbb:	mov    $0x75,%ax
 12c1bbf:	jmp    12c1ab1 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57046+0x6f1>
 12c1bc4:	mov    %ax,-0x9c(%rbp)
 12c1bcb:	lea    -0x9c(%rbp),%rbx
 12c1bd2:	mov    %r14,%rdi
 12c1bd5:	jmp    12c1ba2 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57046+0x7e2>
