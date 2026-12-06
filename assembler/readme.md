# JOHNNY Simulator Toolchain (Assembler & Disassembler)

A lightweight, zero-dependency Lua toolchain for the **JOHNNY Educational Simulator**. It provides a multi-pass assembler (`.asm` $\rightarrow$ `.ram`) and a control-flow-aware disassembler (`.ram` $\rightarrow$ `.asm`), usable both from the command line and as importable Lua modules.

* **Compatibility:** Lua 5.1+
* **Architecture:** 1,000-word memory (`000`–`999`), 5-digit decimal machine words (`OOAAA`, range `0`–`19999`)

---

## Quick Start (CLI)

### Assemble `.asm` to `.ram`
```bash
# Write output to a .ram file
lua johnny_assembler.lua program.asm program.ram

# Print machine code to stdout
lua johnny_assembler.lua program.asm
```

### Disassemble `.ram` to `.asm`
```bash
# Write disassembled output to an .asm file
lua johnny_disassembler.lua program.ram recovered.asm

# Print assembly to stdout
lua johnny_disassembler.lua program.ram
```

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

## Assembly Language Syntax (`johnny_assembler.lua`)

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

## Disassembler Features (`johnny_disassembler.lua`)

* **Control-Flow Traversal:** Walks execution paths starting from address `000`, following `JMP` targets and `TST` skip branches (`PC + 2`) to separate executable instructions from data words.
* **Label Synthesis:** Automatically generates `start`, `L1`, `L2`, ... for jump targets and `var_XXX` for referenced data cells.
* **Sparse Memory Support:** Uses `#ORG` directives to skip unused zero-filled regions, producing compact, re-assemblable source files.
* **Inline Annotations:** Appends original memory addresses and decoded `OO.AAA` machine words as comments on every line.

---

## Lua Module API

Both files return a module table when loaded via `require`:

```lua
local assembler = require("johnny_assembler")
local disassembler = require("johnny_disassembler")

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
```