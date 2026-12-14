
/dev/shm/vort-zstd-five-pointer-validation.fu453_4p/install/bin/vort-decode-compare:     file format elf64-x86-64


Disassembly of section .vort_zstd_huffman_only_decode:

00000000012b2480 <zstd.decodeFourStreamHuffmanReservoirNativeFivePointer>:
 12b2480:	push   rbp
 12b2481:	mov    rbp,rsp
 12b2484:	push   r15
 12b2486:	push   r14
 12b2488:	push   r13
 12b248a:	push   r12
 12b248c:	push   rbx
 12b248d:	sub    rsp,0x38
 12b2491:	mov    QWORD PTR [rbp-0x58],r9
 12b2495:	mov    r15d,ecx
 12b2498:	mov    rbx,rsi
 12b249b:	mov    rax,QWORD PTR [rdi+0x10]
 12b249f:	xor    r14d,r14d
 12b24a2:	mov    ecx,0x0
 12b24a7:	mov    QWORD PTR [rbp-0x98],rcx
 12b24ae:	cmp    rax,0x39
 12b24b2:	jb     12b254c <zstd.decodeFourStreamHuffmanReservoirNativeFivePointer+0xcc>
 12b24b8:	lea    rsi,[rax+0x7]
 12b24bc:	mov    rcx,rsi
 12b24bf:	shr    rcx,0x3
 12b24c3:	mov    r9d,0x0
 12b24c9:	cmp    rcx,QWORD PTR [rdi+0x8]
 12b24cd:	ja     12b24f6 <zstd.decodeFourStreamHuffmanReservoirNativeFivePointer+0x76>
 12b24cf:	mov    r9,QWORD PTR [rdi]
 12b24d2:	and    esi,0xf8
 12b24d8:	sub    esi,eax
 12b24da:	mov    QWORD PTR [rbp-0x98],r9
 12b24e1:	mov    rax,QWORD PTR [r9+rcx*1-0x8]
 12b24e6:	add    rcx,0xfffffffffffffff8
 12b24ea:	or     rax,0x1
 12b24ee:	shlx   r9,rax,rsi
 12b24f3:	mov    r14,rcx
 12b24f6:	mov    rax,QWORD PTR [rdi+0x28]
 12b24fa:	xor    r13d,r13d
 12b24fd:	cmp    rax,0x39
 12b2501:	jb     12b255c <zstd.decodeFourStreamHuffmanReservoirNativeFivePointer+0xdc>
 12b2503:	lea    r10,[rax+0x7]
 12b2507:	mov    rcx,r10
 12b250a:	shr    rcx,0x3
 12b250e:	mov    r11d,0x0
 12b2514:	mov    esi,0x0
 12b2519:	mov    QWORD PTR [rbp-0x80],rsi
 12b251d:	cmp    rcx,QWORD PTR [rdi+0x20]
 12b2521:	ja     12b2567 <zstd.decodeFourStreamHuffmanReservoirNativeFivePointer+0xe7>
 12b2523:	mov    rsi,QWORD PTR [rdi+0x18]
 12b2527:	and    r10d,0xf8
 12b252e:	sub    r10d,eax
 12b2531:	mov    QWORD PTR [rbp-0x80],rsi
 12b2535:	mov    rax,QWORD PTR [rsi+rcx*1-0x8]
 12b253a:	add    rcx,0xfffffffffffffff8
 12b253e:	or     rax,0x1
 12b2542:	shlx   r11,rax,r10
 12b2547:	mov    r13,rcx
 12b254a:	jmp    12b2567 <zstd.decodeFourStreamHuffmanReservoirNativeFivePointer+0xe7>
 12b254c:	xor    r9d,r9d
 12b254f:	mov    rax,QWORD PTR [rdi+0x28]
 12b2553:	xor    r13d,r13d
 12b2556:	cmp    rax,0x39
 12b255a:	jae    12b2503 <zstd.decodeFourStreamHuffmanReservoirNativeFivePointer+0x83>
 12b255c:	xor    r11d,r11d
 12b255f:	mov    QWORD PTR [rbp-0x80],0x0
 12b2567:	mov    QWORD PTR [rbp-0x90],rdx
 12b256e:	mov    rcx,QWORD PTR [rdi+0x40]
 12b2572:	cmp    rcx,0x39
 12b2576:	mov    QWORD PTR [rbp-0x68],r11
 12b257a:	mov    edx,r15d
 12b257d:	jb     12b25d4 <zstd.decodeFourStreamHuffmanReservoirNativeFivePointer+0x154>
 12b257f:	mov    QWORD PTR [rbp-0x30],0x0
 12b2587:	lea    r11,[rcx+0x7]
 12b258b:	mov    rax,r11
 12b258e:	shr    rax,0x3
 12b2592:	mov    r10d,0x0
 12b2598:	mov    esi,0x0
 12b259d:	mov    QWORD PTR [rbp-0x78],rsi
 12b25a1:	cmp    rax,QWORD PTR [rdi+0x38]
 12b25a5:	ja     12b25e7 <zstd.decodeFourStreamHuffmanReservoirNativeFivePointer+0x167>
 12b25a7:	mov    rsi,QWORD PTR [rdi+0x30]
 12b25ab:	and    r11d,0xf8
 12b25b2:	sub    r11d,ecx
 12b25b5:	mov    QWORD PTR [rbp-0x78],rsi
 12b25b9:	mov    rcx,QWORD PTR [rsi+rax*1-0x8]
 12b25be:	add    rax,0xfffffffffffffff8
 12b25c2:	or     rcx,0x1
 12b25c6:	shlx   rcx,rcx,r11
 12b25cb:	mov    QWORD PTR [rbp-0x30],rcx
 12b25cf:	mov    r10,rax
 12b25d2:	jmp    12b25e7 <zstd.decodeFourStreamHuffmanReservoirNativeFivePointer+0x167>
 12b25d4:	mov    QWORD PTR [rbp-0x30],0x0
 12b25dc:	xor    r10d,r10d
 12b25df:	mov    QWORD PTR [rbp-0x78],0x0
 12b25e7:	mov    r12,QWORD PTR [rbx+0x18]
 12b25eb:	mov    rcx,QWORD PTR [rdi+0x58]
 12b25ef:	mov    QWORD PTR [rbp-0x50],0x0
 12b25f7:	cmp    rcx,0x39
 12b25fb:	mov    QWORD PTR [rbp-0xa8],rdi
 12b2602:	jb     12b2659 <zstd.decodeFourStreamHuffmanReservoirNativeFivePointer+0x1d9>
 12b2604:	mov    r15,rdi
 12b2607:	lea    rdi,[rcx+0x7]
 12b260b:	mov    rax,rdi
 12b260e:	shr    rax,0x3
 12b2612:	mov    r11d,0x0
 12b2618:	mov    esi,0x0
 12b261d:	mov    QWORD PTR [rbp-0x70],rsi
 12b2621:	cmp    rax,QWORD PTR [r15+0x50]
 12b2625:	ja     12b2664 <zstd.decodeFourStreamHuffmanReservoirNativeFivePointer+0x1e4>
 12b2627:	mov    rsi,QWORD PTR [rbp-0xa8]
 12b262e:	mov    rsi,QWORD PTR [rsi+0x48]
 12b2632:	and    edi,0xf8
 12b2638:	sub    edi,ecx
 12b263a:	mov    QWORD PTR [rbp-0x70],rsi
 12b263e:	mov    rcx,QWORD PTR [rsi+rax*1-0x8]
 12b2643:	add    rax,0xfffffffffffffff8
 12b2647:	or     rcx,0x1
 12b264b:	shlx   rcx,rcx,rdi
 12b2650:	mov    QWORD PTR [rbp-0x50],rcx
 12b2654:	mov    r11,rax
 12b2657:	jmp    12b2664 <zstd.decodeFourStreamHuffmanReservoirNativeFivePointer+0x1e4>
 12b2659:	xor    r11d,r11d
 12b265c:	mov    QWORD PTR [rbp-0x70],0x0
 12b2664:	mov    rsi,QWORD PTR [rbx]
 12b2667:	mov    rdi,QWORD PTR [rbx+0x8]
 12b266b:	mov    r15,rbx
 12b266e:	mov    rbx,QWORD PTR [rbx+0x10]
 12b2672:	test   dl,0x8
 12b2675:	sete   al
 12b2678:	mov    rdx,QWORD PTR [rbp-0x90]
 12b267f:	mov    rcx,rdx
 12b2682:	sub    rcx,r12
 12b2685:	mov    QWORD PTR [rbp-0x88],rcx
 12b268c:	cmp    rcx,0x8
 12b2690:	setae  cl
 12b2693:	and    cl,al
 12b2695:	cmp    cl,0x1
 12b2698:	mov    QWORD PTR [rbp-0xb0],r15
 12b269f:	jne    12b2c2f <zstd.decodeFourStreamHuffmanReservoirNativeFivePointer+0x7af>
 12b26a5:	mov    QWORD PTR [rbp-0xa0],r12
 12b26ac:	mov    r15,QWORD PTR [rbp-0x58]
 12b26b0:	lea    rax,[r12+r15*1]
 12b26b4:	add    rax,0x7
 12b26b8:	mov    QWORD PTR [rbp-0xc0],rax
 12b26bf:	mov    QWORD PTR [rbp-0x48],rbx
 12b26c3:	lea    rax,[rbx+r15*1+0x7]
 12b26c8:	mov    QWORD PTR [rbp-0xb8],rax
 12b26cf:	mov    QWORD PTR [rbp-0x40],rdi
 12b26d3:	lea    r12,[rdi+r15*1]
 12b26d7:	add    r12,0x7
 12b26db:	mov    QWORD PTR [rbp-0x60],rsi
 12b26df:	lea    rcx,[rsi+r15*1]
 12b26e3:	add    rcx,0x7
 12b26e7:	xor    esi,esi
 12b26e9:	nop    DWORD PTR [rax+0x0]
 12b26f0:	cmp    r14,0x7
 12b26f4:	jb     12b2bb5 <zstd.decodeFourStreamHuffmanReservoirNativeFivePointer+0x735>
 12b26fa:	cmp    r13,0x7
 12b26fe:	jb     12b2bb5 <zstd.decodeFourStreamHuffmanReservoirNativeFivePointer+0x735>
 12b2704:	cmp    r10,0x7
 12b2708:	jb     12b2bb5 <zstd.decodeFourStreamHuffmanReservoirNativeFivePointer+0x735>
 12b270e:	cmp    r11,0x7
 12b2712:	jb     12b2bb5 <zstd.decodeFourStreamHuffmanReservoirNativeFivePointer+0x735>
 12b2718:	mov    rax,r9
 12b271b:	shr    rax,0x35
 12b271f:	movzx  eax,WORD PTR [r8+rax*2]
 12b2724:	mov    QWORD PTR [rbp-0xd0],r10
 12b272b:	mov    r10d,eax
 12b272e:	shr    r10d,0x8
 12b2732:	shlx   r10,r9,r10
 12b2737:	mov    r9,r10
 12b273a:	shr    r9,0x35
 12b273e:	movzx  r9d,WORD PTR [r8+r9*2]
 12b2743:	mov    QWORD PTR [rbp-0x38],r11
 12b2747:	mov    r11d,r9d
 12b274a:	shr    r11d,0x8
 12b274e:	shlx   r11,r10,r11
 12b2753:	mov    r10,r11
 12b2756:	shr    r10,0x35
 12b275a:	movzx  r10d,WORD PTR [r8+r10*2]
 12b275f:	mov    QWORD PTR [rbp-0xe0],r14
 12b2766:	mov    r14d,r10d
 12b2769:	shr    r14d,0x8
 12b276d:	shlx   r14,r11,r14
 12b2772:	mov    r11,r14
 12b2775:	shr    r11,0x35
 12b2779:	movzx  r11d,WORD PTR [r8+r11*2]
 12b277e:	mov    r15d,r11d
 12b2781:	shr    r15d,0x8
 12b2785:	shlx   r15,r14,r15
 12b278a:	mov    r14,r15
 12b278d:	shr    r14,0x35
 12b2791:	movzx  r14d,WORD PTR [r8+r14*2]
 12b2796:	mov    edi,r14d
 12b2799:	shr    edi,0x8
 12b279c:	shlx   rdi,r15,rdi
 12b27a1:	mov    r15,rdi
 12b27a4:	shr    r15,0x35
 12b27a8:	movzx  r15d,WORD PTR [r8+r15*2]
 12b27ad:	mov    edx,r15d
 12b27b0:	shr    edx,0x8
 12b27b3:	shlx   rdx,rdi,rdx
 12b27b8:	mov    rdi,rdx
 12b27bb:	shr    rdi,0x35
 12b27bf:	movzx  edi,WORD PTR [r8+rdi*2]
 12b27c4:	mov    QWORD PTR [rbp-0xd8],r13
 12b27cb:	mov    r13d,edi
 12b27ce:	shr    r13d,0x8
 12b27d2:	shlx   rdx,rdx,r13
 12b27d7:	mov    r13,rdx
 12b27da:	shr    r13,0x35
 12b27de:	movzx  r13d,WORD PTR [r8+r13*2]
 12b27e3:	mov    BYTE PTR [rcx+rsi*1-0x7],al
 12b27e7:	mov    BYTE PTR [rcx+rsi*1-0x6],r9b
 12b27ec:	mov    BYTE PTR [rcx+rsi*1-0x5],r10b
 12b27f1:	mov    BYTE PTR [rcx+rsi*1-0x4],r11b
 12b27f6:	mov    BYTE PTR [rcx+rsi*1-0x3],r14b
 12b27fb:	mov    BYTE PTR [rcx+rsi*1-0x2],r15b
 12b2800:	mov    BYTE PTR [rcx+rsi*1-0x1],dil
 12b2805:	mov    BYTE PTR [rcx+rsi*1],r13b
 12b2809:	mov    eax,r13d
 12b280c:	shr    eax,0x8
 12b280f:	shlx   rax,rdx,rax
 12b2814:	mov    QWORD PTR [rbp-0xc8],rax
 12b281b:	mov    rdi,QWORD PTR [rbp-0x68]
 12b281f:	mov    rax,rdi
 12b2822:	shr    rax,0x35
 12b2826:	movzx  eax,WORD PTR [r8+rax*2]
 12b282b:	mov    edx,eax
 12b282d:	shr    edx,0x8
 12b2830:	shlx   rdi,rdi,rdx
 12b2835:	mov    rdx,rdi
 12b2838:	shr    rdx,0x35
 12b283c:	movzx  edx,WORD PTR [r8+rdx*2]
 12b2841:	mov    r10d,edx
 12b2844:	shr    r10d,0x8
 12b2848:	shlx   rdi,rdi,r10
 12b284d:	mov    r10,rdi
 12b2850:	shr    r10,0x35
 12b2854:	movzx  r10d,WORD PTR [r8+r10*2]
 12b2859:	mov    r11d,r10d
 12b285c:	shr    r11d,0x8
 12b2860:	shlx   rdi,rdi,r11
 12b2865:	mov    r11,rdi
 12b2868:	shr    r11,0x35
 12b286c:	movzx  r11d,WORD PTR [r8+r11*2]
 12b2871:	mov    r14d,r11d
 12b2874:	shr    r14d,0x8
 12b2878:	shlx   rdi,rdi,r14
 12b287d:	mov    r14,rdi
 12b2880:	shr    r14,0x35
 12b2884:	movzx  r14d,WORD PTR [r8+r14*2]
 12b2889:	mov    r15d,r14d
 12b288c:	shr    r15d,0x8
 12b2890:	shlx   rdi,rdi,r15
 12b2895:	mov    r15,rdi
 12b2898:	shr    r15,0x35
 12b289c:	movzx  r15d,WORD PTR [r8+r15*2]
 12b28a1:	mov    r13d,r15d
 12b28a4:	shr    r13d,0x8
 12b28a8:	shlx   rdi,rdi,r13
 12b28ad:	mov    r13,rdi
 12b28b0:	shr    r13,0x35
 12b28b4:	movzx  r13d,WORD PTR [r8+r13*2]
 12b28b9:	mov    r9d,r13d
 12b28bc:	shr    r9d,0x8
 12b28c0:	shlx   rdi,rdi,r9
 12b28c5:	mov    r9,rdi
 12b28c8:	shr    r9,0x35
 12b28cc:	movzx  r9d,WORD PTR [r8+r9*2]
 12b28d1:	mov    BYTE PTR [r12+rsi*1-0x7],al
 12b28d6:	mov    BYTE PTR [r12+rsi*1-0x6],dl
 12b28db:	mov    BYTE PTR [r12+rsi*1-0x5],r10b
 12b28e0:	mov    BYTE PTR [r12+rsi*1-0x4],r11b
 12b28e5:	mov    BYTE PTR [r12+rsi*1-0x3],r14b
 12b28ea:	mov    BYTE PTR [r12+rsi*1-0x2],r15b
 12b28ef:	mov    BYTE PTR [r12+rsi*1-0x1],r13b
 12b28f4:	mov    BYTE PTR [r12+rsi*1],r9b
 12b28f8:	mov    eax,r9d
 12b28fb:	shr    eax,0x8
 12b28fe:	shlx   rax,rdi,rax
 12b2903:	mov    QWORD PTR [rbp-0x68],rax
 12b2907:	mov    rdx,QWORD PTR [rbp-0x30]
 12b290b:	mov    rax,rdx
 12b290e:	shr    rax,0x35
 12b2912:	movzx  eax,WORD PTR [r8+rax*2]
 12b2917:	mov    edi,eax
 12b2919:	shr    edi,0x8
 12b291c:	shlx   r9,rdx,rdi
 12b2921:	mov    rdi,r9
 12b2924:	shr    rdi,0x35
 12b2928:	movzx  edi,WORD PTR [r8+rdi*2]
 12b292d:	mov    r10d,edi
 12b2930:	shr    r10d,0x8
 12b2934:	shlx   r9,r9,r10
 12b2939:	mov    r10,r9
 12b293c:	shr    r10,0x35
 12b2940:	movzx  r10d,WORD PTR [r8+r10*2]
 12b2945:	mov    r11d,r10d
 12b2948:	shr    r11d,0x8
 12b294c:	shlx   r9,r9,r11
 12b2951:	mov    r11,r9
 12b2954:	shr    r11,0x35
 12b2958:	movzx  r11d,WORD PTR [r8+r11*2]
 12b295d:	mov    r14d,r11d
 12b2960:	shr    r14d,0x8
 12b2964:	shlx   r9,r9,r14
 12b2969:	mov    r14,r9
 12b296c:	shr    r14,0x35
 12b2970:	movzx  r14d,WORD PTR [r8+r14*2]
 12b2975:	mov    r15d,r14d
 12b2978:	shr    r15d,0x8
 12b297c:	shlx   r9,r9,r15
 12b2981:	mov    r15,r9
 12b2984:	shr    r15,0x35
 12b2988:	movzx  r15d,WORD PTR [r8+r15*2]
 12b298d:	mov    r13d,r15d
 12b2990:	shr    r13d,0x8
 12b2994:	shlx   r9,r9,r13
 12b2999:	mov    r13,r9
 12b299c:	shr    r13,0x35
 12b29a0:	movzx  r13d,WORD PTR [r8+r13*2]
 12b29a5:	mov    edx,r13d
 12b29a8:	shr    edx,0x8
 12b29ab:	shlx   rdx,r9,rdx
 12b29b0:	mov    r9,rdx
 12b29b3:	shr    r9,0x35
 12b29b7:	movzx  r9d,WORD PTR [r8+r9*2]
 12b29bc:	mov    rbx,QWORD PTR [rbp-0xb8]
 12b29c3:	mov    BYTE PTR [rbx+rsi*1-0x7],al
 12b29c7:	mov    BYTE PTR [rbx+rsi*1-0x6],dil
 12b29cc:	mov    BYTE PTR [rbx+rsi*1-0x5],r10b
 12b29d1:	mov    BYTE PTR [rbx+rsi*1-0x4],r11b
 12b29d6:	mov    BYTE PTR [rbx+rsi*1-0x3],r14b
 12b29db:	mov    BYTE PTR [rbx+rsi*1-0x2],r15b
 12b29e0:	mov    BYTE PTR [rbx+rsi*1-0x1],r13b
 12b29e5:	mov    BYTE PTR [rbx+rsi*1],r9b
 12b29e9:	mov    eax,r9d
 12b29ec:	shr    eax,0x8
 12b29ef:	shlx   rax,rdx,rax
 12b29f4:	mov    QWORD PTR [rbp-0x30],rax
 12b29f8:	mov    rdi,QWORD PTR [rbp-0x50]
 12b29fc:	mov    rax,rdi
 12b29ff:	shr    rax,0x35
 12b2a03:	movzx  eax,WORD PTR [r8+rax*2]
 12b2a08:	mov    edx,eax
 12b2a0a:	shr    edx,0x8
 12b2a0d:	shlx   rdx,rdi,rdx
 12b2a12:	mov    r9,rdx
 12b2a15:	shr    r9,0x35
 12b2a19:	movzx  r10d,WORD PTR [r8+r9*2]
 12b2a1e:	mov    r9d,r10d
 12b2a21:	shr    r9d,0x8
 12b2a25:	shlx   rdx,rdx,r9
 12b2a2a:	mov    r9,rdx
 12b2a2d:	shr    r9,0x35
 12b2a31:	movzx  r11d,WORD PTR [r8+r9*2]
 12b2a36:	mov    r9d,r11d
 12b2a39:	shr    r9d,0x8
 12b2a3d:	shlx   rdx,rdx,r9
 12b2a42:	mov    r9,rdx
 12b2a45:	shr    r9,0x35
 12b2a49:	movzx  r14d,WORD PTR [r8+r9*2]
 12b2a4e:	mov    r9d,r14d
 12b2a51:	shr    r9d,0x8
 12b2a55:	shlx   rdx,rdx,r9
 12b2a5a:	mov    r9,rdx
 12b2a5d:	shr    r9,0x35
 12b2a61:	movzx  r15d,WORD PTR [r8+r9*2]
 12b2a66:	mov    r9d,r15d
 12b2a69:	shr    r9d,0x8
 12b2a6d:	shlx   rdx,rdx,r9
 12b2a72:	mov    r9,rdx
 12b2a75:	shr    r9,0x35
 12b2a79:	movzx  r9d,WORD PTR [r8+r9*2]
 12b2a7e:	mov    r13d,r9d
 12b2a81:	shr    r13d,0x8
 12b2a85:	shlx   rdx,rdx,r13
 12b2a8a:	mov    r13,rdx
 12b2a8d:	shr    r13,0x35
 12b2a91:	movzx  r13d,WORD PTR [r8+r13*2]
 12b2a96:	mov    edi,r13d
 12b2a99:	shr    edi,0x8
 12b2a9c:	shlx   rdx,rdx,rdi
 12b2aa1:	mov    rdi,rdx
 12b2aa4:	shr    rdi,0x35
 12b2aa8:	movzx  edi,WORD PTR [r8+rdi*2]
 12b2aad:	mov    rbx,QWORD PTR [rbp-0xc0]
 12b2ab4:	mov    BYTE PTR [rbx+rsi*1-0x7],al
 12b2ab8:	mov    BYTE PTR [rbx+rsi*1-0x6],r10b
 12b2abd:	mov    r10,QWORD PTR [rbp-0xd0]
 12b2ac4:	mov    BYTE PTR [rbx+rsi*1-0x5],r11b
 12b2ac9:	mov    r11,QWORD PTR [rbp-0x38]
 12b2acd:	mov    BYTE PTR [rbx+rsi*1-0x4],r14b
 12b2ad2:	mov    r14,QWORD PTR [rbp-0xe0]
 12b2ad9:	mov    BYTE PTR [rbx+rsi*1-0x3],r15b
 12b2ade:	mov    BYTE PTR [rbx+rsi*1-0x2],r9b
 12b2ae3:	mov    BYTE PTR [rbx+rsi*1-0x1],r13b
 12b2ae8:	mov    r13,QWORD PTR [rbp-0xd8]
 12b2aef:	mov    BYTE PTR [rbx+rsi*1],dil
 12b2af3:	mov    eax,edi
 12b2af5:	shr    eax,0x8
 12b2af8:	shlx   rax,rdx,rax
 12b2afd:	tzcnt  rdx,QWORD PTR [rbp-0xc8]
 12b2b06:	mov    edi,edx
 12b2b08:	shr    edi,0x3
 12b2b0b:	sub    r14,rdi
 12b2b0e:	mov    rdi,QWORD PTR [rbp-0x98]
 12b2b15:	mov    rdi,QWORD PTR [rdi+r14*1]
 12b2b19:	or     rdi,0x1
 12b2b1d:	and    dl,0x7
 12b2b20:	shlx   r9,rdi,rdx
 12b2b25:	tzcnt  rdx,QWORD PTR [rbp-0x68]
 12b2b2b:	mov    edi,edx
 12b2b2d:	shr    edi,0x3
 12b2b30:	sub    r13,rdi
 12b2b33:	mov    rdi,QWORD PTR [rbp-0x80]
 12b2b37:	mov    rdi,QWORD PTR [rdi+r13*1]
 12b2b3b:	or     rdi,0x1
 12b2b3f:	and    dl,0x7
 12b2b42:	shlx   rdx,rdi,rdx
 12b2b47:	mov    QWORD PTR [rbp-0x68],rdx
 12b2b4b:	tzcnt  rdx,QWORD PTR [rbp-0x30]
 12b2b51:	mov    edi,edx
 12b2b53:	shr    edi,0x3
 12b2b56:	sub    r10,rdi
 12b2b59:	mov    rdi,QWORD PTR [rbp-0x78]
 12b2b5d:	mov    rdi,QWORD PTR [rdi+r10*1]
 12b2b61:	or     rdi,0x1
 12b2b65:	and    dl,0x7
 12b2b68:	shlx   rdx,rdi,rdx
 12b2b6d:	mov    QWORD PTR [rbp-0x30],rdx
 12b2b71:	tzcnt  rax,rax
 12b2b76:	mov    edx,eax
 12b2b78:	shr    edx,0x3
 12b2b7b:	sub    r11,rdx
 12b2b7e:	mov    rdx,QWORD PTR [rbp-0x70]
 12b2b82:	mov    rdx,QWORD PTR [rdx+r11*1]
 12b2b86:	or     rdx,0x1
 12b2b8a:	and    al,0x7
 12b2b8c:	shlx   rax,rdx,rax
 12b2b91:	mov    QWORD PTR [rbp-0x50],rax
 12b2b95:	add    rsi,0x8
 12b2b99:	mov    rax,QWORD PTR [rbp-0x88]
 12b2ba0:	add    rax,0xfffffffffffffff8
 12b2ba4:	mov    QWORD PTR [rbp-0x88],rax
 12b2bab:	cmp    rax,0x7
 12b2baf:	ja     12b26f0 <zstd.decodeFourStreamHuffmanReservoirNativeFivePointer+0x270>
 12b2bb5:	mov    r12,QWORD PTR [rbp-0xa0]
 12b2bbc:	add    r12,rsi
 12b2bbf:	mov    rbx,QWORD PTR [rbp-0x48]
 12b2bc3:	add    rbx,rsi
 12b2bc6:	mov    rdi,QWORD PTR [rbp-0x40]
 12b2bca:	add    rdi,rsi
 12b2bcd:	mov    rcx,QWORD PTR [rbp-0x60]
 12b2bd1:	add    rcx,rsi
 12b2bd4:	mov    rsi,QWORD PTR [rbp-0x58]
 12b2bd8:	mov    rdx,QWORD PTR [rbp-0x90]
 12b2bdf:	mov    rax,rdx
 12b2be2:	sub    rax,r12
 12b2be5:	cmp    rax,0x5
 12b2be9:	jb     12b2c42 <zstd.decodeFourStreamHuffmanReservoirNativeFivePointer+0x7c2>
 12b2beb:	mov    QWORD PTR [rbp-0x40],rdi
 12b2bef:	mov    QWORD PTR [rbp-0x48],rbx
 12b2bf3:	mov    QWORD PTR [rbp-0x38],r11
 12b2bf7:	lea    rax,[rsi+r12*1]
 12b2bfb:	add    rdx,rsi
 12b2bfe:	add    rdx,0xfffffffffffffffb
 12b2c02:	mov    QWORD PTR [rbp-0x88],rdx
 12b2c09:	cmp    rax,rdx
 12b2c0c:	mov    r15,QWORD PTR [rbp-0x68]
 12b2c10:	jbe    12b2c4b <zstd.decodeFourStreamHuffmanReservoirNativeFivePointer+0x7cb>
 12b2c12:	add    rcx,rsi
 12b2c15:	mov    rdi,rsi
 12b2c18:	mov    rsi,QWORD PTR [rbp-0x40]
 12b2c1c:	add    rsi,rdi
 12b2c1f:	mov    rdx,QWORD PTR [rbp-0x48]
 12b2c23:	add    rdx,rdi
 12b2c26:	mov    r11,QWORD PTR [rbp-0x38]
 12b2c2a:	jmp    12b2f76 <zstd.decodeFourStreamHuffmanReservoirNativeFivePointer+0xaf6>
 12b2c2f:	mov    rcx,rsi
 12b2c32:	mov    rsi,QWORD PTR [rbp-0x58]
 12b2c36:	mov    rax,rdx
 12b2c39:	sub    rax,r12
 12b2c3c:	cmp    rax,0x5
 12b2c40:	jae    12b2beb <zstd.decodeFourStreamHuffmanReservoirNativeFivePointer+0x76b>
 12b2c42:	mov    r15,QWORD PTR [rbp-0x68]
 12b2c46:	jmp    12b2f8b <zstd.decodeFourStreamHuffmanReservoirNativeFivePointer+0xb0b>
 12b2c4b:	mov    QWORD PTR [rbp-0x60],rcx
 12b2c4f:	mov    rcx,rsi
 12b2c52:	mov    r11,QWORD PTR [rbp-0x50]
 12b2c56:	mov    rsi,QWORD PTR [rbp-0x30]
 12b2c5a:	mov    rdi,QWORD PTR [rbp-0x60]
 12b2c5e:	xchg   ax,ax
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
 12b2f48:	mov    QWORD PTR [rbp-0x30],rsi
 12b2f4c:	mov    QWORD PTR [rbp-0x50],r11
 12b2f50:	add    r12,rcx
 12b2f53:	mov    rdx,QWORD PTR [rbp-0x48]
 12b2f57:	add    rdx,rcx
 12b2f5a:	mov    rsi,QWORD PTR [rbp-0x40]
 12b2f5e:	add    rsi,rcx
 12b2f61:	mov    rax,QWORD PTR [rbp-0x60]
 12b2f65:	add    rax,rcx
 12b2f68:	mov    rcx,rax
 12b2f6b:	mov    rax,r12
 12b2f6e:	mov    r11,QWORD PTR [rbp-0x38]
 12b2f72:	mov    rdi,QWORD PTR [rbp-0x58]
 12b2f76:	sub    rcx,rdi
 12b2f79:	sub    rsi,rdi
 12b2f7c:	sub    rdx,rdi
 12b2f7f:	sub    rax,rdi
 12b2f82:	mov    r12,rax
 12b2f85:	mov    rbx,rdx
 12b2f88:	mov    rdi,rsi
 12b2f8b:	shl    r14,0x3
 12b2f8f:	tzcnt  rax,r9
 12b2f94:	sub    r14,rax
 12b2f97:	add    r14,0x40
 12b2f9b:	mov    rsi,QWORD PTR [rbp-0xa8]
 12b2fa2:	mov    QWORD PTR [rsi+0x10],r14
 12b2fa6:	mov    rdx,QWORD PTR [rbp-0xb0]
 12b2fad:	mov    QWORD PTR [rdx],rcx
 12b2fb0:	shl    r13,0x3
 12b2fb4:	tzcnt  rax,r15
 12b2fb9:	sub    r13,rax
 12b2fbc:	add    r13,0x40
 12b2fc0:	mov    QWORD PTR [rsi+0x28],r13
 12b2fc4:	mov    QWORD PTR [rdx+0x8],rdi
 12b2fc8:	shl    r10,0x3
 12b2fcc:	tzcnt  rax,QWORD PTR [rbp-0x30]
 12b2fd2:	sub    r10,rax
 12b2fd5:	add    r10,0x40
 12b2fd9:	mov    QWORD PTR [rsi+0x40],r10
 12b2fdd:	mov    QWORD PTR [rdx+0x10],rbx
 12b2fe1:	shl    r11,0x3
 12b2fe5:	tzcnt  rax,QWORD PTR [rbp-0x50]
 12b2feb:	sub    r11,rax
 12b2fee:	add    r11,0x40
 12b2ff2:	mov    QWORD PTR [rsi+0x58],r11
 12b2ff6:	mov    QWORD PTR [rdx+0x18],r12
 12b2ffa:	add    rsp,0x38
 12b2ffe:	pop    rbx
 12b2fff:	pop    r12
 12b3001:	pop    r13
 12b3003:	pop    r14
 12b3005:	pop    r15
 12b3007:	pop    rbp
 12b3008:	ret    
