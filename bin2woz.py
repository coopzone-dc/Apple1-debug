#!/usr/bin/env python3
"""Convert a binary file into WozMon-style hex lines."""

import argparse
from pathlib import Path


def format_wozmon(data: bytes, start_addr: int, width: int = 16, cr_only: bool = True) -> str:
    lines = []
    eol = "\r" if cr_only else "\r\n"

    for offset in range(0, len(data), width):
        addr = (start_addr + offset) & 0xFFFF
        chunk = data[offset : offset + width]
        hex_bytes = " ".join(f"{b:02X}" for b in chunk)
        lines.append(f"{addr:04X}: {hex_bytes}")

    return eol.join(lines) + eol


def main() -> None:
    parser = argparse.ArgumentParser(description="Convert binary to WozMon hex format")
    parser.add_argument("input_bin", type=Path, help="Input binary file")
    parser.add_argument("output_txt", type=Path, nargs="?", help="Output text file (default: stdout)")
    parser.add_argument("--start", type=lambda x: int(x, 0), default=0xF000, help="Start address (default: 0xF000)")
    parser.add_argument("--width", type=int, default=16, help="Bytes per line (default: 16)")
    parser.add_argument("--crlf", action="store_true", help="Use CRLF instead of CR line endings")
    args = parser.parse_args()

    data = args.input_bin.read_bytes()
    output = format_wozmon(data, args.start, width=args.width, cr_only=not args.crlf)

    if args.output_txt:
        args.output_txt.write_bytes(output.encode("ascii"))
    else:
        print(output, end="")


if __name__ == "__main__":
    main()
