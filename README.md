# JOHNNY

A personal take on the JOHNNY Educational Simulator, including a Lua toolchain
for assembling, disassembling, formatting, and compressing JOHNNY programs.

## Project status

The Rust implementation is still being worked on. It is incomplete, and proper
Rust documentation will be added when the implementation is ready.

## Lua toolchain

The Lua tools and their usage are documented in the
[toolchain README](toolchain/README.md). The collection includes:

* `jasm.lua` — assemble `.asm` source into `.ram` machine code.
* `jdasm.lua` — disassemble `.ram` machine code into assembly.
* `jfmt.lua` — format assembly source.
* `jic.lua` — compress and decompress `.ram` files.

## Inspiration

This project was inspired by Peter Dauscher's original [JOHNNY Simulator](https://sourceforge.net/projects/johnnysimulator/files/) and
Felix Heidisch's [web-based JOHNNY Simulator](https://github.com/flxcraft/johnny/).
