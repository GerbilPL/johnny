--[[
================================================================================
  JOHNNY Simulator Disassembler (johnny_disassembler.lua)
================================================================================
  Converts 1,000-line JOHNNY machine code files (.ram) back into clean,
  re-assemblable JOHNNY assembly (.asm) with control-flow-guided code/data
  separation, synthesized labels, #ORG directives, and #DV data blocks.

  Compatibility:
    Lua 5.1+

  Features:
    - Reachability analysis from PC 000 (follows JMP targets and TST skip paths)
    - Automatic label generation (`start`, `L1`..`Ln` for code, `var_XXX` for data)
    - Sparse output using `#ORG` to omit unused zero-filled RAM regions
    - Inline address and `OO.AAA` machine-word annotations
    - Support for custom opcodes and raw-address output mode

  CLI Usage:
    lua johnny_disassembler.lua <input.ram> [output.asm]

  Module Usage:
    local disasm = require("johnny_disassembler")
    local asmText = disasm.disassembleRamString(ramFileContents, opts)
================================================================================
--]]

local JohnnyDisassembler = {}

-- Standard JOHNNY Opcode Table (01..10)
local OPCODE_NAMES = {
    [1]  = "TAKE",
    [2]  = "ADD",
    [3]  = "SUB",
    [4]  = "SAVE",
    [5]  = "JMP",
    [6]  = "TST",
    [7]  = "INC",
    [8]  = "DEC",
    [9]  = "NULL",
    [10] = "HLT",
}

-- Opcodes that take an operand address (all except HLT)
local HAS_OPERAND = {
    [1] = true, [2] = true, [3] = true, [4] = true, [5] = true,
    [6] = true, [7] = true, [8] = true, [9] = true, [10] = false,
}

-- Control-flow jump opcodes vs. data-access opcodes
local IS_JUMP = { [5] = true }
local IS_DATA_REF = {
    [1] = true, [2] = true, [3] = true, [4] = true,
    [6] = true, [7] = true, [8] = true, [9] = true,
}

--- Parses a .ram string into a 0-indexed table of 1000 integers.
function JohnnyDisassembler.parseRamString(ramText)
    local memory = {}
    for i = 0, 999 do
        memory[i] = 0
    end

    local addr = 0
    for line in (ramText .. "\n"):gmatch("([^\r\n]*)\r?\n") do
        local trimmed = line:match("^%s*(.-)%s*$")
        if trimmed ~= "" and addr < 1000 then
            local val = tonumber(trimmed)
            if not val then
                error(string.format("Invalid integer '%s' at RAM line %d", trimmed, addr + 1))
            end
            memory[addr] = math.floor(val)
            addr = addr + 1
        end
    end

    return memory
end

--- Decodes a single 5-digit machine word into (opcode, operand).
function JohnnyDisassembler.decodeWord(word)
    local opcode = math.floor(word / 1000)
    local operand = word % 1000
    return opcode, operand
end

--- Disassembles a 0-indexed memory table into structured, re-assemblable ASM text.
-- @param memory table (0..999 integers)
-- @param opts table|nil { customOpcodes = { [11] = "FOO" }, rawAddresses = false }
function JohnnyDisassembler.disassemble(memory, opts)
    opts = opts or {}
    local opNames = {}
    for k, v in pairs(OPCODE_NAMES) do opNames[k] = v end
    if opts.customOpcodes then
        for k, v in pairs(opts.customOpcodes) do opNames[k] = v end
    end

    -- Pass 1: Classify cells (code vs. data) and discover jump/data target addresses
    local isCode = {}
    local jumpTargets = {}
    local dataTargets = {}
    local activeCells = {}

    -- Heuristic: Walk sequentially from 000 until HLT or non-instruction cell,
    -- and also follow any JMP targets to catch disjoint code blocks.
    local worklist = { 0 }
    local visited = {}

    while #worklist > 0 do
        local pc = table.remove(worklist, 1)
        while pc >= 0 and pc < 1000 and not visited[pc] do
            visited[pc] = true
            local word = memory[pc] or 0
            local op, addr = JohnnyDisassembler.decodeWord(word)

            if opNames[op] then
                isCode[pc] = true
                if IS_JUMP[op] then
                    jumpTargets[addr] = true
                    if not visited[addr] then
                        table.insert(worklist, addr)
                    end
                elseif IS_DATA_REF[op] then
                    dataTargets[addr] = true
                    if op == 6 and (pc + 2) < 1000 and not visited[pc + 2] then
                        table.insert(worklist,pc + 2)
                    end
                end

                if op == 10 then -- HLT stops linear fallthrough
                    break
                end
                pc = pc + 1
            else
                -- Hit a 00000 or raw data word; stop linear code walk
                break
            end
        end
    end

    -- Mark any non-zero or referenced cells so we know which regions to emit
    for addr = 0, 999 do
        if (memory[addr] or 0) ~= 0 or isCode[addr] or jumpTargets[addr] or dataTargets[addr] then
            activeCells[addr] = true
        end
    end

    -- Pass 2: Generate human-readable label names for referenced addresses
    local labels = {}
    if not opts.rawAddresses then
        local codeLabelIdx = 1
        local varLabelIdx = 1
        for addr = 0, 999 do
            if jumpTargets[addr] then
                if addr == 0 then
                    labels[addr] = "start"
                else
                    labels[addr] = string.format("L%d", codeLabelIdx)
                    codeLabelIdx = codeLabelIdx + 1
                end
            elseif dataTargets[addr] and not isCode[addr] then
                labels[addr] = string.format("var_%03d", addr)
                varLabelIdx = varLabelIdx + 1
            end
        end
    end

    -- Pass 3: Emit formatted assembly lines with #ORG for sparse gaps
    local out = {
        "; ============================================================================",
        "; Disassembled JOHNNY Program",
        "; ============================================================================",
        "",
    }

    local expectedAddr = 0
    local inDataSection = false

    for addr = 0, 999 do
        if activeCells[addr] then
            -- Insert #ORG if there is a gap of unused zero cells
            if addr ~= expectedAddr then
                table.insert(out, "")
                table.insert(out, string.format("#ORG %d", addr))
            end

            -- Emit label if this address is targeted by a jump or data reference
            if labels[addr] then
                if not isCode[addr] and not inDataSection then
                    table.insert(out, "")
                    table.insert(out, "; --- Data ---")
                    inDataSection = true
                end
                table.insert(out, labels[addr] .. ":")
            end

            local word = memory[addr] or 0
            local op, operand = JohnnyDisassembler.decodeWord(word)

            if isCode[addr] and opNames[op] then
                local mnemonic = opNames[op]
                if HAS_OPERAND[op] == false and operand == 0 then
                    table.insert(out, string.format("        %-6s              ; [%03d] %02d.%03d", mnemonic, addr, op, operand))
                else
                    local operandStr = labels[operand] or string.format("%03d", operand)
                    table.insert(out, string.format("        %-6s %-12s ; [%03d] %02d.%03d", mnemonic, operandStr, addr, op, operand))
                end
            else
                -- Data cell (#DV)
                table.insert(out, string.format("        #DV    %-12d ; [%03d] %02d.%03d", word, addr, op, operand))
            end

            expectedAddr = addr + 1
        end
    end

    -- If RAM was completely empty
    if #out == 4 then
        table.insert(out, "; (Empty RAM: all 1,000 cells are 00.000)")
    end

    return table.concat(out, "\n") .. "\n"
end

--- Convenience helper: takes raw .ram file text and returns disassembled ASM text.
function JohnnyDisassembler.disassembleRamString(ramText, opts)
    local memory = JohnnyDisassembler.parseRamString(ramText)
    return JohnnyDisassembler.disassemble(memory, opts)
end

if type(arg) == "table" then
    local inputPath = arg[1]
    local outputPath = arg[2]

    if not inputPath then
        io.stderr:write("Usage: lua johnny_disassembler.lua <input.ram> [output.asm]\n")
        os.exit(1)
    end

    local inFile, err = io.open(inputPath, "r")
    if not inFile then
        io.stderr:write("Error opening input file: " .. tostring(err) .. "\n")
        os.exit(1)
    end
    local ramContent = inFile:read("*a")
    inFile:close()

    local ok, result = pcall(function()
        return JohnnyDisassembler.disassembleRamString(ramContent)
    end)

    if not ok then
        io.stderr:write(tostring(result) .. "\n")
        os.exit(1)
    end

    if outputPath then
        local outFile, outErr = io.open(outputPath, "w")
        if not outFile then
            io.stderr:write("Error writing output file: " .. tostring(outErr) .. "\n")
            os.exit(1)
        end
        outFile:write(result)
        outFile:close()
        print(string.format("Disassembled '%s' -> '%s'", inputPath, outputPath))
    else
        io.write(result)
    end
end

return JohnnyDisassembler