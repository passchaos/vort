
/dev/shm/vort-zstd-five-pointer-validation.fu453_4p/install/bin/vort-decode-compare:     file format elf64-x86-64


Disassembly of section .vort_zstd_huffman_only_decode:

00000000012b26f0 <zstd.decodeFourStreamHuffmanReservoirNativeFivePointer+0x270>:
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
