; Seattle Computer Products 8086 Assembler  version 2.44
;   by Tim Paterson
; Runs on the 8086 under MS-DOS

;* * * * * * REVISION HISTORY * * * * * *
;
; 12/29/80  2.01  General release with 86-DOS version 0.34
; 02/22/81  2.10  Increased buffer size from 128 bytes to 1024 bytes
; 03/18/81  2.11  General cleanup and more documentation
; 03/24/81  2.20  Modify ESC handling for full 8087 operation
; 04/01/81  2.21  Fix date in HEX and PRN files; modify buffer handling
; 04/03/81  2.22  Fix 2.21 buffer handling
; 04/13/81  2.23  Re-open source file for listing to allow assembling CON:
; 04/28/81  2.24  Allow nested IFs
; 07/30/81  2.25  Add Intel string mnemonics; clean up a little
; 08/02/81  2.30  Re-write pass 2:
;        Always report errors to console
;        Exact byte lengths for HEX and PRN files
; 11/08/81  2.40  Add 8087 mnemonics; print full error messages;
;       allow expressions with *, /, and ()
; 07/04/82  2.41  Fix Intel's 8087 "reverse-bit" bug; don't copy date
; 08/18/82  2.42  Increase stack from 80 to 256 (Damn! Overflowed again!)
; 01/05/83  2.43  Correct over-zealous optimization in 2.42
; 05/09/83  2.44  Add memory usage report
;
;* * * * * * * * * * * * * * * * * * * * *
.386
.model flat, stdcall
option casemap :none
.stack 4096
.code
SYMWID   EQU   5  ;5 symbols per line in dump
BUFSIZ   EQU   1024  ;Source code buffer
LSTBUFSIZ   EQU   BUFSIZ   ;List file buffer
HEXBUFSIZ   EQU   70 ;Hex file buffer (26*2 + 5*2 + 3 + EXTRA)
EOL      EQU   13 ;\r=13 ASCII carriage return
NEL		 EQU   10 ;\n=10 ASCII new line
OBJECT   EQU   100H  ;DEFAULT "PUT" ADDRESS
NAME_LENGTH EQU 260 ;Maximum length of file name

;The following equates define some token values returned by GETSYM
UNDEFID  EQU   0  ;Undefined identifier (including no nearby RET)
CONST EQU   1  ;Constant (including $)
REG      EQU   2  ;8-bit register
XREG  EQU   3  ;16-bit register (except segment registers)
SREG  EQU   4  ;Segment register
FREG  EQU   6  ;8087 floating point register
NODESIZE EQU 80H ;128
;Bits to build 8087 opcode table entries
ONEREG   EQU   40H   ;Single ST register OK as operand
NEEDOP   EQU   80H   ;Must have an operand
INTEGER  EQU   20H   ;For integer operations
REAL  EQU   28H   ;For real operations
EXTENDED EQU   10H   ;For Long integers or Temporary real
MEMORY   EQU   18H   ;For general memory operations
STACKOP  EQU   10H   ;Two register arithmetic with pop
ARITH EQU   8  ;Non-pop arithmetic operations
SEEK_SET EQU 0
SEEK_CUR EQU 1
SEEK_END EQU 2

EXTERN _cprintf :PROC
EXTERN fopen :PROC
EXTERN fread :PROC
EXTERN fwrite :PROC
EXTERN fclose :PROC
EXTERN feof :PROC
EXTERN fseek :PROC
EXTERN ftell :PROC

PUBLIC ASM32_ENTRY@8
DOPRE PROC

   CMP   EAX,1
   JGE   HAS_FILE_NAME
   XOR   EAX,EAX
   DEC   EAX
   RET

HAS_FILE_NAME:
   ;GET NAME LENGTH
   CLD
   MOV EDX,ECX
   MOV EDI,EDX
   XOR EAX,EAX
   REPNZ SCASB
   DEC EDI
   SUB EDI,EDX
   MOV [SRCNAME_LENGTH],EDI

COPY_NAME:

   MOV ESI,EDX
   MOV EDI,OFFSET SRCNAME
   MOV ECX,[SRCNAME_LENGTH] ;LENGTH
   REP MOVSB 
FIND_DOT:
   CLD
   MOV   EDI,OFFSET SRCNAME
   MOV   ECX,[SRCNAME_LENGTH] ;MAX LENGTH
   ADD   EDI,ECX
   MOV   AL,'.'
   REPNE SCASB    ;Find extion
   ;EDI points to '.'
   JE    DO_OPEN
NO_DOT:
   MOV   EDI,OFFSET SRCNAME
   MOV   ECX,[SRCNAME_LENGTH] ;MAX LENGTH
   ADD   EDI,ECX
   MOV   ESI,OFFSET EXTEND
   MOV   ECX,4
   REP   MOVSB
   ADD   [SRCNAME_LENGTH],4
DO_OPEN:
   ;OPEN FILE
   CLD
   PUSH  OFFSET OPEN_FLAG
   PUSH  OFFSET SRCNAME
   CALL fopen
   ADD   ESP,8
   OR   EAX,EAX
   JNZ   OK_FILE
   ;SAVE FILE HANDLE
   DEC  EAX
   RET
OK_FILE:
   MOV   [SRCFILE],EAX
   ;GET FILE SIZE
   PUSH SEEK_END
   PUSH 0
   PUSH [SRCFILE]
   CALL fseek
   ADD ESP,12
   PUSH [SRCFILE]
   CALL ftell
   ADD ESP,4
   MOV [SRCLENGTH],EAX
   PUSH SEEK_SET
   PUSH 0
   PUSH [SRCFILE]
   CALL fseek
   ADD ESP,12

   ;SET HEX FILE NAME
   MOV   ESI,OFFSET SRCNAME
   MOV   ECX,[SRCNAME_LENGTH] ;LENGTH
   MOV   EDI,OFFSET HEXNAME ;DESTINATION
   CLD
   REP   MOVSB
   MOV   EDI,OFFSET  HEXNAME
   ADD   EDI,[SRCNAME_LENGTH]
   SUB   EDI,3
   MOV   [EDI],'H'
   INC   EDI
   MOV   [EDI],'E'
   INC   EDI
   MOV   [EDI],'X'
  
   ;SET LST FILE NAME
   MOV   ESI,OFFSET SRCNAME
   MOV   ECX,[SRCNAME_LENGTH];LENGTH
   MOV   EDI,OFFSET LSTNAME ;DESTINATION
   CLD
   REP   MOVSB
   MOV   EDI,OFFSET LSTNAME
   ADD   EDI,[SRCNAME_LENGTH]
   SUB   EDI,3
   MOV   [EDI],'L'
   INC   EDI
   MOV   [EDI],'S'
   INC   EDI
   MOV   [EDI],'T'
   
   ;CREATE OUTPUT FILES
   MOV   EDX,OFFSET HEXNAME
   CALL  CREATE_FILE
   MOV   [HEXFILE],EAX

   MOV   EDX,OFFSET LSTNAME
   CALL  CREATE_FILE
   MOV   [LSTFILE],EAX
   RET
DOPRE ENDP
DOINIT PROC
   XOR   EAX,EAX

   MOV   [BUFPT],OFFSET SRCBUF ;Initialize buffer pointer
   MOV   [CODE],OFFSET CODE_START+1 ;POINTER TO NEXT BYTE OF INTERMEDIATE CODE
   MOV   [IY],OFFSET CODE_START  ;POINTER TO CURRENT RELOCATION BYTE

   XOR   EAX,EAX
   MOV   [PC],EAX     ;DEFAULT PROGRAM COUNTER
   MOV   [BASE],EAX   ;POINTER TO ROOT OF ID TREE=NIL
   MOV   [RETPT],EAX  ;Pointer to last RET record
   MOV   [IFFLG],AL  ;NOT WITHIN IF/ENDIF
   MOV   [CHKLAB],AL ;LOOKUP ALL LABELS
   DEC   EAX
   MOV   [LSTRET],EAX ;Location of last RET
   MOV   EAX,OFFSET HEAP_START
   MOV   [_HEAP],EAX  ;BACK END OF SYMBOL TABLE SPACE
   MOV   [BCOUNT],4  ;CODE BYTES PER RELOCATION BYTE
   MOV   ECX,BUFSIZ
   XOR   EAX,EAX
   DEC   EAX
   RET
DOINIT ENDP

NEXTCHR PROC
   MOV   ESI,[BUFPT]
   CMP   ESI,OFFSET SRCBUF
   JNZ   GETCH
;Buffer empty so refill it
   PUSH ECX
   PUSH EAX
   PUSH EDI
   MOV AL, 1AH ;fill eof
   MOV EDI, OFFSET SRCBUF
   MOV ECX, BUFSIZ
   REP STOSB
   POP EDI
   POP EAX
   POP ECX


   PUSH  EDX
   PUSH  EAX    ;AH must be saved

   PUSH  [SRCFILE]
   PUSH  BUFSIZ
   PUSH  1
   PUSH  ESI
   CALL fread
   ADD   ESP,16
   
   
   OR    EAX,EAX
   ;COUNT ALL READ BYTES
   ;
   MOV   [LAST_READ_CHAR_COUNT],EAX
   ADD   [TOTAL_READ_CHAR_COUNT],EAX

   CMP [SRCBUF_COUNT],0
   JZ INIT_LINE_COUNT
   JMP SKIP_INIT_LINE_COUNT
   INIT_LINE_COUNT:
   INC [LINE_COUNT]
   SKIP_INIT_LINE_COUNT:
   ;BUF COUNT++
   INC   [SRCBUF_COUNT]

   XCHG  EAX,EDX    ;Put error code in DL
   POP   EAX    ;Restore AH
   ;MOV   AL,DL    ;Error code back in AL
   POP   EDX
   CMP   [LAST_READ_CHAR_COUNT],0
   JZ    FOUND_EOF

GETCH:
;EAX=PTR 
   LODSB
   ;P=(SRCBUF_COUNT*BUFSIZ)+(ESI-SRCBUF)
   PUSH ECX
   MOV ECX,[SRCBUF_COUNT]
   DEC ECX
   PUSH EAX
   MOV EAX,BUFSIZ
   MUL ECX
   XCHG ECX,EAX
   POP EAX
   ADD ECX,ESI
   SUB ECX,OFFSET SRCBUF
   MOV [CHAR_LOCATION],ECX
   CMP ECX,[SRCLENGTH]
   POP ECX
   JNZ    SKIP_FOUND_END
FOUND_EOF:   
   MOV [BUFPT],ESI
   MOV AL,1AH      ;Possibly signal End of File
   MOV   [CHR],AL
   RET
SKIP_FOUND_END:
   CMP   AL,13
   JNZ	 SKIP_LINE_END
   LODSB ;10
   INC   [LINE_COUNT]
   MOV   [LINE_START],ESI
SKIP_LINE_END:
   CMP   ESI,OFFSET SRCBUF+BUFSIZ
   JNZ   NOMOD
   MOV   ESI,OFFSET SRCBUF
NOMOD:
   MOV   [BUFPT],ESI
   OR AL,AL
   JNZ SKIP_NOMOD
   MOV ESI,OFFSET SRCBUF
   MOV [BUFPT],ESI
   JMP NEXTCHR
SKIP_NOMOD:
   MOV   [CHR],AL
   RET
NEXTCHR ENDP
NEXLIN PROC
   MOV   CH,0C0H     ;Put end of line marker and error code (AL)
   CALL  PUTCD
   CALL  GEN1
   MOV   AL,[CHR]
GETEOL:
   CMP   AL,10       ;CHR=\r
   JZ NEXLIN_RET
   CMP AL,1AH
   JZ ENDJ
   CALL  NEXTCHR     ;Scan over comments for linefeed
   JMP GETEOL
NEXLIN_RET:
   RET
NEXLIN ENDP

;Assemble each line of code
;------------------------------------------------------------------------------
PLINES PROC
   MOV   [STACK_],ESP
_LOOP:
   CALL NEXTCHR
   CMP AL,1AH      ;EOF
   JZ ENDJ           ;FOUND EOF GOTO NEXT PASS
   MOV   AL,-1    ;Flag that no tokens have been read yet
   MOV   [SYM],AL
   CALL  ASMLIN      ;Assemble the line
   MOV   AL,[SYM]
   CMP   AL,-1    ;Any tokens found on line?
   JNZ   L0002
   CALL  GETSYM      ;If no tokens read yet, read first one
L0002:   
   CMP   AL,';'
   JZ ENDLN
   CMP   AL,EOL      ;\r=13, \n=10
   JZ ENDLN
   CMP   AL,14H      ;Garbage at end of line error
   JMP ENDLIN
ENDJ PROC
   RET
ENDJ ENDP

ENDLN PROC
   XOR   AL,AL    ;Flag no errors on line
ENDLIN PROC
;AL = error code for line. Stack depth unknown
   MOV ESP,[STACK_]
   CALL  NEXLIN
ENDLIN ENDP
ENDLN ENDP
   CMP  AL,1AH
   JZ  PLINES_RET
   JMP _LOOP
PLINES_RET:
   RET
PLINES ENDP

ERROR PROC
   MOV   AL,CL
   JMP   ENDLIN
ERROR ENDP

PRERR PROC
   PUSH  EBX
   ;ERROR PRINT HERE ONLY
   CALL  _cprintf
   POP   EBX
   RET
PRERR ENDP

ABORT PROC
   MOV   EBX,OFFSET NOMEM
   XOR   EAX,EAX
   CALL PRERR
   ;TODO HOW TO QUIT
   RET
ABORT ENDP

CREATE_FILE PROC
   PUSH   OFFSET WRITE_FLAG
   PUSH   EDX
   CALL  fopen
   ADD   ESP,8

   OR     EAX,EAX
   JNZ   MAKFIL_RET
   NOP
   MOV   EBX,OFFSET NOSPAC
   JMP   PRERR
MAKFIL_RET:
   RET
CREATE_FILE ENDP

ASM32_ENTRY@8:
ENTRY PROC
   MOV   EAX,[ESP+4]  ;Get argc
   MOV   ECX,[ESP+8]  ;Get argv pointer

	CALL DOPRE
	CALL DOINIT
	CALL PLINES
	CALL _END
	CALL FINI
	RET
ENTRY ENDP

MROPS PROC
; Get two operands and check for certain types, according to flag byte
; in CL. OP code in CH. Returns only if immediate operation.

   PUSH  ECX    ;Save type flags
   CALL  GETOP
   PUSH  EDX    ;Save first operand
   CALL  GETOP2
   POP   EBX    ;First op in EBX, second op in EDX
   MOV   AL,SREG     ;Check for a segment register
   CMP   AL,BH
   JZ SEGCHK
   CMP   AL,DH
   JZ SEGCHK
   MOV   AL,CONST ;Check if the first operand is immediate
   MOV   CL,26
   CMP   AL,BH
   JZ ERROR    ;Error if so
   POP   ECX    ;Restore type flags
   CMP   AL,DH    ;If second operand is immediate, then done
   JZ MRPOS_RET
   MOV   AL,UNDEFID  ;Check for memory reference
   CMP   AL,BH
   JZ _STORE      ;Is destination memory?
   CMP   AL,DH
   JZ _LOAD    ;Is source memory?
   TEST  CL,1     ;Check if register-to-register operation OK
   MOV   CL,27
   JZ ERROR
   MOV   AL,DH
   CMP   AL,BH    ;Registers must be of same length
RR PROC
   MOV   CL,22
   JNZ   ERROR
RR1 PROC
   AND   AL,1     ;Get register length (1=16 bits)
   OR AL,CH    ;Or in to OP code
   CALL  PUT      ;And write it
   POP   ECX    ;Dump return address
   MOV   AL,BL
   ADD   AL,AL    ;Rotate register number into middle position
   ADD   AL,AL
   ADD   AL,AL
   OR AL,0C0H     ;Set register-to-register mode
   OR AL,DL    ;Combine with other register number
   JMP   PUT
RR1 ENDP
RR ENDP
MRPOS_RET:
	RET
SEGCHK PROC
;Come here if at least one operand is a segment register
   POP   ECX    ;Restore flags
   TEST  CL,8     ;Check if segment register OK
   MOV   CL,22
   JZ ERR1
   MOV   ECX,8E03H ;Segment register move OP code
   MOV   AL,UNDEFID
   CMP   AL,DH    ;Check if source is memory
   JZ _LOAD
   CMP   AL,BH    ;Check if destination is memory
   JZ _STORE
   MOV   AL,XREG
   SUB   AL,DH    ;Check if source is 16-bit register
   JZ RR    ;If so, AL must be zero
   MOV   CH,8CH      ;Change direction
   XCHG  EDX,EBX    ;Flip which operand is first and second
   MOV   AL,XREG
   SUB   AL,DH    ;Let RR perform finish the test
   JMP RR
SEGCHK ENDP
MROPS ENDP

_STORE:
   TEST  CL,004H     ;Check if storing is OK
   JNZ   STERR
   XCHG  EDX,EBX    ;If so, flip operands
   AND   CH,0FDH     ;   and zero direction bit
_LOAD:
   MOV   DH,25
   CMP   AL,BH    ;Check if memory-to-memory
   JZ MRERR
   MOV   AL,BH
   CMP   AL,REG      ;Check if 8-bit operation
   JNZ   XRG
   MOV   DH,22
   TEST  CL,1     ;See if 8-bit operation is OK
   JZ MRERR
XRG:
   MOV   AL,DL
   SUB   AL,6     ;Check for R/M mode 6 and register 0
   OR AL,BL    ;   meaning direct load/store of accumulator
   JNZ   NOTAC
   TEST  CL,8     ;See if direct load/store of accumulator
   JZ NOTAC    ;   means anything in this case
; Process direct load/store of accumulator
   MOV   AL,CH
   AND   AL,2     ;Preserve direction bit only
   XOR   AL,2     ;   but flip it
   OR AL,0A0H     ;Combine with OP code
   MOV   CH,AL
   MOV   AL,BH    ;Check byte/word operation
   AND   AL,1
   OR AL,CH
   POP   ECX    ;Dump return address
   JMP   PUTADD      ;Write the address

NOTAC PROC
   MOV   AL,BH
   AND   AL,1     ;Get byte/word bit
   AND   AL,CL    ;But don't use it in word-only operations
   OR AL,CH    ;Combine with OP code
   CALL  PUT
   MOV   AL,BL
   ADD   AL,AL    ;Rotate to middle position
   ADD   AL,AL
   ADD   AL,AL
   OR AL,DL    ;Combine register field
   POP   ECX    ;Dump return address
   JMP   PUTADD      ;Write the address
NOTAC ENDP
STERR:
   MOV   DH,29
MRERR:
   MOV   CL,DH

ERR1: JMP   ERROR


GETOP2 PROC
;Get the second operand: look for a comma and drop into GETOP
   MOV   AL,[SYM]
   CMP   AL,','
   MOV   CL,21
   JNZ   ERR1

GETOP PROC

; Get one operand. Operand may be a memory reference in brackets, a register,
; or a constant. If a flag (such as "B" for byte operation) is encountered,
; it is noted and processing continues to find the operand.
;
; On exit, AL (=DH) has the type of operand. Other information depends
; on the actual operand:
;
; AL=DH=0  Memory Reference.  DL has the address mode properly prepared in
; the 8086 R/M format (middle bits zero). The constant part of the address
; is in _ADDR. If an undefined label needs to be added to this, a pointer to
; its information fields is in ALABEL, otherwise ALABEL is zero.
;
; AL=DH=1  Value. The constant part is in DATA. If an undefined label needs
; to be added to this, a pointer to its information fields is in DLABEL,
; otherwise DLABEL is zero. "$" and "RET" are in this class.
;
; AL=DH=2  8-bit Register. DL has the register number.
;
; AL=DH=3  16-bit Register. DL has the register number.
;
; AL=DH=4  Segment Register. DL has the register number.

   CALL  GETSYM

GETOP1 PROC
;Enter here if we don't need a GETSYM first
   CMP   AL,'['      ;Memory reference?
   JZ MEM
   CMP   AL,5     ;Flag ("B", "W", etc.)?
   JZ FLG
   CMP   AL,REG      ;8-Bit register?
   JZ NREG
   CMP   AL,XREG     ;16-Bit register?
   JZ NREG
   CMP   AL,SREG     ;Segment register?
   JZ NREG
VAL PROC           ;Must be immediate
   XOR   AL,AL    ;No addressing modes allowed
VAL1 PROC
   CALL  GETVAL
   MOV   EAX,[CON] ;Defined part
   MOV   [_DATA_],EAX
   MOV   EAX,[UNDEF]  ;Undefined part
   MOV   [DLABEL],EAX
   MOV   DL,CH
   MOV   DH,CONST
   MOV   AL,DH
   RET
VAL1 ENDP
VAL ENDP
NREG PROC
   PUSH  EDX
   CALL  GETSYM
   POP   EDX
   MOV   AL,DH
   RET
NREG ENDP

MEM PROC
   CALL  GETSYM
   MOV   AL,1
   CALL  GETVAL
   MOV   AL,[SYM]
   CMP   AL,']'
   MOV   CL,24
   JNZ   ERR1
   CALL  GETSYM
   MOV   EBX,[CON]
   MOV   [_ADDR],EBX
   MOV   EBX,[UNDEF]
   MOV   [ALABEL],EBX
   MOV   DL,CH
   MOV   DH,UNDEFID
   MOV   AL,DH
   RET
MEM ENDP
FLG PROC
   CMP   DL,[MAXFLG] ;Invalid flag for this operation?
   MOV   CL,27H
   JG ERR1
   CALL  GETSYM
   CMP   AL,','
   JZ GETOP
   JMP GETOP1
FLG ENDP
GETOP1 ENDP
GETOP ENDP
GETOP2 ENDP


GETVAL PROC

; Expression analyzer. On entry, if AL=0 then do not allow base or index
; registers. If AL=1, we are analyzing a memory reference, so allow base
; and index registers, and compute addressing mode when done. The constant
; part of the expression will be found in CON. If an undefined label is to
; be added to this, a pointer to its information fields will be found in
; UNDEF.

   MOV   AH,AL    ;Flag is kept in AH
   MOV   [UNDEF],0
   MOV   AL,[SYM]
   CALL  EXPRESSION
   MOV   [CON],EDX
   MOV   AL,AH
   MOV   CH,0     ;Initial mode
   TEST  AL,10H      ;Test INDEX bit
   RCL   AL,1     ;BASE bit (zero flag not affected)
   JZ NOIND    ;Jump if not indexed, with BASE bit in carry
   CMC
   RCL   CH,1     ;Rotate in BASE bit
   RCL   AL,1     ;EBP bit
   RCL   CH,1
   RCL   AL,1     ;EDI bit
   RCL   CH,1     ;The low 3 bits now have indexing mode
MODE PROC
   OR CH,080H     ;If undefined label, force 16-bit displacement
   TEST  [UNDEF],-1
   JNZ   MODE_RET
   MOV   EBX,[CON]
   MOV   AL,BL
   CBW         ;Extend sign
   CMP   EAX,EBX    ;Is it a signed 8-bit number?
   JNZ   MODE_RET    ;If not, use 16-bit displacement
   AND   CH,07FH     ;Reset 16-bit displacement
   OR CH,040H     ;Set 8-bit displacement
   OR EBX,EBX
   JNZ   MODE_RET    ;Use it if not zero displacement
   AND   CH,7     ;Specify no displacement
   CMP   CH,6     ;Check for EBP+0 addressing mode
   JNZ   MODE_RET
   OR CH,040H     ;If EBP+0, use 8-bit displacement
MODE_RET:
   RET
MODE ENDP
NOIND PROC
   MOV   CH,6     ;Try direct address mode
   JNC   NOIND_RET    ;If no base register, that's right
   RCL   AL,1     ;Check EBP bit
   JC MODE
   INC   CH    ;If not, must be EBX
   JMP MODE
NOIND_RET:
   RET
NOIND ENDP
GETVAL ENDP

EXPRESSION PROC
;Analyze arbitrary expression. Flag byte in AH.
;On exit, AL has type byte: 0=register or undefined label
   MOV   CH,-1    ;Initial type
   MOV   EDI,EDX
   XOR   EDX,EDX    ;Initial value
   CMP   AL,'+'
   JZ PLSMNS
   CMP   AL,'-'
   JZ PLSMNS
   MOV   CL,'+'
   PUSH  EDX
   PUSH  ECX
   MOV   EDX,EDI
   JMP OPERATE
PLSMNS:
   MOV   CL,AL
   PUSH  EDX
   PUSH  ECX
   OR AH,4     ;Flag that a sign was found
   CALL  GETSYM
OPERATE:
   CALL  TERM
   POP   ECX    ;Recover operator
   POP   EBX    ;Recover current value
   XCHG  EDX,EBX
   AND   CH,AL
   OR AL,AL    ;Is it register or undefined label?
   JZ NOCON    ;If so, then no constant part
   CMP   CL,"-"      ;Subtract it?
   JNZ   _ADD
   NEG   EBX
_ADD:
   ADD   EDX,EBX
NEXTERM:
   MOV   AL,[SYM]
   CMP   AL,'+'
   JZ PLSMNS
   CMP   AL,'-'
   JZ PLSMNS
   MOV   AL,CH
   RET
NOCON:
   CMP   CL,"-"
   JNZ   NEXTERM
BADOP:
   MOV   CL,5
   JMP   ERROR
TERM:
   CALL  FACTOR
MULOP:
   PUSH  EDX    ;Save value
   PUSH  EAX    ;Save type
   CALL  GETSYM
   POP   ECX
   CMP   AL,"*"
   JZ GETFACT
   CMP   AL,"/"
   JNZ   ENDTERM
GETFACT:
   OR CL,CL    ;Can we operate on this type?
   JZ BADOP
   PUSH  EAX    ;Save operator
   CALL  GETSYM      ;Get past operator
   CALL  FACTOR
   OR AL,AL
   JZ BADOP
   POP   ECX    ;Recover operator
   POP   EBP    ;And current value
   XCHG  EAX,EBP    ;Save AH in EBP
   CMP   CL,"/"      ;Do we divide?
   JNZ   DOMUL
   OR EDX,EDX    ;Dividing by zero?
   MOV   CL,29H
   JZ ERR2
   MOV   EBX,EDX
   XOR   EDX,EDX    ;Make 32-bit dividend
   DIV   EBX
   JMP   NEXFACT
DOMUL:
   MUL   EDX
NEXFACT:
   MOV   EDX,EAX    ;Result in EDX
   XCHG  EAX,EBP    ;Restore flags to AH
   MOV   AL,-1    ;Indicate a number
   JMP   MULOP
ENDTERM:
   POP   EDX
   MOV   AL,CL
ENDTERM_RET:
   RET

FACTOR:
   MOV   AL,[SYM]
   CMP   AL,CONST
   JZ ENDTERM_RET
   CMP   AL,UNDEFID
   JZ UVAL
   CMP   AL,"("
   JZ PAREN
   CMP   AL,'"'
   JZ STRING
   CMP   AL,"'"
   JZ STRING
   CMP   AL,XREG     ;Only 16-bit register may index
   MOV   CL,20
   JNZ   ERR2
   TEST  AH,1     ;Check to see if indexing is OK
   MOV   CL,1
   JZ ERR2
   MOV   AL,DL
   MOV   CL,3
   SUB   AL,3     ;Check for EBX
   JZ BXJ
   SUB   AL,2     ;Check for EBP
   JZ BPJ
   DEC   AL    ;Check for ESI
   MOV   CL,4
   JZ SIJ
   DEC   AL    ;Check for EDI
   JZ DIJ
   MOV   CL,2     ;Invalid base/index register
ERR2: JMP   ERROR

DIJ:
   OR AH,20H      ;Flag seeing index register EDI
SIJ:
   TEST  AH,10H      ;Check if already seen index register
   JNZ   ERR2
   OR AH,10H      ;Flag seeing index register
   RET

BPJ:
   OR AH,40H      ;Flag seeing base register EBP
BXJ:
   TEST  AH,80H      ;Check if already seen base register
   JNZ   ERR2
   OR AH,80H      ;Flag seeing base register
   RET
EXPRESSION ENDP

PAREN PROC
   CALL  GETSYM      ;Eat the "("
   CALL  EXPRESSION
   CMP   [SYM],")"  ;Better have closing paren
   MOV   CL,20
   JNZ   ERR30
   RET
PAREN ENDP
UVAL:
   MOV   CL,6
   TEST  AH,8     ;Check if undefined label has been seen
   JNZ   ERR30
   OR AH,8     ;Flag seeing undefined label
   MOV   [UNDEF],EBX
   RET

ERR30:   JMP   ERROR
STRING:
   MOV   CH,AL
   MOV   AL,[CHR]
   CMP   AL,CH
   MOV   CL,35
   MOV   DL,AL
   MOV   DH,0
   JNZ   L0003
   CALL  ZERLEN
L0003:
   CALL  GETCHR
   MOV   CL,37
   TEST  AH,2
   JZ ERR30
   TEST  AH,4
   MOV   CL,38
   JNZ   ERR30
STRGDAT:
   MOV   AL,DL
   CMP   AL,EOL
   MOV   CL,39
   JZ ERR30
   CALL  PUT
   MOV   AL,[DATSIZ]
   OR AL,AL
   JNZ   BYTSIZ
   MOV   AL,DH
   CALL  PUT
BYTSIZ:
   MOV   AL,[CHR]
   MOV   DL,AL
   CALL  GETCHR
   JMP STRGDAT

ZERLEN:
   CALL  NEXTCHR
   CMP   AL,CH
   JNZ   ERR30
   RET
GETCHR:
   CALL  NEXTCHR
   CMP   AL,CH
   JNZ   GETCHR_RET
   CALL  NEXTCHR
   CMP   AL,CH
   JZ GETCHR_RET
   POP   EBX    ;Kill return address to STRGDAT loop
   MOV   AL,-1    ;Flag type as constant
GETCHR_RET:
   RET

GETSYM PROC

; The lexical scanner. Used only in the operand field. Returns with the token
; in SYM and AL, sometimes with additional info in EBX or EDX.
;
; AL=SYM=0  Undefined label. EBX has pointer to information fields.
;
; AL=SYM=1  Constant (or defined label). EDX has value.
;
; AL=SYM=2,3,4  8-bit register, 16-bit register, or segment register,
; respectively. DL has register number.
;
; AL=SYM=5  A mode flag (such as "B" for byte operation). Type of flag in DL
; and also stored in FLAG: -1=no flags, 0=B, 1=W, 2=S, 3=L, 4=T.
;
; AL=SYM=6  8087 floating point register, ST(n) or ST. DL has register number.
;
; All other values are the ASCII code of the character. Note that this may
; never be a letter or number.

   PUSH  EAX    ;Save AH
   CALL  GETSY
   POP   EAX
   MOV   AL,[SYM]
GETSYM_RET:
   RET
GETSYM ENDP


DOLLAR:
   MOV   EDX,[OLDPC]
   MOV   AL,CONST
   MOV   [SYM],AL
NEXTCHJ:
   JMP   NEXTCHR

GETSY:
   CALL  SCANB
   CMP   AL,'$'
   JZ DOLLAR
   MOV   [SYM],AL
   OR AL,20H
   CMP   AL,'z'+1
   JNC   NEXTCHJ
   CMP   AL,'a'
   JC GETSY_SKIP
    JMP   LETTER
GETSY_SKIP:
   CMP   AL,'9'+1
   JNC   NEXTCHJ
   CMP   AL,'0'
   JC NEXTCHJ
   MOV   EBX,OFFSET SYM
   MOV   [EBX],CONST
   CALL  READID
   DEC   EBX
   MOV   AL,[EBX]
   MOV   CL,7
   MOV   EBX,0
   CMP   AL,'h'
   JNZ   GETSY_SKIP2
   JMP   HEX
GETSY_SKIP2:
   INC   CL
   MOV   [IX],OFFSET  ID
_DEC:
   MOV   ESI,[IX]
   MOV   AL,[ESI]
   INC   [IX]
   CMP   AL,'9'+1
   JC _DEC_SKIP
   JMP   ERROR
_DEC_SKIP:
   SUB   AL,'0'
   MOV   EDX,EBX
   SHL   EBX,1
   SHL   EBX,1
   ADD   EBX,EDX
   SHL   EBX,1
   MOV   DL,AL
   MOV   DH,0
   ADD   EBX,EDX
   DEC   CH
   JNZ   _DEC
   XCHG  EDX,EBX
   RET

HEX PROC
   MOV   EDX,OFFSET ID
   DEC   CH
HEX1:
   MOV   ESI,EDX
   LODSB
   INC   EDX
   SUB   AL,'0'
   CMP   AL,10
   JC GOTIT
   CMP   AL,'g'-'0'
   JNC   ERR4
   SUB   AL,'a'-10-'0'
GOTIT:
   SHL   EBX,1
   SHL   EBX,1
   SHL   EBX,1
   SHL   EBX,1
   ADD   BL,AL
   DEC   CH
   JNZ   HEX1
   XCHG  EDX,EBX
   RET
HEX ENDP

ERR4: JMP   ERROR
SCANB PROC
   MOV   AL,[CHR]
SCANT:
   CMP   AL,' '
   JZ NEXB
   CMP   AL,9   ;\t
   JNZ   SCANB_RET
NEXB:
   CALL  NEXTCHR
   JMP SCANT
SCANB_RET:
   RET
SCANB ENDP

GETLET PROC ;SAVE LABEL AND RETURN ':'
   CALL  SCANB
   CMP   AL,EOL
   STC
   JZ GETLET_RET
   CMP   AL,';'
   STC
   JZ GETLET_RET
   MOV   CL,10
   OR AL,20H
   CMP   AL,'a'
   JC ERR4
   CMP   AL,'z'+1
   JNC   ERR4
READID PROC
   MOV   EBX,OFFSET ID
   MOV   CH,0
MOREID: ;READ LABEL CHARS
   MOV   [EBX],AL
   INC   CH
   INC   EBX
   CALL  NEXTCHR
   CMP   AL,'0'
   JC NOMORE
   OR AL,20H
   CMP   AL,'z'+1
   JNC   NOMORE
   CMP   AL,'9'+1
   JC MOREID
   CMP   AL,'a'
   JNC   MOREID
NOMORE:
   MOV   CL,AL
   MOV   AL,CH
   MOV   BYTE PTR[LENID],AL
   OR AL,AL
   MOV   AL,CL
READID ENDP
GETLET_RET:
   RET
GETLET ENDP
LETTER PROC
   CALL  READID
   MOV   AL,CH
   DEC   AL
   JNZ   NOFLG
   MOV   AL,[ID]
   MOV   ECX,5
   MOV   EDI,FLGTAB
   CLD
   REPNE SCASB       ;See if one of B,W,S,L,T
   JZ SAVFLG      ;Go save flag
   XOR   AL,AL
   MOV   CH,BYTE PTR[LENID]
NOFLG:
   DEC   AL
   PUSH  EBX
   JNZ   L0004
   CALL  REGCHK
L0004:   
   POP   EBX
   MOV   AL,DH
   JZ SYMSAV
   CALL  LOOKRET
SYMSAV PROC
   MOV   [SYM],AL
   RET
SYMSAV ENDP

SAVFLG PROC
   MOV   DL,CL    ;Need flag type in DL
   XCHG  [FLAG],CL
   CMP   CL,-1
   MOV   CL,32
   MOV   AL,5
   JZ SYMSAV
SAVFLG ENDP
LETTER ENDP

ERRJ3:   JMP   ERROR

FLGTAB:  DB "tlswb"

FPREG PROC
;Have detected "ST" for 8087 floating point stack register
   MOV   DL,0     ;Default is ST(0)
   CALL  SCANB    ;Get next character
   CMP   AL,"("      ;Specifying register number?
   JNZ   HAVREG
;Get register number
   CALL  NEXTCHR     ;Skip over the "("
   CALL  GETOP    ;A little recursion never hurt anybody
   CMP   AL,CONST ;Better have found a constant
   MOV   CL,20    ;Operand error if not
   JNZ   ERRJ3
   CMP   [DLABEL],0  ;Constant must be defined
   MOV   CL,30
   JNZ   ERRJ3
   MOV   EDX,[_DATA_]  ;Get constant
   CMP   EDX,7     ;Constant must be in range 0-7
   MOV   CL,31
   JA ERRJ3
   MOV   AL,[SYM]
   CMP   AL,")"
   MOV   CL,24
   JNZ   ERRJ3
HAVREG:
   MOV   DH,FREG
   XOR   AL,AL    ;Zero set means register found
   RET

REGCHK PROC
   MOV   EBX,OFFSET ID
   CMP   [EBX],"s"+7400H   ;"st"
   JZ FPREG
   MOV   CL,[EBX]
   INC   EBX
   MOV   AL,[EBX]
   MOV   EBX,OFFSET REGTAB
   MOV   DH,XREG
   MOV   DL,0
   CMP   AL,'x'
   JZ SCANREG
   MOV   DH,REG
   CMP   AL,'l'
   JZ SCANREG
   MOV   DL,4
   CMP   AL,'h'
   JZ SCANREG
   MOV   DH,SREG
   MOV   DL,0
   MOV   EBX,OFFSET SEGTAB
   CMP   AL,'s'
   JZ SCANREG
   MOV   DH,XREG
   CMP   AL,'p'
   JZ PREG
   CMP   AL,'i'
   JNZ   SCANREG_RET
   MOV   DL,6
   MOV   AL,CL
   CMP   AL,'s'
   JZ SCANREG_RET
   INC   DL
   CMP   AL,'d'
SCANREG_RET:
   RET
REGCHK ENDP
PREG PROC
   MOV   DL,4
   MOV   AL,CL
   CMP   AL,'s'
   JZ SCANREG_RET
   INC   DL
   CMP   AL,'b'
   RET
SCANREG_RET:
   RET
PREG ENDP
SCANREG PROC
   MOV   AL,CL
   MOV   ECX,4
   CLD
   MOV   EDI,EBX
   REPNZ   SCASB
   MOV   EBX,EDI
   JNZ   SCANREG_RET
   MOV   AL,CL
   ADD   AL,DL
   MOV   DL,AL
   XOR   AL,AL
SCANREG_RET:
   RET
SCANREG ENDP
FPREG ENDP
SCANREG_RET:
   RET
;-----------------------------------------------
LOOK PROC	;EBX:base of nodes
   MOV   CH,[EBX]
   INC   EBX
   INC   EBX
   INC   EBX
   INC   EBX
   MOV   EDX,OFFSET ID
   CALL  CPSLP
   JZ SCANREG_RET
   XOR   AL,80H
   ROL   AL,1     ;Make end-of-symbol bit least significant
   MOV   CL,AL
   DEC   EBX
   MOV   AL,[EBX] ;EBX: Start of ID in nodes
   XOR   AL,80H
   ROL   AL,1
   CMP   AL,CL

   ADD   EBX,NODESIZE
   JNC   SMALL
   ADD  EBX,4 ;Skip Left Link
SMALL:
   MOV   EDX,[EBX]	;EBX points to LEFT_LINK or RIGHT LINK
   INC   EBX
   INC	 EBX
   INC   EBX
   INC	 EBX
   MOV   AL,DL
   OR    AL,DH ;OR DH,DL
   STC
   JZ ALLRET_RET
   XCHG  EDX,EBX
   JMP LOOK
ALLRET_RET:
   RET

LOOKRET  PROC
   MOV   AL,CH
   CMP   AL,3  ;RET has 3 letters
   JNZ   LOOKUP
   DEC   EBX    ;EBX left link, EBX-1 last char of "RET"
   OR	 [EBX],080H
   MOV   EDX,OFFSET RETSTR+2
CHKRET PROC
   MOV   ESI,EDX
   LODSB
   CMP   AL,[EBX]
   JNZ   LOOKIT
   DEC   EBX
   DEC   EDX
   DEC   CH
   JNZ   CHKRET
   MOV   EDX,[LSTRET]
   MOV   AL,DL
   AND   AL,DH
   INC   AL
   JZ ALLRET
   MOV   EBX,[PC]
   SUB   EBX,EDX
   MOV   AL,BL
   CBW
   CMP   EAX,EBX    ;Signed 8-bit number?
   MOV   AL,1
   JZ ALLRET_RET
ALLRET:
   MOV   EBX,[RETPT]
   MOV   AL,BH
   OR AL,BL
   MOV   AL,0
   JNZ   ALLRET_RET
   MOV   EBX,[_HEAP]
   DEC   EBX
   DEC   EBX
   DEC   EBX
   MOV   [_HEAP],EBX
   XOR   AL,AL
   MOV   [EBX],AL
   MOV   [RETPT],EBX
ALLRET_RET:
   RET
CHKRET ENDP
LOOKRET ENDP
LOOKUP PROC ;EBX:Left link, EBX-1:Last char of Identifier
   DEC   EBX
   OR [EBX],080H	;SET LAST CHAR WITH 0x80
LOOKIT PROC
   MOV   EBX,[BASE]
   MOV   AL,BH
   OR AL,BL
   JZ EMPTY
   CALL  LOOK
   JC _ENTER
   MOV   EDX,4
   ADD   EBX,EDX
   MOV   AL,[EBX]
   OR AL,AL
   JZ LOOKUP_RET
   INC   EBX
   MOV   EDX,[EBX]
   INC   EBX
LOOKUP_RET:
   RET
LOOKIT ENDP
LOOKUP ENDP
LOOK ENDP

_ENTER PROC
   PUSH  EBX    ;Save pointer to link field
   CALL  CREATE      ;Add the node
   POP   ESI
   MOV   [ESI-80],EDX   ;Link new node
   RET         ;Zero was set by CREATE
_ENTER ENDP

EMPTY PROC
   CALL  CREATE
   MOV   [BASE],EDX ;Save node start to BASE
   RET
EMPTY ENDP

CREATE PROC

; Add a new node to the identifier tree. The identifier is at ID with
; bit 7 of the last character set to one. The length of the identifier is
; in LENID, which is ID-4
;
; Node format:
;  4+84+4+4+4+4 =104 ->USE 128
;  1. Length of identifier (4 byte) :
;  2. Identifier (1-80 bytes) :EXTEND TO 1-84, total 84
;  3. Left link (4-byte pointer to alphabetically smaller identifiers) :4
;  4. Right link (4-byte pointer 0 if none larger) :4
;  5. Data field:
;     a. Defined flag (0=undefined, 1=defined) (1 byte) :4
;     b. Value (4 bytes) :4
;
; This routine returns with AL=zero and zero flag set (which indicates
; on return from LOOKUP that it has not yet been defined), EDX points
; to start of new node, and EBX points to data field of new node.

   ;Storage needed for the node ;8 + 6 + 2
   MOV   EBX,[_HEAP]
   XOR   EDX,EDX
   SUB   EBX,NODESIZE    ;Heap grows downward -128
   MOV   [_HEAP],EBX
   XCHG  EDX,EBX
   MOV   EBX,[CODE]   ;Check to make sure there's enough
   ;db 0cch
   CMP   EBX,EDX		;OUT OF MEMORY
   JB SKIP_ABORT
   CALL   ABORT
   RET
SKIP_ABORT:
   PUSH  EDX	;EDX: START POS OF NODE
   MOV   EBX,OFFSET LENID ;EBX: LENID + ID
   XOR   ECX,ECX
   ;MOV   CL,[EBX] ;EBX:ID,CL=id length
   MOV   ECX,4+80
   CLD 
   MOV   ESI,EBX
   MOV   EDI,EDX
   REP   MOVSB       ;Move identifier and length into node
   
   MOV   EBX,EDI
   MOV   EDX,ESI 
   XOR   EAX,EAX
   STOSD ;LEFT LINK
   STOSD ;RIGHT LINK
   STOSD ;ZERO FLAG
   STOSD ;VALUE
   POP   EDX    ;Restore pointer to node start
   RET
CREATE ENDP
CPSLP PROC ;COMPARE EDX: EBX (CH=LENGTH)
   MOV   ESI,EDX
   LODSB
   CMP   AL,[EBX]
   LAHF
   INC   EDX
   INC   EBX
   SAHF
   JNZ   CPSLP_RET
   DEC   CH
   JNZ   CPSLP
CPSLP_RET:
   RET
CPSLP ENDP
GETLAB PROC ;TRY GET LABEL
   MOV   EBX,0
   MOV   [LABPT],EBX
   MOV   [FLAG],-1
   MOV   DH,0
   MOV   AL,[CHR]
   CMP   AL,' '+1
   JC NOT1
   OR DH,001H
NOT1:
   CALL  GETLET
   JC CPSLP_RET
   CMP   AL,':'
   JNZ   LABCHK
   CALL  NEXTCHR
   JMP _LABEL
LABCHK:
   OR AL,AL
   TEST  DH,001H
   JZ CPSLP_RET
_LABEL:
   MOV   AL,[CHKLAB]
   OR AL,AL
   JZ _LABEL_SKIP
   JMP   GETLET
_LABEL_SKIP:
   CALL  LOOKUP ;EBX:Left link,EDX:Last top
   MOV   CL,11
   JNZ   ERR5
   MOV   EDX,[PC]
   MOV    [EBX],1 ;SET FLAG
   INC   EBX
   INC   EBX
   INC   EBX
   INC   EBX
   MOV   [EBX],EDX	;Set Left lik with last top
   MOV   [LABPT],EBX
   JMP   GETLET
CPSLP_RET:
   RET
GETLAB ENDP
ERR5: JMP   ERROR

ASMLIN PROC
   MOV   [MAXFLG],1 ;Allow only B and W flags normally
   MOV   EBX,[PC]
   MOV   [OLDPC],EBX
   CALL  GETLAB
   JNC   ASMLIN_SKIP
   JMP   ENDLN
ASMLIN_SKIP:
   MOV   EBX,OFFSET LENID
   MOV   AL,[EBX]
   MOV   CL,12
   SUB   AL,2
   MOV   CH,AL
   JC ERR5
   INC   EBX
   INC   EBX
   INC   EBX
   INC   EBX
   CMP   [EBX],"f"   ;See if an 8087 mnemonic
   JZ NDPOP
   CMP   AL,5
   JNC   ERR5

LOCATE_OPTAB:
   XOR   EAX,EAX
   MOV   AL,[EBX] ;EBX:LABEL HEAP
   SUB   AL,'a'
   MOV   CL,AL ;CL=AL=ch-'a'
   ;ADD   AL,AL ;
   ;ADD   AL,AL ;
   ADD   EAX,EAX
   ADD   EAX,EAX

   ADD   AL,CL
   ADD   AL,CH
   ;ADD   AL,AL

   ;AL=(AL*5+CH)*4
   ADD   EAX,EAX
   ADD   EAX,EAX

   MOV   EBX,OFFSET OPTAB
   XOR   EDX,EDX
   MOV   EDX,EAX
   ADD   EBX,EDX
   
   MOV   EAX,[EBX];OPTAB+AL =PTR:E3:EQU
   INC   CH ;CH=1+1
   MOV   CL,CH ;CL=CH

   MOV   EBX,EAX
   MOV   AH,[EBX] ;OPERANDS COUNT
   INC   EBX ;Pointer to following string
   OR AH,AH
   JZ OPERR ;AH SHOULD NOT BE 0
FINDOP:
   MOV   CH,CL
   MOV   EDX,OFFSET ID+1
   XCHG  EAX,EBP    ;Save count of opcodes in EBP
   CALL  CPSLP ;CMP EBX,EDX, CH=LENGTH; EBX++,EDX++
   JZ HAVOP
   XCHG  EAX,EBP
   XOR   EDX,EDX
   MOV   DL,CH
   INC   EDX
   INC   EDX
   ;4 bytes ptr
   INC   EDX
   INC   EDX

   ADD   EBX,EDX
   DEC   AH
   JNZ   FINDOP
OPERR:
   MOV   CL,12
   JMP   ERROR

HAVOP:
   ;EBX:Pointer to function
   ;EBX+4:
   MOV   AL,[EBX+4]   ;Get opcode
   JMP   [EBX]

NDPOP:   ;First letter is "F" so must be 8087 opcode ("Numeric Data Processor")
   MOV   [MAXFLG],4 ;Allow all type flags
   INC   EBX
   CMP   [EBX],"n"   ;"No-wait" form?
   MOV   AH,0
   JNZ   SAVNFLG
   MOV   AH,1
   DEC   AL
   INC   EBX    ;Skip over the "N"
SAVNFLG:
   MOV   [NOWAIT],AH ;0 for wait, 1 for no wait
   CMP   AL,1
   JB OPERR    ;Not enough char left for valid opcode?
   CMP   AL,5
   JA OPERR    ;Too many?
   CBW
   XCHG  EAX,EDX    ;Save length in EDX
   MOV   ESI,EDX
   OR [ESI+EBX],80H   ;Set high bit of last character
   MOV   AL,[EBX]     ;Get first char of opcode
   INC   EBX
   SUB   AL,"a"
   JB TRY2XM1     ;Go see if opcode starts with "2"
   CMP   AL,"z"-"a"
   JA OPERR
   CBW
   SHL   EAX,1     ;Double to index into address table
   SHL   EAX,1
   XCHG  EAX,ESI    ;Put in index register
   MOV   EDI,OFFSET NDPTAB ;Get start of opcode table for this letter
   ADD   EDI,ESI
LOOKNDP:
   MOV   AH,[EDI]     ;Number of opcodes starting with this letter
   OR AH,AH
   JZ OPERR    ;Any start with this letter?
FNDNDP:
   INC   EDI
   MOV   ESI,EBX    ;Pointer to start of opcode
   MOV   ECX,EDX    ;Get length of opcode
   REPE CMPSB       ;Compare opcode to table entry
   JZ HAVNDP
   DEC   EDI    ;Back up in case that was last letter
   MOV   AL,80H      ;Look for char with high bit set
ENDOP:
   SCASB
   JA ENDOP
   INC   EDI    ;Skip over info about opcode
   DEC   AH
   JNZ   FNDNDP
OPERRJ:  JMP OPERR

TRY2XM1:
   CMP   AL,"2"-"a"
   JNZ   OPERR
   MOV   EDI,OFFSET XM1
   JMP LOOKNDP

SPECIALOP:
   AND   AL,7     ;Mask to special op number
   JZ _FWAIT      ;If zero, go handle FWAIT
;Handle FNOP
   CMP   [NOWAIT],0 ;Was "N" present (If not opcode was "FOP")
   JZ OPERR
   MOV   AL,9BH      ;Need Wait opcode after all
   CALL  PUT
   MOV   AL,0D9H
   CALL  PUT
   MOV   AL,0D0H
   JMP   PUT

_FWAIT:
   CMP   [NOWAIT],0 ;"FNWAIT" not legal
   JNZ   OPERRJ
   RET         ;Nothing to do - "WAIT" already sent

HAVNDP:
   MOV   ESI,EDI
   CMP   [NOWAIT],0
   JNZ   NWAIT
   MOV   AL,9BH      ;Wait opcode
   CALL  PUT
NWAIT:
   LODSW       ;Get opcode info
   TEST  AL,0F8H     ;Any operand bits set?
   JZ NOOPS    ;If no operands, output code
   TEST  AL,78H      ;Special case?
   JZ SPECIALOP
   PUSH  EAX
   CALL  GETSYM      ;See if any operands
   POP   ECX
   CMP   AL,";"
   JZ NOOPCHK
   CMP   AL,EOL
   JZ NOOPCHK
   CMP   AL,FREG     ;Is it 8087 register?
   JNZ   MEMOP
   XCHG  EAX,ECX
   TEST  AL,ONEREG   ;One register OK as operand?
   JNZ   PUTREG      ;Yes - save it
   TEST  AL,20H      ;Memory-only operation?
   MOV   CL,20
   JNZ   ERRJ4
   TEST  AL,18H      ;Two-register operation?
   JPE   ERRJ4    ;Must be exactly one bit set
   PUSH  EDX    ;Save register number
   PUSH  EAX    ;Save opcode
   CALL  GETSYM
   CMP   AL,","
   MOV   CL,15H
   JNZ   ERRJ4
   CALL  GETSYM
   MOV   CL,20
   CMP   AL,FREG
   JNZ   ERRJ4
   POP   EAX
   POP   EBX
   XOR   AL,2     ;Flip "POP" bit
   AND   AL,0FBH     ;Reset direction bit to ST(0)
   OR BL,BL    ;Is first register ST(0)?
   JZ ST0DEST
   XCHG  EDX,EBX
   OR BL,BL    ;One of these must be ST(0)
   JNZ   ERRJ4
   XOR   AL,4     ;Flip direction
   JMP   PUTREG
ST0DEST:
   TEST  AL,2     ;Is POP bit set?
   JNZ   ERRJ4    ;Don't allow destination ST(0) then pop
PUTREG:
   AND   AH,0F8H     ;Zero out register field
   OR AH,DL
   OR AH,0C0H
   PUSH  EAX
   CALL  GETSYM      ;Get to next symbol
   POP   EAX
   JMP   NOOPS

NOOPCHK:
   XCHG  EAX,ECX
   TEST  AL,80H      ;Is no operands OK?
   MOV   CL,20
   JNZ   ERRJ4
NOOPS:
;First test for FDIV or FSUB and reverse "R" bit if "D" bit is set
   PUSH  EAX
   AND   EAX,0E005H
   CMP   EAX,0E004H
   POP   EAX
   JNZ   NOREV
   XOR   AH,8     ;Reverse "R" bit
NOREV:
   AND   AL,7
   OR AL,0D8H     ;ESC hook
   CALL  PUT
   MOV   AL,AH
   JMP   PUT

BADFLAG:
   MOV   CL,20H
ERRJ4:   JMP   ERROR

MEMOP:
   PUSH  ECX    ;Save opcode
   CALL  GETOP1      ;Get memory operand
   CMP   AL,UNDEFID  ;Is it?
   MOV   CL,20
   JNZ   ERRJ4
   POP   EAX
   TEST  AL,20H      ;Does it have memory format field?
   JNZ   GETFORMAT
   TEST  AL,8     ;Check if any memory operand legal
   JZ ERRJ4
   TEST  AL,10H      ;Check for 2-op arithmetic
   JNZ   PUTMEM      ;If not, just use as plain memory op
GETFORMAT:
   AND   AL,0F9H     ;Zero memory format bits
   MOV   CL,[FLAG]
   DEC   CL    ;Must now be in range 0-3
   JL BADFLAG
   MOV   CH,AL    ;Save opcode byte
   SHR   AL,1     ;Put format bits in bits 2 & 3
   AND   AL,0CH
   OR AL,CL    ;Combine format bits with flag
   MOV   EBX,FORMATTAB
   XLATB
   OR AL,AL    ;Valid combination?
   JS BADFLAG
   OR AH,AL    ;Possibly set new bits in second byte
   OR AL,CH    ;Set memory format bits
PUTMEM:
   AND   AL,7
   OR AL,0D8H
   CALL  PUT
   MOV   AL,AH
   AND   AL,38H
   OR AL,DL    ;Combine addressing mode
   JMP   PUTADD
ASMLIN ENDP

FORMATTAB:
;There are 16 entries in this table. The 4-bit index is built like this:
;  Bit 3    0 for normal memory ops, 1 if extended is OK
;  Bit 2    0 for integer, 1 for real
;  Bit 0 & 1   Flag: 00=W, 01=S, 10=L, 11=T
;
;The entries in the table are used as two 3-bit fields. Bits 0-2 are ORed
;into the first byte of the opcode for the Memory Format field. Bits 3-6
;are ORed into the second byte to modify the opcode for extended operands.
;If bit 7 is set, then that combination is illegal.

   DB 6,2,80H,80H ;Normal integers
   DB 80H,0,4,80H ;Normal reals
   DB 6,2,2EH,80H ;Extended integers
   DB 80H,0,4,2BH ;Extended reals

GRP1 PROC
   MOV   ECX,8A09H
   CALL  MROPS
   MOV   ECX,0C6H
   MOV   AL,BH
   CMP   AL,UNDEFID
   JNZ   L0006
   CALL  STIMM
L0006:   
   AND   AL,1
   JZ BYTIMM
   MOV   AL,0B8H
   OR AL,BL
   CALL  PUT
   JMP   PUTWOR

BYTIMM:
   MOV   AL,0B0H
   OR AL,BL
   CALL  PUT
PUTBJ PROC
	JMP   PUTBYT
PUTBJ ENDP
IMMED PROC
   MOV   AL,BH
   CMP   AL,UNDEFID
   JZ STIMM
   MOV   AL,BL
   OR AL,AL
   JZ IMM_RET
   MOV   AL,BH
   CALL  IMM
   OR AL,0C0H
   CALL  PUT
FINIMM PROC
   MOV   AL,CL
   POP   ECX
   TEST  AL,1
   JZ PUTBJ
   CMP   AL,83H
   JZ PUTBJ
   JMP   PUTWOR
FINIMM ENDP
IMM_RET:
	RET
IMMED ENDP

STIMM PROC
   MOV   AL,[FLAG]
   CALL  IMM
   CALL  PUTADD
   JMP FINIMM
STIMM ENDP

IMM PROC
   AND   AL,1
   OR AL,CL
   MOV   CL,AL
   CALL  PUT
   MOV   AL,CH
   AND   AL,38H
   OR AL,BL
IMM_RET:
   RET
IMM ENDP
GRP1 ENDP

PUT PROC
;Save byte in AL as pure code, with intermediate code bits 00. AL and
;EDI destroyed, no other registers affected.
   PUSH  EBX
   PUSH  ECX
   MOV   CH,0     ;Flag as pure code
   CALL  GEN
   POP   ECX
   POP   EBX
   RET
PUT ENDP

GEN PROC
;Save byte of code in AL, given intermediate code bits in bits 7&8 of CH.
   CALL  PUTINC      ;Save it and bump code pointer
GEN1 PROC
   MOV   AL,[RELOC]
   RCL   CH,1
   RCL   AL,1
   RCL   CH,1
   RCL   AL,1
   MOV   [RELOC],AL
   MOV   EBX,OFFSET BCOUNT
   DEC   BYTE PTR[EBX]
   JNZ   GEN1_RET
   MOV   BYTE PTR[EBX],4
   MOV   EBX,OFFSET RELOC
   MOV   AL,[EBX]
   MOV   BYTE PTR[EBX],0
   MOV   EDI,[IY]
   MOV   [EDI],AL
   MOV   EBX,[CODE]
   MOV   [IY],EBX
   INC   EBX
   MOV   [CODE],EBX
GEN1_RET:
   RET
GEN1 ENDP
GEN ENDP
PUTINC PROC
   INC   [PC]
PUTCD PROC
   MOV   EDI,[CODE]
;PUSH ESI
;LEA ESI,CODE_START
;ADD ESI,10H
;CMP EDI,ESI
;JB SKIP_IT
;	NOP
;SKIP_IT:
;POP ESI
   STOSB
   MOV   [CODE],EDI
   RET
PUTCD ENDP
PUTINC ENDP

PUTWOR PROC
;Save the word value described by [DLABEL] and [DATA] as code. If defined,
;two bytes of pure code will be produced. Otherwise, appropriate intermediate
;code will be generated.
   PUSH  ECX
   MOV   CH,80H
   PUSH  EDX
   PUSH  EBX
   JMP PUTBW
PUTWOR ENDP

PUTBYT PROC
;Same as PUTWOR, above, but for byte value.
   PUSH  ECX
   MOV   CH,40H
   PUSH  EDX
   PUSH  EBX
   MOV   EBX,[DLABEL]
   MOV   AL,BH
   OR AL,BL
   JNZ   PUTBW
   MOV   EBX,[_DATA_]
   OR AL,BH
   JZ PUTBW
   INC   BH
   JZ PUTBW
   MOV   CL,31
   JMP   ERROR
PUTBYT ENDP

PUTBW PROC
   MOV   EDX,[DLABEL]
   MOV   EBX,[_DATA_]
PUTCHK PROC
   OR EDX,EDX
   JZ NOUNDEF
   MOV   AL,DL
   CALL  PUTCD
   MOV   AL,DH
   CALL  PUTCD
   MOV   AL,BL
   CALL  PUTINC
   MOV   AL,BH
   TEST  CH,080H
   JZ SMPUT
   CALL  GEN
   JMP PRET
SMPUT:
   CALL  PUTCD
   CALL  GEN1
PRET:
   POP   EBX
   POP   EDX
   POP   ECX
   RET
PUTCHK ENDP
PUTBW ENDP

NOUNDEF PROC
   MOV   AL,BL
   MOV   CL,BH
   PUSH  ECX
   MOV   CH,0
   CALL  GEN
   POP   ECX
   MOV   AL,CL
   TEST  CH,080H
   MOV   CH,0
   JZ PRET
   CALL  GEN
   JMP PRET
PRET:
   POP   EBX
   POP   EDX
   POP   ECX
   RET
NOUNDEF ENDP

PUTADD PROC
;Save complete addressing mode. Addressing mode is in AL; if this is a register
;operation (>=C0), then the one byte will be saved as pure code. Otherwise,
;the details of the addressing mode will be investigated and the optional one-
;or two-byte displacement will be added, as described by [_ADDR] and [ALABEL].
   PUSH  ECX
   PUSH  EDX
   PUSH  EBX
   MOV   CH,0
   MOV   CL,AL
   CALL  GEN      ;Save the addressing mode as pure code
   MOV   AL,CL
   MOV   CH,80H
   AND   AL,0C7H
   CMP   AL,6
   JZ TWOBT    ;Direct address?
   AND   AL,0C0H
   JZ PRET     ;Indirect through reg, no displacement?
   CMP   AL,0C0H
   JZ PRET     ;Register to register operation?
   MOV   CH,AL    ;Save whether one- or two-byte displacement
TWOBT:
   MOV   EBX,[_ADDR]
   MOV   EDX,[ALABEL]
   JMP PUTCHK
PRET:
   POP   EBX
   POP   EDX
   POP   ECX
   RET

PUTADD ENDP

GRP2 PROC
   CALL  GETOP
   MOV   ECX,0FF30H
   CMP   AL,UNDEFID
   JZ PMEM
   MOV   CH,50H
   CMP   AL,XREG
   JZ PXREG
   MOV   CH,6
   CMP   AL,SREG
   JNZ   GRP2_SKIP
   JMP   PACKREG
GRP2_SKIP:
   MOV   CL,20
   JMP   ERROR
GRP2 ENDP

PMEM PROC
   MOV   AL,CH
   CALL  PUT
   MOV   AL,CL
   OR AL,DL
   JMP   PUTADD
PMEM ENDP

PXREG PROC
   MOV   AL,CH
   OR AL,DL
   JMP   PUT
PXREG ENDP

GRP3 PROC
   CALL  GETOP
   PUSH  EDX
   CALL  GETOP2
   POP   EBX
   MOV   ECX,8614H
   MOV   AL,SREG
   CMP   AL,BH
   JZ ERR6
   CMP   AL,DH
   JZ ERR6
   MOV   AL,CONST
   CMP   AL,BH
   JZ ERR6
   CMP   AL,DH
   JZ ERR6
   MOV   AL,UNDEFID
   CMP   AL,BH
   JZ EXMEM
   CMP   AL,DH
   JZ EXMEM1
   MOV   AL,BH
   CMP   AL,DH
   MOV   CL,22
   JNZ   ERR6
   CMP   AL,XREG
   JZ L0008
   CALL  RR1
L0008:         ;RR1 never returns
   MOV   AL,BL
   OR AL,AL
   JZ EXACC
   XCHG  EDX,EBX
   MOV   AL,BL
   OR AL,AL
   MOV   AL,BH
   JZ EXACC
   CALL  RR1
EXACC:
   MOV   AL,90H
   OR AL,DL
   JMP   PUT
GRP3 ENDP

EXMEM:
   XCHG  EDX,EBX
EXMEM1:
   CMP   AL,BH
   JZ ERR6
   MOV   CL,1  ;Flag word as OK
   CALL  NOTAC ;NOTAC never returns
ERR6: JMP   ERROR

GRP4 PROC
   PUSH  EAX
   CALL  GETOP
   POP   ECX
   XCHG  CL,CH
   CMP   AL,CONST
   JZ FIXED
   SUB   AL,XREG
   DEC   DL
   DEC   DL
   OR AL,DL
   MOV   CL,20
   JNZ   ERR6
   MOV   AL,CH
   OR AL,8
   JMP   PUT
FIXED:
   MOV   AL,CH
   CALL  PUT
   JMP   PUTBYT
GRP4 ENDP

GRP5 PROC
   PUSH  EAX
   CALL  GETOP
   MOV   CL,20
   CMP   AL,CONST
   JNZ   ERR6
   MOV   EBX,[DLABEL]
   MOV   AL,BH
   OR AL,BL
   MOV   CL,30
   JNZ   ERR6
   MOV   EBX,[_DATA_]
   POP   EAX
   OR AL,AL
   JZ _ORG
   DEC   AL
   JZ DSJ
   DEC   AL
   JZ _EQU
   DEC   AL
   JZ PUTOP
   JMP   _IF
PUTOP PROC
   MOV   AL,-3
   JMP NEWLOC
_ALIGN PROC
   MOV   AL,BYTE PTR[PC]
   AND   AL,1
   JZ _EQU_RET
   MOV   EBX,1
DSJ PROC
   XCHG  EDX,EBX
   MOV   EBX,[PC]
   ADD   EBX,EDX
   MOV   [PC],EBX
   XCHG  EDX,EBX
   MOV   AL,-4
   JMP NEWLOC
DSJ ENDP
_EQU_RET:
	RET
_ALIGN ENDP
PUTOP ENDP
_EQU PROC
   XCHG  EDX,EBX
   MOV   EBX,[LABPT]
   MOV   AL,BH
   OR AL,BL
   MOV   CL,34
   JZ ERR7
   MOV   [EBX],DL
   INC   EBX
   MOV   [EBX],DH
_EQU_RET:
   RET
_EQU ENDP
GRP5 ENDP

_ORG PROC
   MOV   [PC],EBX
   MOV   AL,-2
NEWLOC PROC
   CALL  PUTCD
   MOV   AL,BL
   CALL  PUTCD
   MOV   AL,BH
   CALL  PUTCD
   MOV   CH,0C0H
   JMP   GEN1
NEWLOC ENDP
_ORG ENDP

GRP6 PROC
   MOV   CH,AL
   MOV   CL,4
   CALL  MROPS
   MOV   CL,23
ERR7 PROC
	JMP   ERROR
ERR7 ENDP
GRP6 ENDP

GRP7 PROC
   MOV   CH,AL
   MOV   CL,1
   CALL  MROPS
   MOV   CL,80H
   MOV   EDX,[DLABEL]
   MOV   AL,DH
   OR AL,DL
   JNZ   ACCJ
   XCHG  EDX,EBX                                                                                                                                 
   MOV   EBX,[_DATA_]
   MOV   AL,BL
   CBW
   CMP   EAX,EBX
   XCHG  EDX,EBX
   JNZ   ACCJ
   OR CL,002H
ACCJ: JMP   ACCIMM
GRP7 ENDP
GRP8 PROC
   MOV   CL,AL
   MOV   CH,0FEH
   JMP ONEOP
GRP8 ENDP
GRP9 PROC
   MOV   CL,AL
   MOV   CH,0F6H
ONEOP PROC
   PUSH  ECX
   CALL  GETOP
ONE PROC
   MOV   CL,26
   CMP   AL,CONST
   JZ ERR7
   CMP   AL,SREG
   MOV   CL,22
   JZ ERR7
   POP   ECX
   CMP   AL,UNDEFID
   JZ MOP
   AND   AL,1
   JZ ROP
   TEST  CL,001H
   JZ ROP
   MOV   AL,CL
   AND   AL,0F8H
   OR AL,DL
   JMP   PUT
ONE ENDP
ONEOP ENDP
GRP9 ENDP
MOP:
   MOV   AL,[FLAG]
   AND   AL,1
   OR AL,CH
   CALL  PUT
   MOV   AL,CL
   AND   AL,38H
   OR AL,DL
   JMP   PUTADD
ROP PROC
   OR AL,CH
   CALL  PUT
   MOV   AL,CL
   AND   AL,38H
   OR AL,0C0H
   OR AL,DL
   JMP   PUT
ROP ENDP
GRP10 PROC
   MOV   CL,AL
   MOV   CH,0F6H
   PUSH  ECX
   CALL  GETOP
   MOV   CL,20
   MOV   AL,DL
   OR AL,AL
   JNZ   ERRJ1
   MOV   AL,DH
   CMP   AL,XREG
   JZ G10
   CMP   AL,REG
ERRJ1:   JNZ   ERR8
GRP10 ENDP
G10 PROC
   PUSH  EAX
   CALL  GETOP
   POP   EAX
   AND   AL,1
   MOV   [FLAG],AL
   MOV   AL,DH
G10 ENDP
ONEJ: JMP ONE

GRP11 PROC
   CALL  PUT
   MOV   AL,0AH
   JMP   PUT
GRP11 ENDP
GRP12 PROC
   MOV   CL,AL
   MOV   CH,0D0H
   PUSH  ECX
   CALL  GETOP
   MOV   AL,[SYM]
   CMP   AL,','
   MOV   AL,DH
   JNZ   ONEJ
   PUSH  EDX
   CALL  GETOP
   SUB   AL,REG
   MOV   CL,20
   DEC   DL
   OR AL,DL
   JNZ   ERR8
   POP   EDX
   MOV   AL,DH
   POP   ECX
   OR CH,002H
   PUSH  ECX
   JMP   ONE
GRP12 ENDP
GRP13 PROC
   MOV   CH,AL
   MOV   CL,1
   CALL  MROPS
   MOV   CL,80H
ACCIMM PROC
   CALL  IMMED
   OR CH,004H
   AND   CH,0FDH
AIMM PROC
   MOV   AL,BH
   AND   AL,1
   LAHF
   PUSH  EAX
   OR AL,CH
   CALL  PUT
   POP   EAX
   SAHF
   JNZ   AIMM_SKIP
   JMP   PUTBYT
AIMM_SKIP:
   JMP   PUTWOR
AIMM ENDP
ACCIMM ENDP
GRP13 ENDP

ERR8: JMP   ERROR

GRP14 PROC
;JMP and CALL mnemonics
   LAHF
   XCHG  AH,AL
   PUSH  EAX
   XCHG  AH,AL
   MOV   [MAXFLG],3 ;Allow "L" flag
   CALL  GETOP
   CMP   AL,CONST
   JZ DIRECT
   MOV   CL,20
   CMP   AL,REG
   JZ ERR8
   CMP   AL,SREG
   JZ ERR8
   CMP   AL,XREG
   JNZ   NOTRG
   OR DL,0C0H
NOTRG:
;Indirect jump. DL has addressing mode.
   MOV   AL,0FFH
   CALL  PUT
   POP   EAX
   XCHG  AH,AL
   SAHF
   AND   AL,38H
   OR AL,DL
   MOV   CH,[FLAG]
   CMP   CH,3     ;Flag "L" present?
   JZ PUTADDJ     ;If so, do inter-segment
   MOV   CL,27H
   CMP   CH,-1    ;Better not be a flag
   JNZ   ERR8
   AND   AL,0F7H     ;Convert to intra-segment
PUTADDJ:
   JMP   PUTADD
GRP14 ENDP

DIRECT PROC
   MOV   AL,[SYM]
   CMP   AL,','
   JZ LONGJ
   POP   EAX
   XCHG  AH,AL
   SAHF
   DEC   AL
   CMP   AL,0E9H
   JZ GOTOP
   MOV   AL,0E8H
GOTOP:
   CALL  PUT
   MOV   EDX,[PC]
   INC   EDX
   INC   EDX
   SUB   [_DATA_],EDX
   JMP   PUTWOR
LONGJ:
   POP   EAX
   XCHG  AH,AL
   SAHF
   CALL  PUT
   CALL  PUTWOR
   CALL  GETOP
   MOV   CL,20
   CMP   AL,CONST
   JNZ   ERR8
   JMP   PUTWOR
DIRECT ENDP

GRP16 PROC
;RET mnemonic
   LAHF
   XCHG  AH,AL
   PUSH  EAX
   XCHG  AH,AL
   CALL  GETSYM
   CMP   AL,5
   JZ LONGR
   CMP   AL,EOL
   JZ NODEC
   CMP   AL,';'
   JZ NODEC
GETSP:
   CALL  GETOP1
   POP   ECX
   CMP   AL,CONST
   MOV   CL,20
   JNZ   ERR9
   MOV   AL,CH
   AND   AL,0FEH
   CALL  PUT
   JMP   PUTWOR
LONGR:
   CMP   DL,3     ;Is flag "L"?
   MOV   CL,27H
   JNZ   ERR10    ;If not, bad flag
   POP   EAX
   XCHG  AH,AL
   SAHF
   OR AL,8
   LAHF
   XCHG  AH,AL
   PUSH  EAX
   XCHG  AH,AL
NOTLON:
   CALL  GETSYM
   CMP   AL,EOL
   JZ DORET
   CMP   AL,';'
   JZ DORET
   CMP   AL,','
   JNZ   L0011
   CALL  GETSYM
L0011:   
   JMP GETSP
GRP16 ENDP
NODEC PROC
;Return is intra-segment (short) without add to ESP. 
;Record position for RET symbol.
   MOV   EBX,[PC]
   MOV   [LSTRET],EBX
   XCHG  EDX,EBX
   MOV   EBX,[RETPT]
   MOV   AL,BH
   OR AL,BL
   JZ DORET
   MOV   [EBX],1
   INC   EBX
   MOV   [EBX],EDX
   MOV   EBX,0
   MOV   [RETPT],EBX
DORET PROC
   POP   EAX
   XCHG  AH,AL
   SAHF
   JMP   PUT
DORET ENDP
NODEC ENDP

GRP17 PROC
   CALL  PUT
   CALL  GETOP
   CMP   AL,CONST
   MOV   CL,20
ERR9 PROC
   JNZ   ERR10
   MOV   EBX,[_DATA_]
   MOV   EDX,[PC]
   INC   EDX
   SUB   EBX,EDX
   MOV   [_DATA_],EBX
   CALL  PUTBYT
   MOV   EBX,[DLABEL]
   MOV   AL,BH
   OR AL,BL
   JNZ   ERR9_RET
   MOV   EBX,[_DATA_]
   MOV   AL,BL
   CBW
   CMP   EAX,EBX    ;Signed 8-bit number?
   JZ ERR9_RET
   MOV   CL,31
ERR10 PROC
	JMP   ERROR
ERR10 ENDP

ERR9_RET:
   RET
ERR9 ENDP
GRP17 ENDP

GRP18 PROC
   CALL  GETOP
   CMP   AL,CONST
   MOV   CL,20
   JNZ   ERR10
   MOV   EBX,[DLABEL]
   MOV   AL,BH
   OR AL,BL
   JNZ   GENINT
   MOV   EBX,[_DATA_]
   MOV   EDX,3
   SBB   EBX,EDX
   JNZ   GENINT
   MOV   AL,0CCH
   JMP   PUT
GENINT PROC
   MOV   AL,0CDH
   CALL  PUT
   JMP   PUTBYT
GENINT ENDP
GRP18 ENDP

GRP19 PROC   ;ESC opcode
   CALL  GETOP
   MOV   CL,20
   CMP   AL,CONST
   JNZ   ERRJ     ;First operand must be immediate
   MOV   CL,1EH
   TEST  [DLABEL],-1 ;See if all labels have been defined
   JNZ   ERRJ
   MOV   EAX,[_DATA_]
   CMP   EAX,64    ;Must only be 6 bits
   MOV   CL,1FH
   JNB   ERRJ
   MOV   BL,AL    ;Save for second byte
   SHR   AL,1
   SHR   AL,1
   SHR   AL,1
   OR AL,0D8H     ;ESC opcode
   CALL  PUT
   PUSH  EBX
   CALL  GETOP2
   POP   EBX
   AND   BL,7     ;Low 3 bits of first operand
   SHL   BL,1
   SHL   BL,1
   SHL   BL,1
   CMP   AL,UNDEFID  ;Check for memory operand
   JZ ESCMEM
   CMP   AL,CONST ;Check for another immediate
   JZ ESCIMM
   MOV   CL,20
GRP19 ENDP
ERRJ: JMP   ERROR

ESCMEM PROC
   OR BL,DL    ;Combine mode with first operand
   MOV   AL,BL
   JMP   PUTADD
ESCMEM ENDP

ESCIMM PROC
   MOV   CL,1EH
   TEST  [DLABEL],-1 ;See if second operand is fully defined
   JNZ   ERRJ
   MOV   EAX,[_DATA_]
   MOV   CL,1FH
   CMP   EAX,8     ;Must only be 3 bit value
   JNB   ERRJ
   OR AL,BL    ;Combine first and second operands
   OR AL,0C0H     ;Force "register" mode
   JMP   PUT
ESCIMM ENDP

GRP20 PROC
   MOV   CH,AL
   MOV   CL,1
   CALL  MROPS
   MOV   CL,0F6H
   CALL  IMMED
   MOV   CH,0A8H
   JMP   AIMM
GRP20 ENDP
GRP21 PROC
   CALL  GETOP
   CMP   AL,SREG
   MOV   CL,28
   JNZ   ERRJ
   MOV   CH,26H
PACKREG PROC
   MOV   AL,DL
   ADD   AL,AL
   ADD   AL,AL
   ADD   AL,AL
   OR AL,CH
   JMP   PUT
PACKREG ENDP
GRP21 ENDP
GRP22 PROC
   CALL  GETOP
   MOV   ECX,8F00H
   CMP   AL,UNDEFID
   JNZ   GRP22_SKIP
   JMP   PMEM
GRP22_SKIP:
   MOV   CH,58H
   CMP   AL,XREG
   JNZ   GRP22_SKIP2
   JMP   PXREG
GRP22_SKIP2:
   MOV   CH,7
   CMP   AL,SREG
   JZ PACKREG
   MOV   CL,20
GRP22 ENDP
ERR11:   JMP   ERROR
GRP23 PROC
   MOV   [DATSIZ],AL
GETDAT:
   CALL  GETSYM
   MOV   AL,2
   CALL  VAL1
   MOV   AL,[SYM]
   CMP   AL,','
   MOV   AL,[DATSIZ]
   JNZ   ENDDAT
   CALL  SAVDAT
   JMP GETDAT
ENDDAT:
   CMP   AL,2
   JNZ   SAVDAT
   MOV   EBX,[_DATA_]
   LAHF
   OR BL,080H
   SAHF
   MOV   [_DATA_],EBX
SAVDAT:
   OR AL,AL
   JZ SAVDAT_SKIP
   JMP   PUTBYT
SAVDAT_SKIP:
   JMP   PUTWOR
GRP23 ENDP
_IF PROC
   OR EBX,EBX
   JZ SKIPCD
   INC   [IFFLG]
   RET
_IF ENDP
SKIPCD PROC
   INC   [CHKLAB]
SKIPLP:
   XOR   AL,AL
   CALL  NEXLIN
   CALL  NEXTCHR
   CMP AL,1AH
   JZ _END
   CALL  GETLAB
   JC SKIPLP
   MOV   EDI,OFFSET LENID
   MOV   ESI,OFFSET IFEND
   MOV   CH,0
   MOV   CL,[EDI]
   INC   CL
   REPE CMPSB
   JZ ENDCOND
   MOV   EDI,OFFSET LENID
   MOV   ESI,OFFSET IFNEST
   MOV   CL,[EDI]
   INC   CL
   REPE CMPSB
   JNZ   SKIPLP
   INC   [CHKLAB]
   JMP SKIPLP

ENDCOND:
   DEC   [CHKLAB]
   JNZ   SKIPLP
   RET
SKIPCD ENDP

_ENDIF PROC
   MOV   AL,[IFFLG]
   MOV   CL,36
   DEC   AL
   JS ERRJMP
   MOV   [IFFLG],AL
   RET
_ENDIF ENDP

ERRJMP:  JMP   ERROR

;*********************************************************************
;
;  PASS 2
;
;*********************************************************************
REINIT PROC
;----------------------------
   MOV   [BUFPT],OFFSET  SRCBUF
   MOV   [HEXCNT],-5   ;FLAG HEX BUFFER AS EMPTY
   MOV   [LSTPNT],OFFSET  LSTBUF
   MOV   [HEXPNT],OFFSET  HEXBUF
   XOR   EAX,EAX
   MOV   [ERRCNT],EAX
   MOV   [PC],EAX
   MOV   [LINE],EAX   ;Current line number
   MOV   [HEXADD],OBJECT
   
   PUSH SEEK_SET
   PUSH 0
   PUSH [SRCFILE]
   CALL fseek
   ADD ESP,12

   XOR   EAX,EAX
   MOV   [COUNT],AL
   MOV   CH,1
   MOV   ESI,OFFSET CODE_START
;------------------------
   RET
REINIT ENDP

_END PROC
   MOV   DL,4
WREND:
   MOV   CH,0FFH
   MOV   AL,CH
   CALL  GEN
   DEC   DL
   JNZ   WREND
   CALL  REINIT

FIXLINE PROC
   MOV   EDI,OFFSET CODE_START ;Store code over used up intermediate code
   XOR   AL,AL
   MOV   [SPC],AL ;No "special" yet (ORG, PUT, DS)
   MOV   [_ERR],AL   ;No second pass errors yet
NEXBT:
   SHL   CL,1     ;Shift out last bit of previous code
   DEC   CH    ;Still have codes left?
   JNZ   TESTTYP
   LODSB       ;Get next flag byte
   MOV   CL,AL
   MOV   CH,4
TESTTYP:
   SHL   CL,1     ;Set flags based on two bits
   ;JO FIXUP
   LODSB
   JC EMARK
OBJBT:
   STOSB
   JMP NEXBT

FIXUP:
;Either a word or byte fixup is needed from a forward reference
   LODSB       ;Get pointer to symbol
   XCHG  EAX,EBX
   LODSB       ;Get constant part
   ADD   EAX,[EBX+1]   ;Add symbol value to constant part
   CMP   [EBX],0  ;See if symbol got defined
   JNZ   HAVDEF
   MOV   [_ERR],100 ;Undefined - flag error
   XOR   EAX,EAX
HAVDEF:
   OR CL,CL    ;See if word or byte fixup
   JS DEFBYT
   STOSW
   JMP NEXBT

DEFBYT:
   MOV   EDX,EAX
   CBW         ;Extend sign
   CMP   EAX,EDX    ;See if in range +127 to -128
   JZ OBJBT    ;If so, it's always OK
   NOT   AH    ;Check for range +255 to -256
   CMP   AH,DH
   JNZ   RNGERR      ;Must always be in this range
;Check for short jump. If so, we're out of range; otherwise we're OK
   CMP   EDI,OFFSET CODE_START+1  ;Only one other byte on line?
   JNZ   OBJBT    ;Can't be short jump if not
   MOV   AL,[CODE_START]  ;Get the first byte of this line
   CMP   AL,0EBH     ;Direct short jump?
   JZ RNGERR
   AND   AL,0FCH
   CMP   AL,0E0H     ;LOOP or JCXZ instruction?
   JZ RNGERR
   AND   AL,0F0H
   CMP   AL,70H      ;Conditional jump?
   MOV   AL,DL    ;Get code byte in AL
   JNZ   OBJBT    ;If not, we're OK
RNGERR:
   MOV   [_ERR],101 ;Value out of range
   JMP OBJBT

FINIJ:  
	RET ;
;JMP   FINI

EMARK:
   CMP   AL,-1    ;End of file?
   JZ FINIJ
   CMP   AL,-10      ;Special item?
   JA SPEND
   PUSH  ECX
   PUSH  ESI
   PUSH  EAX    ;Save error code
   MOV   AH,[LSTDEV]
   AND   AH,0FEH     ;Reset error indicator
   OR AL,[_ERR]   ;See if any errors on this line
   JZ NOERR
   OR AH,1     ;Send line to console if error occured
NOERR:
   MOV   [LSTDEV],AH
   MOV   ECX,EDI
   CALL  STRTLIN     ;Print address of line
   MOV   ESI,OFFSET CODE_START
   SUB   ECX,ESI    ;Get count of bytes of code
   JZ SHOLIN
CODLP:
   LODSB
   CALL  SAVCD    ;Ouput code to HEX and PRN files
   LOOP  CODLP
SHOLIN:
   MOV   AL,0
   XCHG  AL,[COUNT]
   MOV   ECX,7     ;Allow 7 bytes of code per line
   SUB   CL,AL
   MOV   AL,' '
   JZ NOFIL
BLNK:          ;Put in 3 blanks for each byte not present
   CALL  LIST
   CALL  LIST
   CALL  LIST
   LOOP  BLNK
NOFIL:
   CALL  OUTLIN
   POP   EAX    ;Restore error code
   CALL  REPERR
   MOV   AL,[_ERR]
   CALL  REPERR
   POP   ESI
   POP   ECX
   MOV   AL,[SPC] ;Any special funtion?
   OR AL,AL
   JNZ   SPCFUN
   JMP   FIXLINE

SPEND:
   MOV   [SPC],AL ;Record special function
   LODSW       ;Get it's data
   MOV   [_DATA_],EAX
   JMP   NEXBT

SPCFUN:
   MOV   EDX,[_DATA_]
   CMP   AL,-2
   JZ DORG
   CMP   AL,-3
   JZ DPUT
DDS:
;Handle DS pseudo-op
   ADD   [PC],EDX
   ADD   [HEXADD],EDX
   JMP   FIXLINE

DORG:
;Handle ORG pseudo-op
   MOV   [PC],EDX
   JMP   FIXLINE

DPUT:
;Handle PUT pseudo-op
   MOV   [HEXADD],EDX
   JMP   FIXLINE
FIXLINE ENDP
OUTLIN PROC
;Copy the source line to the ouput device. Line will be preceded by
;assembler-generated line number. This routine may be called several times
;on one line (once for each line of object code bytes), so it sets a flag
;so the line will only be output on the first call.
   MOV   AL,-1
   XCHG  AL,[LINFLG]
   OR AL,AL
   JNZ   CRLF     ;Output line only if first time
   MOV   EAX,[LINE]
   INC   EAX
   MOV   [LINE],EAX
   MOV   BH,0     ;No leading zero suppression
   CALL  OUT10
   MOV   AL," "
   CALL  LIST
   PUSH  ESI    ;Save the only register destroyed by NEXTCHR
OUTLN:
   CALL  NEXTCHR
   CALL  LIST
   CMP   AL,10    ;Output until linefeed found
   JNZ   OUTLN
   POP   ESI
   RET
OUTLIN ENDP

CRLF PROC
   MOV   AL,13
   CALL  LIST
   MOV   AL,10
   CALL  LIST
   RET
CRLF ENDP

PRTCNT PROC
   MOV   EAX,[ERRCNT]
   MOV   EBX,OFFSET ERCNTM
PRNT10 PROC
   PUSH  EAX
   CALL  PRINT
   POP   EAX
   MOV   BH,"0"-" "  ;Enable leading zero suppression
   CALL  OUT10
   CALL  CRLF
   RET

OUT10 PROC
   XOR   EDX,EDX
   MOV   EDI,10000
   DIV   EDI
   OR AL,AL    ;>10,000?
   JNZ   LEAD
   SUB   AL,"0"-" "  ;Convert leading zero to blank
LEAD:
   ADD   AL,"0"
   CALL  LIST
   XCHG  EAX,EDX
   MOV   BL,100
   DIV   BL
   MOV   BL,AH
   CALL  HIDIG    ;Convert to decimal and print 1000s digit
   CALL  DIGIT    ;Print 100s digit
   MOV   AL,BL
   CALL  HIDIG    ;Convert to decimal and print 10s digit
   MOV   BH,0     ;Ensure leading zero suppression is off
   JMP DIGIT

HIDIG PROC
   AAM         ;Convert binary to unpacked BCD
   OR EAX,3030H ;Add "0" bias
DIGIT PROC
   XCHG  AL,AH
   CMP   AL,"0"
   JZ SUPZ
   MOV   BH,0     ;Turn off zero suppression if not zero
SUPZ:
   SUB   AL,BH    ;Convert leading zeros to blanks
   CALL LIST
   RET
DIGIT ENDP
HIDIG ENDP
OUT10 ENDP
PRNT10 ENDP
PRTCNT ENDP
_END ENDP

STRTLIN PROC
   MOV   [LINFLG],0
   MOV   EBX,[PC]
   MOV   AL,BH
   CALL  PHEX
   MOV   AL,BL
   CALL  PHEXB
   CALL  WRTBUF
   RET
STRTLIN ENDP

PHEXB PROC
   CALL  PHEX
   MOV   AL,' '
   CALL  LIST
   RET
PHEXB ENDP

LIST PROC
   PUSH  EAX
   PUSH  EDX
   AND   AL,7FH
   MOV   DL,AL
FILCHK:
   MOV   AL,DL
   POP   EDX
   CALL  WRTBUF
   POP   EAX
   RET
LIST ENDP

WRTBUF PROC
   PUSH  EDI
   MOV   EDI,[LSTPNT]
   STOSB
   CMP   EDI,OFFSET LSTBUF+LSTBUFSIZ
   JNZ   SAVPT
   PUSH  EAX
   PUSH  ECX
   PUSH  EDX
   CALL  FLUSHBUF
   POP   EDX
   POP   ECX
   POP   EAX
SAVPT:
   MOV   [LSTPNT],EDI
   POP   EDI
   RET
WRTBUF ENDP

PHEX PROC
   PUSH  EAX
   CALL  UHALF
   CALL  LIST
   POP   EAX
   CALL  LHALF
   CALL LIST
   RET
PHEX ENDP

FINI PROC
   OR [LSTDEV],1
   CALL  PRTCNT
   MOV   EBX,OFFSET SYMSIZE
   MOV   EAX,OFFSET HEAP_START
   SUB   EAX,[_HEAP]     ;Size of symbol table
   CALL  PRNT10
   MOV   EBX,OFFSET FRESIZE
   MOV   EAX,[_HEAP]
   SUB   EAX,[CODE]      ;Free space remaining
   CALL  PRNT10
   AND   [LSTDEV],0FEH
   MOV   AL,[HEXCNT]
   CMP   AL,-5
   JZ L0012
   CALL  ENHEXL
L0012:   
   MOV   AL,':'
   CALL  PUTCHR
   MOV   CH,10
   CALL HEXEND
   RET
FINI ENDP

HEXEND PROC
   PUSH  ECX
   MOV   AL,'0'
   CALL  PUTCHR
   POP   ECX
   DEC   CH
   JNZ   HEXEND
   MOV   AL,13
   CALL  PUTCHR
   MOV   AL,10
   CALL  PUTCHR
   CALL  WRTHEX      ;Flush HEX file buffer
   CALL  DOSYMTAB
   RET
HEXEND ENDP

DOSYMTAB PROC
   MOV   EBX,OFFSET SYMMES
   CALL  PRINT
   MOV   EDX,[BASE]
   MOV   AL,DH
   OR AL,DL
   JZ ENDSYM
   MOV   [SYMLIN],SYMWID  ;No symbols on this line yet
   MOV   EBX,[_HEAP]
   MOV   ESP,EBX    ;Need maximum stack for recursive tree walk
   CALL  NODE
   CALL  ENDSYM
   RET
DOSYMTAB ENDP
ENDSYM PROC
   TEST  [LSTDEV],80H  ;Print listing to file?
   JZ EXIT
   MOV AL,1AH
   CALL  WRTBUF      ;Write end-of-file mark
   MOV   EDI,[LSTPNT]
   CALL  FLUSHBUF
   PUSH  [LSTFILE]
   CALL  fclose
   ADD   ESP,4
EXIT:
   PUSH  [SRCFILE]
   XOR   EAX,EAX
   CALL  fclose
   ADD   ESP,4
   RET
ENDSYM ENDP
NODE PROC
   XCHG  EDX,EBX
   PUSH  EBX
XOR EDX,EDX
   MOV   DL,[EBX]
	INC   EBX
	INC   EBX
   ADD   EBX,EDX
   MOV   EDX,[EBX]
   OR EDX,EDX
   JZ L0014
   CALL  NODE

L0014:   
   POP   EBX
   MOV   AL,[EBX]
   INC   EBX
   MOV   CH,AL
   ADD   AL,24
   SHR   AL,1
   SHR   AL,1
   SHR   AL,1
   MOV   CL,AL
   INC   CL    ;Invert last bit
   AND   CL,1     ;Number of extra tabs needed (0 or 1)
   SHR   AL,1     ;Number of positions wide this symbol needs
   SUB   [SYMLIN],AL
   JNC   WRTSYM      ;Will it fit?
   SUB   AL,SYMWID
   NEG   AL
   MOV   [SYMLIN],AL
   CALL  CRLF     ;Start new line if not

WRTSYM:
   MOV   AL,[EBX]
   INC   EBX
   CALL  LIST
   DEC   CH
   JNZ   WRTSYM
   INC   CL
TABVAL:
   MOV   AL,9
   CALL  LIST
   LOOP  TABVAL
   INC   EBX
   INC   EBX
   PUSH  EBX
   MOV   AL,[EBX+4]
   CALL  PHEX
   MOV   AL,[EBX+3]
   CALL  PHEX
   CMP   [SYMLIN],0 ;Will any more fit on line?
   JZ NEXSYMLIN
   MOV   AL,9
   CALL  LIST
   JMP RIGHTSON
NEXSYMLIN:
   CALL  CRLF
   MOV   [SYMLIN],SYMWID
RIGHTSON:
   POP   EBX
   MOV   EDX,[EBX]
   OR EDX,EDX
   JNZ   NODE
   RET
NODE ENDP


SAVCD PROC
   MOV   [PREV],AL
   PUSH  EBX
   PUSH  ECX
   PUSH  EAX
   PUSH  EDX
   CALL  CODBYT
   POP   EDX
   MOV   EBX,OFFSET COUNT
   INC   BYTE PTR[EBX]
   MOV   AL,[EBX]
   CMP   AL,8
   JNZ   NOEXT
   MOV   [EBX],1
   CALL  OUTLIN
   MOV   AL,' '
   MOV   CH,5
TAB:
   CALL  LIST
   DEC   CH
   JNZ   TAB
NOEXT:
   POP   EAX
   CALL  PHEXB
   POP   ECX
   INC   [PC]
   INC   [HEXADD]
   POP   EBX
NOEXT_RET:
   RET
SAVCD ENDP

REPERR PROC
   OR AL,AL    ;Did an error occur?
   JZ NOEXT_RET
   INC   [ERRCNT]
   PUSH  EAX
   MOV   EBX,OFFSET ERRMES   ;Print "ERROR"
   CALL  PRINT
   POP   EAX
;We have error number in AL. See if there's an error message for it
   MOV   EDI,OFFSET ERRTAB
   MOV   BL,80H
ERRLOOK:
   SCASB       ;Do we have the error message
   JBE   HAVMES      ;Quit looking if we have it or passed it
   XCHG  EAX,EBX    ;Put 80H in AL to look for end of this message
NEXTMES:
   SCASB       ;Look for high bit set in message
   JA NEXTMES     ;   which means we've reached the end
   XCHG  EAX,EBX    ;Restore error number to AL
   JMP   ERRLOOK     ;Keep looking

HAVMES:
   MOV   EBX,EDI    ;Put address of message in EBX
   JZ PRNERR      ;Do we have a message for this error?
   CALL  PHEX     ;If not, just print error number
   JMP   CRLF
NOEXT_RET:
   RET
REPERR ENDP

PRNERR PROC
   CALL  PRINT
   CALL  CRLF
   RET
PRNERR ENDP

PRINT PROC
   MOV   AL,[EBX]
   CALL  LIST
   OR AL,AL
   JZ SYSTEM_RET
   INC   EBX
   JMP PRINT

;OUTA:
;   MOV   DL,AL
;_OUT:
;   AND   DL,7FH
;   MOV   CL,2
;SYSTEM:
   ;CALL  5
SYSTEM_RET:
   INT 3
   RET
PRINT ENDP

CODBYT PROC
   PUSH  EAX
   MOV   EDX,[LASTAD]
   MOV   EBX,[HEXADD]
   MOV   [LASTAD],EBX
   INC   EDX
   MOV   AL,[HEXCNT]
   CMP   AL,-5
   JNZ SKIP_NEWLIN
   CALL NEWLIN
SKIP_NEWLIN:
   CMP   EBX,EDX
   JZ AFHEX
   CALL  ENHEXL
   CALL NEWLIN
AFHEX:
   POP   EAX
   CALL HEXBYT
   RET
CODBYT ENDP

NEWLIN PROC
   MOV   AL,':'
   CALL  PUTCHR
   MOV   AL,-4
   MOV   [HEXCNT],AL
   XOR   AL,AL
   MOV   [CHKSUM],AL
   MOV   EBX,[HEXPNT]
   MOV   [HEXLEN],EBX
   CALL  HEXBYT
   MOV   AL,BYTE PTR[HEXADD+1]
   CALL  HEXBYT
   MOV   AL,BYTE PTR[HEXADD]
   CALL  HEXBYT
   XOR   AL,AL
   CALL  HEXBYT
   RET
NEWLIN ENDP

HEXBYT PROC
   MOV   CH,AL
   MOV   EBX,OFFSET CHKSUM
   ADD   AL,[EBX]
   MOV   [EBX],AL
   MOV   AL,CH
   CALL  UHALF
   CALL  PUTCHR
   MOV   AL,CH
   CALL  LHALF
   CALL  PUTCHR
   MOV   EBX,OFFSET HEXCNT
   INC   BYTE PTR[EBX]
   MOV   AL,[EBX]
   CMP   AL,26
   JNZ   WRTHEX_RET
   CALL ENHEXL
WRTHEX_RET:
	RET
HEXBYT ENDP

ENHEXL PROC
   MOV   EDI,[HEXLEN]
   MOV   CH,AL
   CALL  UHALF
   STOSB
   MOV   AL,CH
   CALL  LHALF
   STOSB
   MOV   AL,-6
   MOV   [HEXCNT],AL
   MOV   AL,[CHKSUM]
   ADD   AL,CH
   NEG   AL
   CALL  HEXBYT
   MOV   AL,13
   CALL  PUTCHR
   MOV   AL,10
   CALL  PUTCHR
   RET
ENHEXL ENDP

WRTHEX PROC
;Write out the line
   MOV   EDX,OFFSET HEXBUF
   MOV   [HEXPNT],EDX
   SUB   EDI,EDX    ;Length of buffer
   MOV   ECX,EDI

   PUSH  [HEXFILE]
   PUSH  ECX
   PUSH  1
   PUSH  EDX
   CALL  fwrite
   ADD   ESP,16

   OR EAX,EAX
   JNZ   WRTHEX_RET

   CALL DSKFUL
WRTHEX_RET:
   RET
WRTHEX ENDP

PUTCHR PROC
   MOV   EDI,[HEXPNT]
   STOSB
   MOV   [HEXPNT],EDI
   RET
PUTCHR ENDP

FLUSHBUF PROC ;EDI FLUSH SIZE
   MOV   ECX,EDI
   MOV   EDX,OFFSET LSTBUF
   MOV   EDI,EDX
   SUB   ECX,EDX
   JZ FLUSHBUF_RET      ;Buffer empty?

   PUSH [LSTFILE]
   PUSH  ECX
   PUSH  1
   PUSH  EDX
   CALL fwrite
   ADD   ESP,16
   OR EAX,EAX
   JZ FLUSHBUF_RET
   RET
FLUSHBUF_RET:
	CALL DSKFUL
	RET
FLUSHBUF ENDP

DSKFUL PROC
   MOV   EBX,OFFSET WRTERR
   CALL  PRERR
   RET
DSKFUL ENDP

UHALF PROC
   RCR   AL,1
   RCR   AL,1
   RCR   AL,1
   RCR   AL,1
   AND   AL,0FH
   OR AL,30H
   CMP   AL,'9'+1
   JC UHALF_RET
   ADD   AL,7
UHALF_RET:
   RET
UHALF ENDP
LHALF PROC
   AND   AL,0FH
   OR AL,30H
   CMP   AL,'9'+1
   JC LHALF_RET
   ADD   AL,7
LHALF_RET:
   RET
LHALF ENDP


;CODESEG ENDS

.data
;DATASEG SEGMENT "DATA" PUBLIC

NONE DB 0

; 8086 MNEMONIC TABLE

; This table is actually a sequence of subtables, each starting with a label.
; The label signifies which mnemonics the subtable applies to--A3, for example,
; means all 3-letter mnemonics beginning with A.

A3 DB 7     ;items count
   DB 'dd'  ;chars following 'a''
   DD OFFSET GRP7  ;handler
   DB 2		;opcode or count of operand
   DB 'nd'
   DD OFFSET GRP13
   DB 22H
   DB 'dc'

   DD OFFSET GRP7
   DB 12H
   DB 'aa'
   DD OFFSET PUT
   DB 37H
   DB 'as'
   DD OFFSET PUT
   DB 3FH
   DB 'am'
   DD OFFSET GRP11
   DB 0D4H ;opcode
   DB 'ad'
   DD OFFSET GRP11
   DB 0D5H	;opcode
A5 DB 1
   DB 'lign'
   DD OFFSET _ALIGN
   DB 0
C3 DB 7
   DB 'mp'
   DD OFFSET GRP7
   DB 3AH
   DB 'lc'
   DD OFFSET PUT
   DB 0F8H
   DB 'ld'
   DD OFFSET PUT
   DB 0FCH
   DB 'li'
   DD OFFSET PUT
   DB 0FAH
   DB 'mc'
   DD OFFSET PUT
   DB 0F5H
   DB 'bw'
   DD OFFSET PUT
   DB 98H
   DB 'wd'
   DD OFFSET PUT
   DB 99H
C4 DB 3
   DB 'all'
   DD OFFSET GRP14
   DB 9AH
   DB 'mpb'
   DD OFFSET PUT
   DB 0A6H
   DB 'mpw'
   DD OFFSET PUT
   DB 0A7H
C5 DB 2
   DB 'mpsb'
   DD OFFSET PUT
   DB 0A6H
   DB 'mpsw'
   DD OFFSET PUT
   DB 0A7H
D2 DB 5
   DB 'b'
   DD OFFSET GRP23
   DB 1
   DB 'w'
   DD OFFSET GRP23
   DB 0
   DB 'm'
   DD OFFSET GRP23
   DB 2
   DB 's'
   DD OFFSET GRP5
   DB 1
   DB 'i'
   DD OFFSET PUT
   DB 0FAH
D3 DB 4
   DB 'ec'
   DD OFFSET GRP8
   DB 49H
   DB 'iv'
   DD OFFSET GRP10
   DB 30H
   DB 'aa'
   DD OFFSET PUT
   DB 27H
   DB 'as'
   DD OFFSET PUT
   DB 2FH
D4 DB 1
   DB 'own'
   DD OFFSET PUT
   DB 0FDH
E2 DB 1
   DB 'i'
   DD OFFSET PUT
   DB 0FBH
E3 DB 3 ;OPERANDS COUNT
   DB 'qu'
   DD OFFSET GRP5
   DB 2
   DB 'sc'
   DD OFFSET GRP19
   DB 0D8H
   DB 'nd'
   DD OFFSET _END
   DB 0
E5 DB 1
   DB 'ndif'
   DD OFFSET _ENDIF
   DB 0
H3 DB 1
   DB 'lt'
   DD OFFSET PUT
   DB 0F4H
H4 DB 1
   DB 'alt'
   DD OFFSET PUT
   DB 0F4H
I2 DB 2
   DB 'n'
   DD OFFSET GRP4
   DB 0E4H
   DB 'f'
   DD OFFSET GRP5
   DB 4
I3 DB 4
   DB 'nc'
   DD OFFSET GRP8
   DB 41H
   DB 'nb'
   DD OFFSET GRP4
   DB 0E4H
   DB 'nw'
   DD OFFSET GRP4
   DB 0E5H
   DB 'nt'
   DD OFFSET GRP18
   DB 0CCH
I4 DB 4
   DB 'mul'
   DD OFFSET GRP10
   DB 28H
   DB 'div'
   DD OFFSET GRP10
   DB 38H
   DB 'ret'
   DD OFFSET PUT
   DB 0CFH
   DB 'nto'
   DD OFFSET PUT
   DB 0CEH
J2 DB 10
   DB 'p'
   DD OFFSET GRP17
   DB 0EBH
   DB 'z'
   DD OFFSET GRP17
   DB 74H
   DB 'e'
   DD OFFSET GRP17
   DB 74H
   DB 'l'
   DD OFFSET GRP17
   DB 7CH
   DB 'b'
   DD OFFSET GRP17
   DB 72H
   DB 'a'
   DD OFFSET GRP17
   DB 77H
   DB 'g'
   DD OFFSET GRP17
   DB 7FH
   DB 'o'
   DD OFFSET GRP17
   DB 70H
   DB 's'
   DD OFFSET GRP17
   DB 78H
   DB 'c'
   DD OFFSET GRP17
   DB 72H
J3 DB 17
   DB 'mp'
   DD OFFSET GRP14
   DB 0EAH
   DB 'nz'
   DD OFFSET GRP17
   DB 75H
   DB 'ne'
   DD OFFSET GRP17
   DB 75H
   DB 'nl'
   DD OFFSET GRP17
   DB 7DH
   DB 'ge'
   DD OFFSET GRP17
   DB 7DH
   DB 'nb'
   DD OFFSET GRP17
   DB 73H
   DB 'ae'
   DD OFFSET GRP17
   DB 73H
   DB 'nc'
   DD OFFSET GRP17
   DB 73H
   DB 'ng'
   DD OFFSET GRP17
   DB 7EH
   DB 'le'
   DD OFFSET GRP17
   DB 7EH
   DB 'na'
   DD OFFSET GRP17
   DB 76H
   DB 'be'
   DD OFFSET GRP17
   DB 76H
   DB 'pe'
   DD OFFSET GRP17
   DB 7AH
   DB 'np'
   DD OFFSET GRP17
   DB 7BH
   DB 'po'
   DD OFFSET GRP17
   DB 7BH
   DB 'no'
   DD OFFSET GRP17
   DB 71H
   DB 'ns'
   DD OFFSET GRP17
   DB 79H
J4 DB 6
   DB 'mps'
   DD OFFSET GRP17
   DB 0EBH
   DB 'cxz'
   DD OFFSET GRP17
   DB 0E3H
   DB 'nge'
   DD OFFSET GRP17
   DB 7CH
   DB 'nae'
   DD OFFSET GRP17
   DB 72H
   DB 'nbe'
   DD OFFSET GRP17
   DB 77H
   DB 'nle'
   DD OFFSET GRP17
   DB 7FH
L3 DB 3
   DB 'ea'
   DD OFFSET GRP6
   DB 8DH
   DB 'ds'
   DD OFFSET GRP6
   DB 0C5H
   DB 'es'
   DD OFFSET GRP6
   DB 0C4H
L4 DB 5
   DB 'oop'
   DD OFFSET GRP17
   DB 0E2H
   DB 'odb'
   DD OFFSET PUT
   DB 0ACH
   DB 'odw'
   DD OFFSET PUT
   DB 0ADH
   DB 'ahf'
   DD OFFSET PUT
   DB 9FH
   DB 'ock'
   DD OFFSET PUT
   DB 0F0H
L5 DB 4
   DB 'oope'
   DD OFFSET GRP17
   DB 0E1H
   DB 'oopz'
   DD OFFSET GRP17
   DB 0E1H
   DB 'odsb'
   DD OFFSET PUT
   DB 0ACH
   DB 'odsw'
   DD OFFSET PUT
   DB 0ADH
L6 DB 2
   DB 'oopne'
   DD OFFSET GRP17
   DB 0E0H
   DB 'oopnz'
   DD OFFSET GRP17
   DB 0E0H
M3 DB 2
   DB 'ov'
   DD OFFSET GRP1
   DB 88H
   DB 'ul'
   DD OFFSET GRP10
   DB 20H
M4 DB 2
   DB 'ovb'
   DD OFFSET PUT
   DB 0A4H
   DB 'ovw'
   DD OFFSET PUT
   DB 0A5H
M5 DB 2
   DB 'ovsb'
   DD OFFSET PUT
   DB 0A4H
   DB 'ovsw'
   DD OFFSET PUT
   DB 0A5H
N3 DB 3
   DB 'ot'
   DD OFFSET GRP9
   DB 10H
   DB 'eg'
   DD OFFSET GRP9
   DB 18H
   DB 'op'
   DD OFFSET PUT
   DB 90H
O2 DB 1
   DB 'r'
   DD OFFSET GRP13
   DB 0AH
O3 DB 2
   DB 'ut'
   DD OFFSET GRP4
   DB 0E6H
   DB 'rg'
   DD OFFSET GRP5
   DB 0
O4 DB 2
   DB 'utb'
   DD OFFSET GRP4
   DB 0E6H
   DB 'utw'
   DD OFFSET GRP4
   DB 0E7H
P3 DB 2
   DB 'op'
   DD OFFSET GRP22
   DB 8FH
   DB 'ut'
   DD OFFSET GRP5
   DB 3
P4 DB 2
   DB 'ush'
   DD OFFSET GRP2
   DB 0FFH
   DB 'opf'
   DD OFFSET PUT
   DB 9DH
P5 DB 1
   DB 'ushf'
   DD OFFSET PUT
   DB 9CH
R3 DB 6
   DB 'et'
   DD OFFSET GRP16
   DB 0C3H
   DB 'ep'
   DD OFFSET PUT
   DB 0F3H
   DB 'ol'
   DD OFFSET GRP12
   DB 0
   DB 'or'
   DD OFFSET GRP12
   DB 8
   DB 'cl'
   DD OFFSET GRP12
   DB 10H
   DB 'cr'
   DD OFFSET GRP12
   DB 18H
R4 DB 2
   DB 'epz'
   DD OFFSET PUT
   DB 0F3H
   DB 'epe'
   DD OFFSET PUT
   DB 0F3H
R5 DB 2
   DB 'epnz'
   DD OFFSET PUT
   DB 0F2H
   DB 'epne'
   DD OFFSET PUT
   DB 0F2H
S3 DB 11
   DB 'ub'
   DD OFFSET GRP7
   DB 2AH
   DB 'bb'
   DD OFFSET GRP7
   DB 1AH
   DB 'bc'
   DD OFFSET GRP7
   DB 1AH
   DB 'tc'
   DD OFFSET PUT
   DB 0F9H
   DB 'td'
   DD OFFSET PUT
   DB 0FDH
   DB 'ti'
   DD OFFSET PUT
   DB 0FBH
   DB 'hl'
   DD OFFSET GRP12
   DB 20H
   DB 'hr'
   DD OFFSET GRP12
   DB 28H
   DB 'al'
   DD OFFSET GRP12
   DB 20H
   DB 'ar'
   DD OFFSET GRP12
   DB 38H
   DB 'eg'
   DD OFFSET GRP21
   DB 26H
S4 DB 5
   DB 'cab'
   DD OFFSET PUT
   DB 0AEH
   DB 'caw'
   DD OFFSET PUT
   DB 0AFH
   DB 'tob'
   DD OFFSET PUT
   DB 0AAH
   DB 'tow'
   DD OFFSET PUT
   DB 0ABH
   DB 'ahf'
   DD OFFSET PUT
   DB 9EH
S5 DB 4
   DB 'casb'
   DD OFFSET PUT
   DB 0AEH
   DB 'casw'
   DD OFFSET PUT
   DB 0AFH
   DB 'tosb'
   DD OFFSET PUT
   DB 0AAH
   DB 'tosw'
   DD OFFSET PUT
   DB 0ABH
T4 DB 1
   DB 'est'
   DD OFFSET GRP20
   DB 84H
U2 DB 1
   DB 'p'
   DD OFFSET PUT
   DB 0FCH
W4 DB 1
   DB 'ait'
   DD OFFSET PUT
   DB 9BH
X3 DB 1
   DB 'or'
   DD OFFSET GRP13
   DB 32H
X4 DB 2
   DB 'chg'
   DD OFFSET GRP3
   DB 86H
   DB 'lat'
   DD OFFSET PUT
   DB 0D7H


; 8087 MNEMONIC TABLE
; Similar to 8086 table above, except NOT distinguished by opcode length

;F2XM1
XM1 DB	1		;One opcode
	DB	"xm", '1'+ 080H
	DB	1,0F0H

NDPA DB	3
	DB	"d", 'd'+ 080H
	DB	6+ARITH,0C1H
	DB	"dd", 'p'+ 080H
	DB	NEEDOP+STACKOP,0
	DB	"b", 's'+ 080H
	DB	1,0E1H

NDPB DB	2
	DB	"l", 'd'+ 080H
	DB	7+NEEDOP+MEMORY,20H
	DB	"st", 'p'+ 080H
	DB	7+NEEDOP+MEMORY,30H

NDPC DB	5
	DB	"o", 'm'+ 080H
	DB	0+ONEREG+REAL,0D1H
	DB	"om", 'p'+ 080H
	DB	0+ONEREG+REAL,0D9H
	DB	"h", 's'+ 080H
	DB	1,0E0H
	DB	"omp", 'p'+ 080H
	DB	6,0D9H
	DB	"le", 'x'+ 080H
	DB	3,0E2H

NDPD DB	6
	DB	"i", 'v'+ 080H
	DB	6+ARITH,0F1H
	DB	"iv", 'p'+ 080H
	DB	NEEDOP+STACKOP,30H
	DB	"iv", 'r'+ 080H
	DB	6+ARITH,0F9H
	DB	"ivr", 'p'+ 080H
	DB	NEEDOP+STACKOP,38H
	DB	"ecst", 'p'+ 080H
	DB	1,0F6H
	DB	"is", 'i'+ 080H
	DB	3,0E1H

NDPE DB	1
	DB	"n", 'i'+ 080H
	DB	3,0E0H

NDPF DB	1
	DB	"re", 'e'+ 080H
	DB	5+NEEDOP+ONEREG,0

NDPI DB	13
	DB	"ad", 'd'+ 080H
	DB	2+NEEDOP+INTEGER,0
	DB	"l", 'd'+ 080H
	DB	3+NEEDOP+INTEGER+EXTENDED,0
	DB	"su", 'b'+ 080H
	DB	2+NEEDOP+INTEGER,20H
	DB	"st", 'p'+ 080H
	DB	3+NEEDOP+INTEGER+EXTENDED,18H
	DB	"s", 't'+ 080H
	DB	3+NEEDOP+INTEGER,10H
	DB	"mu", 'l'+ 080H
	DB	2+NEEDOP+INTEGER,8
	DB	"di", 'v'+ 080H
	DB	2+NEEDOP+INTEGER,30H
	DB	"sub", 'r'+ 080H
	DB	2+NEEDOP+INTEGER,28H
	DB	"div", 'r'+ 080H
	DB	2+NEEDOP+INTEGER,38H
	DB	"co", 'm'+ 080H
	DB	2+NEEDOP+INTEGER,10H
	DB	"com", 'p'+ 080H
	DB	2+NEEDOP+INTEGER,18H
	DB	"ncst", 'p'+ 080H
	DB	1,0F7H
	DB	"ni", 't'+ 080H
	DB	3,0E3H

NDPL DB	10
	DB	'd' + 080H
	DB	1+NEEDOP+ONEREG+REAL+EXTENDED,0
	DB	"d", 'z'+ 080H
	DB	1,0EEH
	DB	"d", '1'+ 080H
	DB	1,0E8H
	DB	"dp", 'i'+ 080H
	DB	1,0EBH
	DB	"dl2", 't'+ 080H
	DB	1,0E9H
	DB	"dl2", 'e'+ 080H
	DB	1,0EAH
	DB	"dlg", '2'+ 080H
	DB	1,0ECH
	DB	"dln", '2'+ 080H
	DB	1,0EDH
	DB	"dc", 'w'+ 080H
	DB	1+NEEDOP+MEMORY,28H
	DB	"den", 'v'+ 080H
	DB	1+NEEDOP+MEMORY,20H

NDPM DB	2
	DB	"u", 'l'+ 080H
	DB	6+ARITH,0C9H
	DB	"ul", 'p'+ 080H
	DB	NEEDOP+STACKOP,8

NDPO DB	1
	DB	'p' + 080H
	DB	NEEDOP+1,0	;Flag special handling

NDPN DB	1
	DB	"o", 'p'+ 080H
	DB	1,0D0H

NDPP DB	3
	DB	"re", 'm'+ 080H
	DB	1,0F8H
	DB	"ta", 'n'+ 080H
	DB	1,0F2H
	DB	"ata", 'n'+ 080H
	DB	1,0F3H

NDPR DB	2
	DB	"ndin", 't'+ 080H
	DB	1,0FCH
	DB	"sto", 'r'+ 080H
	DB	5+NEEDOP+MEMORY,20H

NDPS DB	12
	DB	't' + 080H
	DB	5+NEEDOP+ONEREG+REAL,0D0H
	DB	"t", 'p'+ 080H
	DB	7+NEEDOP+ONEREG+REAL+EXTENDED,0D8H
	DB	"u", 'b'+ 080H
	DB	6+ARITH,0E1H
	DB	"ub", 'p'+ 080H
	DB	NEEDOP+STACKOP,0E0H
	DB	"ub", 'r'+ 080H
	DB	6+ARITH,0E9H
	DB	"ubr", 'p'+ 080H
	DB	NEEDOP+STACKOP,0E8H
	DB	"qr", 't'+ 080H
	DB	1,0FAH
	DB	"cal", 'e'+ 080H
	DB	1,0FDH
	DB	"av", 'e'+ 080H
	DB	5+NEEDOP+MEMORY,30H
	DB	"tc", 'w'+ 080H
	DB	1+NEEDOP+MEMORY,38H
	DB	"ten", 'v'+ 080H
	DB	1+NEEDOP+MEMORY,30H
	DB	"ts", 'w'+ 080H
	DB	5+NEEDOP+MEMORY,38H

NDPT DB	1
	DB	"s", 't'+ 080H
	DB	1,0E4H

NDPW DB	1
	DB	"ai", 't'+ 080H
	DB	NEEDOP,0	;Flag special handling

NDPX DB	3
	DB	"c", 'h'+ 080H
	DB	1+ONEREG,0C9H
	DB	"a", 'm'+ 080H
	DB	1,0E5H
	DB	"trac", 't'+ 080H
	DB	1,0F4H

NDPY DB	2
	DB	"l2", 'x'+ 080H
	DB	1,0F1H
	DB	"l2xp", '1'+ 080H
	DB	1,0F9H

ALIGN 4
; Table of pointers  to mnemonics. For each letter of the alphabet (the
; starting letter of the mnemonic), there are 5 entries. Each entry
; corresponds to a mnemonic whose length is 2, 3, 4, 5, and 6 characters
; long, respectively. If there are no mnemonics for a given combination
; of first letter and length (such as A-2), then the corresponding entry
; points to NONE. Otherwise, it points to a place in the mnemonic table
; for that type.

; This table only needs to be modified if a mnemonic is added to a group
; previously marked NONE. Change the NONE to a label made up of the first
; letter of the mnemonic and its length, then add a new subsection to
; the mnemonic table in alphabetical order.

OPTAB DD NONE  ;A2
   DD A3    ;A3
   DD NONE  ;A4
   DD A5    ;A5
   DD NONE  ;B1
   DD NONE  ;B2
   DD NONE  ;B3
   DD NONE  ;B4
   DD NONE  ;B5
   DD NONE  ;C1
   DD NONE  ;C2
   DD C3    ;C3
   DD C4    ;C4
   DD C5    ;C5
   DD NONE  ;D1
   DD D2    ;D2
   DD D3    ;D3
   DD D4    ;D4
   DD NONE  ;D5
   DD NONE  ;E1
   DD E2    ;E2
   DD E3    ;E3
   DD NONE  ;E4
   DD E5    ;E5
   DD NONE
   DD NONE  ;F
   DD NONE
   DD NONE
   DD NONE
   DD NONE
   DD NONE  ;G
   DD NONE
   DD NONE
   DD NONE
   DD NONE
   DD NONE  ;H
   DD H3
   DD H4
   DD NONE
   DD NONE
   DD I2 ;I
   DD I3
   DD I4
   DD NONE
   DD NONE
   DD J2 ;J
   DD J3
   DD J4
   DD NONE
   DD NONE
   DD NONE  ;K
   DD NONE
   DD NONE
   DD NONE
   DD NONE
   DD NONE  ;L
   DD L3
   DD L4
   DD L5
   DD L6
   DD NONE  ;M
   DD M3
   DD M4
   DD M5
   DD NONE
   DD NONE  ;N
   DD N3
   DD NONE
   DD NONE
   DD NONE
   DD O2 ;O
   DD O3
   DD O4
   DD NONE
   DD NONE
   DD NONE  ;P
   DD P3
   DD P4
   DD P5
   DD NONE
   DD NONE  ;Q
   DD NONE
   DD NONE
   DD NONE
   DD NONE
   DD NONE  ;R
   DD R3
   DD R4
   DD R5
   DD NONE
   DD NONE  ;S
   DD S3
   DD S4
   DD S5
   DD NONE
   DD NONE  ;T
   DD NONE
   DD T4
   DD NONE
   DD NONE
   DD U2 ;U
   DD NONE
   DD NONE
   DD NONE
   DD NONE
   DD NONE  ;V
   DD NONE
   DD NONE
   DD NONE
   DD NONE
   DD NONE  ;W
   DD NONE
   DD W4
   DD NONE
   DD NONE
   DD NONE  ;X
   DD X3
   DD X4
   DD NONE
   DD NONE
   DD NONE  ;Y
   DD NONE
   DD NONE
   DD NONE
   DD NONE
   DD NONE  ;Z
   DD NONE
   DD NONE
   DD NONE
   DD NONE
ALIGN 4
;Lookup table for 8087 mnemonics. There is one entry for each letter of the
;alphabet
NDPTAB DD NDPA
   DD NDPB
   DD NDPC
   DD NDPD
   DD NDPE
   DD NDPF
   DD NONE  ;G
   DD NONE  ;H
   DD NDPI
   DD NONE  ;J
   DD NONE  ;K
   DD NDPL
   DD NDPM
   DD NDPN
   DD NDPO
   DD NDPP
   DD NONE  ;Q
   DD NDPR
   DD NDPS
   DD NDPT
   DD NONE  ;U
   DD NONE  ;V
   DD NDPW
   DD NDPX
   DD NDPY
   DD NONE  ;Z

;Error message table

;Error message table

ERRTAB DB	1, "Register not allowed in immediate valu", 'e'+ 080H
	DB	2, "Index or base register must be BP, BX, SI, or D", 'I'+ 080H
	DB	3, "Only one base register (BX, BP) allowe", 'd'+ 080H
	DB	4, "Only one index register (SI or DI) allowe", 'd'+ 080H
	DB	5, "Only addition allowed on register or undefined labe", 'l'+ 080H
	DB	6, "Only one undefined label per expression allowe", 'd'+ 080H
	DB	7, "Illegal digit in hexadecimal numbe", 'r'+ 080H
	DB	8, "Illegal digit in decimal numbe", 'r'+ 080H
	DB	10, "Illegal character in label or opcod", 'e'+ 080H
	DB	11, "Label defined twic", 'e'+ 080H
	DB	12, "Opcode not recognize", 'd'+ 080H
	DB	20, "Invalid operan", 'd'+ 080H
	DB	21, '", " and second operand expected'
	DB	22, "Register mismatc", 'h'+ 080H
	DB	23, "Immediate operand not allowe", 'd'+ 080H
	DB	24, '"]" expecte', 'd'+ 080H
	DB	25, "Two memory operands not allowe", 'd'+ 080H
	DB	26, "Destination must not be immediate valu", 'e'+ 080H
	DB	27, "Both operands must not be register", 's'+ 080H
	DB	28, "Operand must be segment registe", 'r'+ 080H
	DB	29, "First operand must be registe", 'r'+ 080H
	DB	30, "Undefined label not allowe", 'd'+ 080H
	DB	31, "Value out of rang", 'e'+ 080H
	DB	32, "Missing or illegal operand size fla", 'g'+ 080H
	DB	33, "Must have label on same lin", 'e'+ 080H
	DB	35, "Zero-length string illega", 'l'+ 080H
	DB	36, "ENDIF without I", 'F'+ 080H
	DB	37, "One-character strings onl", 'y'+ 080H
	DB	38, "Illegal expressio", 'n'+ 080H
	DB	39, "End of string not foun", 'd'+ 080H
	DB	100, "Undefined labe", 'l'+ 080H
	DB	101, "Value out of range (forward", ')'+ 080H
	DB	255

ERRMES	DB	'***** ERROR: ',0A0H
NOSPAC	DB	13,10,'File creation error',13,10,0
NOMEM	DB	13,10,'Insufficient memory',13,10,0
NOFILE	DB	13,10,'File not found',13,10,0
WRTERR	DB	13,10,'Disk full',13,10,0
BADDSK	DB	13,10,'Bad disk specifier',13,10,0
ERCNTM	DB	13, 10, 13, 10, 'Error Count ', '='+ 080H
SYMSIZE	DB	13, 10, 'Symbol Table size =', ' '+ 080H
FRESIZE	DB	'Free space =       ', ' '+ 080H
SYMMES	DB	13, 10, 'Symbol Tabl', 'e'+ 080H, 13, 10, 13, 10
EXTEND	DB	'.ASM',0,0
IFEND	DB	5,'endif'
IFNEST	DB	2,'if'
RETSTR	DB	're', 't'+ 080H
;NOTICE: should use rb to make length correct
OPEN_FLAG  DB 'rb',0
WRITE_FLAG DB 'wb',0

REGTAB  DB 'bdca'
SEGTAB  DB 'dsce'

SRCNAME  DB (NAME_LENGTH + 2) DUP(0)

SRCNAME_LENGTH DD 0
SRCLENGTH DD 0
SRCFILE  DD 0
HEXFILE  DD 0
LSTFILE  DD 0

HEXNAME  DB (NAME_LENGTH + 2) DUP(0)

LSTNAME  DB (NAME_LENGTH + 2) DUP(0)
ALIGN 4
MAXFLG  DB 0
FLAG    DB 0
CHR     DB -1
SYM     DB 0
SYMLIN  DB 0
RELOC   DB 0
COUNT   DB 0
_ERR    DB 0
HEXCNT  DB 0
CHKSUM  DB 0
LINFLG  DB 0
PREV    DB 0
IFFLG   DB 0
CHKLAB  DB 0
LSTDEV  DB 0
SPC     DB 0
NOWAIT  DB 0
DATSIZ  DB 0
BCOUNT  DB 0
ALIGN 4
;4+80
LENID   DD 0	;USE 4 BYTES
ID      DB 80 DUP(0)
ALIGN 4
PC      DD 0
OLDPC   DD 0
LABPT   DD 0
_ADDR   DD 0
ALABEL  DD 0
_DATA_  DD 0
DLABEL  DD 0
CON     DD 0
UNDEF   DD 0
BASE    DD 0
_HEAP   DD 0
CODE    DD 0
LINE    DD 0
HEXLEN  DD 0
HEXADD  DD 0
LASTAD  DD 0
ERRCNT  DD 0
LSTRET  DD 0
RETPT   DD 0
IX      DD 0
IY      DD 0
HEXPNT  DD 0
LSTPNT  DD 0
STACK_  DD 0
LINE_COUNT DD 0
LINE_START DD 0
CHAR_LOCATION DD 0
LAST_READ_CHAR_COUNT DD 0
TOTAL_READ_CHAR_COUNT DD 0
SRCBUF_COUNT DD 0
HEXBUF  DB HEXBUFSIZ DUP(0)
LSTBUF  DB LSTBUFSIZ DUP(0)
ALIGN 4
BUFPT   DD 0
SRCBUF  DB BUFSIZ DUP(0)
ALIGN 4
        DB 100H DUP(0)
ALIGN 4
CODE_START DB 1000000H DUP(0)
HEAP_START DB 1000000H DUP(0)

;DATASEG ENDS
;		END REAL_START
END