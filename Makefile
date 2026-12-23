CA65    ?= ca65
LD65    ?= ld65
PYTHON  ?= python3

TARGET   = dbg
SRC      = $(TARGET).s
INC      = optab.inc
CFG      = $(TARGET).cfg
OBJ      = $(TARGET).o
BIN      = $(TARGET).bin
WOZ      = $(TARGET).woz
MAP      = $(TARGET).map
LBL      = $(TARGET).lbl

.PHONY: all clean

all: $(BIN) $(WOZ)

# opcode / mnemonic tables are generated (a pre-built copy is included)
$(INC): gentab.py
	$(PYTHON) gentab.py > $@

# the debugger itself is plain NMOS 6502 code, so it runs on 6502 and 65C02
$(OBJ): $(SRC) $(INC)
	$(CA65) --cpu 6502 -g -o $@ $<

$(BIN): $(OBJ) $(CFG)
	$(LD65) -C $(CFG) -m $(MAP) -Ln $(LBL) -o $@ $<

$(WOZ): $(BIN) bin2woz.py
	$(PYTHON) bin2woz.py $< $@ --start 0xF000 --width 16 --crlf

clean:
	rm -f $(OBJ) $(BIN) $(WOZ) $(MAP) $(LBL)
