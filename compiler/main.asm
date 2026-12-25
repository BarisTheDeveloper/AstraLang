; ============================================================================
;  compiler/main.asm -- CLI driver: build / run / check / clean / explain
;
;  The `astra` program.  Pure NASM, links against kernel32 only; shells out to
;  nasm.exe and link.exe for the object/link steps.
; ============================================================================

default rel
bits 64
%include "astra.inc"
extern mod_load_program

%define IR_DEBUG_TEXT_MAX 524288 ; IR text above this is assembled without -g
extern ExitProcess
extern uc_write
extern uc_path
extern uc_winpath
extern uc_full
extern MoveFileExA
extern sys_program
extern CloseHandle
extern GetFileAttributesA
extern GetCommandLineA
extern lstrcmpiA

global astra_compiler_entry
global build_mode
extern irl_lower, irl_error_name, irl_err_line, irl_err_col, iropt_module, ir_verify
extern irgen_run, irgen_line, irgen_col

%define MODE_DEBUG   0
%define MODE_RELEASE 1
%define MODE_ULTRA   2
%define ARGS_NONE    0            ; check_args policies
%define ARGS_MODES   1
%define ARGS_CHECK   2
%define OWNER_MAX    98304          ; longest full source path an owner record holds
%define BASE_MAX     200            ; longest file name, without ".ast", for build/run

section .data
align 8
out_base:       times 256 db 0
mid_base:       times 256 db 0         ; the same for the .asm and .obj: ASCII only
exe_path:       times 512 db 0
owner_path:     times 256 db 0          ; build\<base>.owner
mid_exe:        dq 0                     ; 1: its own name is too long for the linker
build_mode:     dq MODE_DEBUG
use_ir:         dq 1              ; --ast: build through the old AST backend
ir_opt:         dq 1              ; the IR optimiser runs unless --no-opt
ir_text_len:    dq 0              ; bytes of IR-backend assembly (0 = other backend)
tc_nasm_p:      dq 0
tc_nasm_l:      dq 0
tc_link_p:      dq 0
tc_link_l:      dq 0
tc_libs_p:      dq 0
tc_libs_l:      dq 0
tc_runtime_p:   dq 0
tc_runtime_l:   dq 0
src_ptr:        dq 0
src_len:        dq 0
selfdir:        dq 0

section .bss
fname_buf:      resb OWNER_MAX
owner_full:     resb OWNER_MAX          ; full path of the source being built
full_buf:       resb OWNER_MAX
build_lock:     resq 1
fw_server:      resq 1                    ; forward to astra-lsp.exe

section .rdata
msg_usage:
        db "astra -- compiler for the Astra programming language", 10
        db 10
        db "usage:", 10
        db 10
        db "projects (a folder with astra.toml), or one source with --file:", 10
        db "  astra new NAME", 10
        db "  astra build [PROJECT | --file FILE.ast] [--output FILE.exe] [--release]", 10
        db "  astra run   [PROJECT | --file FILE.ast] [--release] [-- ARGUMENTS]", 10
        db "  astra check [PROJECT | --file FILE.ast]", 10
        db "  astra test  [PROJECT]", 10
        db "  astra clean [PROJECT] [--debug | --release | --cache]", 10
        db "  astra build --help          (all options)", 10
        db 10
        db "one source file:", 10
        db "  astra build [--debug|--release|--ultra] [file.ast]", 10
        db "  astra run   [--release] [file.ast]", 10
        db "  astra check [file.ast]", 10
        db "  (build, run, check: --ast selects the old AST backend; the default is", 10
        db "   the IR backend, --no-opt turns its optimiser off)", 10
        db "  astra clean", 10
        db "  astra explain <E0101>", 10
        db "  astra tokens [file.ast]     (developer: dump the token stream)", 10
        db "  astra version", 10
        db 10
        db "packages from GitHub and from folders (see: astra build --help)", 10
        db "  add, remove, install, update, list, tree", 10, 10
        db "for editors (docs/EDITOR_SETUP.md):", 10
        db "  astra fmt [--check] [FILE.ast | FOLDER ...]", 10
        db "  astra lsp                   (the language server, on standard input and output)", 10, 10
        db "not implemented in this build: debug, lock, search, info", 10, 0
msg_version: db "astra 0.1.0 (stage 2, x86-64 Windows, compiler written in NASM)", 10, 0
msg_nofile:  db "error: no input file (expected main.ast)", 10
        db "       and no astra.toml here: name a project or a source file", 10, 0
msg_noread:  db "error: cannot read source file: ", 0
msg_path_long: db "error: source path too long (max 98000 bytes)", 10, 0
msg_path_win:  db "error: this is not a path for Windows", 10, 0
msg_name_long: db "error: source file name too long (max 200 bytes before '.ast')", 10, 0
msg_not_ast:   db "error: source file name must be <name>.ast to build or run", 10, 0
msg_many_args: db "error: too many arguments (max 64)", 10, 0
msg_conflict: db "error: conflicting build modes: ", 0
msg_unused:   db "error: this command does not take the flag ", 0
msg_unknown:  db "error: unknown flag ", 0
msg_extra:    db "error: unexpected argument ", 0
msg_warn_flag:  db "warning: unknown flag '", 0
msg_warn_flag2: db "' ignored", 10, 0
msg_own1:   db "error: build\", 0
msg_own2:   db ".exe belongs to another source file", 10, "  built from: ", 0
msg_own3:   db 10, "  this is:    ", 0
msg_own4:   db 10, "       rename one of them, run 'astra clean', or delete build\", 0
msg_own5:   db ".owner", 10, 0
msg_own_nowrite: db "warning: cannot record the source of this output in ", 0
c_owner:    db ".owner", 0
msg_codepage: db "error: an argument has a character outside the system ANSI code page;", 10
              db "       astra supports only file names that the code page can represent", 10, 0
msg_noconf:  db "error: toolchain.conf not found next to astra.exe", 10
             db "       run: python tools/setup_toolchain.py", 10, 0
msg_nonasm:  db "error: NASM failed", 10, 0
msg_nobuild: db "error: cannot create the 'build' directory (is there a file with that name?)", 10, 0
msg_nolink:  db "error: linker failed", 10, 0
msg_busy1:   db "error: cannot replace ", 0
msg_busy2:   db ": the file is in use or cannot be deleted (is the program still running?)", 10, 0
msg_ok:      db "ok: ", 0
msg_built:   db "built ", 0
msg_clean:   db "cleaned Astra artifacts", 10, 0
msg_noclean: db "nothing to clean", 10, 0
msg_skipped: db "warning: clean skipped (not a file directly inside build\): ", 0
msg_nodelete: db "error: could not delete ", 0
msg_partial: db "error: clean did not finish; the list of artifacts was kept", 10, 0
msg_unimpl:  db "error: '", 0
msg_unimpl2: db "' is not implemented in this build (see docs/ROADMAP.md)", 10, 0
msg_badcmd:  db "error: unknown command '", 0
msg_badcmd2: db "' -- run 'astra help'", 10, 0
msg_explain: db ": no such diagnostic code", 10, 0

p_main_ast:   db "main.ast", 0
p_src_main:   db "src\main.ast", 0
p_conf:       db "toolchain.conf", 0
p_build:      db "build", 0
p_slash:      db "\", 0
p_parent:     db "..\", 0

a_build:   db "build"
a_run:     db "run"
a_check:   db "check"
a_clean:   db "clean"
a_version: db "version"
a_help:    db "help"
a_explain: db "explain"
a_tokens:  db "tokens"
a_fmt:     db "fmt"
a_lsp:     db "lsp"
a_test:    db "test"
a_install: db "install"
a_add:     db "add"
a_tree:    db "tree"
a_remove:  db "remove"
a_update:  db "update"
a_lock:    db "lock"
a_list:    db "list"

p_toml:    db "astra.toml", 0
p_cache:   db "build\cache", 0
p_astrac1: db "self\astrac.exe", 0
p_astrac2: db "astrac.exe", 0
p_lsp1:    db "self\astra-lsp.exe", 0
p_lsp2:    db "astra-lsp.exe", 0
msg_noself: db "error: this command is part of the compiler written in Astra, and there is no", 10
        db "       build\self\astrac.exe; make it with: bash tools/bootstrap.sh", 10, 0
msg_nolsp: db "error: there is no build\self\astra-lsp.exe; make it with: bash tools/build_lsp.sh", 10, 0
f_rest:    db "--"
f_cache:   db "--cache"
f_pkgcache: db "--package-cache"
f_help:    db "--help"
f_h:       db "-h"
a_new:     db "new"
opts_plain:                               ; options that only the new form has
        db 6, "--help"
        db 2, "-h"
        db 0
opts_value:
        db 2, "-f"
        db 6, "--file"
        db 2, "-o"
        db 8, "--output"
        db 0
f_debug:   db "--debug"
f_release: db "--release"
f_ultra:   db "--ultra"
f_ir:      db "--ir"
f_ast:     db "--ast"
f_noopt:   db "--no-opt"
msg_ir_tag:  db " (ir backend)", 0
msg_ast_tag: db " (ast backend)", 0
msg_ir_err:  db "error: ir backend: ", 0
msg_ir_at:   db " at line ", 0
msg_ir_col:  db " column ", 0
msg_ir_frame: db "stack frame of a function is too large", 0
msg_ir_bad:  db "internal code generation error", 0
msg_ir_opt:  db "the optimiser produced invalid IR", 0

c_obj:       db ".obj", 0
c_exe:       db ".exe", 0
c_asm:       db ".asm", 0
c_manifest:  db "build\.astra-artifacts.txt", 0
c_lock:      db "build\.astra-lock", 0
msg_locked:  db "error: another astra process is still using build\ (waited 60 s)", 10, 0
; -O1: the default optimises jumps in many passes over the text, 77 s against 1.3 s
; for the 3.4 MB of the compiler written in Astra, for code that is 3 % smaller
c_nasm_g:    db " -O1 -f win64 -g -o ", 0
c_nasm_g0:   db " -O1 -f win64 -o ", 0
c_nasm_tail: db " ", 0
c_link_mid:  db " /NOLOGO /STACK:67108864 /SUBSYSTEM:CONSOLE /ENTRY:astra_entry /NODEFAULTLIB kernel32.lib ", 0
c_space:     db " ", 0
c_out:       db " /OUT:", 0
c_libpath:   db " /LIBPATH:", 0
q:           db 34, 0
NL:          db 10, 0

codes:  dd 1,2,3,100,101,102,103,104,105,106,107,108,109,110,111,112,113,114,115,116,117,118,119,120,121,122,123,124,125,126,127,128,129,130,131,132,200,201,202,203,300,901,902,0

section .text

astra_compiler_entry:
        cld                               ; DF must be clear for every rep movs/stos
        mov     rbp, rsp
        and     rsp, -16
        sub     rsp, 32
        call    ty_init
        call    comp_main
        mov     ecx, eax
        call    ExitProcess

; ---------------------------------------------------------------------------
; out_c(rcx = NUL-terminated)
; ---------------------------------------------------------------------------
out_c:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     [rbp-8], rcx
        mov     rax, rcx
.l:
        cmp     byte [rax], 0
        je      .d
        inc     rax
        jmp     .l
.d:
        mov     rdx, rax
        sub     rdx, [rbp-8]
        mov     rcx, [rbp-8]
        call    diag_write
        leave
        ret

; ---------------------------------------------------------------------------
; putc_out(ecx = byte)
; ---------------------------------------------------------------------------
putc_out:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     [rbp-8], cl
        lea     rcx, [rbp-8]
        mov     rdx, 1
        call    diag_write
        leave
        ret

; ---------------------------------------------------------------------------
; usage_fail(rcx = NUL-terminated message) -- print it and exit 2 (never returns)
; ---------------------------------------------------------------------------
usage_fail:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        call    out_c
        mov     ecx, 2
        call    ExitProcess

; ---------------------------------------------------------------------------
; copy_cstr(rcx = src, rdx = len) -> rax = fname_buf
; ---------------------------------------------------------------------------
copy_cstr:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 64
        mov     [rbp-8], rcx
        mov     [rbp-16], rdx
        lea     rdi, [rel fname_buf]
        mov     rsi, [rbp-8]
        mov     rcx, [rbp-16]
        cmp     rcx, 98000
        ja      .too_long                 ; never open a truncated path
        rep     movsb
        mov     byte [rdi], 0
        lea     rax, [rel fname_buf]
        leave
        ret
.too_long:
        lea     rcx, [rel msg_path_long]
        call    usage_fail

; ---------------------------------------------------------------------------
; arg_text(ecx = index) -> rax = ptr, rdx = len (zero when absent)
; ---------------------------------------------------------------------------
arg_text:
        mov     r10d, ecx
        cmp     r10, [sys_argc]
        jae     .none
        mov     rcx, [sys_argv]
        mov     rax, [rcx+r10*8]
        mov     rcx, [sys_argv_len]
        mov     rdx, [rcx+r10*8]
        ret
.none:
        xor     eax, eax
        xor     edx, edx
        ret

; ---------------------------------------------------------------------------
; arg_is(ecx = index, rdx = literal, r8 = len) -> eax
; ---------------------------------------------------------------------------
arg_is:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 80
        mov     [rbp-8], rdx
        mov     [rbp-16], r8
        mov     [rbp-24], ecx
        call    arg_text
        test    rax, rax
        jz      .no
        cmp     rdx, [rbp-16]
        jne     .no
        mov     rcx, rax
        mov     rdx, [rbp-8]
        mov     r8, [rbp-16]
        call    mem_eq
        leave
        ret
.no:
        xor     eax, eax
        leave
        ret

; ---------------------------------------------------------------------------
; arg_is_flag(ecx = index) -> eax = 1 when it starts with "--"
; ---------------------------------------------------------------------------
arg_is_flag:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        call    arg_text
        test    rax, rax
        jz      .no
        cmp     rdx, 2
        jb      .no
        cmp     byte [rax], '-'
        jne     .no
        cmp     byte [rax+1], '-'
        jne     .no
        mov     eax, 1
        leave
        ret
.no:
        xor     eax, eax
        leave
        ret

; ---------------------------------------------------------------------------
; line_starts(rcx = line, rdx = prefix, r8 = len) -> eax
; ---------------------------------------------------------------------------
line_starts:
        jmp     mem_eq

; ---------------------------------------------------------------------------
; tc_load(rcx = conf path) -> eax = 1/0
; ---------------------------------------------------------------------------
tc_load:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 112
        mov     [rbp-8], rbx
        mov     [rbp-16], r12
        mov     [rbp-24], r13
        mov     [rbp-32], r14
        call    sys_read_file
        test    rax, rax
        jz      .fail
        mov     r12, rax                  ; line start
        mov     r13, rax
        add     r13, rdx                  ; end
        cmp     rdx, 3                    ; skip a UTF-8 byte order mark
        jb      .line
        cmp     word [rax], 0xBBEF
        jne     .line
        cmp     byte [rax+2], 0xBF
        jne     .line
        add     r12, 3
.line:
        cmp     r12, r13
        jae     .done
        mov     r14, r12
.findend:
        cmp     r14, r13
        jae     .haveend
        cmp     byte [r14], 10
        je      .haveend
        cmp     byte [r14], 13
        je      .haveend
        inc     r14
        jmp     .findend
.haveend:
        mov     rcx, r12
        lea     rdx, [rel k_nasm]
        mov     r8d, 5
        call    line_starts
        test    eax, eax
        jz      .t1
        lea     rax, [r12+5]
        mov     [tc_nasm_p], rax
        mov     rcx, r14
        sub     rcx, rax
        mov     [tc_nasm_l], rcx
        jmp     .next
.t1:
        mov     rcx, r12
        lea     rdx, [rel k_link]
        mov     r8d, 5
        call    line_starts
        test    eax, eax
        jz      .t2
        lea     rax, [r12+5]
        mov     [tc_link_p], rax
        mov     rcx, r14
        sub     rcx, rax
        mov     [tc_link_l], rcx
        jmp     .next
.t2:
        mov     rcx, r12
        lea     rdx, [rel k_libs]
        mov     r8d, 5
        call    line_starts
        test    eax, eax
        jz      .t3
        lea     rax, [r12+5]
        mov     [tc_libs_p], rax
        mov     rcx, r14
        sub     rcx, rax
        mov     [tc_libs_l], rcx
        jmp     .next
.t3:
        mov     rcx, r12
        lea     rdx, [rel k_runtime]
        mov     r8d, 8
        call    line_starts
        test    eax, eax
        jz      .next
        lea     rax, [r12+8]
        mov     [tc_runtime_p], rax
        mov     rcx, r14
        sub     rcx, rax
        mov     [tc_runtime_l], rcx
.next:
        mov     r12, r14
        cmp     r12, r13
        jae     .done
        inc     r12
        jmp     .line
.done:
        cmp     qword [tc_nasm_l], 0
        je      .fail
        cmp     qword [tc_link_l], 0
        je      .fail
        mov     eax, 1
        jmp     .out
.fail:
        xor     eax, eax
.out:
        mov     rbx, [rbp-8]
        mov     r12, [rbp-16]
        mov     r13, [rbp-24]
        mov     r14, [rbp-32]
        leave
        ret

section .rdata
k_nasm:    db "nasm="
k_link:    db "link="
k_libs:    db "libs="
k_runtime: db "runtime="
section .text

; ---------------------------------------------------------------------------
; find_default_source() -> rax = path, rdx = len (0 when missing)
; ---------------------------------------------------------------------------
find_default_source:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        lea     rcx, [rel p_main_ast]
        call    sys_file_exists
        test    eax, eax
        jz      .alt
        lea     rax, [rel p_main_ast]
        mov     rdx, 8
        leave
        ret
.alt:
        lea     rcx, [rel p_src_main]
        call    sys_file_exists
        test    eax, eax
        jz      .none
        lea     rax, [rel p_src_main]
        mov     rdx, 11
        leave
        ret
.none:
        xor     eax, eax
        xor     edx, edx
        leave
        ret

; ---------------------------------------------------------------------------
; derive_mid() -- mid_base from out_base. NASM opens only names of the ANSI code page, and
; the linker only full paths of 259 characters, so a name outside ASCII, or too long where
; build\ is, becomes its first letters, `~` and a hash
; ---------------------------------------------------------------------------
derive_mid:
        push    rbx
        sub     rsp, 32
        call    sb_reset
        lea     rcx, [rel p_build]
        call    sb_cstr
        lea     rcx, [rel p_slash]
        call    sb_cstr
        lea     rcx, [rel out_base]
        call    sb_cstr
        lea     rcx, [rel c_owner]
        call    sb_cstr
        mov     rcx, [sb_ptr]
        call    uc_path
        xor     ebx, ebx
        cmp     rax, [sb_ptr]
        setne   bl
        mov     [mid_exe], rbx
        lea     rcx, [rel out_base]
        lea     rdx, [rel mid_base]
        xor     r8d, r8d
        xor     r9d, r9d                  ; bits of all the bytes
.copy:
        mov     al, [rcx+r8]
        mov     [rdx+r8], al
        or      r9b, al
        inc     r8d
        test    al, al
        jnz     .copy
        test    ebx, ebx
        jnz     .other
        test    r9b, r9b
        jns     .done
.other:
        mov     r10, 0xCBF29CE484222325   ; FNV-1a
        mov     r11, 0x100000001B3
        xor     r8d, r8d
.hash:
        movzx   eax, byte [rcx+r8]
        test    al, al
        jz      .hashed
        xor     r10, rax
        imul    r10, r11
        cmp     r8d, 40
        jae     .next
        test    al, al
        jns     .next
        mov     byte [rdx+r8], '_'
.next:
        inc     r8d
        jmp     .hash
.hashed:
        mov     eax, 40
        cmp     r8d, eax
        cmova   r8d, eax
        add     rdx, r8
        mov     byte [rdx], '~'
        mov     ecx, 16
.digit:
        rol     r10, 4
        mov     eax, r10d
        and     eax, 15
        add     al, '0'
        cmp     al, '9'
        jbe     .put
        add     al, 'a'-'9'-1
.put:
        inc     rdx
        mov     [rdx], al
        dec     ecx
        jnz     .digit
        mov     byte [rdx+1], 0
.done:
        add     rsp, 32
        pop     rbx
        ret

; ---------------------------------------------------------------------------
; derive_base(rcx = path, rdx = len) -- fills out_base and mid_base
; ---------------------------------------------------------------------------
derive_base:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 96
        mov     [rbp-8], rcx
        mov     [rbp-16], rdx
        xor     r8, r8                    ; start index after last separator
        xor     r9, r9
.scan:
        cmp     r9, [rbp-16]
        jae     .copy
        mov     rsi, [rbp-8]
        movzx   eax, byte [rsi+r9]
        cmp     al, '\'
        je      .sep
        cmp     al, '/'
        jne     .cont
.sep:
        lea     r8, [r9+1]
.cont:
        inc     r9
        jmp     .scan
.copy:
        mov     rsi, [rbp-8]
        add     rsi, r8
        mov     rcx, [rbp-16]
        sub     rcx, r8
        ; The file name must be <base>.ast (any letter case, as Windows matches
        ; files). Anything else is rejected: `x` and `x.ast` would otherwise
        ; both build build\x.exe.
        cmp     rcx, 5
        jb      .not_ast
        cmp     byte [rsi+rcx-4], '.'
        jne     .not_ast
        mov     eax, [rsi+rcx-4]
        or      eax, 0x20202000           ; fold the three letters to lower case
        cmp     eax, 0x7473612E           ; ".ast"
        jne     .not_ast
        sub     rcx, 4
        cmp     rcx, BASE_MAX             ; never truncate: distinct sources
        ja      .too_long                 ; must not share an output
        lea     rdi, [rel out_base]
        xor     r10, r10
.cl:
        cmp     r10, rcx
        jae     .cld
        mov     al, [rsi+r10]
        mov     [rdi+r10], al
        inc     r10
        jmp     .cl
.cld:
        mov     byte [rdi+r10], 0
        call    derive_mid
        leave
        ret
.not_ast:
        lea     rcx, [rel msg_not_ast]
        call    usage_fail
.too_long:
        lea     rcx, [rel msg_name_long]
        call    usage_fail

; ---------------------------------------------------------------------------
; analyze(rcx = path, rdx = len) -> eax = error count
; ---------------------------------------------------------------------------
analyze:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 96
        mov     [rbp-8], rcx
        mov     [rbp-16], rdx
        call    copy_cstr
        mov     [dg_filename], rax
        mov     rcx, rax
        call    sys_read_file
        test    rax, rax
        jz      .noread
        mov     [src_ptr], rax
        mov     [src_len], rdx
        call    diag_reset
        mov     rcx, [dg_filename]
        mov     rdx, [src_ptr]
        mov     r8, [src_len]
        call    mod_load_program
        cmp     qword [dg_count], 0
        jne     .fail
        call    parse_program
        cmp     qword [dg_count], 0
        jne     .fail
        mov     rcx, [ps_prog]
        call    sema_run
        cmp     qword [dg_count], 0
        jne     .fail
        xor     eax, eax
        leave
        ret
.fail:
        call    diag_summary
        mov     rax, [dg_count]
        test    rax, rax
        jnz     .ret
        mov     eax, 1
.ret:
        leave
        ret
.noread:
        lea     rcx, [rel msg_noread]
        call    out_c
        mov     rcx, [dg_filename]
        call    out_c
        lea     rcx, [rel NL]
        call    out_c
        mov     eax, 1
        leave
        ret

; ---------------------------------------------------------------------------
; path_build_asm() -- sb = "build\<base>.asm"
; ---------------------------------------------------------------------------
path_build_asm:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        call    sb_reset
        lea     rcx, [rel p_build]
        call    sb_cstr
        lea     rcx, [rel p_slash]
        call    sb_cstr
        lea     rcx, [rel mid_base]
        call    sb_cstr
        lea     rcx, [rel c_asm]
        call    sb_cstr
        leave
        ret

; ---------------------------------------------------------------------------
; path_build_asm_b2() -- b2 = "build\<base>.asm"
; ---------------------------------------------------------------------------
path_build_asm_b2:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        call    b2_reset
        lea     rcx, [rel p_build]
        call    b2_cstr
        lea     rcx, [rel p_slash]
        call    b2_cstr
        lea     rcx, [rel mid_base]
        call    b2_cstr
        lea     rcx, [rel c_asm]
        call    b2_cstr
        leave
        ret

; ---------------------------------------------------------------------------
; folder_is_ascii() -> eax = 1 when the full path of build\ is
; ---------------------------------------------------------------------------
folder_is_ascii:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 32
        lea     rcx, [rel p_build]
        lea     rdx, [rel full_buf]
        call    uc_full
        test    eax, eax
        jz      .no
        lea     rcx, [rel full_buf]
.byte:
        mov     al, [rcx]
        test    al, al
        js      .no
        inc     rcx
        test    al, al
        jnz     .byte
        mov     eax, 1
        leave
        ret
.no:
        xor     eax, eax
        leave
        ret

; ---------------------------------------------------------------------------
; nasm_cmd()
; ---------------------------------------------------------------------------
nasm_cmd:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 64
        call    path_build_asm_b2         ; b2 = asm path
        mov     rax, [b2_ptr]
        mov     [rbp-8], rax
        mov     rax, [b2_len]
        mov     [rbp-16], rax
        call    sb_reset
        lea     rcx, [rel q]
        call    sb_cstr
        mov     rcx, [tc_nasm_p]
        mov     rdx, [tc_nasm_l]
        call    sb_puts
        lea     rcx, [rel q]
        call    sb_cstr
        mov     rax, [build_mode]
        test    rax, rax
        jnz     .release
        ; nasm -g is superlinear in the size of one function (15 s for 2.6 MB of
        ; IR-backend text, 1 s without it), and the text has no source lines to
        ; map back to: big IR output is assembled without debug information
        cmp     qword [ir_text_len], IR_DEBUG_TEXT_MAX
        ja      .release
        ; with -g NASM opens the file once more, by its full path, and cannot when a folder
        ; has a name outside the ANSI code page
        call    folder_is_ascii
        test    eax, eax
        jz      .release
        lea     rcx, [rel c_nasm_g]
        call    sb_cstr
        jmp     .paths
.release:
        lea     rcx, [rel c_nasm_g0]
        call    sb_cstr
.paths:
        ; output object (quoted: the source name may contain spaces)
        lea     rcx, [rel q]
        call    sb_cstr
        lea     rcx, [rel p_build]
        call    sb_cstr
        lea     rcx, [rel p_slash]
        call    sb_cstr
        lea     rcx, [rel mid_base]
        call    sb_cstr
        lea     rcx, [rel c_obj]
        call    sb_cstr
        lea     rcx, [rel q]
        call    sb_cstr
        lea     rcx, [rel c_nasm_tail]
        call    sb_cstr
        ; input asm (quoted, absolute-ish path already)
        lea     rcx, [rel q]
        call    sb_cstr
        mov     rcx, [rbp-8]
        mov     rdx, [rbp-16]
        call    sb_puts
        lea     rcx, [rel q]
        call    sb_cstr
        leave
        ret

; ---------------------------------------------------------------------------
; runtime_path() -- resolve the runtime object into b2:
;   <selfdir><runtime>  or  <selfdir>..\<runtime>
; ---------------------------------------------------------------------------
runtime_path:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 64
        call    b2_reset
        mov     rcx, [selfdir]
        call    b2_cstr
        mov     rcx, [tc_runtime_p]
        mov     rdx, [tc_runtime_l]
        call    b2_puts
        mov     rcx, [b2_ptr]
        call    sys_file_exists
        test    eax, eax
        jnz     .done
        call    b2_reset
        mov     rcx, [selfdir]
        call    b2_cstr
        lea     rcx, [rel p_parent]
        call    b2_cstr
        mov     rcx, [tc_runtime_p]
        mov     rdx, [tc_runtime_l]
        call    b2_puts
.done:
        leave
        ret

; ---------------------------------------------------------------------------
; link_cmd()
; ---------------------------------------------------------------------------
link_cmd:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 112
        mov     [rbp-8], r12
        mov     [rbp-16], r13
        mov     [rbp-24], r14
        call    sb_reset
        lea     rcx, [rel q]
        call    sb_cstr
        mov     rcx, [tc_link_p]
        mov     rdx, [tc_link_l]
        call    sb_puts
        lea     rcx, [rel q]
        call    sb_cstr
        lea     rcx, [rel c_link_mid]
        call    sb_cstr
        ; runtime object (resolved)
        call    runtime_path
        lea     rcx, [rel q]
        call    sb_cstr
        mov     rcx, [b2_ptr]
        mov     rdx, [b2_len]
        call    sb_puts
        lea     rcx, [rel q]
        call    sb_cstr
        ; generated object
        lea     rcx, [rel c_space]
        call    sb_cstr
        lea     rcx, [rel q]
        call    sb_cstr
        lea     rcx, [rel p_build]
        call    sb_cstr
        lea     rcx, [rel p_slash]
        call    sb_cstr
        lea     rcx, [rel mid_base]
        call    sb_cstr
        lea     rcx, [rel c_obj]
        call    sb_cstr
        lea     rcx, [rel q]
        call    sb_cstr
        ; /OUT:"build\<base>.exe"
        lea     rcx, [rel c_out]
        call    sb_cstr
        lea     rcx, [rel q]
        call    sb_cstr
        lea     rcx, [rel p_build]
        call    sb_cstr
        lea     rcx, [rel p_slash]
        call    sb_cstr
        lea     rcx, [rel out_base]
        lea     rax, [rel mid_base]
        cmp     qword [mid_exe], 0
        cmovne  rcx, rax                  ; renamed after the link
        call    sb_cstr
        lea     rcx, [rel c_exe]
        call    sb_cstr
        lea     rcx, [rel q]
        call    sb_cstr
        ; remember the exe path for `astra run`
        lea     rdi, [rel exe_path]
        lea     rsi, [rel p_build]
        mov     rcx, 5
        rep     movsb
        lea     rsi, [rel p_slash]
        mov     rcx, 1
        rep     movsb
        lea     rsi, [rel out_base]
.cp:
        mov     al, [rsi]
        mov     [rdi], al
        test    al, al
        jz      .cpd
        inc     rsi
        inc     rdi
        jmp     .cp
.cpd:
        lea     rsi, [rel c_exe]
        mov     rcx, 4
        rep     movsb
        mov     byte [rdi], 0
        ; /LIBPATH entries
        mov     r12, [tc_libs_p]
        mov     r13, [tc_libs_l]
        test    r12, r12
        jz      .done
        add     r13, r12
.split:
        cmp     r12, r13
        jae     .done
        lea     rcx, [rel c_libpath]
        call    sb_cstr
        lea     rcx, [rel q]
        call    sb_cstr
        mov     r14, r12
.findend:
        cmp     r14, r13
        jae     .emit
        cmp     byte [r14], ';'
        je      .emit
        inc     r14
        jmp     .findend
.emit:
        mov     rcx, r12
        mov     rdx, r14
        sub     rdx, r12
        call    sb_puts
        lea     rcx, [rel q]
        call    sb_cstr
        mov     r12, r14
        cmp     r12, r13
        jae     .done
        inc     r12
        jmp     .split
.done:
        mov     r12, [rbp-8]
        mov     r13, [rbp-16]
        mov     r14, [rbp-24]
        leave
        ret

; ---------------------------------------------------------------------------
; manifest_has(rcx = line, rdx = len) -> eax = 1 when sb already holds that line
; ---------------------------------------------------------------------------
manifest_has:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 80
        mov     [rbp-8], rcx
        mov     [rbp-16], rdx
        mov     rax, [sb_ptr]
        mov     [rbp-24], rax             ; start of the current line
        add     rax, [sb_len]
        mov     [rbp-32], rax             ; end of the text
.line:
        mov     rax, [rbp-24]
        cmp     rax, [rbp-32]
        jae     .no
.find:                                    ; every line in sb ends with LF
        cmp     byte [rax], 10
        je      .have
        inc     rax
        jmp     .find
.have:
        mov     [rbp-40], rax
        sub     rax, [rbp-24]
        cmp     rax, [rbp-16]
        jne     .next
        mov     rcx, [rbp-24]
        mov     rdx, [rbp-8]
        mov     r8, [rbp-16]
        call    mem_eq
        test    eax, eax
        jnz     .out
.next:
        mov     rax, [rbp-40]
        inc     rax
        mov     [rbp-24], rax
        jmp     .line
.no:
        xor     eax, eax
.out:
        leave
        ret

; ---------------------------------------------------------------------------
; manifest_line(rcx = line, rdx = len) -- append to sb unless empty or present
; ---------------------------------------------------------------------------
manifest_line:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     [rbp-8], rcx
        mov     [rbp-16], rdx
        test    rdx, rdx
        jz      .done
        call    manifest_has
        test    eax, eax
        jnz     .done
        mov     rcx, [rbp-8]
        mov     rdx, [rbp-16]
        call    sb_puts
        lea     rcx, [rel NL]
        call    sb_cstr
.done:
        leave
        ret

; ---------------------------------------------------------------------------
; manifest_output(rcx = extension) -- record "build\<base><extension>"
; ---------------------------------------------------------------------------
manifest_output:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     [rbp-8], rcx
        call    b2_reset
        lea     rcx, [rel p_build]
        call    b2_cstr
        lea     rcx, [rel p_slash]
        call    b2_cstr
        lea     rcx, [rel mid_base]
        lea     rax, [rel c_exe]
        cmp     [rbp-8], rax
        jne     .base
        lea     rcx, [rel out_base]
.base:
        call    b2_cstr
        mov     rcx, [rbp-8]
        call    b2_cstr
        mov     rcx, [b2_ptr]
        mov     rdx, [b2_len]
        call    manifest_line
        leave
        ret

; ---------------------------------------------------------------------------
; manifest_add() -- merge this build's artifacts into build\.astra-artifacts.txt
;   Lines are written once each, LF-terminated.
; ---------------------------------------------------------------------------
manifest_add:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 96
        call    sb_reset
        ; keep the previous manifest entries (if any)
        lea     rcx, [rel c_manifest]
        call    sys_read_file
        test    rax, rax
        jz      .new
        mov     [rbp-8], rax              ; line start
        add     rdx, rax
        mov     [rbp-16], rdx             ; end
.old:
        mov     rax, [rbp-8]
        cmp     rax, [rbp-16]
        jae     .new
.find:
        cmp     rax, [rbp-16]
        jae     .have
        cmp     byte [rax], 10
        je      .have
        inc     rax
        jmp     .find
.have:
        mov     [rbp-24], rax
        mov     rdx, rax
        mov     rcx, [rbp-8]
        sub     rdx, rcx
        jz      .next
        cmp     byte [rcx+rdx-1], 13      ; CRLF checkout of the manifest
        jne     .keep
        dec     rdx
        jz      .next
.keep:
        ; a list of ours has no line twice; comparing each with all made a build in a
        ; folder with thousands of outputs take seconds
        call    sb_puts
        lea     rcx, [rel NL]
        call    sb_cstr
.next:
        mov     rax, [rbp-24]
        inc     rax
        mov     [rbp-8], rax
        jmp     .old
.new:
        lea     rcx, [rel c_asm]
        call    manifest_output
        lea     rcx, [rel c_obj]
        call    manifest_output
        lea     rcx, [rel c_exe]
        call    manifest_output
        lea     rcx, [rel c_manifest]
        mov     rdx, [sb_ptr]
        mov     r8, [sb_len]
        call    sys_write_file
        leave
        ret

; ---------------------------------------------------------------------------
; owner_check(rcx = path, rdx = len) -> eax = 0 to go on, 2 to refuse
;   build\<base>.owner holds the full path of the source that produced
;   build\<base>.exe. A different source may take the name over only when that
;   file is gone. A record that is empty or not an absolute path is ignored.
;   Fills owner_path and owner_full for owner_record. Writes nothing.
; ---------------------------------------------------------------------------
owner_check:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 80
        call    copy_cstr
        mov     rcx, rax
        lea     rdx, [rel owner_full]
        call    uc_full
        test    eax, eax
        jz      .too_long
        call    sb_reset
        lea     rcx, [rel p_build]
        call    sb_cstr
        lea     rcx, [rel p_slash]
        call    sb_cstr
        lea     rcx, [rel out_base]
        call    sb_cstr
        lea     rcx, [rel c_owner]
        call    sb_cstr
        mov     rsi, [sb_ptr]
        lea     rdi, [rel owner_path]
        mov     rcx, [sb_len]
        inc     rcx                       ; with the NUL; out_base bounds it
        rep     movsb
        lea     rcx, [rel owner_path]
        call    sys_read_file
        test    rax, rax
        jz      .free
        mov     [rbp-8], rax              ; the record: its first line
        xor     edx, edx
.line:
        cmp     byte [rax+rdx], 0
        je      .cut
        cmp     byte [rax+rdx], 13
        je      .cut
        cmp     byte [rax+rdx], 10
        je      .cut
        inc     rdx
        jmp     .line
.cut:
        mov     byte [rax+rdx], 0
        cmp     rdx, 3
        jb      .free
        cmp     rdx, OWNER_MAX
        jae     .free
        cmp     byte [rax+1], ':'         ; X:\...
        je      .absolute
        cmp     word [rax], 0x5C5C        ; \\server\...
        jne     .free
.absolute:
        mov     rcx, rax
        lea     rdx, [rel owner_full]
        call    lstrcmpiA                 ; file names ignore letter case
        test    eax, eax
        jz      .free
        mov     rcx, [rbp-8]
        call    uc_winpath
        call    GetFileAttributesA
        cmp     eax, -1
        je      .free
        test    eax, 0x10                 ; a directory is not a source
        jnz     .free
        lea     rcx, [rel msg_own1]
        call    out_c
        lea     rcx, [rel out_base]
        call    out_c
        lea     rcx, [rel msg_own2]
        call    out_c
        mov     rcx, [rbp-8]
        call    out_c
        lea     rcx, [rel msg_own3]
        call    out_c
        lea     rcx, [rel owner_full]
        call    out_c
        lea     rcx, [rel msg_own4]
        call    out_c
        lea     rcx, [rel out_base]
        call    out_c
        lea     rcx, [rel msg_own5]
        call    out_c
        mov     eax, 2
        leave
        ret
.free:
        xor     eax, eax
        leave
        ret
.too_long:
        lea     rcx, [rel msg_path_win]
        call    usage_fail

; ---------------------------------------------------------------------------
; owner_record() -- after a successful link, write owner_full to owner_path
; ---------------------------------------------------------------------------
owner_record:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        lea     rdx, [rel owner_full]
        xor     r8d, r8d
.len:
        cmp     byte [rdx+r8], 0
        je      .write
        inc     r8
        jmp     .len
.write:
        lea     rcx, [rel owner_path]
        call    sys_write_file
        test    eax, eax
        jnz     .done
        lea     rcx, [rel msg_own_nowrite]
        lea     rdx, [rel owner_path]
        call    say_entry
.done:
        leave
        ret

; ---------------------------------------------------------------------------
; build(rcx = path, rdx = len) -> eax = exit code
; ---------------------------------------------------------------------------
build:
        push    rbp                       ; the lock ends with the build, so
        mov     rbp, rsp                  ; that `run` does not hold it
        sub     rsp, 48
        mov     qword [build_lock], 0
        call    build_steps
        mov     [rbp-8], eax
        mov     rcx, [build_lock]
        test    rcx, rcx
        jz      .unlocked
        call    CloseHandle
.unlocked:
        mov     eax, [rbp-8]
        leave
        ret

build_steps:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 128
        mov     [rbp-8], rcx
        mov     [rbp-16], rdx
        call    derive_base
        mov     rcx, [rbp-8]
        mov     rdx, [rbp-16]
        call    owner_check               ; before anything is written
        test    eax, eax
        jnz     .refused
        mov     rcx, [rbp-8]
        mov     rdx, [rbp-16]
        call    analyze
        test    eax, eax
        jnz     .compile_error
        lea     rcx, [rel p_build]
        call    sys_mkdir
        test    eax, eax
        jz      .mkdir_fail
        ; One build at a time writes to build\: the files are named after the
        ; source alone and the manifest is rewritten whole.
        lea     rcx, [rel c_lock]
        call    sys_lock
        cmp     rax, -1
        je      .locked_out
        mov     [build_lock], rax
        mov     rcx, [rbp-8]              ; again: another build may have taken
        mov     rdx, [rbp-16]             ; the name while this one compiled
        call    owner_check
        test    eax, eax
        jnz     .refused
        cmp     qword [use_ir], 0
        je      .ast_backend
        ; a failed IR build leaves no executable, whichever built the old one
        call    link_cmd                  ; sets exe_path
        lea     rcx, [rel exe_path]
        call    sys_remove_wait
        test    eax, eax
        jz      .exe_busy
        call    ir_codegen
        test    eax, eax
        jnz     .compile_error
        jmp     .generated
.ast_backend:
        mov     rcx, [ps_prog]
        call    codegen_run
.generated:
        ; generated source is in sb -- keep it
        mov     rax, [sb_ptr]
        mov     [rbp-24], rax
        mov     rax, [sb_len]
        mov     [rbp-32], rax
        call    path_build_asm_b2
        ; The .asm and .obj of an earlier build may be held for a moment too (see
        ; sys_remove_wait): NASM and the write below would fail. Wait for both
        ; names; if one stays taken, the step that needs it reports the error.
        mov     rcx, [b2_ptr]
        call    sys_remove_wait
        mov     rcx, [b2_ptr]
        call    .to_ext
        mov     dword [rax-3], 'obj'      ; the fourth byte is the terminator
        mov     rcx, [b2_ptr]
        call    sys_remove_wait
        mov     rcx, [b2_ptr]
        call    .to_ext
        mov     dword [rax-3], 'asm'
        mov     rcx, [b2_ptr]
        mov     rdx, [rbp-24]
        mov     r8, [rbp-32]
        call    sys_write_file
        test    eax, eax
        jz      .nasm_fail
        ; NASM
        call    nasm_cmd
        mov     rcx, [sb_ptr]
        call    sys_run
        test    eax, eax
        jnz     .nasm_fail
        ; link
        call    link_cmd                  ; also sets exe_path
        ; The old executable goes first: one that just ran may still be held for a
        ; moment, and the linker then fails with LNK1104. From here on a failed
        ; build leaves no executable (owner_check has already had its say).
        lea     rcx, [rel exe_path]
        call    sys_remove_wait
        test    eax, eax
        jz      .exe_busy
        mov     rcx, [sb_ptr]
        call    sys_run
        test    eax, eax
        jnz     .link_fail
        cmp     qword [mid_exe], 0
        je      .named
        call    sb_reset
        lea     rcx, [rel p_build]
        call    sb_cstr
        lea     rcx, [rel p_slash]
        call    sb_cstr
        lea     rcx, [rel mid_base]
        call    sb_cstr
        lea     rcx, [rel c_exe]
        call    sb_cstr
        lea     rcx, [rel exe_path]
        call    uc_path
        mov     rcx, [sb_ptr]
        mov     rdx, rax
        mov     r8d, 1                    ; replace
        call    MoveFileExA
        test    eax, eax
        jz      .link_fail
.named:
        call    manifest_add
        call    owner_record
        lea     rcx, [rel msg_built]
        call    out_c
        lea     rcx, [rel exe_path]
        call    out_c
        cmp     qword [use_ir], 0
        je      .ast_tag
        lea     rcx, [rel msg_ir_tag]
        call    out_c
        jmp     .untagged
.ast_tag:
        lea     rcx, [rel msg_ast_tag]
        call    out_c
.untagged:
        lea     rcx, [rel NL]
        call    out_c
        xor     eax, eax
        leave
        ret
.to_ext:                                  ; rcx = path -> rax = its terminator
        mov     rax, rcx
.to_ext_next:
        cmp     byte [rax], 0
        je      .to_ext_done
        inc     rax
        jmp     .to_ext_next
.to_ext_done:
        ret
.mkdir_fail:
        lea     rcx, [rel msg_nobuild]
        call    out_c
        mov     eax, 3
        leave
        ret
.nasm_fail:
        lea     rcx, [rel msg_nonasm]
        call    out_c
        mov     eax, 3
        leave
        ret
.link_fail:
        lea     rcx, [rel msg_nolink]
        call    out_c
        mov     eax, 3
        leave
        ret
.exe_busy:
        lea     rcx, [rel msg_busy1]
        call    out_c
        lea     rcx, [rel exe_path]
        call    out_c
        lea     rcx, [rel msg_busy2]
        call    out_c
        mov     eax, 3
        leave
        ret
.locked_out:
        lea     rcx, [rel msg_locked]
        call    out_c
        mov     eax, 3
        leave
        ret
.compile_error:
        mov     eax, 1
        leave
        ret
.refused:
        leave                             ; eax = 2 from owner_check
        ret

; ---------------------------------------------------------------------------
; ir_codegen() -- lower ps_prog to IR, validate it and emit NASM text into sb
; -> eax = 0, or 1 after printing why. There is no fallback to the other
; backend.
; ---------------------------------------------------------------------------
ir_codegen:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     rcx, [ps_prog]
        call    irl_lower                 ; verifies what it built
        test    eax, eax
        jz      .lowered
        mov     ecx, eax
        call    irl_error_name
        mov     [rbp-8], rax
        mov     eax, [irl_err_line]
        mov     [rbp-16], rax
        mov     eax, [irl_err_col]
        mov     [rbp-24], rax
        jmp     .report
.lowered:
        mov     ecx, 1
        cmp     qword [ir_opt], 0
        jne     .optimise
        xor     ecx, ecx
.optimise:
        call    iropt_module
        call    ir_verify                 ; what the optimiser leaves must pass again
        test    eax, eax
        jz      .verified
        lea     rcx, [rel msg_ir_opt]
        mov     [rbp-8], rcx
        mov     qword [rbp-16], 0
        mov     qword [rbp-24], 0
        jmp     .report
.verified:
        xor     ecx, ecx
        call    irgen_run
        mov     rdx, [sb_len]
        mov     [ir_text_len], rdx        ; nasm_cmd decides on debug info by size
        test    eax, eax
        jz      .done
        lea     rcx, [rel msg_ir_frame]
        cmp     eax, 1
        je      .named
        lea     rcx, [rel msg_ir_bad]
.named:
        mov     [rbp-8], rcx
        mov     eax, [irgen_line]
        mov     [rbp-16], rax
        mov     eax, [irgen_col]
        mov     [rbp-24], rax
.report:
        lea     rcx, [rel msg_ir_err]
        call    out_c
        mov     rcx, [rbp-8]
        call    out_c
        lea     rcx, [rel msg_ir_at]
        call    out_c
        call    sb_reset
        mov     rcx, [rbp-16]
        call    sb_i64
        lea     rcx, [rel msg_ir_col]
        call    sb_cstr
        mov     rcx, [rbp-24]
        call    sb_i64
        mov     rcx, [sb_ptr]
        mov     rdx, [sb_len]
        call    diag_write
        lea     rcx, [rel NL]
        call    out_c
        mov     eax, 1
.done:
        leave
        ret

; ---------------------------------------------------------------------------
; artifact_ok(rcx = NUL-terminated entry) -> eax = 1 only for a name directly
; inside build\: "build\<name>" with no further separator, no ':' and a <name>
; that is not made of dots and spaces alone (so not "." or "..").
; ---------------------------------------------------------------------------
artifact_ok:
        mov     eax, [rcx]                ; stops at a NUL: the compare fails first
        or      eax, 0x20202020
        cmp     eax, 0x6C697562           ; "buil"
        jne     .no
        mov     al, [rcx+4]
        or      al, 0x20
        cmp     al, 'd'
        jne     .no
        cmp     byte [rcx+5], '\'
        je      .name
        cmp     byte [rcx+5], '/'
        jne     .no
.name:
        add     rcx, 6
        xor     edx, edx                  ; 1 once a real name byte is seen
.l:
        mov     al, [rcx]
        test    al, al
        jz      .end
        cmp     al, '\'
        je      .no
        cmp     al, '/'
        je      .no
        cmp     al, ':'
        je      .no
        cmp     al, '.'
        je      .next
        cmp     al, ' '
        je      .next
        mov     edx, 1
.next:
        inc     rcx
        jmp     .l
.end:
        mov     eax, edx
        ret
.no:
        xor     eax, eax
        ret

; ---------------------------------------------------------------------------
; owner_delete(rcx = artifact entry) -> eax = 0 when "<name>.owner" of a
; "<name>.exe" entry could not be deleted (rdx then points to its path)
; ---------------------------------------------------------------------------
owner_delete:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     [rbp-8], rcx
        xor     edx, edx
.len:
        cmp     byte [rcx+rdx], 0
        je      .have
        inc     rdx
        jmp     .len
.have:
        cmp     rdx, 4                    ; artifact_ok guarantees 7 or more
        jb      .ok
        mov     eax, [rcx+rdx-4]
        or      eax, 0x20202000
        cmp     eax, 0x6578652E           ; ".exe"
        jne     .ok
        sub     rdx, 4
        mov     [rbp-16], rdx
        call    b2_reset
        mov     rcx, [rbp-8]
        mov     rdx, [rbp-16]
        call    b2_puts
        lea     rcx, [rel c_owner]
        call    b2_cstr
        mov     rcx, [b2_ptr]
        call    sys_delete
        mov     rdx, [b2_ptr]
        leave
        ret
.ok:
        mov     eax, 1
        leave
        ret

; ---------------------------------------------------------------------------
; say_entry(rcx = prefix, rdx = entry) -- print "<prefix><entry>\n"
; ---------------------------------------------------------------------------
say_entry:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     [rbp-8], rdx
        call    out_c
        mov     rcx, [rbp-8]
        call    out_c
        lea     rcx, [rel NL]
        call    out_c
        leave
        ret

; ---------------------------------------------------------------------------
; cmd_clean() -> eax = 0, or 1 when something could not be deleted
;   Only direct children of build\ are ever deleted; other entries are skipped
;   with a warning. The manifest is kept if any deletion failed.
; ---------------------------------------------------------------------------
cmd_clean:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 96
        lea     rcx, [rel c_lock]         ; not while a build is writing
        call    sys_lock                  ; (held until the process exits or
        cmp     rax, -1                   ; the caller closes it)
        je      .locked_out
        mov     [build_lock], rax
        lea     rcx, [rel c_manifest]
        call    sys_read_file
        test    rax, rax
        jz      .nothing
        mov     [rbp-8], rax              ; line start
        add     rdx, rax
        mov     [rbp-16], rdx             ; end
        mov     qword [rbp-32], 0         ; a deletion failed
.line:
        mov     rax, [rbp-8]
        cmp     rax, [rbp-16]
        jae     .after
.find:
        cmp     rax, [rbp-16]
        jae     .end
        cmp     byte [rax], 10
        je      .end
        inc     rax
        jmp     .find
.end:
        mov     byte [rax], 0
        lea     rcx, [rax+1]
        xchg    rcx, [rbp-8]              ; rcx = this line, [rbp-8] = the next
        mov     [rbp-24], rcx
        cmp     rax, rcx
        je      .line
        cmp     byte [rax-1], 13          ; CRLF manifest
        jne     .check
        mov     byte [rax-1], 0
.check:
        cmp     byte [rcx], 0
        je      .line
        call    artifact_ok
        test    eax, eax
        jz      .skip
        mov     rcx, [rbp-24]
        call    sys_delete
        test    eax, eax
        jz      .undeleted
        mov     rcx, [rbp-24]
        call    owner_delete
        test    eax, eax
        jnz     .line
        mov     [rbp-24], rdx             ; name the owner record instead
.undeleted:
        mov     qword [rbp-32], 1
        lea     rcx, [rel msg_nodelete]
        mov     rdx, [rbp-24]
        call    say_entry
        jmp     .line
.skip:
        lea     rcx, [rel msg_skipped]
        mov     rdx, [rbp-24]
        call    say_entry
        jmp     .line
.after:
        cmp     qword [rbp-32], 0
        jne     .failed
        lea     rcx, [rel c_manifest]
        call    sys_delete
        test    eax, eax
        jnz     .ok
        lea     rcx, [rel msg_nodelete]
        lea     rdx, [rel c_manifest]
        call    say_entry
.failed:
        lea     rcx, [rel msg_partial]
        call    out_c
        mov     eax, 1
        leave
        ret
.ok:
        lea     rcx, [rel msg_clean]
        call    out_c
        xor     eax, eax
        leave
        ret
.locked_out:
        lea     rcx, [rel msg_locked]
        call    out_c
        mov     eax, 3
        leave
        ret
.nothing:
        lea     rcx, [rel msg_noclean]
        call    out_c
        xor     eax, eax
        leave
        ret

; ---------------------------------------------------------------------------
; cmd_explain(rcx = code text, rdx = len)
; ---------------------------------------------------------------------------
cmd_explain:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 96
        mov     [rbp-8], rcx
        mov     [rbp-16], rdx
        lea     rbx, [rel codes]
.scan:
        mov     ecx, [rbx]
        test    ecx, ecx
        jz      .none
        call    diag_lookup
        test    rax, rax
        jz      .next
        mov     [rbp-24], rax
        ; the whole code must match, not a prefix of it
        mov     rcx, [rax+8]
        xor     edx, edx
.len:
        cmp     byte [rcx+rdx], 0
        je      .len_done
        inc     rdx
        jmp     .len
.len_done:
        cmp     rdx, [rbp-16]
        jne     .next
        mov     rdx, [rbp-8]
        mov     r8, [rbp-16]
        call    mem_eq
        test    eax, eax
        jz      .next
        mov     rax, [rbp-24]
        mov     rcx, [rax+8]
        call    out_c
        lea     rcx, [rel k_colon]
        call    out_c
        mov     rax, [rbp-24]
        mov     rcx, [rax+16]
        call    out_c
        lea     rcx, [rel NL]
        call    out_c
        xor     eax, eax
        leave
        ret
.next:
        add     rbx, 4
        jmp     .scan
.none:
        mov     rcx, [rbp-8]
        mov     rdx, [rbp-16]
        call    diag_write
        lea     rcx, [rel msg_explain]
        call    out_c
        mov     eax, 2
        leave
        ret

section .rdata
k_colon: db ": ", 0
section .text

; ---------------------------------------------------------------------------
; print_num(ecx = unsigned)
; ---------------------------------------------------------------------------
print_num:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     [rbp-8], ecx
        lea     rdi, [rbp-32+16]
        mov     eax, [rbp-8]
        mov     ecx, 10
.d:
        xor     edx, edx
        div     ecx
        add     dl, '0'
        dec     rdi
        mov     [rdi], dl
        test    eax, eax
        jnz     .d
        lea     rdx, [rbp-32+16]
        sub     rdx, rdi
        mov     rcx, rdi
        call    diag_write
        leave
        ret

; ---------------------------------------------------------------------------
; cmd_tokens(rcx = path, rdx = len)
; ---------------------------------------------------------------------------
cmd_tokens:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 96
        mov     [rbp-8], r12
        call    copy_cstr
        mov     [dg_filename], rax
        mov     rcx, rax
        call    sys_read_file
        test    rax, rax
        jz      .nofile
        call    diag_reset
        mov     rcx, [dg_filename]
        call    sys_read_file
        test    rax, rax
        jz      .nofile
        mov     rcx, rax
        call    lex_all
        xor     r12, r12
.loop:
        cmp     r12, [lx_ntok]
        jae     .done
        mov     rax, r12
        imul    rax, TK_SIZE
        add     rax, [lx_toks]
        mov     [rbp-24], rax
        mov     ecx, [rax+TK_LINE]
        call    print_num
        mov     ecx, ':'
        call    putc_out
        mov     rax, [rbp-24]
        mov     ecx, [rax+TK_COL]
        call    print_num
        mov     ecx, ' '
        call    putc_out
        mov     rax, [rbp-24]
        mov     eax, [rax+TK_TYPE]
        call    token_name
        mov     rcx, rax
        call    diag_write
        mov     rax, [rbp-24]
        mov     eax, [rax+TK_TYPE]
        cmp     eax, TT_IDENT
        je      .txt
        cmp     eax, TT_INTLIT
        je      .txt
        cmp     eax, TT_STRLIT
        je      .txt
        cmp     eax, TT_TOPEN
        jb      .nl
        cmp     eax, TT_TCLOSE
        jbe     .txt
        jmp     .nl
.txt:
        mov     ecx, ' '
        call    putc_out
        mov     rax, [rbp-24]
        mov     rcx, [rax+TK_PTR]
        mov     edx, [rax+TK_LEN]
        call    diag_write
.nl:
        lea     rcx, [rel NL]
        call    out_c
        inc     r12
        jmp     .loop
.done:
        mov     r12, [rbp-8]
        xor     eax, eax
        leave
        ret
.nofile:
        lea     rcx, [rel msg_noread]
        call    out_c
        lea     rcx, [rel fname_buf]
        call    out_c
        lea     rcx, [rel NL]
        call    out_c
        mov     r12, [rbp-8]
        mov     eax, 3
        leave
        ret

; ---------------------------------------------------------------------------
; pick_source() -> rax = path, rdx = len
; ---------------------------------------------------------------------------
pick_source:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 64
        mov     r12, 2
.loop:
        cmp     r12, [sys_argc]
        jae     .dflt
        mov     ecx, r12d
        call    arg_is_flag
        test    eax, eax
        jz      .found
        inc     r12
        jmp     .loop
.found:
        mov     ecx, r12d
        call    arg_text
        leave
        ret
.dflt:
        call    find_default_source
        leave
        ret

; ---------------------------------------------------------------------------
; scan_mode_flags()
; ---------------------------------------------------------------------------
scan_mode_flags:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 64
        mov     r12, 2
.loop:
        cmp     r12, [sys_argc]
        jae     .done
        mov     ecx, r12d
        lea     rdx, [rel f_release]
        mov     r8d, 9
        call    arg_is
        test    eax, eax
        jz      .ultra
        mov     qword [build_mode], MODE_RELEASE
        jmp     .next
.ultra:
        mov     ecx, r12d
        lea     rdx, [rel f_ir]
        mov     r8d, 4
        call    arg_is
        test    eax, eax
        jz      .not_ir
        mov     qword [use_ir], 1
        jmp     .next
.not_ir:
        mov     ecx, r12d
        lea     rdx, [rel f_ast]
        mov     r8d, 5
        call    arg_is
        test    eax, eax
        jz      .not_ast
        mov     qword [use_ir], 0
        jmp     .next
.not_ast:
        mov     ecx, r12d
        lea     rdx, [rel f_noopt]
        mov     r8d, 8
        call    arg_is
        test    eax, eax
        jz      .not_noopt
        mov     qword [ir_opt], 0
        jmp     .next
.not_noopt:
        mov     ecx, r12d
        lea     rdx, [rel f_ultra]
        mov     r8d, 7
        call    arg_is
        test    eax, eax
        jz      .next
        mov     qword [build_mode], MODE_ULTRA
.next:
        inc     r12
        jmp     .loop
.done:
        leave
        ret

; ---------------------------------------------------------------------------
; warn_flag(ecx = argument index) -- "warning: unknown flag 'x' ignored" on
; stderr, so that a program's own output on stdout is not disturbed
; ---------------------------------------------------------------------------
warn_flag:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 64
        mov     [rbp-8], ecx
        call    sb_reset
        lea     rcx, [rel msg_warn_flag]
        call    sb_cstr
        mov     ecx, [rbp-8]
        call    arg_text
        mov     rcx, rax
        call    sb_puts
        lea     rcx, [rel msg_warn_flag2]
        call    sb_cstr
        mov     ecx, 1                    ; standard error
        mov     rdx, [sb_ptr]
        mov     r8, [sb_len]
        call    uc_write                  ; a closed stderr only loses the warning
        leave
        ret

; ---------------------------------------------------------------------------
; check_args(ecx = positional arguments allowed, edx = policy) -- validate every
; argument after the command; on the first bad one report it and exit 2.
; policy ARGS_NONE: no flags at all.  ARGS_MODES (build, run): the mode flags.
; ARGS_CHECK: check, which uses no mode flag.
; Under MODES and CHECK any other "--..." argument is ignored with a warning on
; stderr; under NONE it is refused like any flag.
; ---------------------------------------------------------------------------
check_args:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 112
        mov     [rbp-8], rcx              ; positionals still allowed
        mov     [rbp-16], rdx             ; policy
        mov     qword [rbp-24], 2         ; argument index
        mov     qword [rbp-32], 0         ; mode flag seen (1/2/3)
.loop:
        mov     rax, [rbp-24]
        cmp     rax, [sys_argc]
        jae     .done
        mov     qword [rbp-40], 1
        mov     ecx, [rbp-24]
        lea     rdx, [rel f_debug]
        mov     r8d, 7
        call    arg_is
        test    eax, eax
        jnz     .mode
        mov     qword [rbp-40], 2
        mov     ecx, [rbp-24]
        lea     rdx, [rel f_release]
        mov     r8d, 9
        call    arg_is
        test    eax, eax
        jnz     .mode
        mov     qword [rbp-40], 3
        mov     ecx, [rbp-24]
        lea     rdx, [rel f_ultra]
        mov     r8d, 7
        call    arg_is
        test    eax, eax
        jnz     .mode
        cmp     qword [rbp-16], ARGS_NONE
        je      .not_ir
        mov     ecx, [rbp-24]
        lea     rdx, [rel f_ir]
        mov     r8d, 4
        call    arg_is
        test    eax, eax
        jnz     .next
        mov     ecx, [rbp-24]
        lea     rdx, [rel f_noopt]
        mov     r8d, 8
        call    arg_is
        test    eax, eax
        jnz     .next
        mov     ecx, [rbp-24]
        lea     rdx, [rel f_ast]
        mov     r8d, 5
        call    arg_is
        test    eax, eax
        jnz     .next
.not_ir:
        mov     ecx, [rbp-24]
        call    arg_is_flag
        test    eax, eax
        jz      .not_long
        cmp     qword [rbp-16], ARGS_NONE
        jne     .ignored
        lea     rcx, [rel msg_unknown]
        jmp     .fail
.ignored:                                 ; build, run, check go on without it
        mov     ecx, [rbp-24]
        call    warn_flag
        jmp     .next
.not_long:
        mov     ecx, [rbp-24]
        call    arg_text
        ; "-x" is a flag unless it names a source file
        cmp     rdx, 1
        jb      .positional
        cmp     byte [rax], '-'
        jne     .positional
        lea     rcx, [rel msg_unknown]
        cmp     rdx, 4
        jb      .fail
        mov     eax, [rax+rdx-4]
        or      eax, 0x20202000
        cmp     eax, 0x7473612E           ; ".ast"
        jne     .fail
.positional:
        lea     rcx, [rel msg_extra]
        cmp     qword [rbp-8], 0
        je      .fail
        dec     qword [rbp-8]
        jmp     .next
.mode:
        lea     rcx, [rel msg_unused]
        cmp     qword [rbp-16], ARGS_MODES
        jne     .fail
        lea     rcx, [rel msg_conflict]
        mov     rax, [rbp-32]
        test    rax, rax
        jz      .first_mode
        cmp     rax, [rbp-40]             ; repeating one mode is allowed
        jne     .fail
.first_mode:
        mov     rax, [rbp-40]
        mov     [rbp-32], rax
.next:
        inc     qword [rbp-24]
        jmp     .loop
.done:
        leave
        ret
.fail:
        call    out_c
        mov     ecx, [rbp-24]
        call    arg_text
        mov     rcx, rax
        call    diag_write
        lea     rcx, [rel NL]
        call    usage_fail

; ---------------------------------------------------------------------------
; load_toolchain()
; ---------------------------------------------------------------------------
load_toolchain:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 96
        call    sb_reset
        mov     rcx, [selfdir]
        call    sb_cstr
        lea     rcx, [rel p_conf]
        call    sb_cstr
        mov     rcx, [sb_ptr]
        call    sys_file_exists
        test    eax, eax
        jz      .parent
        mov     rcx, [sb_ptr]
        call    tc_load
        leave
        ret
.parent:
        ; also accept the config one directory above the compiler binary
        call    sb_reset
        mov     rcx, [selfdir]
        call    sb_cstr
        lea     rcx, [rel p_parent]
        call    sb_cstr
        lea     rcx, [rel p_conf]
        call    sb_cstr
        mov     rcx, [sb_ptr]
        call    tc_load
        leave
        ret

; ---------------------------------------------------------------------------
; comp_main() -> eax
; ---------------------------------------------------------------------------
; ---------------------------------------------------------------------------
; arg_in(ecx = index, rdx = list of length-prefixed words, 0 ends it) -> eax
; ---------------------------------------------------------------------------
arg_in:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     [rbp-8], ecx
        mov     [rbp-16], rdx
.word:
        mov     rdx, [rbp-16]
        movzx   r8d, byte [rdx]
        test    r8d, r8d
        jz      .no
        inc     rdx
        lea     rax, [rdx+r8]
        mov     [rbp-16], rax
        mov     ecx, [rbp-8]
        call    arg_is
        test    eax, eax
        jz      .word
        leave
        ret
.no:
        xor     eax, eax
        leave
        ret

; ---------------------------------------------------------------------------
; arg_ends_ast(ecx = index) -> eax = 1 when the argument ends in .ast
; ---------------------------------------------------------------------------
arg_ends_ast:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        call    arg_text
        cmp     rdx, 4
        jb      .no
        mov     eax, [rax+rdx-4]
        or      eax, 0x20202000
        cmp     eax, 0x7473612E
        jne     .no
        mov     eax, 1
        leave
        ret
.no:
        xor     eax, eax
        leave
        ret

; ---------------------------------------------------------------------------
; try_project(ecx = 1 for clean) -- build, run, check and clean of a project or
; with --file are done by the compiler written in Astra (selfhost/86_cli.ast,
; is_project_command makes the same choice). Returns when the command is the
; older form with a source file, which this program does itself:
;   * the first plain argument is <name>.ast and no folder,
;   * or it is an existing file, or a missing one with a dot in its name
;     (refused by pick_source's callers),
;   * or there is none, no --file, --output or --help, and no astra.toml.
; ---------------------------------------------------------------------------
try_project:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 80
        mov     [rbp-8], ecx
        mov     qword [rbp-16], 2         ; index
        mov     qword [rbp-24], 0         ; an option of the new form was seen
        mov     qword [rbp-32], 0         ; index of the first plain argument
.arg:
        mov     rcx, [rbp-16]
        cmp     rcx, [sys_argc]
        jae     .decide
        lea     rdx, [rel f_rest]
        mov     r8d, 2
        call    arg_is
        test    eax, eax
        jnz     .decide                   ; what follows is for the program
        mov     ecx, [rbp-16]
        lea     rdx, [rel opts_plain]
        call    arg_in
        test    eax, eax
        jnz     .option
        mov     ecx, [rbp-16]
        lea     rdx, [rel opts_value]
        call    arg_in
        test    eax, eax
        jz      .plain
        inc     qword [rbp-16]
.option:
        mov     qword [rbp-24], 1
        jmp     .next
.plain:
        cmp     dword [rbp-8], 0
        je      .name
        mov     ecx, [rbp-16]
        lea     rdx, [rel f_cache]
        mov     r8d, 7
        call    arg_is
        test    eax, eax
        jnz     .option
        mov     ecx, [rbp-16]
        lea     rdx, [rel f_pkgcache]
        mov     r8d, 15
        call    arg_is
        test    eax, eax
        jnz     .option
.name:
        cmp     qword [rbp-32], 0
        jne     .next
        mov     ecx, [rbp-16]
        call    arg_ends_ast
        test    eax, eax
        jnz     .first
        mov     ecx, [rbp-16]
        call    arg_text
        test    rdx, rdx
        jz      .first
        cmp     byte [rax], '-'
        je      .next
.first:
        mov     rax, [rbp-16]
        mov     [rbp-32], rax
.next:
        inc     qword [rbp-16]
        jmp     .arg
.decide:
        cmp     qword [rbp-32], 0
        je      .no_name
        mov     ecx, [rbp-32]
        call    arg_text
        test    rdx, rdx
        jz      .legacy
        mov     [rbp-40], rdx
        mov     rcx, rax
        call    copy_cstr
        mov     rcx, rax
        call    uc_winpath
        call    GetFileAttributesA
        cmp     eax, -1
        je      .missing
        test    eax, 0x10
        jnz     forward                   ; a folder, whatever its name
        mov     ecx, [rbp-32]
        call    arg_ends_ast
        test    eax, eax
        jnz     .legacy
        cmp     qword [rbp-24], 0
        jne     forward
        jmp     .legacy
.missing:
        mov     ecx, [rbp-32]
        call    arg_ends_ast
        test    eax, eax
        jnz     .legacy
        cmp     qword [rbp-24], 0
        jne     forward
        mov     ecx, [rbp-32]
        call    arg_text
.dot:
        cmp     byte [rax+rdx-1], '\'
        je      forward
        cmp     byte [rax+rdx-1], '/'
        je      forward
        cmp     byte [rax+rdx-1], '.'
        je      .legacy
        dec     rdx
        jnz     .dot
        jmp     forward
.no_name:
        cmp     qword [rbp-24], 0
        jne     forward
        lea     rcx, [rel p_toml]
        call    sys_file_exists
        test    eax, eax
        jnz     forward
.legacy:
        leave
        ret

; ---------------------------------------------------------------------------
; forward -- run astrac.exe (astra-lsp.exe when fw_server is set) with this command line and end with its exit code.
; Jumped to; never returns.
; ---------------------------------------------------------------------------
forward:
        and     rsp, -16
        sub     rsp, 48
        lea     rdx, [rel p_astrac1]
        cmp     qword [fw_server], 0
        je      .first
        lea     rdx, [rel p_lsp1]
.first:
        call    .have
        test    eax, eax
        jnz     .found
        lea     rdx, [rel p_astrac2]
        cmp     qword [fw_server], 0
        je      .second
        lea     rdx, [rel p_lsp2]
.second:
        call    .have
        test    eax, eax
        jnz     .found
        lea     rcx, [rel msg_noself]
        cmp     qword [fw_server], 0
        je      .missing
        lea     rcx, [rel msg_nolsp]
.missing:
        call    out_c
        mov     ecx, 3
        call    ExitProcess
.found:
        call    sb_reset
        lea     rcx, [rel q]
        call    sb_cstr
        lea     rcx, [rel fname_buf]
        call    sb_cstr
        lea     rcx, [rel q]
        call    sb_cstr
        ; the command line after the program's name, untouched
        call    GetCommandLineA
        xor     edx, edx                  ; inside quotes
.skip:
        mov     cl, [rax]
        test    cl, cl
        jz      .tail
        cmp     cl, '"'
        jne     .space
        xor     edx, 1
.space:
        test    edx, edx
        jnz     .more
        cmp     cl, ' '
        je      .tail
        cmp     cl, 9
        je      .tail
.more:
        inc     rax
        jmp     .skip
.tail:
        mov     rcx, rax
        call    sb_cstr
        mov     rcx, [sb_ptr]
        call    sys_run
        mov     ecx, eax
        call    ExitProcess
.have:                                    ; rdx = path below selfdir -> fname_buf, eax
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     [rbp-8], rdx
        call    sb_reset
        mov     rcx, [selfdir]
        call    sb_cstr
        mov     rcx, [rbp-8]
        call    sb_cstr
        mov     rcx, [sb_ptr]
        mov     rdx, [sb_len]
        call    copy_cstr
        mov     rcx, rax
        call    sys_file_exists
        leave
        ret

; ---------------------------------------------------------------------------
comp_main:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 256
        mov     rcx, 128*1024*1024
        call    arena_init
        test    eax, eax
        jz      .oom
        call    sb_init
        call    b2_init
        call    sys_args
        test    rax, rax
        jns     .args_ok
        lea     rcx, [rel msg_codepage]
        cmp     rax, -2
        je      .args_bad
        lea     rcx, [rel msg_many_args]
.args_bad:
        call    usage_fail                ; nothing is read or built
.args_ok:
        call    sys_self_dir
        mov     [selfdir], rax
        call    load_toolchain
        test    eax, eax
        jz      .noconf
        cmp     qword [sys_argc], 2
        jae     .dispatch
        lea     rcx, [rel msg_usage]
        call    out_c
        mov     eax, 2
        leave
        ret
.dispatch:
        mov     ecx, 1
        lea     rdx, [rel a_build]
        mov     r8d, 5
        call    arg_is
        test    eax, eax
        jnz     .build
        mov     ecx, 1
        lea     rdx, [rel a_run]
        mov     r8d, 3
        call    arg_is
        test    eax, eax
        jnz     .run
        mov     ecx, 1
        lea     rdx, [rel a_check]
        mov     r8d, 5
        call    arg_is
        test    eax, eax
        jnz     .check
        mov     ecx, 1
        lea     rdx, [rel a_clean]
        mov     r8d, 5
        call    arg_is
        test    eax, eax
        jnz     .clean
        mov     ecx, 1
        lea     rdx, [rel a_version]
        mov     r8d, 7
        call    arg_is
        test    eax, eax
        jnz     .version
        mov     ecx, 1
        lea     rdx, [rel a_help]
        mov     r8d, 4
        call    arg_is
        test    eax, eax
        jnz     .help
        mov     ecx, 1
        lea     rdx, [rel f_help]
        mov     r8d, 6
        call    arg_is
        test    eax, eax
        jnz     .help
        mov     ecx, 1
        lea     rdx, [rel f_h]
        mov     r8d, 2
        call    arg_is
        test    eax, eax
        jnz     .help
        mov     ecx, 1
        lea     rdx, [rel a_explain]
        mov     r8d, 7
        call    arg_is
        test    eax, eax
        jnz     .explain
        mov     ecx, 1
        lea     rdx, [rel a_tokens]
        mov     r8d, 6
        call    arg_is
        test    eax, eax
        jnz     .tokens
        mov     ecx, 1
        lea     rdx, [rel a_fmt]
        mov     r8d, 3
        call    arg_is
        test    eax, eax
        jnz     .server
        mov     ecx, 1
        lea     rdx, [rel a_lsp]
        mov     r8d, 3
        call    arg_is
        test    eax, eax
        jnz     .server
        mov     ecx, 1
        lea     rdx, [rel a_test]
        mov     r8d, 4
        call    arg_is
        test    eax, eax
        jnz     .project
        mov     ecx, 1
        lea     rdx, [rel a_new]
        mov     r8d, 3
        call    arg_is
        test    eax, eax
        jnz     .project
        mov     ecx, 1
        lea     rdx, [rel a_add]
        mov     r8d, 3
        call    arg_is
        test    eax, eax
        jnz     .project
        mov     ecx, 1
        lea     rdx, [rel a_tree]
        mov     r8d, 4
        call    arg_is
        test    eax, eax
        jnz     .project
        mov     ecx, 1
        lea     rdx, [rel a_install]
        mov     r8d, 7
        call    arg_is
        test    eax, eax
        jnz     .project
        mov     ecx, 1
        lea     rdx, [rel a_remove]
        mov     r8d, 6
        call    arg_is
        test    eax, eax
        jnz     .project
        mov     ecx, 1
        lea     rdx, [rel a_update]
        mov     r8d, 6
        call    arg_is
        test    eax, eax
        jnz     .project
        mov     ecx, 1
        lea     rdx, [rel a_lock]
        mov     r8d, 4
        call    arg_is
        test    eax, eax
        jnz     .unimpl
        mov     ecx, 1
        lea     rdx, [rel a_list]
        mov     r8d, 4
        call    arg_is
        test    eax, eax
        jnz     .project
        lea     rcx, [rel msg_badcmd]
        call    out_c
        mov     ecx, 1
        call    arg_text
        mov     rcx, rax
        call    diag_write
        lea     rcx, [rel msg_badcmd2]
        call    out_c
        mov     eax, 2
        leave
        ret
.server:
        mov     qword [fw_server], 1
        jmp     forward
.unimpl:
        lea     rcx, [rel msg_unimpl]
        call    out_c
        mov     ecx, 1
        call    arg_text
        mov     rcx, rax
        call    diag_write
        lea     rcx, [rel msg_unimpl2]
        call    out_c
        mov     eax, 3
        leave
        ret
.help:
        mov     ecx, 0
        mov     edx, ARGS_NONE
        call    check_args
        lea     rcx, [rel msg_usage]
        call    out_c
        xor     eax, eax
        leave
        ret
.version:
        mov     ecx, 0
        mov     edx, ARGS_NONE
        call    check_args
        lea     rcx, [rel msg_version]
        call    out_c
        xor     eax, eax
        leave
        ret
.clean:
        mov     ecx, 1
        call    try_project
        mov     ecx, 0
        mov     edx, ARGS_NONE
        call    check_args
        call    cmd_clean
        test    eax, eax
        jnz     .cleaned
        mov     rcx, [build_lock]         ; the other program takes it next
        call    CloseHandle
        lea     rcx, [rel p_cache]
        call    sys_file_exists           ; also what `build --file` left
        test    eax, eax
        jnz     forward
.cleaned:
        leave
        ret
.project:
        jmp     forward
.build:
        xor     ecx, ecx
        call    try_project
        mov     ecx, 1
        mov     edx, ARGS_MODES
        call    check_args
        mov     qword [build_mode], MODE_DEBUG
        call    scan_mode_flags
        call    pick_source
        test    rax, rax
        jz      .nofile
        mov     rcx, rax
        call    build
        leave
        ret
.run:
        xor     ecx, ecx
        call    try_project
        mov     ecx, 1
        mov     edx, ARGS_MODES
        call    check_args
        mov     qword [build_mode], MODE_DEBUG
        call    scan_mode_flags
        call    pick_source
        test    rax, rax
        jz      .nofile
        mov     rcx, rax
        call    build
        test    eax, eax
        jnz     .run_done
        ; run the program; quoted so a name with spaces stays one path
        call    sb_reset
        lea     rcx, [rel q]
        call    sb_cstr
        lea     rcx, [rel exe_path]
        call    sb_cstr
        lea     rcx, [rel q]
        call    sb_cstr
        lea     rcx, [rel exe_path]
        call    uc_path
        lea     rcx, [rel exe_path]
        cmp     rax, rcx
        je      .run_it
        mov     [sys_program], rax
.run_it:
        mov     rcx, [sb_ptr]
        call    sys_run
.run_done:
        leave
        ret
.check:
        xor     ecx, ecx
        call    try_project
        mov     ecx, 1
        mov     edx, ARGS_CHECK
        call    check_args
        call    scan_mode_flags           ; --ir only: check takes no mode
        call    pick_source
        test    rax, rax
        jz      .nofile
        mov     rcx, rax
        call    analyze
        test    eax, eax
        jnz     .check_bad
        ; run the code generator too (output discarded) so that `check` reports every
        ; limit `build` would hit, never accepting a program that build rejects
        cmp     qword [use_ir], 0
        je      .check_ast
        call    ir_codegen
        test    eax, eax
        jnz     .check_bad
        jmp     .checked
.check_ast:
        mov     rcx, [ps_prog]
        call    codegen_run
.checked:
        lea     rcx, [rel msg_ok]
        call    out_c
        mov     rcx, [dg_filename]
        call    out_c
        lea     rcx, [rel NL]
        call    out_c
        xor     eax, eax
        leave
        ret
.check_bad:
        mov     eax, 1
        leave
        ret
.explain:
        mov     ecx, 1
        mov     edx, ARGS_NONE
        call    check_args
        cmp     qword [sys_argc], 3
        jb      .help
        mov     ecx, 2
        call    arg_text
        mov     rcx, rax
        call    cmd_explain
        leave
        ret
.tokens:
        mov     ecx, 1
        mov     edx, ARGS_NONE
        call    check_args
        call    pick_source
        test    rax, rax
        jz      .nofile
        mov     rcx, rax
        call    cmd_tokens
        leave
        ret
.nofile:
        lea     rcx, [rel msg_nofile]
        call    out_c
        mov     eax, 2
        leave
        ret
.noconf:
        lea     rcx, [rel msg_noconf]
        call    out_c
        mov     eax, 3
        leave
        ret
.oom:
        mov     eax, 3
        leave
        ret
