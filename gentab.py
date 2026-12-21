#!/usr/bin/env python3
"""Generate optab.inc: opcode tables for the dbg.s disassembler / stepper.

Covers the full 65C02 set (incl. Rockwell/WDC RMBn/SMBn/BBRn/BBSn, WAI, STP).
Undefined opcodes are shown as "???" using the 65C02 NOP lengths.

Usage:  python3 gentab.py > optab.inc
"""

import sys

# ---- addressing modes: name -> (length, operand-kind, prefix, suffix) --------
# kind: 0 none, 1 byte, 2 word, 3 relative target, 4 zp + relative target
MODES = [
    ("IMP", 1, 0, "",  ""),
    ("ACC", 1, 0, "",  "A"),
    ("IMM", 2, 1, "#", ""),
    ("ZP",  2, 1, "",  ""),
    ("ZPX", 2, 1, "",  ",X"),
    ("ZPY", 2, 1, "",  ",Y"),
    ("ABS", 3, 2, "",  ""),
    ("ABX", 3, 2, "",  ",X"),
    ("ABY", 3, 2, "",  ",Y"),
    ("IND", 3, 2, "(", ")"),
    ("IZX", 2, 1, "(", ",X)"),
    ("IZY", 2, 1, "(", "),Y"),
    ("IZP", 2, 1, "(", ")"),
    ("AIX", 3, 2, "(", ",X)"),
    ("REL", 2, 3, "",  ""),
    ("ZPR", 3, 4, "",  ""),
    ("U1",  1, 0, "",  ""),   # undefined, 1 byte
    ("U2",  2, 0, "",  ""),   # undefined, 2 bytes
    ("U3",  3, 0, "",  ""),   # undefined, 3 bytes
]
MODE_NUM = {m[0]: i for i, m in enumerate(MODES)}

# ---- opcode map: mnemonic -> {mode: opcode} --------------------------------
OPS = {
    "ADC": dict(IMM=0x69, ZP=0x65, ZPX=0x75, ABS=0x6D, ABX=0x7D, ABY=0x79, IZX=0x61, IZY=0x71, IZP=0x72),
    "AND": dict(IMM=0x29, ZP=0x25, ZPX=0x35, ABS=0x2D, ABX=0x3D, ABY=0x39, IZX=0x21, IZY=0x31, IZP=0x32),
    "ASL": dict(ACC=0x0A, ZP=0x06, ZPX=0x16, ABS=0x0E, ABX=0x1E),
    "BCC": dict(REL=0x90), "BCS": dict(REL=0xB0), "BEQ": dict(REL=0xF0),
    "BMI": dict(REL=0x30), "BNE": dict(REL=0xD0), "BPL": dict(REL=0x10),
    "BRA": dict(REL=0x80), "BVC": dict(REL=0x50), "BVS": dict(REL=0x70),
    "BIT": dict(IMM=0x89, ZP=0x24, ZPX=0x34, ABS=0x2C, ABX=0x3C),
    "BRK": dict(IMP=0x00),
    "CLC": dict(IMP=0x18), "CLD": dict(IMP=0xD8), "CLI": dict(IMP=0x58), "CLV": dict(IMP=0xB8),
    "CMP": dict(IMM=0xC9, ZP=0xC5, ZPX=0xD5, ABS=0xCD, ABX=0xDD, ABY=0xD9, IZX=0xC1, IZY=0xD1, IZP=0xD2),
    "CPX": dict(IMM=0xE0, ZP=0xE4, ABS=0xEC),
    "CPY": dict(IMM=0xC0, ZP=0xC4, ABS=0xCC),
    "DEC": dict(ACC=0x3A, ZP=0xC6, ZPX=0xD6, ABS=0xCE, ABX=0xDE),
    "DEX": dict(IMP=0xCA), "DEY": dict(IMP=0x88),
    "EOR": dict(IMM=0x49, ZP=0x45, ZPX=0x55, ABS=0x4D, ABX=0x5D, ABY=0x59, IZX=0x41, IZY=0x51, IZP=0x52),
    "INC": dict(ACC=0x1A, ZP=0xE6, ZPX=0xF6, ABS=0xEE, ABX=0xFE),
    "INX": dict(IMP=0xE8), "INY": dict(IMP=0xC8),
    "JMP": dict(ABS=0x4C, IND=0x6C, AIX=0x7C),
    "JSR": dict(ABS=0x20),
    "LDA": dict(IMM=0xA9, ZP=0xA5, ZPX=0xB5, ABS=0xAD, ABX=0xBD, ABY=0xB9, IZX=0xA1, IZY=0xB1, IZP=0xB2),
    "LDX": dict(IMM=0xA2, ZP=0xA6, ZPY=0xB6, ABS=0xAE, ABY=0xBE),
    "LDY": dict(IMM=0xA0, ZP=0xA4, ZPX=0xB4, ABS=0xAC, ABX=0xBC),
    "LSR": dict(ACC=0x4A, ZP=0x46, ZPX=0x56, ABS=0x4E, ABX=0x5E),
    "NOP": dict(IMP=0xEA),
    "ORA": dict(IMM=0x09, ZP=0x05, ZPX=0x15, ABS=0x0D, ABX=0x1D, ABY=0x19, IZX=0x01, IZY=0x11, IZP=0x12),
    "PHA": dict(IMP=0x48), "PHP": dict(IMP=0x08), "PHX": dict(IMP=0xDA), "PHY": dict(IMP=0x5A),
    "PLA": dict(IMP=0x68), "PLP": dict(IMP=0x28), "PLX": dict(IMP=0xFA), "PLY": dict(IMP=0x7A),
    "ROL": dict(ACC=0x2A, ZP=0x26, ZPX=0x36, ABS=0x2E, ABX=0x3E),
    "ROR": dict(ACC=0x6A, ZP=0x66, ZPX=0x76, ABS=0x6E, ABX=0x7E),
    "RTI": dict(IMP=0x40), "RTS": dict(IMP=0x60),
    "SBC": dict(IMM=0xE9, ZP=0xE5, ZPX=0xF5, ABS=0xED, ABX=0xFD, ABY=0xF9, IZX=0xE1, IZY=0xF1, IZP=0xF2),
    "SEC": dict(IMP=0x38), "SED": dict(IMP=0xF8), "SEI": dict(IMP=0x78),
    "STA": dict(ZP=0x85, ZPX=0x95, ABS=0x8D, ABX=0x9D, ABY=0x99, IZX=0x81, IZY=0x91, IZP=0x92),
    "STP": dict(IMP=0xDB),
    "STX": dict(ZP=0x86, ZPY=0x96, ABS=0x8E),
    "STY": dict(ZP=0x84, ZPX=0x94, ABS=0x8C),
    "STZ": dict(ZP=0x64, ZPX=0x74, ABS=0x9C, ABX=0x9E),
    "TAX": dict(IMP=0xAA), "TAY": dict(IMP=0xA8), "TSX": dict(IMP=0xBA),
    "TXA": dict(IMP=0x8A), "TXS": dict(IMP=0x9A), "TYA": dict(IMP=0x98),
    "TRB": dict(ZP=0x14, ABS=0x1C),
    "TSB": dict(ZP=0x04, ABS=0x0C),
    "WAI": dict(IMP=0xCB),
}
# Rockwell / WDC bit instructions: the bit number is (opcode >> 4) & 7
OPS["RMB"] = dict(ZP=0x07)   # $07..$77, printed with digit appended
OPS["SMB"] = dict(ZP=0x87)   # $87..$F7
OPS["BBR"] = dict(ZPR=0x0F)  # $0F..$7F
OPS["BBS"] = dict(ZPR=0x8F)  # $8F..$FF

UNDEF_LEN = {}
for op in (0x02, 0x22, 0x42, 0x62, 0x82, 0xC2, 0xE2, 0x44, 0x54, 0xD4, 0xF4):
    UNDEF_LEN[op] = "U2"
for op in (0x5C, 0xDC, 0xFC):
    UNDEF_LEN[op] = "U3"


def build():
    """Return list of 256 (mnemonic, mode) tuples. Bit-ops carry the base name."""
    tab = [None] * 256

    def put(op, name, mode):
        assert tab[op] is None, "duplicate opcode %02X (%s)" % (op, name)
        tab[op] = (name, mode)

    for name, modes in OPS.items():
        for mode, op in modes.items():
            if name in ("RMB", "SMB", "BBR", "BBS"):
                for bit in range(8):
                    put(op + (bit << 4), name, mode)
            else:
                put(op, name, mode)
    for op in range(256):
        if tab[op] is None:
            mode = UNDEF_LEN.get(op, "U1")
            put(op, "???", mode)
    return tab


def main():
    tab = build()
    names = []
    for name, _ in tab:
        if name not in names:
            names.append(name)
    names.sort(key=lambda n: (n == "???", n))      # ??? last, alphabetical rest
    assert len(names) * 3 < 256, "mnemonic offsets must fit in a byte"

    out = []
    w = out.append
    w("; ---------------------------------------------------------------------------")
    w("; optab.inc - GENERATED by gentab.py, do not edit by hand.")
    w("; ---------------------------------------------------------------------------")
    w("")
    for i, m in enumerate(MODES):
        w("M_%-4s = %d" % (m[0], i))
    w("")

    w("; Addressing mode properties, indexed by mode number")
    w("LEN_TAB:   .byte " + ",".join(str(m[1]) for m in MODES))
    w("KIND_TAB:  .byte " + ",".join(str(m[2]) for m in MODES))
    pre = ",".join(("'%s'" % m[3]) if m[3] else "0" for m in MODES)
    w("PRE_TAB:   .byte " + pre)
    # suffix strings (zero terminated), shared
    sufs = []
    offs = []
    blob = []
    for m in MODES:
        s = m[4]
        if s not in sufs:
            sufs.append(s)
        offs.append(None)
    pos = 0
    sufpos = {}
    for s in sufs:
        sufpos[s] = pos
        pos += len(s) + 1
    w("SUFO_TAB:  .byte " + ",".join(str(sufpos[m[4]]) for m in MODES))
    w("SUF_STR:")
    for s in sufs:
        w('        .byte   %s0' % (('"%s",' % s) if s else ""))
    w("")

    w("; Mode number for each opcode")
    w("MODE_TAB:")
    for r in range(16):
        w("        .byte   " + ",".join("%2d" % MODE_NUM[tab[r * 16 + c][1]] for c in range(16))
          + "      ; $%X0" % r)
    w("")

    w("; Offset into MNEM_STR for each opcode (index * 3)")
    w("MNEM_OFF:")
    for r in range(16):
        w("        .byte   " + ",".join("%3d" % (names.index(tab[r * 16 + c][0]) * 3) for c in range(16))
          + "      ; $%X0" % r)
    w("")

    w("MNEM_STR:")
    for n in names:
        w('        .byte   "%s"' % n)
    w("")
    sys.stdout.write("\n".join(out) + "\n")


if __name__ == "__main__":
    main()
