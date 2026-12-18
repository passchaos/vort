
/home/passchaos/project-z/vort-zstd-binaries-20261218/candidate8:     file format elf64-x86-64


Disassembly of section .vort_zstd_split_dense_literal_decode:

00000000012c1480 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57021>:
 12c1480:	push   %rbp
 12c1481:	mov    %rsp,%rbp
 12c1484:	push   %r15
 12c1486:	push   %r14
 12c1488:	push   %r13
 12c148a:	push   %r12
 12c148c:	push   %rbx
 12c148d:	sub    $0x4158,%rsp
 12c1494:	mov    %r8,-0x48(%rbp)
 12c1498:	mov    %rcx,-0xa0(%rbp)
 12c149f:	mov    %rdx,-0x50(%rbp)
 12c14a3:	movzbl 0x18(%rbp),%ecx
 12c14a7:	mov    (%rsi),%r13
 12c14aa:	movzbl 0x58(%rsi),%eax
 12c14ae:	and    $0x1,%cl
 12c14b1:	mov    %cl,-0x29(%rbp)
 12c14b4:	lea    -0x14323b(%rip),%rbx        # 117e280 <__anon_16636>
 12c14bb:	cmp    $0x4000,%r13
 12c14c2:	ja     12c1ccb <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57021+0x84b>
 12c14c8:	and    $0x3,%al
 12c14ca:	cmp    $0x2,%al
 12c14cc:	jne    12c1ccb <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57021+0x84b>
 12c14d2:	lea    -0x143219(%rip),%rcx        # 117e2c0 <__anon_55079>
 12c14d9:	mov    -0x48(%rbp),%rax
 12c14dd:	cmp    (%rax),%r9
 12c14e0:	jbe    12c14ea <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57021+0x6a>
 12c14e2:	mov    %rcx,%rbx
 12c14e5:	jmp    12c1ccb <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57021+0x84b>
 12c14ea:	mov    %r9,%r14
 12c14ed:	mov    %rdi,-0x40(%rbp)
 12c14f1:	lea    -0x8c(%rbp),%rdi
 12c14f8:	lea    -0x4180(%rbp),%rdx
 12c14ff:	mov    %r13,%rcx
 12c1502:	call   12b83c0 <zstd.decodeLargeFourStreamHuffmanNative>
 12c1507:	movzwl -0x8c(%rbp),%eax
 12c150e:	test   %ax,%ax
 12c1511:	jne    12c1cff <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57021+0x87f>
 12c1517:	cmpb   $0x1,-0x8a(%rbp)
 12c151e:	mov    -0x40(%rbp),%rdi
 12c1522:	jne    12c1ccb <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57021+0x84b>
 12c1528:	mov    %r14,-0x80(%rbp)
 12c152c:	mov    0x20(%rbp),%rcx
 12c1530:	vxorps %xmm0,%xmm0,%xmm0
 12c1534:	vmovups %xmm0,-0x4180(%rbp,%r13,1)
 12c153e:	mov    (%rcx),%rax
 12c1541:	mov    %rax,-0xc0(%rbp)
 12c1548:	mov    0x48(%rcx),%rax
 12c154c:	mov    %rax,-0x60(%rbp)
 12c1550:	vmovups 0x38(%rcx),%xmm0
 12c1555:	vmovaps %xmm0,-0x70(%rbp)
 12c155a:	vmovups 0x8(%rcx),%xmm0
 12c155f:	vmovaps %xmm0,-0xf0(%rbp)
 12c1567:	mov    0x18(%rcx),%rax
 12c156b:	mov    %rax,-0xe0(%rbp)
 12c1572:	mov    0x50(%rcx),%rdx
 12c1576:	mov    0x20(%rcx),%r8
 12c157a:	mov    0x28(%rcx),%rsi
 12c157e:	mov    0x30(%rcx),%r9
 12c1582:	mov    -0x48(%rbp),%rax
 12c1586:	mov    (%rax),%rax
 12c1589:	mov    %rax,-0x38(%rbp)
 12c158d:	movq   $0x0,-0x88(%rbp)
 12c1598:	xor    %ecx,%ecx
 12c159a:	mov    -0xa0(%rbp),%rax
 12c15a1:	sub    $0xf,%rax
 12c15a5:	cmovae %rax,%rcx
 12c15a9:	mov    %rcx,-0x108(%rbp)
 12c15b0:	cmp    $0x2,%rdx
 12c15b4:	jb     12c1b1a <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57021+0x69a>
 12c15ba:	mov    -0x50(%rbp),%rax
 12c15be:	add    $0x10,%rax
 12c15c2:	mov    %rax,-0x100(%rbp)
 12c15c9:	mov    %r8,%r14
 12c15cc:	mov    %r9,%r15
 12c15cf:	mov    %rsi,%r12
 12c15d2:	mov    %r13,-0x98(%rbp)
 12c15d9:	jmp    12c1666 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57021+0x1e6>
 12c15de:	xchg   %ax,%ax
 12c15e0:	sub    $0x8,%rsp
 12c15e4:	mov    $0x4010,%esi
 12c15e9:	lea    -0x4180(%rbp),%rdi
 12c15f0:	mov    %r13,%rdx
 12c15f3:	mov    -0x50(%rbp),%rcx
 12c15f7:	mov    %r14,%rax
 12c15fa:	mov    %r8,%r14
 12c15fd:	mov    -0xa0(%rbp),%r8
 12c1604:	mov    %r9,%r15
 12c1607:	lea    -0x38(%rbp),%r9
 12c160b:	push   %rax
 12c160c:	push   %r10
 12c160e:	push   %r11
 12c1610:	lea    -0x88(%rbp),%rax
 12c1617:	push   %rax
 12c1618:	push   %rbx
 12c1619:	vzeroupper 
 12c161c:	call   1256ad0 <zstd.executeSplitHuffmanSequenceCold>
 12c1621:	mov    %r15,%r9
 12c1624:	mov    %r14,%r8
 12c1627:	add    $0x30,%rsp
 12c162b:	test   %ax,%ax
 12c162e:	jne    12c1ce4 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57021+0x864>
 12c1634:	mov    -0x118(%rbp),%rdx
 12c163b:	dec    %rdx
 12c163e:	add    -0x110(%rbp),%r8
 12c1645:	add    -0xa8(%rbp),%r9
 12c164c:	mov    -0x78(%rbp),%rsi
 12c1650:	add    %r12,%rsi
 12c1653:	mov    %r8,%r14
 12c1656:	mov    %r9,%r15
 12c1659:	mov    %rsi,%r12
 12c165c:	cmp    $0x1,%rdx
 12c1660:	jbe    12c1b1f <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57021+0x69f>
 12c1666:	mov    %rdx,-0x118(%rbp)
 12c166d:	mov    -0xc0(%rbp),%rax
 12c1674:	movzbl 0xe(%rax,%r14,8),%r8d
 12c167a:	movzbl 0x101e(%rax,%r12,8),%ebx
 12c1683:	movzbl 0x202e(%rax,%r15,8),%ecx
 12c168c:	movzbl 0xf(%rax,%r14,8),%esi
 12c1692:	movzbl 0x202f(%rax,%r15,8),%edx
 12c169b:	movzbl 0x101f(%rax,%r12,8),%eax
 12c16a4:	mov    %rdx,-0x78(%rbp)
 12c16a8:	lea    (%rax,%rdx,1),%r9
 12c16ac:	mov    %rsi,-0xa8(%rbp)
 12c16b3:	add    %r9d,%esi
 12c16b6:	lea    (%rbx,%r8,1),%r10d
 12c16ba:	add    %cl,%r10b
 12c16bd:	add    %sil,%r10b
 12c16c0:	cmp    $0x38,%r10b
 12c16c4:	ja     12c19ed <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57021+0x56d>
 12c16ca:	mov    -0xe0(%rbp),%r11
 12c16d1:	cmp    $0x3f,%r11
 12c16d5:	jbe    12c19ed <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57021+0x56d>
 12c16db:	lea    0x7(%r11),%rdi
 12c16df:	mov    %rdi,%r13
 12c16e2:	shr    $0x3,%r13
 12c16e6:	and    $0xf8,%edi
 12c16ec:	sub    %r11d,%edi
 12c16ef:	mov    -0xf0(%rbp),%rdx
 12c16f6:	shlx   %rdi,-0x8(%rdx,%r13,1),%rdi
 12c16fd:	movzbl %r10b,%edx
 12c1701:	sub    %rdx,%r11
 12c1704:	mov    %r11,-0xe0(%rbp)
 12c170b:	test   %rbx,%rbx
 12c170e:	je     12c1750 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57021+0x2d0>
 12c1710:	mov    %ebx,%edx
 12c1712:	neg    %dl
 12c1714:	shrx   %rdx,%rdi,%r10
 12c1719:	shlx   %rbx,%rdi,%rdi
 12c171e:	test   %rcx,%rcx
 12c1721:	je     12c1758 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57021+0x2d8>
 12c1723:	mov    %ecx,%edx
 12c1725:	neg    %dl
 12c1727:	shrx   %rdx,%rdi,%r13
 12c172c:	shlx   %rcx,%rdi,%rdi
 12c1731:	test   %r8,%r8
 12c1734:	je     12c1760 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57021+0x2e0>
 12c1736:	mov    %r8d,%ecx
 12c1739:	neg    %cl
 12c173b:	shrx   %rcx,%rdi,%rcx
 12c1740:	shlx   %r8,%rdi,%rdi
 12c1745:	jmp    12c1762 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57021+0x2e2>
 12c1747:	nopw   0x0(%rax,%rax,1)
 12c1750:	xor    %r10d,%r10d
 12c1753:	test   %rcx,%rcx
 12c1756:	jne    12c1723 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57021+0x2a3>
 12c1758:	xor    %r13d,%r13d
 12c175b:	test   %r8,%r8
 12c175e:	jne    12c1736 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57021+0x2b6>
 12c1760:	xor    %ecx,%ecx
 12c1762:	neg    %sil
 12c1765:	shrx   %rsi,%rdi,%rdx
 12c176a:	mov    $0x0,%esi
 12c176f:	cmovb  %rdx,%rsi
 12c1773:	shrx   %r9,%rsi,%rdx
 12c1778:	mov    -0xa8(%rbp),%rdi
 12c177f:	bzhi   %rdi,%rdx,%r8
 12c1784:	shrx   %rax,%rsi,%rdx
 12c1789:	mov    -0x78(%rbp),%rdi
 12c178d:	bzhi   %rdi,%rdx,%r9
 12c1792:	bzhi   %rax,%rsi,%rsi
 12c1797:	mov    -0xc0(%rbp),%rdx
 12c179e:	movzwl 0xc(%rdx,%r14,8),%eax
 12c17a4:	mov    %rax,-0x110(%rbp)
 12c17ab:	movzwl 0x202c(%rdx,%r15,8),%eax
 12c17b4:	mov    %rax,-0xa8(%rbp)
 12c17bb:	movzwl 0x101c(%rdx,%r12,8),%edi
 12c17c4:	mov    0x2028(%rdx,%r15,8),%eax
 12c17cc:	mov    0x8(%rdx,%r14,8),%r11d
 12c17d1:	add    %rcx,%r11
 12c17d4:	mov    0x1018(%rdx,%r12,8),%ecx
 12c17dc:	cmp    $0x1,%bl
 12c17df:	jbe    12c1810 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57021+0x390>
 12c17e1:	add    %rcx,%r10
 12c17e4:	vmovaps -0x70(%rbp),%xmm0
 12c17e9:	mov    %r10,-0x70(%rbp)
 12c17ed:	vmovups %xmm0,-0x68(%rbp)
 12c17f2:	mov    -0x80(%rbp),%rbx
 12c17f6:	mov    %r13,%r14
 12c17f9:	mov    -0x98(%rbp),%r13
 12c1800:	jmp    12c18ba <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57021+0x43a>
 12c1805:	data16 cs nopw 0x0(%rax,%rax,1)
 12c1810:	test   %rbx,%rbx
 12c1813:	mov    %r13,%r14
 12c1816:	je     12c1861 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57021+0x3e1>
 12c1818:	cmp    $0x1,%r11
 12c181c:	adc    %rcx,%r10
 12c181f:	cmp    $0x3,%r10
 12c1823:	mov    -0x98(%rbp),%r13
 12c182a:	jne    12c1873 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57021+0x3f3>
 12c182c:	mov    -0x70(%rbp),%rdx
 12c1830:	lea    -0x143687(%rip),%rcx        # 117e1b0 <__anon_36148>
 12c1837:	test   %rdx,%rdx
 12c183a:	mov    -0x80(%rbp),%rbx
 12c183e:	je     12c1880 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57021+0x400>
 12c1840:	mov    %rdx,%r10
 12c1843:	lea    -0x14369a(%rip),%rcx        # 117e1b0 <__anon_36148>
 12c184a:	dec    %r10
 12c184d:	je     12c1880 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57021+0x400>
 12c184f:	mov    -0x68(%rbp),%rcx
 12c1853:	mov    %r10,-0x70(%rbp)
 12c1857:	mov    %rdx,-0x68(%rbp)
 12c185b:	mov    %rcx,-0x60(%rbp)
 12c185f:	jmp    12c18ba <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57021+0x43a>
 12c1861:	test   %r11,%r11
 12c1864:	mov    -0x80(%rbp),%rbx
 12c1868:	mov    -0x98(%rbp),%r13
 12c186f:	jne    12c18ad <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57021+0x42d>
 12c1871:	jmp    12c18a1 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57021+0x421>
 12c1873:	lea    -0x143a5a(%rip),%rcx        # 117de20 <__anon_56152>
 12c187a:	mov    -0x80(%rbp),%rbx
 12c187e:	jb     12c1892 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57021+0x412>
 12c1880:	movzwl 0x8(%rcx),%edx
 12c1884:	test   %dx,%dx
 12c1887:	jne    12c1cae <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57021+0x82e>
 12c188d:	mov    (%rcx),%r10
 12c1890:	jmp    12c18ba <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57021+0x43a>
 12c1892:	test   %r10,%r10
 12c1895:	je     12c18ad <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57021+0x42d>
 12c1897:	cmp    $0x1,%r10
 12c189b:	jne    12c19c4 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57021+0x544>
 12c18a1:	vpermilps $0x4e,-0x70(%rbp),%xmm0
 12c18a8:	vmovaps %xmm0,-0x70(%rbp)
 12c18ad:	mov    -0x70(%rbp),%r10
 12c18b1:	test   %r10,%r10
 12c18b4:	je     12c1caa <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57021+0x82a>
 12c18ba:	mov    %rdi,%r12
 12c18bd:	mov    %rsi,-0x78(%rbp)
 12c18c1:	add    %rax,%r14
 12c18c4:	mov    -0x88(%rbp),%rsi
 12c18cb:	lea    (%rsi,%r11,1),%rdx
 12c18cf:	cmp    %r13,%rdx
 12c18d2:	ja     12c15e0 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57021+0x160>
 12c18d8:	cmp    $0x10,%r10
 12c18dc:	jb     12c15e0 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57021+0x160>
 12c18e2:	mov    -0x38(%rbp),%rdi
 12c18e6:	mov    %r11,%rax
 12c18e9:	sub    %rbx,%rax
 12c18ec:	add    %rdi,%rax
 12c18ef:	cmp    %rax,%r10
 12c18f2:	ja     12c15e0 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57021+0x160>
 12c18f8:	lea    (%rdi,%r11,1),%rcx
 12c18fc:	lea    (%rcx,%r14,1),%rax
 12c1900:	cmp    -0x108(%rbp),%rax
 12c1907:	ja     12c15e0 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57021+0x160>
 12c190d:	cmp    $0x11,%r11
 12c1911:	jae    12c1a59 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57021+0x5d9>
 12c1917:	vmovups -0x4180(%rbp,%rsi,1),%xmm0
 12c1920:	mov    -0x50(%rbp),%rsi
 12c1924:	vmovups %xmm0,(%rsi,%rdi,1)
 12c1929:	mov    %rdx,-0x88(%rbp)
 12c1930:	cmp    $0x11,%r14
 12c1934:	jae    12c193e <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57021+0x4be>
 12c1936:	mov    %rcx,%rdx
 12c1939:	sub    %r10,%rdx
 12c193c:	jmp    12c19ad <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57021+0x52d>
 12c193e:	mov    %r9,%rbx
 12c1941:	mov    %r8,%r11
 12c1944:	add    $0xf,%r14
 12c1948:	mov    %r14,%rdi
 12c194b:	and    $0xfffffffffffffff0,%rdi
 12c194f:	mov    %rcx,%rdx
 12c1952:	sub    %r10,%rdx
 12c1955:	mov    -0x100(%rbp),%rsi
 12c195c:	lea    (%rsi,%rcx,1),%r8
 12c1960:	lea    (%rsi,%rdx,1),%r9
 12c1964:	xor    %esi,%esi
 12c1966:	cs nopw 0x0(%rax,%rax,1)
 12c1970:	vmovups -0x10(%r9,%rsi,1),%xmm0
 12c1977:	vmovups %xmm0,-0x10(%r8,%rsi,1)
 12c197e:	vmovups (%r9,%rsi,1),%xmm0
 12c1984:	vmovups %xmm0,(%r8,%rsi,1)
 12c198a:	add    $0xffffffffffffffe0,%rdi
 12c198e:	add    $0x20,%rsi
 12c1992:	cmp    $0x1f,%rdi
 12c1996:	ja     12c1970 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57021+0x4f0>
 12c1998:	and    $0xfffffffffffffff0,%r14
 12c199c:	cmp    %r14,%rsi
 12c199f:	mov    %r11,%r8
 12c19a2:	mov    %rbx,%r9
 12c19a5:	je     12c19bb <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57021+0x53b>
 12c19a7:	add    %rsi,%rcx
 12c19aa:	add    %rsi,%rdx
 12c19ad:	mov    -0x50(%rbp),%rsi
 12c19b1:	vmovups (%rsi,%rdx,1),%xmm0
 12c19b6:	vmovups %xmm0,(%rsi,%rcx,1)
 12c19bb:	mov    %rax,-0x38(%rbp)
 12c19bf:	jmp    12c1634 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57021+0x1b4>
 12c19c4:	vmovaps -0x60(%rbp),%xmm0
 12c19c9:	vunpcklpd -0x70(%rbp),%xmm0,%xmm0
 12c19ce:	mov    -0x68(%rbp),%rcx
 12c19d2:	vmovaps %xmm0,-0x70(%rbp)
 12c19d7:	mov    %rcx,-0x60(%rbp)
 12c19db:	mov    -0x70(%rbp),%r10
 12c19df:	test   %r10,%r10
 12c19e2:	jne    12c18ba <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57021+0x43a>
 12c19e8:	jmp    12c1caa <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57021+0x82a>
 12c19ed:	sub    $0x8,%rsp
 12c19f1:	lea    -0x170(%rbp),%rdi
 12c19f8:	lea    -0xf0(%rbp),%rsi
 12c19ff:	mov    %ebx,%edx
 12c1a01:	mov    -0xa8(%rbp),%r9
 12c1a08:	push   $0x1
 12c1a0a:	push   %rax
 12c1a0b:	push   -0x78(%rbp)
 12c1a0e:	vzeroupper 
 12c1a11:	call   1253aa0 <zstd.readUngroupedSequenceFields>
 12c1a16:	add    $0x20,%rsp
 12c1a1a:	movzwl -0x140(%rbp),%eax
 12c1a21:	test   %ax,%ax
 12c1a24:	jne    12c1d2a <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57021+0x8aa>
 12c1a2a:	mov    -0x170(%rbp),%r10
 12c1a31:	mov    -0x168(%rbp),%r13
 12c1a38:	mov    -0x160(%rbp),%rcx
 12c1a3f:	mov    -0x158(%rbp),%r8
 12c1a46:	mov    -0x150(%rbp),%r9
 12c1a4d:	mov    -0x148(%rbp),%rsi
 12c1a54:	jmp    12c1797 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57021+0x317>
 12c1a59:	mov    %r14,-0xf8(%rbp)
 12c1a60:	mov    %r9,-0xb0(%rbp)
 12c1a67:	mov    %r8,-0xb8(%rbp)
 12c1a6e:	mov    %r11,%r8
 12c1a71:	shr    $0x4,%r8
 12c1a75:	cmp    $0x20,%r11
 12c1a79:	jae    12c1a80 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57021+0x600>
 12c1a7b:	xor    %r9d,%r9d
 12c1a7e:	jmp    12c1ab9 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57021+0x639>
 12c1a80:	lea    (%rsi,%rbp,1),%rbx
 12c1a84:	add    $0xffffffffffffbe80,%rbx
 12c1a8b:	mov    -0x50(%rbp),%r9
 12c1a8f:	lea    (%r9,%rdi,1),%r14
 12c1a93:	xor    %r15d,%r15d
 12c1a96:	xor    %r13d,%r13d
 12c1a99:	vmovups (%rbx,%r15,1),%ymm0
 12c1a9f:	vmovups %ymm0,(%r14,%r15,1)
 12c1aa5:	lea    0x2(%r13),%r9
 12c1aa9:	add    $0x4,%r13
 12c1aad:	add    $0x20,%r15
 12c1ab1:	cmp    %r8,%r13
 12c1ab4:	mov    %r9,%r13
 12c1ab7:	jbe    12c1a99 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57021+0x619>
 12c1ab9:	cmp    %r8,%r9
 12c1abc:	jae    12c1adc <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57021+0x65c>
 12c1abe:	shl    $0x4,%r9
 12c1ac2:	add    %rbp,%rsi
 12c1ac5:	add    $0xffffffffffffbe80,%rsi
 12c1acc:	add    -0x50(%rbp),%rdi
 12c1ad0:	vmovups (%r9,%rsi,1),%xmm0
 12c1ad6:	vmovups %xmm0,(%r9,%rdi,1)
 12c1adc:	test   $0xf,%r11b
 12c1ae0:	mov    -0x98(%rbp),%r13
 12c1ae7:	mov    -0xb8(%rbp),%r8
 12c1aee:	mov    -0xb0(%rbp),%r9
 12c1af5:	mov    -0xf8(%rbp),%r14
 12c1afc:	je     12c1929 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57021+0x4a9>
 12c1b02:	vmovups -0x4190(%rbp,%rdx,1),%xmm0
 12c1b0b:	mov    -0x50(%rbp),%rsi
 12c1b0f:	vmovups %xmm0,-0x10(%rsi,%rcx,1)
 12c1b15:	jmp    12c1929 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57021+0x4a9>
 12c1b1a:	test   %rdx,%rdx
 12c1b1d:	je     12c1b9e <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57021+0x71e>
 12c1b1f:	lea    -0x70(%rbp),%rax
 12c1b23:	lea    -0xf0(%rbp),%r10
 12c1b2a:	lea    -0x88(%rbp),%r11
 12c1b31:	lea    -0x138(%rbp),%rdi
 12c1b38:	mov    %rsi,%r15
 12c1b3b:	lea    -0x4180(%rbp),%rsi
 12c1b42:	mov    %r9,%r14
 12c1b45:	lea    -0x38(%rbp),%r9
 12c1b49:	mov    %r13,%rdx
 12c1b4c:	mov    -0x50(%rbp),%rcx
 12c1b50:	mov    %r8,%rbx
 12c1b53:	mov    -0xa0(%rbp),%r8
 12c1b5a:	push   %r15
 12c1b5c:	push   %r14
 12c1b5e:	push   %rbx
 12c1b5f:	push   %rax
 12c1b60:	push   -0xc0(%rbp)
 12c1b66:	push   %r10
 12c1b68:	push   %r11
 12c1b6a:	push   -0x80(%rbp)
 12c1b6d:	vzeroupper 
 12c1b70:	call   1256250 <zstd.executeDenseSplitLastSequence>
 12c1b75:	add    $0x40,%rsp
 12c1b79:	movzwl -0x120(%rbp),%eax
 12c1b80:	test   %ax,%ax
 12c1b83:	jne    12c1d0f <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57021+0x88f>
 12c1b89:	mov    -0x138(%rbp),%r8
 12c1b90:	mov    -0x130(%rbp),%r9
 12c1b97:	mov    -0x128(%rbp),%rsi
 12c1b9e:	mov    -0x88(%rbp),%rax
 12c1ba5:	sub    %rax,%r13
 12c1ba8:	jae    12c1bc1 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57021+0x741>
 12c1baa:	mov    -0x38(%rbp),%rax
 12c1bae:	mov    -0x48(%rbp),%rcx
 12c1bb2:	mov    %rax,(%rcx)
 12c1bb5:	lea    -0x1438fc(%rip),%rbx        # 117e2c0 <__anon_55079>
 12c1bbc:	jmp    12c1cc7 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57021+0x847>
 12c1bc1:	mov    -0x38(%rbp),%rbx
 12c1bc5:	mov    -0xa0(%rbp),%rcx
 12c1bcc:	sub    %rbx,%rcx
 12c1bcf:	cmp    %r13,%rcx
 12c1bd2:	jae    12c1be7 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57021+0x767>
 12c1bd4:	mov    -0x48(%rbp),%rax
 12c1bd8:	mov    %rbx,(%rax)
 12c1bdb:	lea    -0x143932(%rip),%rbx        # 117e2b0 <__anon_56161>
 12c1be2:	jmp    12c1cc7 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57021+0x847>
 12c1be7:	mov    0x20(%rbp),%r12
 12c1beb:	lea    0x38(%r12),%r14
 12c1bf0:	lea    0x8(%r12),%r15
 12c1bf5:	mov    -0x50(%rbp),%rdi
 12c1bf9:	add    %rbx,%rdi
 12c1bfc:	mov    %rsi,-0x78(%rbp)
 12c1c00:	lea    (%rax,%rbp,1),%rsi
 12c1c04:	add    $0xffffffffffffbe80,%rsi
 12c1c0b:	mov    %r13,%rdx
 12c1c0e:	mov    %r8,-0xb8(%rbp)
 12c1c15:	mov    %r9,-0xb0(%rbp)
 12c1c1c:	call   12a6580 <compiler_rt.memcpy.memcpyFast>
 12c1c21:	add    %r13,%rbx
 12c1c24:	movq   $0x0,0x50(%r12)
 12c1c2d:	vmovaps -0xf0(%rbp),%xmm0
 12c1c35:	vmovups %xmm0,(%r15)
 12c1c3a:	mov    -0xe0(%rbp),%rax
 12c1c41:	mov    %rax,0x10(%r15)
 12c1c45:	mov    -0xb8(%rbp),%rax
 12c1c4c:	mov    %rax,0x20(%r12)
 12c1c51:	mov    -0xb0(%rbp),%rax
 12c1c58:	mov    %rax,0x30(%r12)
 12c1c5d:	mov    -0x78(%rbp),%rax
 12c1c61:	mov    %rax,0x28(%r12)
 12c1c66:	mov    -0x60(%rbp),%rax
 12c1c6a:	mov    %rax,0x10(%r14)
 12c1c6e:	vmovaps -0x70(%rbp),%xmm0
 12c1c73:	vmovups %xmm0,(%r14)
 12c1c78:	testb  $0x1,-0x29(%rbp)
 12c1c7c:	je     12c1c9a <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57021+0x81a>
 12c1c7e:	mov    0x10(%rbp),%rax
 12c1c82:	mov    -0x60(%rbp),%rcx
 12c1c86:	mov    %rcx,0x3070(%rax)
 12c1c8d:	vmovaps -0x70(%rbp),%xmm0
 12c1c92:	vmovups %xmm0,0x3060(%rax)
 12c1c9a:	mov    -0x48(%rbp),%rax
 12c1c9e:	mov    %rbx,(%rax)
 12c1ca1:	lea    -0x1439e4(%rip),%rbx        # 117e2c4 <__anon_114270>
 12c1ca8:	jmp    12c1cc7 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57021+0x847>
 12c1caa:	mov    $0x75,%dx
 12c1cae:	mov    -0x38(%rbp),%rax
 12c1cb2:	mov    -0x48(%rbp),%rcx
 12c1cb6:	mov    %rax,(%rcx)
 12c1cb9:	mov    %dx,-0xcc(%rbp)
 12c1cc0:	lea    -0xcc(%rbp),%rbx
 12c1cc7:	mov    -0x40(%rbp),%rdi
 12c1ccb:	mov    (%rbx),%eax
 12c1ccd:	mov    %eax,(%rdi)
 12c1ccf:	add    $0x4158,%rsp
 12c1cd6:	pop    %rbx
 12c1cd7:	pop    %r12
 12c1cd9:	pop    %r13
 12c1cdb:	pop    %r14
 12c1cdd:	pop    %r15
 12c1cdf:	pop    %rbp
 12c1ce0:	vzeroupper 
 12c1ce3:	ret    
 12c1ce4:	mov    -0x38(%rbp),%rcx
 12c1ce8:	mov    -0x48(%rbp),%rdx
 12c1cec:	mov    %rcx,(%rdx)
 12c1cef:	mov    %ax,-0xd0(%rbp)
 12c1cf6:	lea    -0xd0(%rbp),%rbx
 12c1cfd:	jmp    12c1cc7 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57021+0x847>
 12c1cff:	mov    %ax,-0xc4(%rbp)
 12c1d06:	lea    -0xc4(%rbp),%rbx
 12c1d0d:	jmp    12c1cc7 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57021+0x847>
 12c1d0f:	mov    -0x38(%rbp),%rcx
 12c1d13:	mov    -0x48(%rbp),%rdx
 12c1d17:	mov    %rcx,(%rdx)
 12c1d1a:	mov    %ax,-0xd4(%rbp)
 12c1d21:	lea    -0xd4(%rbp),%rbx
 12c1d28:	jmp    12c1cc7 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57021+0x847>
 12c1d2a:	mov    -0x38(%rbp),%rcx
 12c1d2e:	mov    -0x48(%rbp),%rdx
 12c1d32:	mov    %rcx,(%rdx)
 12c1d35:	mov    %ax,-0xc8(%rbp)
 12c1d3c:	lea    -0xc8(%rbp),%rbx
 12c1d43:	jmp    12c1cc7 <zstd.tryDecodeAllFseSplitDenseHuffmanSequencesNative__anon_57021+0x847>
