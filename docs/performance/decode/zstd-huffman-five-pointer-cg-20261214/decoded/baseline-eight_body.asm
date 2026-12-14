
/tmp/vort-zstd-native-generic-grouped.EokMTQ/baseline/bin/vort-decode-compare:     file format elf64-x86-64


Disassembly of section .vort_zstd_huffman_only_decode:

00000000012b2700 <zstd.decodeFourStreamHuffmanReservoirNative+0x280>:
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
