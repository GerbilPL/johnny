# JOHNNY Simulator Toolchain

A lightweight, zero-dependency Lua toolchain for the **JOHNNY Educational Simulator**. It provides a multi-pass assembler (`jasm.lua`), a control-flow-aware disassembler (`jdasm.lua`), an assembly formatter (`jfmt.lua`), and the JIC RAM compressor (`jic.lua`).

* **Compatibility:** Lua 5.1+
* **Architecture:** 1,000-word memory (`000`–`999`), 5-digit decimal machine words (`OOAAA`, range `0`–`19999`)

---

## Quick Start (CLI)

### Assemble `.asm` to `.ram`
```bash
# Write output to a .ram file
lua jasm.lua program.asm program.ram

# Print machine code to stdout
lua jasm.lua program.asm
```

### Disassemble `.ram` to `.asm`
```bash
# Write disassembled output to an .asm file
lua jdasm.lua program.ram recovered.asm

# Print assembly to stdout
lua jdasm.lua program.ram
```

### Format `.asm`
```bash
# Print formatted assembly to stdout
lua jfmt.lua program.asm

# Write formatted output to another file
lua jfmt.lua program.asm formatted.asm

# Format files in-place, or check without changing them
lua jfmt.lua --write program.asm other.asm
lua jfmt.lua --check program.asm other.asm

# Format assembly read from stdin
cat program.asm | lua jfmt.lua -
```

### Compress and decompress `.ram`
```bash
# Compress to a binary JIC file
lua jic.lua program.ram program.jic

# Decompress back to RAM text
lua jic.lua --decompress program.jic recovered.ram
```

Compression is skipped if the JIC output would be larger than the input. The
compressor requires Lua 5.3 or newer.

---

## Instruction Set Reference

Each JOHNNY machine word is encoded as $\text{opcode} \times 1000 + \text{address}$.

| Opcode | Mnemonic | Operands | Description |
| :--- | :--- | :--- | :--- |
| `01` | `TAKE` | `<addr>` | Load value at `<addr>` into the accumulator |
| `02` | `ADD` | `<addr>` | Add value at `<addr>` to the accumulator |
| `03` | `SUB` | `<addr>` | Subtract value at `<addr>` from the accumulator |
| `04` | `SAVE` | `<addr>` | Store accumulator value into `<addr>` |
| `05` | `JMP` | `<addr>` | Unconditional jump to `<addr>` |
| `06` | `TST` | `<addr>` | Skip next instruction if value at `<addr>` is `0` |
| `07` | `INC` | `<addr>` | Increment value at `<addr>` by `1` |
| `08` | `DEC` | `<addr>` | Decrement value at `<addr>` by `1` |
| `09` | `NULL` | `<addr>` | Set value at `<addr>` to `0` |
| `10` | `HLT` | *(none)* | Halt program execution |

---

## Assembly Language Syntax (`jasm.lua`)

* **Case-Insensitivity:** Instructions, directives, and labels are case-insensitive (`loop:` and `LOOP:` refer to the same symbol).
* **Comments:** Single-line comments begin with `;` or `//`.
* **Labels:** Defined with a trailing colon (e.g., `start:`, `end_loop:`). Forward and backward label references are resolved automatically across up to 4 layout passes.
* **Arithmetic Expressions:** Operands and `#DV` values support `+`, `-`, `*`, `/`, parentheses, and label names (e.g., `TAKE array_base + 2`).

### Compiler Directives

| Directive | Description | Example |
| :--- | :--- | :--- |
| `#ORG <expr>` | Sets the current memory location counter (`0`–`999`). Supports forward label expressions. | `#ORG 100` |
| `#DV <expr>` | **Define Value:** Emits a raw 5-digit word (`0`–`19999`) at the current address. | `#DV 42` |
| `#TIMES <expr>` | Repeats the immediately following instruction or directive `<expr>` times. | `#TIMES 10` |

### Example Program (`multiply.asm`)

```asm
; Multiplies A * B and stores the result in RES
start:
        NULL RES            ; RES = 0
loop:
        TST  B              ; Skip next JMP if B == 0
        JMP  body
        HLT
body:
        TAKE RES
        ADD  A
        SAVE RES
        DEC  B
        JMP  loop

#ORG 100
A:      #DV  6
B:      #DV  7
RES:    #DV  0
```

---

## Disassembler Features (`jdasm.lua`)

* **Control-Flow Traversal:** Walks execution paths starting from address `000`, following `JMP` targets and `TST` skip branches (`PC + 2`) to separate executable instructions from data words.
* **Label Synthesis:** Automatically generates `start`, `L1`, `L2`, ... for jump targets and `var_XXX` for referenced data cells.
* **Sparse Memory Support:** Uses `#ORG` directives to skip unused zero-filled regions, producing compact, re-assemblable source files.
* **Inline Annotations:** Appends original memory addresses and decoded `OO.AAA` machine words as comments on every line.

## Formatter Features (`jfmt.lua`)

* **Consistent layout:** Indents instructions and aligns mnemonics, directives, and inline comments.
* **Assembly-aware formatting:** Uppercases mnemonics and directives while preserving label and operand casing; aligns labeled statements and `#DV` continuations.
* **Whitespace cleanup:** Trims trailing whitespace, limits consecutive blank lines, and emits LF line endings with one final newline.
* **Configurable output:** Adjust indentation and alignment with options such as `--tab-width`, `--mnemonic-width`, and `--comment-col`; use `--preserve-case` or `--lenient` when needed.
* **Safe workflows:** `--check` reports files that need formatting without modifying them; `--write` formats files in-place.

## JIC Compression (`jic.lua`)

JIC stores the numeric words from a `.ram` text file as a compact, MSB-first
bitstream. It uses three encodings:

* A nonzero word uses a `0` marker followed by its 15-bit value (`1`–`19999`).
* A zero word is encoded as `11`, only two bits.
* A repeated run uses `10`, a 10-bit run length (`1`–`1023`), and the encoded
  word. Runs longer than 1023 words are split into chunks. Nonzero runs of two
  or more are encoded this way; zero runs use run encoding at eight or more
  words, since shorter zero runs are smaller when written as individual `11`
  codes.

The bitstream has an 11-byte, big-endian header containing the `JIC\0` magic,
payload length, line-ending/padding flags, and a CRC-32 checksum of the
compressed payload. The padding count marks unused bits in the last payload
byte, and a flag records CRLF line endings so decompression can reproduce them.
The checksum is validated before the payload is decoded.

The Lua module API is `compress(ramText)`, which returns the number of bytes
saved and the binary blob (or `-1, nil` when compression would make the file
larger), and `decompress(blob)`, which returns the RAM text or `nil, error`.

---

## Lua Module API

The assembler, disassembler, formatter, and JIC compressor can also be loaded
as Lua modules:

```lua
local assembler = require("jasm")
local disassembler = require("jdasm")
local fmt = require("jfmt")
local jic = require("jic")

-- Assemble source string -> 0-indexed memory table (0..999) + label map
local memory, labels = assembler.assemble(asmSource)
local ramText = assembler.toRamString(memory)

-- Disassemble .ram string -> formatted .asm string
local recoveredAsm = disassembler.disassembleRamString(ramText)

-- Disassemble with options (custom opcodes or raw numeric addresses)
local rawAsm = disassembler.disassemble(memory, {
    rawAddresses = true,
    customOpcodes = { [11] = "OUT" }
})

-- Format assembly, or compress RAM text into a binary string
local formattedAsm = fmt.format(asmSource)
local savedBytes, compressedRam = jic.compress(ramText)
```