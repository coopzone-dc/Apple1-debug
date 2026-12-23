; ============================================================================
; DBG - 6502 / 65C02 debugger for Apple-1 / Replica-1, lives at $F000 (ca65)
;
; Entered by BRK (via the IRQ/BRK vector) or by a hardware IRQ.  The debugger
; itself uses only NMOS 6502 instructions so it runs on either CPU, but the
; disassembler/stepper understand the whole 65C02 instruction set.
;
; Commands (enter a complete line; upper/lower case accepted):
;   R          show registers and the next instruction
;   D [addr][nn] disassemble nn instructions (hex; default 08)
;   H [addr]   hex dump 64 bytes (default start = saved PC)
;   M addr ... modify memory using space-separated hex bytes
;   S          step one instruction (steps OVER JSR), then show it and the next
;   J          like S but follows a JSR into the subroutine (a JSR into ROM is
;              still stepped over, since a ROM can't be patched)
;   G          go: resume at the displayed PC
;   P addr     set PC (then G to run from there)
;   Q          quit: abort back to WozMon
;   A/X/Y/F dd set register A, X, Y or the status register
;   ?          help
;
; BRK is treated as a ONE byte instruction: after a BRK the program resumes at
; the byte following it (not BRK+2 as the hardware would).
;
; How stepping works: no hardware single-step exists, so a temporary BRK is
; planted at every place the instruction can go next (two places for a
; conditional branch) and the original bytes are put back on the next entry.
; Code in ROM cannot be patched, so a step whose destination is in ROM is refused.
; INSTALL_VEC (end of file) can be called to put JMP $F000 at $0000, the
; BRK/IRQ vector target used by most WozMon ROMs.
; ============================================================================

        .setcpu "6502"

; ---- Apple-1 / Replica-1 hardware & WozMon ---------------------------------
ECHO    = $FFEF                 ; WozMon: print char in A (preserves A,X,Y)
WOZMON  = $FF00                 ; WozMon entry used by Q (standard RESET entry)
KBD     = $D010                 ; keyboard data
KBDCR   = $D011                 ; keyboard control (bit 7 = key ready)

CR      = $0D
ESC     = $1B

; Set to 0 when debugging a 65C02, whose JMP ($xxFF) does not page-wrap.
NMOS_JMP_WRAP = 1

; ---- Zero page workspace: 31 bytes, move ZP_BASE if your program uses these -
ZP_BASE = $E0

REG_A   = ZP_BASE+0             ; --- target CPU state, saved on entry
REG_X   = ZP_BASE+1
REG_Y   = ZP_BASE+2
REG_P   = ZP_BASE+3
REG_SP  = ZP_BASE+4             ; SP as it was before the BRK/IRQ
PC_L    = ZP_BASE+5
PC_H    = ZP_BASE+6
DP_L    = ZP_BASE+7             ; disassembler pointer
DP_H    = ZP_BASE+8
ADR_L   = ZP_BASE+9             ; "current address" for H, M, trap patching
ADR_H   = ZP_BASE+10
TGT_L   = ZP_BASE+11            ; scratch: branch target / string pointer
TGT_H   = ZP_BASE+12
NXT_L   = ZP_BASE+13            ; address of the following instruction
NXT_H   = ZP_BASE+14
OPC     = ZP_BASE+15            ; decoded opcode
MODE    = ZP_BASE+16            ; decoded addressing mode
LEN     = ZP_BASE+17            ; decoded length
TMP     = ZP_BASE+18
TLO     = ZP_BASE+19            ; two trap slots (index 0 / 1)
THI     = ZP_BASE+21
TOP     = ZP_BASE+23            ; original byte under each trap
TACT    = ZP_BASE+25            ; = checksum of the slot while it is planted
TSIG    = ZP_BASE+27            ; = SIGVAL1,SIGVAL2 once the area is initialised
LASTPC  = ZP_BASE+29            ; address of the instruction S last executed

; Line buffer is outside WozMon's $0200-$027F input area.
LINEBUF = $02A0
LINE_LEN = $02E0
LINE_POS = $02E1
LINE_MAX = 64

SIGVAL1 = $5A
SIGVAL2 = $A5

        .segment "CODE"

        ; exported so they appear in the ld65 map file (dbg.map)
        .export DBG_ENTRY, INSTALL_VEC

; ----------------------------------------------------------------------------
; Entry point ($F000)
; ----------------------------------------------------------------------------
DBG_ENTRY:
	SEI			;disable hardware interupts 
        STA     REG_A
        STX     REG_X
        STY     REG_Y
        CLD                     ; NMOS 6502 leaves D alone on BRK/IRQ
        TSX
        INX                     ; (INX wraps like the real stack does)
        LDA     $0100,X         ; stacked P
        STA     REG_P
        INX
        LDA     $0100,X         ; stacked PC low
        STA     PC_L
        INX
        LDA     $0100,X         ; stacked PC high
        STA     PC_H
        STX     REG_SP          ; SP as it was before the interrupt

        ; first run after power-up: zero page is garbage, don't trust it
        LDA     TSIG
        CMP     #SIGVAL1
        BNE     @Init
        LDA     TSIG+1
        CMP     #SIGVAL2
        BEQ     @SigOk
@Init:  LDA     #0              ; clear TLO..TACT (8 bytes) and sign it
        LDX     #7
@Zero:  STA     TLO,X
        DEX
        BPL     @Zero
        LDA     #SIGVAL1
        STA     TSIG
        LDA     #SIGVAL2
        STA     TSIG+1
@SigOk:
        LDA     REG_P
        AND     #$10
        BNE     @IsBrk
        LDA     #0              ; reason 0 = hardware IRQ, PC is exact
        STA     TMP
        BEQ     @Fixed

@IsBrk: SEC                     ; stacked PC = address of the BRK + 2
        LDA     PC_L
        SBC     #2
        STA     TGT_L
        LDA     PC_H
        SBC     #0
        STA     TGT_H
        LDX     #1
@Chk:   JSR     CHKSUM          ; was it one of our single-step traps?
        CMP     TACT,X
        BNE     @Next
        LDA     TLO,X
        CMP     TGT_L
        BNE     @Next
        LDA     THI,X
        CMP     TGT_H
        BEQ     @Hit
@Next:  DEX
        BPL     @Chk

        LDA     #1              ; reason 1 = user BRK: continue after the BRK
        STA     TMP
        LDA     PC_L
        BNE     @DecLo
        DEC     PC_H
@DecLo: DEC     PC_L
        JMP     @Fixed

@Hit:   LDA     TGT_L           ; reason 2 = step trap: PC = trap address
        STA     PC_L
        LDA     TGT_H
        STA     PC_H
        LDA     #2
        STA     TMP

@Fixed: LDA     REG_P
        AND     #$EF            ; B is not a real flag: hide it
        ORA     #$20
        STA     REG_P
        JSR     REMOVE_TRAPS

        LDA     PC_L            ; H and M start at PC
        STA     ADR_L
        LDA     PC_H
        STA     ADR_H

        JSR     CRLF
        LDA     TMP
        CMP     #2
        BEQ     @Exe            ; after a step: just show what was executed
        TAX                     ; IRQ / BRK: say which one it was
        LDA     RSN_LO,X
        PHA
        LDA     RSN_HI,X
        TAX
        PLA
        JSR     PUTS
        JMP     @NoExe
@Exe:   LDA     LASTPC
        STA     DP_L
        LDA     LASTPC+1
        STA     DP_H
        JSR     DIS_ONE
@NoExe: JSR     PRT_REGS
        JSR     PRT_INSN

; ----------------------------------------------------------------------------
; Line input and command loop
; ----------------------------------------------------------------------------
CMD_LOOP:
        JSR     CRLF
        LDA     #'>'
        JSR     PUTC
        JSR     READ_LINE
        LDY     #0
@Lead:  CPY     LINE_LEN
        BCS     CMD_LOOP
        LDA     LINEBUF,Y
        CMP     #' '
        BNE     @Find
        INY
        BNE     @Lead
@Find:  INY                     ; argument parser starts after command letter
        STY     LINE_POS
        LDX     #CMD_COUNT-1
@Scan:  CMP     CMD_KEYS,X
        BEQ     @Hit
        DEX
        BPL     @Scan
        LDA     #'?'
        JSR     PUTC
        JMP     CMD_LOOP
@Hit:   LDA     CMD_HI,X        ; dispatch: push (handler-1), RTS
        PHA
        LDA     CMD_LO,X
        PHA
        RTS

CMD_KEYS:
        .byte   "RDHMSJGPAXYFQ?"
CMD_COUNT = * - CMD_KEYS
CMD_LO: .byte   <(CMD_REGS-1),<(CMD_DIS-1),<(CMD_HEX-1),<(CMD_MOD-1)
        .byte   <(CMD_STEP-1),<(CMD_JSTEP-1),<(CMD_GO-1),<(CMD_PC-1),<(CMD_SETA-1)
        .byte   <(CMD_SETX-1),<(CMD_SETY-1),<(CMD_SETF-1),<(CMD_QUIT-1),<(CMD_HELP-1)
CMD_HI: .byte   >(CMD_REGS-1),>(CMD_DIS-1),>(CMD_HEX-1),>(CMD_MOD-1)
        .byte   >(CMD_STEP-1),>(CMD_JSTEP-1),>(CMD_GO-1),>(CMD_PC-1),>(CMD_SETA-1)
        .byte   >(CMD_SETX-1),>(CMD_SETY-1),>(CMD_SETF-1),>(CMD_QUIT-1),>(CMD_HELP-1)

; ----------------------------------------------------------------------------
; R: registers + next instruction
; ----------------------------------------------------------------------------
CMD_REGS:
        JSR     PRT_REGS
        JSR     PRT_INSN
        JMP     CMD_LOOP

; ----------------------------------------------------------------------------
; D [addr] [nn]: disassemble nn instructions (hex; default 08)
; ----------------------------------------------------------------------------
CMD_DIS:
        JSR     GET_ADDR
        BCC     @Count
        BNE     @Cancel         ; garbage: abort
        LDA     PC_L            ; Enter: start at the saved PC
        STA     ADR_L
        LDA     PC_H
        STA     ADR_H
        LDA     #8              ; Enter at address prompt: default count
        BNE     @SetCount
@Count: JSR     GET_BYTE        ; optional two-digit hex instruction count
        BCC     @SetCount
        CMP     #CR
        BNE     @Cancel         ; malformed count
        LDA     #8              ; Enter: default count
@SetCount:
        BEQ     @Cancel         ; zero instructions is not useful
        PHA                     ; preserve count while loading the start PC
        LDA     ADR_L
        STA     DP_L
        LDA     ADR_H
        STA     DP_H
        PLA
        STA     ADR_H           ; reuse ADR_H as the remaining count
@Line:  JSR     CRLF
        JSR     DIS_ONE
        DEC     ADR_H
        BNE     @Line
@Cancel:
        JMP     CMD_LOOP

; ----------------------------------------------------------------------------
; H [addr]: hex dump, 8 bytes per line (fits a 40 column screen)
; ----------------------------------------------------------------------------
CMD_HEX:
        JSR     GET_ADDR
        BCC     @Go
        BNE     @Cancel
@Go:    LDX     #8
@Line:  JSR     CRLF
        LDA     ADR_H
        JSR     PRT_BYTE
        LDA     ADR_L
        JSR     PRT_BYTE
        LDA     #':'
        JSR     PUTC
        JSR     SPACE
        LDY     #0
@Hex:   LDA     (ADR_L),Y
        JSR     PRT_BYTE
        JSR     SPACE
        INY
        CPY     #8
        BNE     @Hex
        LDY     #0
@Asc:   LDA     (ADR_L),Y
        CMP     #$20
        BCC     @Dot
        CMP     #$60
        BCC     @Put
@Dot:   LDA     #'.'
@Put:   JSR     PUTC
        INY
        CPY     #8
        BNE     @Asc
        CLC
        LDA     ADR_L
        ADC     #8
        STA     ADR_L
        BCC     @NoC
        INC     ADR_H
@NoC:   DEX
        BNE     @Line
@Cancel:
        JMP     CMD_LOOP

; ----------------------------------------------------------------------------
; M addr bytes...: modify memory from the command line.
; ----------------------------------------------------------------------------
CMD_MOD:
        JSR     GET_ADDR
        BCC     @Go
        BNE     @Done
@Go:    JSR     CRLF
        LDA     ADR_H
        JSR     PRT_BYTE
        LDA     ADR_L
        JSR     PRT_BYTE
        LDA     #':'
        JSR     PUTC
        JSR     SPACE
@Byte:  JSR     GET_BYTE
        BCC     @Store
        BNE     @Done
@Store: LDY     #0
        STA     (ADR_L),Y
        INC     ADR_L
        BNE     @NoC
        INC     ADR_H
@NoC:   JSR     SPACE
        JMP     @Byte
@Done:  JMP     CMD_LOOP

; ----------------------------------------------------------------------------
; P addr: set PC          A/X/Y/F byte: set a register
; ----------------------------------------------------------------------------
CMD_PC:
        JSR     GET_ADDR
        BCS     @Done
        LDA     ADR_L
        STA     PC_L
        LDA     ADR_H
        STA     PC_H
        JMP     CMD_REGS
@Done:  JMP     CMD_LOOP

CMD_SETA:
        LDX     #REG_A
        BNE     SETREG
CMD_SETX:
        LDX     #REG_X
        BNE     SETREG
CMD_SETY:
        LDX     #REG_Y
        BNE     SETREG
CMD_SETF:
        LDX     #REG_P
SETREG: JSR     GET_BYTE
        BCS     @Done
        STA     $00,X
        JMP     CMD_REGS
@Done:  JMP     CMD_LOOP

; ----------------------------------------------------------------------------
; Q: abort back to WozMon (target's stack pointer restored first)
; ----------------------------------------------------------------------------
CMD_QUIT:
        JSR     CRLF
        LDX     REG_SP
        TXS
        JMP     WOZMON

; ----------------------------------------------------------------------------
; ?: help
; ----------------------------------------------------------------------------
CMD_HELP:
        JSR     CRLF
        LDA     #<S_HELP
        LDX     #>S_HELP
        JSR     PUTS
        JMP     CMD_LOOP

; ----------------------------------------------------------------------------
; G: resume at PC.  S / J: step one instruction (J follows JSR).
; ----------------------------------------------------------------------------
CMD_GO:
        JSR     CRLF
        JMP     RESUME

CMD_STEP:
        LDA     #0              ; TMP = 0: step over JSR
        BEQ     DO_STEP
CMD_JSTEP:
        LDA     #1              ; TMP = 1: follow JSR
DO_STEP:
        STA     TMP
        LDA     PC_L
        STA     DP_L
        STA     LASTPC
        LDA     PC_H
        STA     DP_H
        STA     LASTPC+1
        JSR     DECODE
        JSR     SET_NXT         ; NXT = PC + length

        LDX     MODE
        CPX     #M_REL
        BEQ     @Branch
        CPX     #M_ZPR
        BEQ     @Branch

        JSR     STEP_TARGET     ; TGT = where this instruction goes next
        JSR     TRAP0
        BCC     @Go
        LDA     OPC             ; J on a JSR into ROM: step over it instead
        CMP     #$20
        BNE     @Fail
        LDA     TMP
        BEQ     @Fail
        LDA     NXT_L
        STA     TGT_L
        LDA     NXT_H
        STA     TGT_H
        JSR     TRAP0
        BCC     @Go

@Fail:  JSR     REMOVE_TRAPS    ; target not in RAM: give up cleanly
        LDA     #<S_NOSTEP
        LDX     #>S_NOSTEP
        JSR     PUTS
        JMP     CMD_LOOP

@Branch:
        JSR     REL_TARGET      ; TGT = branch destination
        JSR     TRAP0           ; slot 0 = taken path
        BCS     @Fail
        LDA     OPC
        CMP     #$80            ; BRA never falls through
        BEQ     @Go
        LDA     NXT_L           ; slot 1 = not taken, unless same address
        CMP     TGT_L
        BNE     @Two
        LDA     NXT_H
        CMP     TGT_H
        BEQ     @Go
@Two:   LDA     NXT_L
        STA     TGT_L
        LDA     NXT_H
        STA     TGT_H
        LDX     #1
        JSR     SET_TRAP
        BCS     @Fail
@Go:    JMP     RESUME

; ----------------------------------------------------------------------------
; STEP_TARGET: for a non-branch instruction at DP (decoded, NXT set) work out
; the address executed after it and leave it in TGT.
; ----------------------------------------------------------------------------
STEP_TARGET:
        LDA     OPC
        CMP     #$4C            ; JMP abs
        BEQ     @Abs
        CMP     #$20            ; JSR: S steps over it, J follows it
        BEQ     @Jsr
        CMP     #$6C            ; JMP (abs)
        BEQ     @Ind
        CMP     #$7C            ; JMP (abs,X)
        BEQ     @IndX
        CMP     #$60            ; RTS
        BEQ     @Rts
        CMP     #$40            ; RTI
        BEQ     @Rti
@Nxt:   LDA     NXT_L           ; ordinary instruction: the following one
        STA     TGT_L
        LDA     NXT_H
        STA     TGT_H
        RTS

@Jsr:   LDA     TMP
        BNE     @Abs            ; J: go to the subroutine
        BEQ     @Nxt            ; S: go to the instruction after the JSR

@Abs:   LDY     #1              ; JMP absolute
        LDA     (DP_L),Y
        STA     TGT_L
        INY
        LDA     (DP_L),Y
        STA     TGT_H
        RTS

@IndX:  LDY     #1              ; JMP (abs,X)
        CLC
        LDA     (DP_L),Y
        ADC     REG_X
        STA     ADR_L
        INY
        LDA     (DP_L),Y
        ADC     #0
        STA     ADR_H
        JMP     @Load
@Ind:   LDY     #1              ; JMP (abs)
        LDA     (DP_L),Y
        STA     ADR_L
        INY
        LDA     (DP_L),Y
        STA     ADR_H
@Load:  LDY     #0
        LDA     (ADR_L),Y
        STA     TGT_L
        .if NMOS_JMP_WRAP
        LDA     ADR_L           ; NMOS 6502 JMP ($xxFF) reads high byte at $xx00
        CMP     #$FF
        BNE     @NextPage
        LDA     #$00
        STA     ADR_L
        LDY     #0
        BEQ     @GetHigh
@NextPage:
        LDY     #1
        .else
        INY
        .endif
@GetHigh:
        LDA     (ADR_L),Y
        STA     TGT_H
        RTS

@Rts:   LDX     REG_SP          ; return address is on the target's stack
        INX
        LDA     $0100,X
        CLC
        ADC     #1
        STA     TGT_L
        INX
        LDA     $0100,X
        ADC     #0
        STA     TGT_H
        RTS

@Rti:   LDX     REG_SP          ; stack holds P, PCL, PCH
        INX
        INX
        LDA     $0100,X
        STA     TGT_L
        INX
        LDA     $0100,X
        STA     TGT_H
        RTS

TRAP0:  LDX     #0
        ; fall through

; ----------------------------------------------------------------------------
; SET_TRAP: plant a BRK ($00) at TGT in slot X.  C=1 if it didn't stick.
; ----------------------------------------------------------------------------
SET_TRAP:
        LDA     TGT_L
        STA     TLO,X
        STA     ADR_L
        LDA     TGT_H
        STA     THI,X
        STA     ADR_H
        LDY     #0
        LDA     (ADR_L),Y
        STA     TOP,X
        TYA
        STA     (ADR_L),Y
        LDA     (ADR_L),Y       ; read back: ROM / missing RAM won't be 0
        BNE     @Bad
        JSR     CHKSUM          ; mark the slot as planted
        STA     TACT,X
        CLC
        RTS
@Bad:   JSR     CHKSUM          ; mark the slot as not planted
        EOR     #$FF
        STA     TACT,X
        SEC
        RTS

; CHKSUM: A = check value of trap slot X (a slot is planted iff TACT = this)
CHKSUM: LDA     TLO,X
        EOR     THI,X
        EOR     TOP,X
        EOR     #$A5
        RTS

; ----------------------------------------------------------------------------
; REMOVE_TRAPS: put back the original bytes under any planted traps
; ----------------------------------------------------------------------------
REMOVE_TRAPS:
        LDX     #1
@Lp:    JSR     CHKSUM
        CMP     TACT,X
        BNE     @Next
        EOR     #$FF            ; no longer planted
        STA     TACT,X
        LDA     TLO,X
        STA     ADR_L
        LDA     THI,X
        STA     ADR_H
        LDY     #0
        LDA     TOP,X
        STA     (ADR_L),Y
@Next:  DEX
        BPL     @Lp
        RTS

; ----------------------------------------------------------------------------
; RESUME: restore the target's registers and RTI into it
; ----------------------------------------------------------------------------
RESUME:
        LDX     REG_SP
        TXS
        LDA     PC_H
        PHA
        LDA     PC_L
        PHA
        LDA     REG_P
        PHA
        LDY     REG_Y
        LDX     REG_X
        LDA     REG_A
        RTI

; ----------------------------------------------------------------------------
; Register display (two lines, 40 column friendly)
; ----------------------------------------------------------------------------
PRT_REGS:
        JSR     CRLF
        LDA     #<S_PC
        LDX     #>S_PC
        JSR     PUTS
        LDA     PC_H
        JSR     PRT_BYTE
        LDA     PC_L
        JSR     PRT_BYTE
        LDA     #<S_A
        LDX     #>S_A
        JSR     PUTS
        LDA     REG_A
        JSR     PRT_BYTE
        LDA     #<S_X
        LDX     #>S_X
        JSR     PUTS
        LDA     REG_X
        JSR     PRT_BYTE
        LDA     #<S_Y
        LDX     #>S_Y
        JSR     PUTS
        LDA     REG_Y
        JSR     PRT_BYTE
        LDA     #<S_SP
        LDX     #>S_SP
        JSR     PUTS
        LDA     REG_SP
        JSR     PRT_BYTE
        JSR     CRLF
        LDA     #<S_P
        LDX     #>S_P
        JSR     PUTS
        LDA     REG_P
        JSR     PRT_BYTE
        JSR     SPACE
        LDX     #0
        LDA     REG_P
        STA     TMP
@Flag:  ASL     TMP             ; N V - B D I Z C, bit 7 first
        BCS     @Set
        LDA     #'.'
        BNE     @Out
@Set:   LDA     FLAG_CHARS,X
@Out:   JSR     PUTC
        INX
        CPX     #8
        BNE     @Flag
        RTS

FLAG_CHARS:
        .byte   "NV-BDIZC"

; ----------------------------------------------------------------------------
; Disassemble the instruction at PC
; ----------------------------------------------------------------------------
PRT_INSN:
        LDA     PC_L
        STA     DP_L
        LDA     PC_H
        STA     DP_H
        JSR     CRLF
        ; fall through

; ----------------------------------------------------------------------------
; DIS_ONE: print "AAAA: bb bb bb  MNE operand" for the instruction at DP,
; then advance DP past it.
; ----------------------------------------------------------------------------
DIS_ONE:
        JSR     DECODE
        LDA     DP_H
        JSR     PRT_BYTE
        LDA     DP_L
        JSR     PRT_BYTE
        LDA     #':'
        JSR     PUTC
        JSR     SPACE

        LDY     #0
@Byte:  CPY     LEN
        BCS     @Pad
        LDA     (DP_L),Y
        JSR     PRT_BYTE
        JSR     SPACE
        INY
        BNE     @Byte
@Pad:   CPY     #3
        BCS     @Mnem
        JSR     SPACE
        JSR     SPACE
        JSR     SPACE
        INY
        BNE     @Pad

@Mnem:  LDX     OPC
        LDA     MNEM_OFF,X
        TAX
        LDY     #3
@Ch:    LDA     MNEM_STR,X
        JSR     PUTC
        INX
        DEY
        BNE     @Ch

        LDA     OPC             ; RMBn/SMBn/BBRn/BBSn: append bit number
        AND     #$07
        CMP     #$07
        BNE     @NoBit
        LDA     OPC
        LSR     A
        LSR     A
        LSR     A
        LSR     A
        AND     #$07
        ORA     #'0'
        JSR     PUTC
@NoBit:
        JSR     SPACE
        LDX     MODE
        LDA     PRE_TAB,X
        BEQ     @NoPre
        JSR     PUTC
@NoPre: LDA     KIND_TAB,X
        BEQ     @Suffix
        LDA     #'$'
        JSR     PUTC
        LDX     MODE
        LDA     KIND_TAB,X
        CMP     #2
        BEQ     @Word
        BCC     @Byt
        CMP     #3
        BEQ     @Rel
        LDY     #1              ; zp,rel (BBRn / BBSn)
        LDA     (DP_L),Y
        JSR     PRT_BYTE
        LDA     #','
        JSR     PUTC
        LDA     #'$'
        JSR     PUTC
@Rel:   JSR     REL_TARGET
        LDA     TGT_H
        JSR     PRT_BYTE
        LDA     TGT_L
        JSR     PRT_BYTE
        JMP     @Suffix
@Word:  LDY     #2
        LDA     (DP_L),Y
        JSR     PRT_BYTE
@Byt:   LDY     #1
        LDA     (DP_L),Y
        JSR     PRT_BYTE

@Suffix:
        LDX     MODE
        LDA     SUFO_TAB,X
        TAX
@Sf:    LDA     SUF_STR,X
        BEQ     @Done
        JSR     PUTC
        INX
        BNE     @Sf
@Done:  JSR     SET_NXT         ; advance DP past the instruction
        LDA     NXT_L
        STA     DP_L
        LDA     NXT_H
        STA     DP_H
        RTS

; ----------------------------------------------------------------------------
; DECODE: fetch opcode at DP, set OPC, MODE, LEN
; ----------------------------------------------------------------------------
DECODE:
        LDY     #0
        LDA     (DP_L),Y
        STA     OPC
        TAX
        LDA     MODE_TAB,X
        STA     MODE
        TAX
        LDA     LEN_TAB,X
        STA     LEN
        RTS

; NXT = DP + LEN
SET_NXT:
        CLC
        LDA     DP_L
        ADC     LEN
        STA     NXT_L
        LDA     DP_H
        ADC     #0
        STA     NXT_H
        RTS

; TGT = DP + LEN + signed offset (last byte of the instruction)
REL_TARGET:
        LDX     #0
        LDY     LEN
        DEY
        LDA     (DP_L),Y
        STA     TMP
        BPL     @Pos
        DEX                     ; X = $FF: sign extension
@Pos:   CLC
        LDA     DP_L
        ADC     LEN
        STA     TGT_L
        LDA     DP_H
        ADC     #0
        STA     TGT_H
        CLC
        LDA     TGT_L
        ADC     TMP
        STA     TGT_L
        TXA
        ADC     TGT_H
        STA     TGT_H
        RTS

; ----------------------------------------------------------------------------
; Console I/O
; ----------------------------------------------------------------------------
; PUTC: print A (bit 7 set, like WozMon does), preserves A, X, Y
PUTC:   PHA
        ORA     #$80
        JSR     ECHO
        PLA
        RTS

CRLF:   LDA     #CR
        BNE     PUTC
SPACE:  LDA     #' '
        BNE     PUTC

; PUTS: print 0-terminated string at X:A (A = low).  Clobbers A, Y, TGT.
PUTS:   STA     TGT_L
        STX     TGT_H
        LDY     #0
@Lp:    LDA     (TGT_L),Y
        BEQ     @Done
        JSR     PUTC
        INY
        BNE     @Lp
@Done:  RTS

; PRT_BYTE: A as two hex digits (clobbers A)
PRT_BYTE:
        PHA
        LSR     A
        LSR     A
        LSR     A
        LSR     A
        JSR     PRT_NIB
        PLA
PRT_NIB:
        AND     #$0F
        ORA     #'0'
        CMP     #'9'+1
        BCC     @Out
        ADC     #6              ; carry is set here: adds 7
@Out:   JMP     PUTC

; READ_KEY: wait for a physical key, return it in A (7 bit, upper case)
READ_KEY:
        LDA     KBDCR
        BPL     READ_KEY
        LDA     KBD
        AND     #$7F
        CMP     #'a'
        BCC     @Ok
        CMP     #'z'+1
        BCS     @Ok
        AND     #$DF
@Ok:    RTS

; READ_LINE: collect a command, echoing it; BS, DEL, '_' edit; ESC cancels.
READ_LINE:
        LDA     #0
        STA     LINE_LEN
@Key:   JSR     READ_KEY
        CMP     #CR
        BEQ     @Done
        CMP     #ESC
        BEQ     @Cancel
        CMP     #$08
        BEQ     @Back
        CMP     #$7F
        BEQ     @Back
        CMP     #'_'
        BEQ     @Back
        LDX     LINE_LEN
        CPX     #LINE_MAX
        BCS     @Key            ; ignore characters past the buffer limit
        STA     LINEBUF,X
        INC     LINE_LEN
        JSR     PUTC
        JMP     @Key
@Back:  LDA     LINE_LEN
        BEQ     @Key
        DEC     LINE_LEN
        LDA     #'_'
        JSR     PUTC            ; Apple-1 monitor backspace convention
        JMP     @Key
@Cancel:
        LDA     #0
        STA     LINE_LEN
@Done:  JSR     CRLF
        RTS

; GET_KEY: next non-space command character, or CR at end of buffered line.
GET_KEY:
        LDX     LINE_POS
@Next:  CPX     LINE_LEN
        BCS     @End
        LDA     LINEBUF,X
        INX
        STX     LINE_POS
        CMP     #' '
        BEQ     @Next
        CMP     #$09
        BEQ     @Next
        RTS
@End:   LDA     #CR
        RTS

; GET_NIBBLE: C=0, A=0..15 for a hex key; C=1, A=key otherwise
GET_NIBBLE:
        JSR     GET_KEY
        CMP     #'0'
        BCC     @Bad
        CMP     #'9'+1
        BCC     @Dig
        CMP     #'A'
        BCC     @Bad
        CMP     #'F'+1
        BCS     @Bad
        SEC
        SBC     #'A'-10
        CLC
        RTS
@Dig:   AND     #$0F
        CLC
        RTS
@Bad:   SEC
        RTS

; GET_BYTE: C=0, A=byte.  C=1: A = the offending key (Esc if the failure was
; on the second digit).
GET_BYTE:
        JSR     GET_NIBBLE
        BCS     @Fail
        ASL     A
        ASL     A
        ASL     A
        ASL     A
        STA     TMP
        JSR     GET_NIBBLE
        BCS     @Esc
        ORA     TMP
        CLC
@Fail:  RTS
@Esc:   LDA     #ESC
        SEC
        RTS

; GET_ADDR: read an optional 4 digit address into ADR, with optional $ prefix.
;   C=0           address entered
;   C=1, Z=1      Enter pressed, no address (ADR unchanged)
;   C=1, Z=0      anything else: cancel
GET_ADDR:
        JSR     GET_KEY
        CMP     #CR
        BEQ     @Empty
        CMP     #'$'
        BEQ     @Digits
        DEC     LINE_POS        ; return the first digit to the parser
@Digits:
        JSR     GET_BYTE
        BCS     @Fail
        STA     TGT_L
        JSR     GET_BYTE
        BCS     @Bad
        STA     ADR_L
        LDA     TGT_L
        STA     ADR_H
        CLC
        RTS
@Fail:  CMP     #CR
        BNE     @Bad
@Empty:
        SEC                     ; Z=1 from the compare
        RTS
@Bad:   LDA     #1
        SEC
        RTS

; ----------------------------------------------------------------------------
; Text
; ----------------------------------------------------------------------------
RSN_LO: .byte   <S_IRQ,<S_BRK
RSN_HI: .byte   >S_IRQ,>S_BRK

S_IRQ:  .byte   "IRQ",0
S_BRK:  .byte   "BRK",0
S_PC:   .byte   "PC=",0
S_A:    .byte   " A=",0
S_X:    .byte   " X=",0
S_Y:    .byte   " Y=",0
S_SP:   .byte   " SP=",0
S_P:    .byte   "P=",0
S_NOSTEP:
        .byte   " CAN'T STEP",0
S_HELP: .byte   "R       REGISTERS",CR
        .byte   "D [AD] [NN] DISASSEMBLE",CR
        .byte   "H [AD]  HEX DUMP",CR
        .byte   "M AD BYTES  MODIFY MEMORY",CR
        .byte   "S       STEP (OVER JSR)",CR
        .byte   "J       STEP (INTO JSR)",CR
        .byte   "G       GO (RESUME AT PC)",CR
        .byte   "P AD    SET PC",CR
        .byte   "Q       QUIT TO WOZMON",CR
        .byte   "A X Y F DD  SET REGISTER",0

; ----------------------------------------------------------------------------
; Opcode tables (generated by gentab.py)
; ----------------------------------------------------------------------------
        .include "optab.inc"

; ----------------------------------------------------------------------------
; INSTALL_VEC: put JMP DBG_ENTRY at $0000.  Most WozMon ROMs point the BRK/IRQ
; vector at $0000, so BRK then lands in the debugger.  Not called by the
; debugger; call it yourself (JSR or run it from WozMon).  Clobbers A.
; ----------------------------------------------------------------------------
INSTALL_VEC:
        LDA     #$4C            ; JMP absolute
        STA     $00
        LDA     #<DBG_ENTRY
        STA     $01
        LDA     #>DBG_ENTRY
        STA     $02
        RTS
