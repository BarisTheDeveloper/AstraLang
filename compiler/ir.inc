; ============================================================================
;  compiler/ir.inc -- layout, limits and codes of the typed IR
;  See docs/IR_STORAGE_DESIGN.md. Not part of astra.exe yet.
; ============================================================================

%ifndef IR_INC
%define IR_INC

; ----------------------------------------------------------------- limits ---
%define IR_MAX_FUNCS    8192
%define IR_MAX_GLOBALS  1024
%define IR_MAX_CONSTS   524288
%define IR_MAX_LOCALS   524288
%define IR_MAX_FNLOCALS 131072      ; MAX_VARS (8192) plus temporaries of the lowering
%define IR_MAX_BLOCKS   262144
%define IR_MAX_INSTS    1048576
%define IR_MAX_OPNDS    2097152
%define IR_MAX_PARAMS   16

; ---------------------------------------------------------------- records ---
%define IRF_SIZE        128
%define IRF_NAME        0           ; qword, borrowed, never dereferenced
%define IRF_NLEN        8
%define IRF_RET         12
%define IRF_NPARAM      16
%define IRF_PTYPES      64          ; IR_MAX_PARAMS dwords
%define IRF_LOCAL0      36
%define IRF_NLOCAL      40
%define IRF_BLOCK0      44
%define IRF_NBLOCK      48
%define IRF_BODY        52          ; 1 once the body was opened
%define IRF_EXTERN      56          ; 1: the runtime supplies the function

%define IRG_SIZE        16          ; 1 << IRG_SHIFT
%define IRG_SHIFT       4
%define IRG_TYPE        0
%define IRG_FLAGS       4
%define IRG_INIT        8           ; constant index, or -1 for zero
%define IR_GF_CONST     1

%define IRC_SIZE        16
%define IRC_TYPE        0
%define IRC_SLEN        4           ; String constant: byte length + 1
%define IRC_VALUE       8           ; qword

%define IRL_SIZE        8
%define IRL_TYPE        0
%define IRL_FLAGS       4

%define IRB_SIZE        16
%define IRB_INST0       0
%define IRB_NINST       4
%define IRB_FUNC        8

%define IRI_SIZE        32
%define IRI_OP          0
%define IRI_TYPE        4
%define IRI_OPND0       8
%define IRI_NOPND       12
%define IRI_LINE        16
%define IRI_COL         20
%define IRI_FLAGS       24
%define IRIF_EXACT      1           ; add, sub, mul of Int that cannot overflow: no check

%define IRO_SIZE        8
%define IRO_KIND        0
%define IRO_INDEX       4

; ---------------------------------------------------------- operand kinds ---
%define IRK_CONST       1
%define IRK_VALUE       2
%define IRK_LOCAL       3
%define IRK_GLOBAL      4
%define IRK_BLOCK       5
%define IRK_FUNC        6

; ---------------------------------------------------------------- opcodes ---
%define IROP_RET        1
%define IROP_BR         2
%define IROP_CBR        3
%define IROP_ADD        4
%define IROP_SUB        5
%define IROP_MUL        6
%define IROP_CMPEQ      7
%define IROP_CMPLT      8
%define IROP_LOAD       9
%define IROP_STORE      10
%define IROP_CALL       11
%define IROP_DIV        12
%define IROP_MOD        13
%define IROP_AND        14
%define IROP_OR         15
%define IROP_XOR        16
%define IROP_SHL        17
%define IROP_SHR        18
%define IROP_CMPLE      19
%define IROP_NEG        20
%define IROP_ITOF       21
%define IROP_ADDR       22
%define IROP_FIELD      23
%define IROP_INDEX      24
%define IROP_NONNULL    25
%define IROP_LDIND      26
%define IROP_STIND      27
%define IROP_COPY       28
%define IROP_ZERO       29
%define IROP_NEW        30
%define IROP_DELETE     31
%define IROP_PRINT      32
%define IROP_COUNT      33          ; one past the last

; ------------------------------------------------------------ error codes ---
%define IRE_OK          0
%define IRE_LIMIT_FUNCS   1
%define IRE_LIMIT_GLOBALS 2
%define IRE_LIMIT_CONSTS  3
%define IRE_LIMIT_LOCALS  4
%define IRE_LIMIT_FNLOCALS 5
%define IRE_LIMIT_BLOCKS  6
%define IRE_LIMIT_INSTS   7
%define IRE_LIMIT_OPNDS   8
%define IRE_LIMIT_PARAMS  9
%define IRE_BUILD       10          ; builder called out of order
%define IRE_COUNT       11          ; a table count is over its capacity
%define IRE_NOBODY      12
%define IRE_RANGE       13          ; runs do not partition their table
%define IRE_EMPTY       14          ; a function with no block
%define IRE_TYPE        15
%define IRE_CONSTVAL    16
%define IRE_OPCODE      17
%define IRE_NOPNDS      18
%define IRE_OPKIND      19
%define IRE_OPINDEX     20
%define IRE_OPTYPE      21
%define IRE_RESULT      22
%define IRE_NOTERM      23
%define IRE_MIDTERM     24
%define IRE_BLOCKREF    25
%define IRE_FUNCREF     26
%define IRE_ARGS        27
%define IRE_RETTYPE     28
%define IRE_LAST        28

%endif
