# DBG - 6502/65C02 debugger for Apple-1 / Replica-1 at $F000

Build: `make` (needs cc65 + python3) -> `dbg.bin`, `dbg.woz` (paste into WozMon).

## Hooking it up
BRK jumps through the vector at $FFFE. On a stock Apple-1 ROM that vector points at
$0000, so put `4C 00 F0` (JMP $F000) at $0000, or point the vector at $F000 directly.
(`JMP $F000` from normal code does NOT work: there is no BRK stack frame to read.)
Needs WozMon's ECHO at $FFEF. Uses zero page $E0-$FE (change `ZP_BASE` in dbg.s).
`NMOS_JMP_WRAP` defaults to `1` for the Apple-1's NMOS 6502 `JMP ($xxFF)` page-wrap
behavior; set it to `0` in dbg.s when building for a 65C02.

Every command is entered as a line and runs when you press Enter. Commands and
hex digits are case-insensitive. Backspace, Delete, or `_` erases a character;
Escape cancels the line.

    R                 registers + next instruction
    D [addr] [count]  disassemble count instructions (hex; default 08)
    H [addr]          hex dump 64 bytes + ASCII (Enter continues)
    M addr byte...    modify memory with space-separated hex bytes
    S                 step one instruction (steps over JSR), shows it + next
    J                 like S but follows a JSR into the subroutine
    G                 go: resume at the displayed PC
    P addr            set PC (then G)
    A/X/Y/F byte      set A, X, Y, or status
    Q                 quit: return to WozMon
    ?                 help

Examples: `D` disassembles 8 instructions from the saved PC; `D 2000 10` lists
16 instructions from `$2000`; `H 2000` dumps memory; `M 2000 A9 01` writes two
bytes. Addresses use four hex digits and may have a `$` prefix. For example,
`P $0300` sets the saved PC to `0300`, and `G` resumes execution there.
The line buffer reserves `$02A0-$02E1` while the debugger is active.

Conventions: BRK is a 1-byte instruction (resume at the next byte).

## Stepping (S and J)
Neither command has hardware single-step to use, so each plants a temporary BRK at
every place the instruction can go next (both outcomes of a conditional branch or
bit branch), runs it, then puts the original bytes back. After each step the
executed instruction is printed, then the registers, then the next instruction.

* `S` steps over a JSR: the whole subroutine runs and you stop after the call.
* `J` follows a JSR into the subroutine. A JSR into ROM (e.g. `JSR ECHO`) can't be
  patched, so `J` steps over that call as `S` does.
* `CAN'T STEP` is printed only when the instruction's destination is in ROM or
  otherwise can't be patched (e.g. a JMP, branch, RTS or RTI into ROM). Nothing is
  changed in that case. A JSR never gives this message. Use `G` to run on instead.

## Register and flag display
`R` (and every step or BRK) shows two lines, then the next instruction:

    PC=0302 A=12 X=00 Y=00 SP=FF
    P=A3 N.-...ZC
    0302: A2 02    LDX #$02

* `PC` is the address of the next instruction to run. After a BRK it is the byte
  after the BRK (the debugger treats BRK as 1 byte).
* `A`, `X`, `Y` are the accumulator and index registers.
* `SP` is the low byte of the stack pointer (the stack is at $0100+SP), as it was
  before the BRK/IRQ pushed its 3-byte frame.
* `P` is the processor status register in hex, followed by its 8 bits from bit 7
  down to bit 0. A set bit shows its letter; a clear bit shows `.`:

        N  negative     (bit 7)  result had bit 7 set
        V  overflow     (bit 6)  signed overflow from ADC/SBC (or bit 6 from BIT)
        -  unused       (bit 5)  always 1 on a 6502, so always shown as `-`
        B  break        (bit 4)  not a real flag, only exists in the copy pushed by
                                 BRK/PHP, so the debugger hides it (always `.`)
        D  decimal      (bit 3)  ADC/SBC use BCD arithmetic
        I  interrupt    (bit 2)  IRQs are disabled
        Z  zero         (bit 1)  result was zero (or a compare was equal)
        C  carry        (bit 0)  carry out / no-borrow; used by ADC, SBC, shifts, compares

  So `P=A3 N.-...ZC` is $A3 = 1010 0011: N, bit 5, Z and C set. You can change
  registers with `A`, `X`, `Y` and `F` (status) followed by two hex digits, e.g.
  `F01` sets the status to exactly $01 (carry only). The value is stored as typed,
  so bit 5 then shows as `.`; this is harmless, the CPU ignores bit 5 and bit 4 when
  the status is restored.

`INSTALL_VEC` (end of dbg.s, address is in dbg.map after `make`; dbg.lbl lists every symbol) writes `JMP $F000` at
$0000 for WozMon ROMs whose BRK/IRQ vector points there. It is never called
automatically: JSR to it, or run it from WozMon.
