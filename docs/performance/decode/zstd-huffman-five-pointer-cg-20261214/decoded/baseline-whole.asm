
/tmp/vort-zstd-native-generic-grouped.EokMTQ/baseline/bin/vort-decode-compare:     file format elf64-x86-64


Disassembly of section .vort_zstd_huffman_only_decode:

00000000012b2480 <zstd.decodeFourStreamHuffmanReservoirNative>:
 12b2480:	push   rbp
 12b2481:	mov    rbp,rsp
 12b2484:	push   r15
 12b2486:	push   r14
 12b2488:	push   r13
 12b248a:	push   r12
 12b248c:	push   rbx
 12b248d:	sub    rsp,0x38
 12b2491:	mov    QWORD PTR [rbp-0xa8],r9
 12b2498:	mov    ebx,ecx
 12b249a:	mov    r15,rdi
 12b249d:	mov    rax,QWORD PTR [rdi+0x10]
 12b24a1:	xor    r13d,r13d
 12b24a4:	mov    ecx,0x0
 12b24a9:	mov    QWORD PTR [rbp-0xa0],rcx
 12b24b0:	cmp    rax,0x39
 12b24b4:	jb     12b2555 <zstd.decodeFourStreamHuffmanReservoirNative+0xd5>
 12b24ba:	lea    r9,[rax+0x7]
 12b24be:	mov    r10,r9
 12b24c1:	shr    r10,0x3
 12b24c5:	mov    ecx,0x0
 12b24ca:	cmp    r10,QWORD PTR [r15+0x8]
 12b24ce:	ja     12b24f9 <zstd.decodeFourStreamHuffmanReservoirNative+0x79>
 12b24d0:	mov    rcx,QWORD PTR [r15]
 12b24d3:	and    r9d,0xf8
 12b24da:	sub    r9d,eax
 12b24dd:	mov    QWORD PTR [rbp-0xa0],rcx
 12b24e4:	mov    rax,QWORD PTR [rcx+r10*1-0x8]
 12b24e9:	add    r10,0xfffffffffffffff8
 12b24ed:	or     rax,0x1
 12b24f1:	shlx   rcx,rax,r9
 12b24f6:	mov    r13,r10
 12b24f9:	mov    rax,QWORD PTR [r15+0x28]
 12b24fd:	xor    r10d,r10d
 12b2500:	cmp    rax,0x39
 12b2504:	jb     12b2564 <zstd.decodeFourStreamHuffmanReservoirNative+0xe4>
 12b2506:	lea    r9,[rax+0x7]
 12b250a:	mov    r11,r9
 12b250d:	shr    r11,0x3
 12b2511:	mov    r14d,0x0
 12b2517:	mov    edi,0x0
 12b251c:	mov    QWORD PTR [rbp-0x98],rdi
 12b2523:	cmp    r11,QWORD PTR [r15+0x20]
 12b2527:	ja     12b2572 <zstd.decodeFourStreamHuffmanReservoirNative+0xf2>
 12b2529:	mov    rdi,QWORD PTR [r15+0x18]
 12b252d:	and    r9d,0xf8
 12b2534:	sub    r9d,eax
 12b2537:	mov    QWORD PTR [rbp-0x98],rdi
 12b253e:	mov    rax,QWORD PTR [rdi+r11*1-0x8]
 12b2543:	add    r11,0xfffffffffffffff8
 12b2547:	or     rax,0x1
 12b254b:	shlx   r14,rax,r9
 12b2550:	mov    r10,r11
 12b2553:	jmp    12b2572 <zstd.decodeFourStreamHuffmanReservoirNative+0xf2>
 12b2555:	xor    ecx,ecx
 12b2557:	mov    rax,QWORD PTR [r15+0x28]
 12b255b:	xor    r10d,r10d
 12b255e:	cmp    rax,0x39
 12b2562:	jae    12b2506 <zstd.decodeFourStreamHuffmanReservoirNative+0x86>
 12b2564:	xor    r14d,r14d
 12b2567:	mov    QWORD PTR [rbp-0x98],0x0
 12b2572:	mov    rdi,QWORD PTR [r15+0x40]
 12b2576:	mov    QWORD PTR [rbp-0x40],0x0
 12b257e:	cmp    rdi,0x39
 12b2582:	mov    DWORD PTR [rbp-0x70],ebx
 12b2585:	jb     12b25da <zstd.decodeFourStreamHuffmanReservoirNative+0x15a>
 12b2587:	lea    r9,[rdi+0x7]
 12b258b:	mov    rax,r9
 12b258e:	shr    rax,0x3
 12b2592:	mov    r11d,0x0
 12b2598:	mov    ebx,0x0
 12b259d:	mov    QWORD PTR [rbp-0x90],rbx
 12b25a4:	cmp    rax,QWORD PTR [r15+0x38]
 12b25a8:	ja     12b25e8 <zstd.decodeFourStreamHuffmanReservoirNative+0x168>
 12b25aa:	mov    r11,QWORD PTR [r15+0x30]
 12b25ae:	and    r9d,0xf8
 12b25b5:	sub    r9d,edi
 12b25b8:	mov    QWORD PTR [rbp-0x90],r11
 12b25bf:	mov    rdi,QWORD PTR [r11+rax*1-0x8]
 12b25c4:	add    rax,0xfffffffffffffff8
 12b25c8:	or     rdi,0x1
 12b25cc:	shlx   rdi,rdi,r9
 12b25d1:	mov    QWORD PTR [rbp-0x40],rdi
 12b25d5:	mov    r11,rax
 12b25d8:	jmp    12b25e8 <zstd.decodeFourStreamHuffmanReservoirNative+0x168>
 12b25da:	xor    r11d,r11d
 12b25dd:	mov    QWORD PTR [rbp-0x90],0x0
 12b25e8:	mov    QWORD PTR [rbp-0x38],r14
 12b25ec:	mov    rbx,QWORD PTR [rsi+0x18]
 12b25f0:	mov    rdi,QWORD PTR [r15+0x58]
 12b25f4:	xor    r12d,r12d
 12b25f7:	cmp    rdi,0x39
 12b25fb:	jb     12b2652 <zstd.decodeFourStreamHuffmanReservoirNative+0x1d2>
 12b25fd:	lea    r9,[rdi+0x7]
 12b2601:	mov    rax,r9
 12b2604:	shr    rax,0x3
 12b2608:	mov    r14d,0x0
 12b260e:	mov    QWORD PTR [rbp-0x30],r14
 12b2612:	mov    r14d,0x0
 12b2618:	mov    QWORD PTR [rbp-0x88],r14
 12b261f:	cmp    rax,QWORD PTR [r15+0x50]
 12b2623:	ja     12b2665 <zstd.decodeFourStreamHuffmanReservoirNative+0x1e5>
 12b2625:	mov    r14,QWORD PTR [r15+0x48]
 12b2629:	and    r9d,0xf8
 12b2630:	sub    r9d,edi
 12b2633:	mov    QWORD PTR [rbp-0x88],r14
 12b263a:	mov    rdi,QWORD PTR [r14+rax*1-0x8]
 12b263f:	add    rax,0xfffffffffffffff8
 12b2643:	or     rdi,0x1
 12b2647:	shlx   r12,rdi,r9
 12b264c:	mov    QWORD PTR [rbp-0x30],rax
 12b2650:	jmp    12b2665 <zstd.decodeFourStreamHuffmanReservoirNative+0x1e5>
 12b2652:	mov    QWORD PTR [rbp-0x30],0x0
 12b265a:	mov    QWORD PTR [rbp-0x88],0x0
 12b2665:	mov    QWORD PTR [rbp-0x78],r12
 12b2669:	mov    QWORD PTR [rbp-0xb8],r15
 12b2670:	mov    r12,QWORD PTR [rsi]
 12b2673:	mov    r15,QWORD PTR [rsi+0x8]
 12b2677:	mov    r9,QWORD PTR [rsi+0x10]
 12b267b:	test   BYTE PTR [rbp-0x70],0x8
 12b267f:	sete   al
 12b2682:	mov    r14,rdx
 12b2685:	sub    r14,rbx
 12b2688:	cmp    r14,0x8
 12b268c:	setae  dil
 12b2690:	and    dil,al
 12b2693:	cmp    dil,0x1
 12b2697:	mov    QWORD PTR [rbp-0x80],rsi
 12b269b:	jne    12b2bed <zstd.decodeFourStreamHuffmanReservoirNative+0x76d>
 12b26a1:	mov    QWORD PTR [rbp-0xb0],r14
 12b26a8:	mov    QWORD PTR [rbp-0x68],rdx
 12b26ac:	mov    QWORD PTR [rbp-0x60],rbx
 12b26b0:	mov    rdx,QWORD PTR [rbp-0xa8]
 12b26b7:	lea    rax,[rbx+rdx*1]
 12b26bb:	add    rax,0x7
 12b26bf:	mov    QWORD PTR [rbp-0xc8],rax
 12b26c6:	mov    QWORD PTR [rbp-0x58],r9
 12b26ca:	lea    rax,[r9+rdx*1+0x7]
 12b26cf:	mov    QWORD PTR [rbp-0xc0],rax
 12b26d6:	mov    QWORD PTR [rbp-0x50],r15
 12b26da:	mov    rax,r12
 12b26dd:	lea    r12,[r15+rdx*1]
 12b26e1:	add    r12,0x7
 12b26e5:	mov    QWORD PTR [rbp-0x48],rax
 12b26e9:	add    rax,rdx
 12b26ec:	add    rax,0x7
 12b26f0:	xor    edi,edi
 12b26f2:	mov    rbx,QWORD PTR [rbp-0x30]
 12b26f6:	cs nop WORD PTR [rax+rax*1+0x0]
 12b2700:	cmp    r13,0x7
 12b2704:	mov    QWORD PTR [rbp-0x30],rbx
 12b2708:	jb     12b2bc9 <zstd.decodeFourStreamHuffmanReservoirNative+0x749>
 12b270e:	cmp    r10,0x7
 12b2712:	jb     12b2bc9 <zstd.decodeFourStreamHuffmanReservoirNative+0x749>
 12b2718:	cmp    r11,0x7
 12b271c:	jb     12b2bc9 <zstd.decodeFourStreamHuffmanReservoirNative+0x749>
 12b2722:	cmp    rbx,0x7
 12b2726:	jb     12b2bc9 <zstd.decodeFourStreamHuffmanReservoirNative+0x749>
 12b272c:	mov    rdx,rcx
 12b272f:	shr    rdx,0x35
 12b2733:	movzx  r9d,WORD PTR [r8+rdx*2]
 12b2738:	mov    edx,r9d
 12b273b:	shr    edx,0x8
 12b273e:	shlx   rdx,rcx,rdx
 12b2743:	mov    rcx,rdx
 12b2746:	shr    rcx,0x35
 12b274a:	movzx  ecx,WORD PTR [r8+rcx*2]
 12b274f:	mov    QWORD PTR [rbp-0xd8],r10
 12b2756:	mov    r10d,ecx
 12b2759:	shr    r10d,0x8
 12b275d:	shlx   rdx,rdx,r10
 12b2762:	mov    r10,rdx
 12b2765:	shr    r10,0x35
 12b2769:	movzx  r10d,WORD PTR [r8+r10*2]
 12b276e:	mov    ebx,r10d
 12b2771:	shr    ebx,0x8
 12b2774:	shlx   rbx,rdx,rbx
 12b2779:	mov    rdx,rbx
 12b277c:	shr    rdx,0x35
 12b2780:	movzx  edx,WORD PTR [r8+rdx*2]
 12b2785:	mov    QWORD PTR [rbp-0xe0],r13
 12b278c:	mov    r13d,edx
 12b278f:	shr    r13d,0x8
 12b2793:	shlx   r13,rbx,r13
 12b2798:	mov    rbx,r13
 12b279b:	shr    rbx,0x35
 12b279f:	movzx  ebx,WORD PTR [r8+rbx*2]
 12b27a4:	mov    QWORD PTR [rbp-0x70],r11
 12b27a8:	mov    r11d,ebx
 12b27ab:	shr    r11d,0x8
 12b27af:	shlx   r11,r13,r11
 12b27b4:	mov    r13,r11
 12b27b7:	shr    r13,0x35
 12b27bb:	movzx  r13d,WORD PTR [r8+r13*2]
 12b27c0:	mov    esi,r13d
 12b27c3:	shr    esi,0x8
 12b27c6:	shlx   rsi,r11,rsi
 12b27cb:	mov    r11,rsi
 12b27ce:	shr    r11,0x35
 12b27d2:	movzx  r11d,WORD PTR [r8+r11*2]
 12b27d7:	mov    r15d,r11d
 12b27da:	shr    r15d,0x8
 12b27de:	shlx   rsi,rsi,r15
 12b27e3:	mov    r15,rsi
 12b27e6:	shr    r15,0x35
 12b27ea:	movzx  r15d,WORD PTR [r8+r15*2]
 12b27ef:	mov    BYTE PTR [rax+rdi*1-0x7],r9b
 12b27f4:	mov    BYTE PTR [rax+rdi*1-0x6],cl
 12b27f8:	mov    BYTE PTR [rax+rdi*1-0x5],r10b
 12b27fd:	mov    BYTE PTR [rax+rdi*1-0x4],dl
 12b2801:	mov    BYTE PTR [rax+rdi*1-0x3],bl
 12b2805:	mov    BYTE PTR [rax+rdi*1-0x2],r13b
 12b280a:	mov    BYTE PTR [rax+rdi*1-0x1],r11b
 12b280f:	mov    BYTE PTR [rax+rdi*1],r15b
 12b2813:	mov    ecx,r15d
 12b2816:	shr    ecx,0x8
 12b2819:	shlx   rcx,rsi,rcx
 12b281e:	mov    QWORD PTR [rbp-0xd0],rcx
 12b2825:	mov    rcx,QWORD PTR [rbp-0x38]
 12b2829:	mov    rdx,rcx
 12b282c:	shr    rdx,0x35
 12b2830:	movzx  r9d,WORD PTR [r8+rdx*2]
 12b2835:	mov    edx,r9d
 12b2838:	shr    edx,0x8
 12b283b:	shlx   rdx,rcx,rdx
 12b2840:	mov    rsi,rdx
 12b2843:	shr    rsi,0x35
 12b2847:	movzx  esi,WORD PTR [r8+rsi*2]
 12b284c:	mov    r10d,esi
 12b284f:	shr    r10d,0x8
 12b2853:	shlx   rdx,rdx,r10
 12b2858:	mov    r10,rdx
 12b285b:	shr    r10,0x35
 12b285f:	movzx  r10d,WORD PTR [r8+r10*2]
 12b2864:	mov    r11d,r10d
 12b2867:	shr    r11d,0x8
 12b286b:	shlx   r11,rdx,r11
 12b2870:	mov    rdx,r11
 12b2873:	shr    rdx,0x35
 12b2877:	movzx  edx,WORD PTR [r8+rdx*2]
 12b287c:	mov    ebx,edx
 12b287e:	shr    ebx,0x8
 12b2881:	shlx   r11,r11,rbx
 12b2886:	mov    rbx,r11
 12b2889:	shr    rbx,0x35
 12b288d:	movzx  ebx,WORD PTR [r8+rbx*2]
 12b2892:	mov    r15d,ebx
 12b2895:	shr    r15d,0x8
 12b2899:	shlx   r11,r11,r15
 12b289e:	mov    r15,r11
 12b28a1:	shr    r15,0x35
 12b28a5:	movzx  r15d,WORD PTR [r8+r15*2]
 12b28aa:	mov    r13d,r15d
 12b28ad:	shr    r13d,0x8
 12b28b1:	shlx   r11,r11,r13
 12b28b6:	mov    r13,r11
 12b28b9:	shr    r13,0x35
 12b28bd:	movzx  r13d,WORD PTR [r8+r13*2]
 12b28c2:	mov    ecx,r13d
 12b28c5:	shr    ecx,0x8
 12b28c8:	shlx   rcx,r11,rcx
 12b28cd:	mov    r11,rcx
 12b28d0:	shr    r11,0x35
 12b28d4:	movzx  r11d,WORD PTR [r8+r11*2]
 12b28d9:	mov    BYTE PTR [r12+rdi*1-0x7],r9b
 12b28de:	mov    BYTE PTR [r12+rdi*1-0x6],sil
 12b28e3:	mov    BYTE PTR [r12+rdi*1-0x5],r10b
 12b28e8:	mov    BYTE PTR [r12+rdi*1-0x4],dl
 12b28ed:	mov    BYTE PTR [r12+rdi*1-0x3],bl
 12b28f2:	mov    BYTE PTR [r12+rdi*1-0x2],r15b
 12b28f7:	mov    BYTE PTR [r12+rdi*1-0x1],r13b
 12b28fc:	mov    BYTE PTR [r12+rdi*1],r11b
 12b2900:	mov    edx,r11d
 12b2903:	shr    edx,0x8
 12b2906:	shlx   rcx,rcx,rdx
 12b290b:	mov    QWORD PTR [rbp-0x38],rcx
 12b290f:	mov    rdx,QWORD PTR [rbp-0x40]
 12b2913:	mov    rcx,rdx
 12b2916:	shr    rcx,0x35
 12b291a:	movzx  r9d,WORD PTR [r8+rcx*2]
 12b291f:	mov    ecx,r9d
 12b2922:	shr    ecx,0x8
 12b2925:	shlx   rcx,rdx,rcx
 12b292a:	mov    rdx,rcx
 12b292d:	shr    rdx,0x35
 12b2931:	movzx  r11d,WORD PTR [r8+rdx*2]
 12b2936:	mov    edx,r11d
 12b2939:	shr    edx,0x8
 12b293c:	shlx   rcx,rcx,rdx
 12b2941:	mov    rdx,rcx
 12b2944:	shr    rdx,0x35
 12b2948:	movzx  r10d,WORD PTR [r8+rdx*2]
 12b294d:	mov    edx,r10d
 12b2950:	shr    edx,0x8
 12b2953:	shlx   rcx,rcx,rdx
 12b2958:	mov    rdx,rcx
 12b295b:	shr    rdx,0x35
 12b295f:	movzx  edx,WORD PTR [r8+rdx*2]
 12b2964:	mov    ebx,edx
 12b2966:	shr    ebx,0x8
 12b2969:	shlx   rcx,rcx,rbx
 12b296e:	mov    rbx,rcx
 12b2971:	shr    rbx,0x35
 12b2975:	movzx  ebx,WORD PTR [r8+rbx*2]
 12b297a:	mov    r15d,ebx
 12b297d:	shr    r15d,0x8
 12b2981:	shlx   rcx,rcx,r15
 12b2986:	mov    r15,rcx
 12b2989:	shr    r15,0x35
 12b298d:	movzx  r15d,WORD PTR [r8+r15*2]
 12b2992:	mov    r13d,r15d
 12b2995:	shr    r13d,0x8
 12b2999:	shlx   rcx,rcx,r13
 12b299e:	mov    r13,rcx
 12b29a1:	shr    r13,0x35
 12b29a5:	movzx  r13d,WORD PTR [r8+r13*2]
 12b29aa:	mov    esi,r13d
 12b29ad:	shr    esi,0x8
 12b29b0:	shlx   rcx,rcx,rsi
 12b29b5:	mov    rsi,rcx
 12b29b8:	shr    rsi,0x35
 12b29bc:	movzx  esi,WORD PTR [r8+rsi*2]
 12b29c1:	mov    r14,QWORD PTR [rbp-0xc0]
 12b29c8:	mov    BYTE PTR [r14+rdi*1-0x7],r9b
 12b29cd:	mov    BYTE PTR [r14+rdi*1-0x6],r11b
 12b29d2:	mov    BYTE PTR [r14+rdi*1-0x5],r10b
 12b29d7:	mov    BYTE PTR [r14+rdi*1-0x4],dl
 12b29dc:	mov    BYTE PTR [r14+rdi*1-0x3],bl
 12b29e1:	mov    BYTE PTR [r14+rdi*1-0x2],r15b
 12b29e6:	mov    BYTE PTR [r14+rdi*1-0x1],r13b
 12b29eb:	mov    BYTE PTR [r14+rdi*1],sil
 12b29ef:	mov    edx,esi
 12b29f1:	shr    edx,0x8
 12b29f4:	shlx   rcx,rcx,rdx
 12b29f9:	mov    QWORD PTR [rbp-0x40],rcx
 12b29fd:	mov    rdx,QWORD PTR [rbp-0x78]
 12b2a01:	mov    rcx,rdx
 12b2a04:	shr    rcx,0x35
 12b2a08:	movzx  r9d,WORD PTR [r8+rcx*2]
 12b2a0d:	mov    ecx,r9d
 12b2a10:	shr    ecx,0x8
 12b2a13:	shlx   rcx,rdx,rcx
 12b2a18:	mov    rdx,rcx
 12b2a1b:	shr    rdx,0x35
 12b2a1f:	movzx  r10d,WORD PTR [r8+rdx*2]
 12b2a24:	mov    edx,r10d
 12b2a27:	shr    edx,0x8
 12b2a2a:	shlx   rcx,rcx,rdx
 12b2a2f:	mov    rdx,rcx
 12b2a32:	shr    rdx,0x35
 12b2a36:	movzx  edx,WORD PTR [r8+rdx*2]
 12b2a3b:	mov    esi,edx
 12b2a3d:	shr    esi,0x8
 12b2a40:	shlx   rcx,rcx,rsi
 12b2a45:	mov    rsi,rcx
 12b2a48:	shr    rsi,0x35
 12b2a4c:	movzx  ebx,WORD PTR [r8+rsi*2]
 12b2a51:	mov    esi,ebx
 12b2a53:	shr    esi,0x8
 12b2a56:	shlx   rcx,rcx,rsi
 12b2a5b:	mov    rsi,rcx
 12b2a5e:	shr    rsi,0x35
 12b2a62:	movzx  r13d,WORD PTR [r8+rsi*2]
 12b2a67:	mov    esi,r13d
 12b2a6a:	shr    esi,0x8
 12b2a6d:	shlx   rcx,rcx,rsi
 12b2a72:	mov    rsi,rcx
 12b2a75:	shr    rsi,0x35
 12b2a79:	movzx  esi,WORD PTR [r8+rsi*2]
 12b2a7e:	mov    r15d,esi
 12b2a81:	shr    r15d,0x8
 12b2a85:	shlx   rcx,rcx,r15
 12b2a8a:	mov    r15,rcx
 12b2a8d:	shr    r15,0x35
 12b2a91:	movzx  r15d,WORD PTR [r8+r15*2]
 12b2a96:	mov    r11d,r15d
 12b2a99:	shr    r11d,0x8
 12b2a9d:	shlx   rcx,rcx,r11
 12b2aa2:	mov    r11,rcx
 12b2aa5:	shr    r11,0x35
 12b2aa9:	movzx  r11d,WORD PTR [r8+r11*2]
 12b2aae:	mov    r14,QWORD PTR [rbp-0xc8]
 12b2ab5:	mov    BYTE PTR [r14+rdi*1-0x7],r9b
 12b2aba:	mov    BYTE PTR [r14+rdi*1-0x6],r10b
 12b2abf:	mov    r10,QWORD PTR [rbp-0xd8]
 12b2ac6:	mov    BYTE PTR [r14+rdi*1-0x5],dl
 12b2acb:	mov    BYTE PTR [r14+rdi*1-0x4],bl
 12b2ad0:	mov    rbx,QWORD PTR [rbp-0x30]
 12b2ad4:	mov    BYTE PTR [r14+rdi*1-0x3],r13b
 12b2ad9:	mov    r13,QWORD PTR [rbp-0xe0]
 12b2ae0:	mov    BYTE PTR [r14+rdi*1-0x2],sil
 12b2ae5:	mov    BYTE PTR [r14+rdi*1-0x1],r15b
 12b2aea:	mov    BYTE PTR [r14+rdi*1],r11b
 12b2aee:	mov    edx,r11d
 12b2af1:	mov    r11,QWORD PTR [rbp-0x70]
 12b2af5:	shr    edx,0x8
 12b2af8:	shlx   rdx,rcx,rdx
 12b2afd:	tzcnt  rcx,QWORD PTR [rbp-0xd0]
 12b2b06:	mov    esi,ecx
 12b2b08:	shr    esi,0x3
 12b2b0b:	sub    r13,rsi
 12b2b0e:	mov    rsi,QWORD PTR [rbp-0xa0]
 12b2b15:	mov    rsi,QWORD PTR [rsi+r13*1]
 12b2b19:	or     rsi,0x1
 12b2b1d:	and    cl,0x7
 12b2b20:	shlx   rcx,rsi,rcx
 12b2b25:	tzcnt  rsi,QWORD PTR [rbp-0x38]
 12b2b2b:	mov    r9d,esi
 12b2b2e:	shr    r9d,0x3
 12b2b32:	sub    r10,r9
 12b2b35:	mov    r9,QWORD PTR [rbp-0x98]
 12b2b3c:	mov    r9,QWORD PTR [r9+r10*1]
 12b2b40:	or     r9,0x1
 12b2b44:	and    sil,0x7
 12b2b48:	shlx   rsi,r9,rsi
 12b2b4d:	mov    QWORD PTR [rbp-0x38],rsi
 12b2b51:	tzcnt  rsi,QWORD PTR [rbp-0x40]
 12b2b57:	mov    r9d,esi
 12b2b5a:	shr    r9d,0x3
 12b2b5e:	sub    r11,r9
 12b2b61:	mov    r9,QWORD PTR [rbp-0x90]
 12b2b68:	mov    r9,QWORD PTR [r9+r11*1]
 12b2b6c:	or     r9,0x1
 12b2b70:	and    sil,0x7
 12b2b74:	shlx   rsi,r9,rsi
 12b2b79:	mov    QWORD PTR [rbp-0x40],rsi
 12b2b7d:	tzcnt  rdx,rdx
 12b2b82:	mov    esi,edx
 12b2b84:	shr    esi,0x3
 12b2b87:	sub    rbx,rsi
 12b2b8a:	mov    rsi,QWORD PTR [rbp-0x88]
 12b2b91:	mov    rsi,QWORD PTR [rsi+rbx*1]
 12b2b95:	or     rsi,0x1
 12b2b99:	and    dl,0x7
 12b2b9c:	shlx   rdx,rsi,rdx
 12b2ba1:	mov    QWORD PTR [rbp-0x78],rdx
 12b2ba5:	add    rdi,0x8
 12b2ba9:	mov    rdx,QWORD PTR [rbp-0xb0]
 12b2bb0:	add    rdx,0xfffffffffffffff8
 12b2bb4:	mov    QWORD PTR [rbp-0xb0],rdx
 12b2bbb:	cmp    rdx,0x7
 12b2bbf:	ja     12b2700 <zstd.decodeFourStreamHuffmanReservoirNative+0x280>
 12b2bc5:	mov    QWORD PTR [rbp-0x30],rbx
 12b2bc9:	mov    rbx,QWORD PTR [rbp-0x60]
 12b2bcd:	add    rbx,rdi
 12b2bd0:	mov    r9,QWORD PTR [rbp-0x58]
 12b2bd4:	add    r9,rdi
 12b2bd7:	mov    r15,QWORD PTR [rbp-0x50]
 12b2bdb:	add    r15,rdi
 12b2bde:	mov    r12,QWORD PTR [rbp-0x48]
 12b2be2:	add    r12,rdi
 12b2be5:	mov    rsi,QWORD PTR [rbp-0x80]
 12b2be9:	mov    rdx,QWORD PTR [rbp-0x68]
 12b2bed:	sub    rdx,rbx
 12b2bf0:	cmp    rdx,0x5
 12b2bf4:	mov    rdi,QWORD PTR [rbp-0x40]
 12b2bf8:	jb     12b2f69 <zstd.decodeFourStreamHuffmanReservoirNative+0xae9>
 12b2bfe:	mov    QWORD PTR [rbp-0x68],rdx
 12b2c02:	mov    QWORD PTR [rbp-0x58],r9
 12b2c06:	mov    rax,QWORD PTR [rbp-0xa8]
 12b2c0d:	lea    rdx,[r9+rax*1]
 12b2c11:	add    rdx,0x4
 12b2c15:	mov    QWORD PTR [rbp-0x50],r15
 12b2c19:	lea    r15,[r15+rax*1+0x4]
 12b2c1e:	mov    QWORD PTR [rbp-0x60],rbx
 12b2c22:	lea    r14,[rbx+rax*1]
 12b2c26:	add    r14,0x4
 12b2c2a:	mov    QWORD PTR [rbp-0x48],r12
 12b2c2e:	add    r12,rax
 12b2c31:	add    r12,0x4
 12b2c35:	xor    eax,eax
 12b2c37:	mov    rbx,QWORD PTR [rbp-0x30]
 12b2c3b:	nop    DWORD PTR [rax+rax*1+0x0]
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
 12b2f45:	mov    QWORD PTR [rbp-0x30],rbx
 12b2f49:	mov    r9,QWORD PTR [rbp-0x58]
 12b2f4d:	add    r9,rax
 12b2f50:	mov    r15,QWORD PTR [rbp-0x50]
 12b2f54:	add    r15,rax
 12b2f57:	mov    rbx,QWORD PTR [rbp-0x60]
 12b2f5b:	add    rbx,rax
 12b2f5e:	mov    r12,QWORD PTR [rbp-0x48]
 12b2f62:	add    r12,rax
 12b2f65:	mov    rsi,QWORD PTR [rbp-0x80]
 12b2f69:	mov    r8,QWORD PTR [rbp-0x38]
 12b2f6d:	shl    r13,0x3
 12b2f71:	tzcnt  rax,rcx
 12b2f76:	sub    r13,rax
 12b2f79:	add    r13,0x40
 12b2f7d:	mov    rdx,QWORD PTR [rbp-0xb8]
 12b2f84:	mov    QWORD PTR [rdx+0x10],r13
 12b2f88:	mov    QWORD PTR [rsi],r12
 12b2f8b:	shl    r10,0x3
 12b2f8f:	tzcnt  rax,r8
 12b2f94:	sub    r10,rax
 12b2f97:	add    r10,0x40
 12b2f9b:	mov    QWORD PTR [rdx+0x28],r10
 12b2f9f:	mov    QWORD PTR [rsi+0x8],r15
 12b2fa3:	shl    r11,0x3
 12b2fa7:	tzcnt  rax,rdi
 12b2fac:	sub    r11,rax
 12b2faf:	add    r11,0x40
 12b2fb3:	mov    QWORD PTR [rdx+0x40],r11
 12b2fb7:	mov    QWORD PTR [rsi+0x10],r9
 12b2fbb:	mov    rcx,QWORD PTR [rbp-0x30]
 12b2fbf:	shl    rcx,0x3
 12b2fc3:	tzcnt  rax,QWORD PTR [rbp-0x78]
 12b2fc9:	sub    rcx,rax
 12b2fcc:	add    rcx,0x40
 12b2fd0:	mov    QWORD PTR [rdx+0x58],rcx
 12b2fd4:	mov    QWORD PTR [rsi+0x18],rbx
 12b2fd8:	add    rsp,0x38
 12b2fdc:	pop    rbx
 12b2fdd:	pop    r12
 12b2fdf:	pop    r13
 12b2fe1:	pop    r14
 12b2fe3:	pop    r15
 12b2fe5:	pop    rbp
 12b2fe6:	ret    
