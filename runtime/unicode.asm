; ============================================================================
;  Text outside ASCII on Windows  --  runtime/unicode.asm
;  Included by the runtime (so by every program) and by the compiler.
;
;  * The manifest makes UTF-8 the code page of the process: the A functions of
;    kernel32 take and give UTF-8 for file names, arguments and the environment.
;    Windows 10 1903 and later; an older one ignores it.
;  * uc_write: a console gets UTF-16, whatever its own code page is; anything
;    else (a file, a pipe) gets the bytes as they are.
; ============================================================================

; the resource section: type 24 (manifest) / name 1 / language / the text
section .rsrc$01 rdata align=8
uc_res:         dd 0, 0, 0
                dw 0, 1
                dd 24, 0x80000000 + (uc_res_name - uc_res)
uc_res_name:    dd 0, 0, 0
                dw 0, 1
                dd 1, 0x80000000 + (uc_res_lang - uc_res)
uc_res_lang:    dd 0, 0, 0
                dw 0, 1
                dd 1033, uc_res_data - uc_res
uc_res_data:    dd uc_manifest wrt ..imagebase, uc_manifest_end - uc_manifest, 0, 0
uc_manifest:
        db '<assembly xmlns="urn:schemas-microsoft-com:asm.v1" manifestVersion="1.0">'
        db '<application><windowsSettings>'
        db '<activeCodePage xmlns="http://schemas.microsoft.com/SMI/2019/WindowsSettings">UTF-8</activeCodePage>'
        db '</windowsSettings></application></assembly>'
uc_manifest_end:

%define UC_CHUNK   480                  ; bytes converted at a time

section .bss
uc_handle:      resq 2                  ; standard output, standard error
uc_kind:        resd 2                  ; 0: not looked at, 1: a file or pipe, 2: a console
uc_nheld:       resd 2                  ; bytes of a character that has not ended yet
uc_held:        resd 2

section .text
extern GetStdHandle
extern WriteFile
extern GetConsoleMode
extern MultiByteToWideChar
extern WriteConsoleW

; ---------------------------------------------------------------------------
; uc_write(ecx = 0 output / 1 error, rdx = ptr, r8 = length) -> eax = 1 when written
; ---------------------------------------------------------------------------
uc_write:
        push    rbp
        mov     rbp, rsp
        push    rbx
        push    rsi
        push    rdi
        push    r12
        sub     rsp, 48 + UC_CHUNK + 16 + 2*UC_CHUNK + 32
        ; [rsp+48] the bytes, behind them the UTF-16
%define UC_BYTES   rsp+48
%define UC_WIDE    rsp+48+UC_CHUNK+16
%define UC_DONE    rbp-40
        mov     ebx, ecx
        mov     rsi, rdx
        mov     rdi, r8
        lea     r12, [rel uc_kind]
        cmp     dword [r12+rbx*4], 0
        jne     .known
        mov     ecx, -11
        sub     ecx, ebx
        call    GetStdHandle
        lea     rcx, [rel uc_handle]
        mov     [rcx+rbx*8], rax
        mov     rcx, rax
        lea     rdx, [UC_DONE]
        call    GetConsoleMode
        cmp     eax, 1                  ; 0: no console
        mov     eax, 1
        sbb     eax, -1
        mov     [r12+rbx*4], eax
.known:
        cmp     dword [r12+rbx*4], 2
        je      .console
.bytes:
        test    rdi, rdi
        jz      .good
        lea     rcx, [rel uc_handle]
        mov     rcx, [rcx+rbx*8]
        mov     rdx, rsi
        mov     r8d, 0x100000
        cmp     r8, rdi
        cmova   r8, rdi
        lea     r9, [UC_DONE]
        mov     dword [r9], 0
        mov     qword [rsp+32], 0
        call    WriteFile
        test    eax, eax
        jz      .bad
        mov     eax, [UC_DONE]
        test    eax, eax
        jz      .bad
        add     rsi, rax
        sub     rdi, rax
        jmp     .bytes

.console:
        test    rdi, rdi
        jz      .good
        ; what was held back comes first
        lea     rdx, [rel uc_nheld]
        mov     r8d, [rdx+rbx*4]
        mov     dword [rdx+rbx*4], 0
        lea     rdx, [rel uc_held]
        mov     eax, [rdx+rbx*4]
        mov     [UC_BYTES], eax
.fill:
        mov     al, [rsi]
        mov     [UC_BYTES+r8], al
        inc     rsi
        inc     r8d
        dec     rdi
        jz      .filled
        cmp     r8d, UC_CHUNK
        jb      .fill
.filled:
        ; a character whose bytes are not all here yet waits for the next call
        xor     ecx, ecx
.back:
        inc     ecx
        cmp     ecx, 4
        je      .whole
        mov     edx, r8d
        sub     edx, ecx
        js      .whole
        movzx   eax, byte [UC_BYTES+rdx]
        cmp     al, 0x80
        jb      .whole
        cmp     al, 0xC0
        jb      .back                   ; a byte inside one
        mov     r9d, 2
        cmp     al, 0xE0
        jb      .length
        inc     r9d
        cmp     al, 0xF0
        jb      .length
        inc     r9d
.length:
        cmp     r9d, ecx
        jbe     .whole
        lea     r9, [rel uc_nheld]
        mov     [r9+rbx*4], ecx
        mov     eax, [UC_BYTES+rdx]
        lea     r9, [rel uc_held]
        mov     [r9+rbx*4], eax
        mov     r8d, edx
.whole:
        test    r8d, r8d
        jz      .console
        mov     r9d, r8d
        lea     r8, [UC_BYTES]
        lea     rax, [UC_WIDE]
        mov     [rsp+32], rax
        mov     dword [rsp+40], UC_CHUNK + 8
        mov     ecx, 65001
        xor     edx, edx                ; what is no UTF-8 becomes U+FFFD
        call    MultiByteToWideChar
        test    eax, eax
        jz      .bad
        mov     r8d, eax
        lea     rcx, [rel uc_handle]
        mov     rcx, [rcx+rbx*8]
        lea     rdx, [UC_WIDE]
        lea     r9, [UC_DONE]
        mov     qword [rsp+32], 0
        call    WriteConsoleW
        test    eax, eax
        jnz     .console
.bad:
        xor     eax, eax
        jmp     .out
.good:
        mov     eax, 1
.out:
        lea     rsp, [rbp-32]
        pop     r12
        pop     rdi
        pop     rsi
        pop     rbx
        pop     rbp
        ret

; ---------------------------------------------------------------------------
; uc_path(rcx = NUL-terminated path) -> rax = the path to give to Windows
;   The file functions stop at 259 characters (247 for a folder) unless the full path
;   begins with \\?\. Only a path that needs it gets that form. The last two results
;   stay valid.
; ---------------------------------------------------------------------------
%define UC_PATH_MAX 98304               ; 32767 characters of three bytes
%define UC_PATH_OLD 240                 ; characters of a full path that is short enough

section .rtbuf bss align=16             ; large, and never with pointers in them
alignb 16
uc_paths:       resb 2*(UC_PATH_MAX+16)
section .bss
uc_path_turn:   resd 1
uc_path_in:     resw 32768              ; the A function for the full path stops at 259 too
uc_path_full:   resw 32768

section .text
extern GetFullPathNameW
extern WideCharToMultiByte
; uc_full(rcx = path, rdx = UC_PATH_MAX bytes) -> eax = characters of the full path that is
; there now, 0: none
uc_full:
        push    rbp
        mov     rbp, rsp
        push    rbx
        push    rsi
        sub     rsp, 64
        mov     rsi, rdx
        mov     r8, rcx
        xor     ecx, ecx                ; CP_ACP: UTF-8, because of the manifest
        xor     edx, edx
        mov     r9d, -1
        lea     rax, [uc_path_in]
        mov     [rsp+32], rax
        mov     dword [rsp+40], 32768
        call    MultiByteToWideChar
        test    eax, eax
        jz      .none
        lea     rcx, [uc_path_in]
        mov     edx, 32768
        lea     r8, [uc_path_full]
        xor     r9d, r9d
        call    GetFullPathNameW
        test    eax, eax
        jz      .none
        cmp     eax, 32768
        jae     .none
        mov     ebx, eax
        xor     ecx, ecx
        xor     edx, edx
        lea     r8, [uc_path_full]
        mov     r9d, -1
        mov     [rsp+32], rsi
        mov     dword [rsp+40], UC_PATH_MAX
        mov     qword [rsp+48], 0
        mov     qword [rsp+56], 0
        call    WideCharToMultiByte
        test    eax, eax
        cmovnz  eax, ebx
        jmp     .out
.none:
        xor     eax, eax
.out:
        add     rsp, 64
        pop     rsi
        pop     rbx
        pop     rbp
        ret

uc_path:
        push    rbp
        mov     rbp, rsp
        push    rbx
        push    rsi
        sub     rsp, 32
        mov     rbx, rcx
        cmp     word [rcx], '\\'
        jne     .ask
        cmp     word [rcx+2], '?\'       ; it has the form already
        je      .same
.ask:
        xor     dword [uc_path_turn], 1
        imul    esi, dword [uc_path_turn], UC_PATH_MAX+16
        lea     rax, [uc_paths]
        add     rsi, rax
        mov     rcx, rbx
        lea     rdx, [rsi+8]
        call    uc_full
        cmp     eax, UC_PATH_OLD
        jb      .same
        cmp     word [rsi+8], '\\'
        je      .share
        lea     rax, [rsi+4]
        mov     dword [rax], '\\?\'
        jmp     .out
.share:                                 ; \\server\x -> \\?\UNC\server\x
        cmp     word [rsi+10], '.\'      ; a device
        je      .same
        lea     rax, [rsi+2]
        mov     dword [rax], '\\?\'
        mov     dword [rax+4], 'UNC\'
        jmp     .out
.same:
        mov     rax, rbx
.out:
        add     rsp, 32
        pop     rsi
        pop     rbx
        pop     rbp
        ret

; uc_winpath(rcx = path) -> rcx = uc_path of it; the other argument registers stay
uc_winpath:
        push    rdx
        push    r8
        push    r9
        sub     rsp, 32
        call    uc_path
        mov     rcx, rax
        add     rsp, 32
        pop     r9
        pop     r8
        pop     rdx
        ret
