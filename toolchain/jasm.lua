--[[
================================================================================
  JOHNNY Simulator Assembler (jasm.lua)
================================================================================
  Translates JOHNNY assembly source (.asm) into 1,000-word RAM machine code
  images (.ram) compatible with the JOHNNY Educational Simulator.

  Compatibility:
    Lua 5.1+

  Features:
    - Standard 10-instruction set (TAKE, ADD, SUB, SAVE, JMP, TST, INC, DEC, NULL, HLT)
    - Extensible opcode table for custom simulator instructions
    - Multi-pass label resolution (supports forward/backward references)
    - Directives: #ORG <addr>, #DV <expr>, #TIMES <count>
    - Integer arithmetic expressions (+, -, *, /, parentheses, labels)
    - Line comments using `;` or `//`

  CLI Usage:
    lua jasm.lua <input.asm> [output.ram]

  Module Usage:
    local assembler = require("jasm")
    local memory, labels = assembler.assemble(asmSource, customInstructions)
    local ramText = assembler.toRamString(memory)
================================================================================
--]]

local JohnnyAssembler        = {}

-- Standard Instruction Set (Opcode * 1000 + Address)
JohnnyAssembler.INSTRUCTIONS = {
    TAKE = { opcode = 1, args = 1 },
    ADD  = { opcode = 2, args = 1 },
    SUB  = { opcode = 3, args = 1 },
    SAVE = { opcode = 4, args = 1 },
    JMP  = { opcode = 5, args = 1 },
    TST  = { opcode = 6, args = 1 },
    INC  = { opcode = 7, args = 1 },
    DEC  = { opcode = 8, args = 1 },
    NULL = { opcode = 9, args = 1 },
    HLT  = { opcode = 10, args = 0 },
}

-- Token types
local T_IDENT                = "IDENT"
local T_NUMBER               = "NUMBER"
local T_ARITH_SYMBOL         = "ARITH_SYMBOL"
local T_LABEL_MAKER          = "LABEL_MAKER"
local T_INSTRUCTION          = "INSTRUCTION"
local T_DIRECTIVE            = "DIRECTIVE"
local T_LINENUM              = "LINENUM"
local T_COMMA                = "COMMA"

-- Directives
local DIRECTIVES             = {
    ORG   = { args = 1 },
    TIMES = { args = 1 },
    DV    = { args = 1 },
}

local function evalExpression(exprStr, labels, lineNum)
    -- Replace identifiers with their label values
    local substituted = exprStr:gsub("[A-Z_][A-Z0-9_]*", function(ident)
        if labels[ident] ~= nil then
            return tostring(labels[ident])
        else
            error(string.format("Undefined label '%s' referenced near line %d", ident, lineNum))
        end
    end)

    -- Validate that only safe math characters remain
    if substituted:find("[^0-9%+%-%*%/%(%)%s]") then
        error(string.format("Invalid characters in expression '%s' near line %d", exprStr, lineNum))
    end

    local chunk, err
    chunk, err = load("return (" .. substituted .. ")", "expr", "t", {})

    if not chunk then
        error(string.format("Syntax error in expression '%s' near line %d: %s", exprStr, lineNum, tostring(err)))
    end

    local ok, result = pcall(chunk)
    if not ok or type(result) ~= "number" then
        error(string.format("Failed to evaluate expression '%s' near line %d", exprStr, lineNum))
    end

    return math.floor(result)
end

-- Lexer: Converts source string into a flat stream of tokens
function JohnnyAssembler.lex(source, customInstructions)
    local instrTable = {}
    for k, v in pairs(JohnnyAssembler.INSTRUCTIONS) do instrTable[k] = v end
    if customInstructions then
        for k, v in pairs(customInstructions) do instrTable[k:upper()] = v end
    end

    local data = source .. "\n"
    local len = #data
    local cursor = 1
    local lineNumber = 1
    local tokens = {
        { type = T_LINENUM, value = lineNumber }
    }

    local function peek()
        if cursor > len then return "" end
        return data:sub(cursor, cursor):upper()
    end

    local function nextChar()
        local ch = peek()
        cursor = cursor + 1
        return ch
    end

    local function collectWhile(predicate)
        local start = cursor
        while cursor <= len and predicate(data:sub(cursor, cursor):upper()) do
            cursor = cursor + 1
        end
        return data:sub(start, cursor - 1):upper()
    end

    while cursor <= len do
        local ch = nextChar()

        if ch == " " or ch == "\t" or ch == "\r" then
            -- Skip whitespace
        elseif ch == "\n" then
            lineNumber = lineNumber + 1
            table.insert(tokens, { type = T_LINENUM, value = lineNumber })
        elseif ch == ";" then
            -- Comment until end of line
            collectWhile(function(c) return c ~= "\n" end)
        elseif ch == "/" and peek() == "/" then
            -- C-style comment support
            collectWhile(function(c) return c ~= "\n" end)
        elseif ch:match("%d") then
            local numStr = ch .. collectWhile(function(c) return c:match("%d") ~= nil end)
            table.insert(tokens, { type = T_NUMBER, value = tonumber(numStr, 10) })
        elseif ch == "+" or ch == "-" or ch == "*" or ch == "/" or ch == "(" or ch == ")" then
            table.insert(tokens, { type = T_ARITH_SYMBOL, value = ch })
        elseif ch:match("[A-Z_]") then
            local word = ch .. collectWhile(function(c) return c:match("[A-Z0-9_]") ~= nil end)
            if instrTable[word] then
                table.insert(tokens, { type = T_INSTRUCTION, value = word, meta = instrTable[word] })
            else
                table.insert(tokens, { type = T_IDENT, value = word })
            end
        elseif ch == ":" then
            table.insert(tokens, { type = T_LABEL_MAKER, value = ":" })
        elseif ch == "#" then
            local dirName = collectWhile(function(c) return c:match("[A-Z]") ~= nil end)
            if not DIRECTIVES[dirName] then
                error(string.format("Unknown compiler directive '#%s' at line %d", dirName, lineNumber))
            end
            table.insert(tokens, { type = T_DIRECTIVE, value = dirName, meta = DIRECTIVES[dirName] })
        elseif ch == "," then
            table.insert(tokens, { type = T_COMMA, value = "," })
        else
            error(string.format("Unexpected character '%s' at line %d", ch, lineNumber))
        end
    end

    return tokens
end

-- Parser: Groups tokens into structured statements (labels, instructions, directives)
function JohnnyAssembler.parse(tokens)
    local expressions = {}
    local cursor = 1
    local count = #tokens
    local currentLine = 1

    local function peek()
        return tokens[cursor]
    end

    local function consume()
        local tok = tokens[cursor]
        cursor = cursor + 1
        return tok
    end

    local function collectArgs(stmtName, expectedCount)
        local args = {}
        local buffer = {}

        while cursor <= count and peek().type ~= T_LINENUM do
            local tok = consume()
            if tok.type == T_COMMA then
                table.insert(args, buffer)
                buffer = {}
            else
                table.insert(buffer, tok)
            end
        end

        if #buffer > 0 then
            table.insert(args, buffer)
        end

        if expectedCount == -1 then
            if #args < 1 then
                error(string.format("Line %d: %s requires at least 1 argument", currentLine, stmtName))
            end
        elseif #args ~= expectedCount then
            error(string.format(
                "Line %d: Invalid argument count for %s (expected %d, got %d)",
                currentLine, stmtName, expectedCount, #args
            ))
        end

        return args
    end

    while cursor <= count do
        local tok = consume()
        if tok.type == T_LINENUM then
            currentLine = tok.value
            table.insert(expressions, { kind = "LINENUM", line = currentLine })
        elseif tok.type == T_IDENT then
            local nextTok = peek()
            if not nextTok or nextTok.type ~= T_LABEL_MAKER then
                error(string.format("Line %d: Expected ':' after label identifier '%s'", currentLine, tok.value))
            end
            consume() -- consume ':'
            table.insert(expressions, { kind = "LABEL", name = tok.value, line = currentLine })
        elseif tok.type == T_DIRECTIVE then
            local args = collectArgs("#" .. tok.value, tok.meta.args)
            table.insert(expressions, {
                kind = "DIRECTIVE",
                name = tok.value,
                args = args,
                line = currentLine
            })
        elseif tok.type == T_INSTRUCTION then
            local args = collectArgs(tok.value, tok.meta.args)
            table.insert(expressions, {
                kind = "INSTRUCTION",
                name = tok.value,
                opcode = tok.meta.opcode,
                args = args,
                line = currentLine
            })
        else
            error(string.format("Line %d: Unexpected token '%s' (%s)", currentLine, tostring(tok.value), tok.type))
        end
    end

    return expressions
end

-- Helper to serialize an argument token list into an evaluatable expression string
local function tokensToExprString(tokenList)
    local parts = {}
    for _, t in ipairs(tokenList) do
        table.insert(parts, tostring(t.value))
    end
    return table.concat(parts, " ")
end

-- Helper: tries to evaluate an expression; returns (value, nil) or (nil, errMsg)
local function tryEvalExpression(exprStr, labels, lineNum)
    local ok, res = pcall(evalExpression, exprStr, labels, lineNum)
    if ok then
        return res, nil
    end
    return nil, res
end

local function labelsEqual(a, b)
    for k, v in pairs(a) do
        if b[k] ~= v then return false end
    end
    for k, v in pairs(b) do
        if a[k] ~= v then return false end
    end
    return true
end

-- Assembler: Multi-pass layout + fixup code generator producing a 1000-cell RAM table (0..999)
function JohnnyAssembler.assemble(source, customInstructions)
    local tokens = JohnnyAssembler.lex(source, customInstructions)
    local expressions = JohnnyAssembler.parse(tokens)

    local memory = {}
    local labels = {}
    local fixups = {}
    local MAX_LAYOUT_PASSES = 4

    for pass = 1, MAX_LAYOUT_PASSES do
        for i = 0, 999 do
            memory[i] = 0
        end

        local nextLabels = {}
        fixups = {}
        local org = 0
        local unresolvedOrgError = nil

        local function emit(word, line)
            if org < 0 or org > 999 then
                error(string.format("Line %d: Memory address %d out of bounds (0..999)", line, org))
            end
            if word < 0 or word > 19999 then
                error(string.format("Line %d: Machine word %d out of Johnny range (0..19999)", line, word))
            end
            memory[org] = word
            org = org + 1
        end

        local function processIndex(idx)
            local expr = expressions[idx]
            if not expr then return idx + 1 end

            if expr.kind == "LINENUM" then
                return idx + 1
            elseif expr.kind == "LABEL" then
                if nextLabels[expr.name] ~= nil then
                    error(string.format("Line %d: Duplicate label '%s'", expr.line, expr.name))
                end
                nextLabels[expr.name] = org
                return idx + 1
            elseif expr.kind == "DIRECTIVE" then
                if expr.name == "ORG" then
                    local exprStr = tokensToExprString(expr.args[1])
                    -- Prefer labels discovered so far in this pass, fall back to previous pass
                    local lookup = setmetatable({}, {
                        __index = function(_, k)
                            if nextLabels[k] ~= nil then return nextLabels[k] end
                            return labels[k]
                        end
                    })

                    local resolvedOrg, err = tryEvalExpression(exprStr, lookup, expr.line)
                    if resolvedOrg ~= nil then
                        if resolvedOrg < 0 or resolvedOrg > 999 then
                            error(string.format("Line %d: #ORG address %d out of range (0..999)", expr.line, resolvedOrg))
                        end
                        org = resolvedOrg
                    else
                        -- Defer until labels later in the file are discovered
                        unresolvedOrgError = err
                    end
                    return idx + 1
                elseif expr.name == "DV" then
                    local exprStr = tokensToExprString(expr.args[1])
                    table.insert(fixups, {
                        address = org,
                        expr = exprStr,
                        line = expr.line,
                        isFullWord = true
                    })
                    emit(0, expr.line)
                    return idx + 1
                elseif expr.name == "TIMES" then
                    local countStr = tokensToExprString(expr.args[1])
                    local lookup = setmetatable({}, {
                        __index = function(_, k)
                            if nextLabels[k] ~= nil then return nextLabels[k] end
                            return labels[k]
                        end
                    })
                    local repeatCount = evalExpression(countStr, lookup, expr.line)
                    local targetIdx = idx + 1
                    while expressions[targetIdx] and expressions[targetIdx].kind == "LINENUM" do
                        targetIdx = targetIdx + 1
                    end
                    if not expressions[targetIdx] then
                        error(string.format("Line %d: #TIMES has no following statement to repeat", expr.line))
                    end
                    local nextIdx = targetIdx + 1
                    for _ = 1, repeatCount do
                        nextIdx = processIndex(targetIdx)
                    end
                    return nextIdx
                end
            elseif expr.kind == "INSTRUCTION" then
                local baseWord = expr.opcode * 1000
                if #expr.args == 1 then
                    local exprStr = tokensToExprString(expr.args[1])
                    table.insert(fixups, {
                        address = org,
                        expr = exprStr,
                        line = expr.line,
                        isFullWord = false
                    })
                end
                emit(baseWord, expr.line)
                return idx + 1
            end

            return idx + 1
        end

        local i = 1
        while i <= #expressions do
            i = processIndex(i)
        end

        local converged = (unresolvedOrgError == nil) and labelsEqual(labels, nextLabels)
        labels = nextLabels

        if converged then
            break
        elseif pass == MAX_LAYOUT_PASSES then
            if unresolvedOrgError then
                error(unresolvedOrgError)
            else
                error("Circular or unresolvable #ORG label dependency detected")
            end
        end
    end

    -- Final Pass: Resolve instruction operands and #DV expressions
    for _, fix in ipairs(fixups) do
        local val = evalExpression(fix.expr, labels, fix.line)
        if fix.isFullWord then
            if val < 0 or val > 19999 then
                error(string.format("Line %d: #DV value %d out of range (0..19999)", fix.line, val))
            end
            memory[fix.address] = val
        else
            if val < 0 or val > 999 then
                error(string.format("Line %d: Operand address %d out of range (0..999)", fix.line, val))
            end
            memory[fix.address] = memory[fix.address] + val
        end
    end

    return memory, labels
end

-- Formats the 1000-word memory table into Johnny's .ram file format (1000 newline-separated integers)
function JohnnyAssembler.toRamString(memory)
    local lines = {}
    for i = 0, 999 do
        table.insert(lines, tostring(memory[i] or 0))
    end
    return table.concat(lines, "\n") .. "\n"
end

-- CLI Entrypoint when run directly: `lua jasm.lua input.asm [output.ram]`
if type(arg) == "table" then
    local inputPath = arg[1]
    local outputPath = arg[2]

    if not inputPath then
        print("No input file specified. <input.asm> [output.ram]\n")
        os.exit(0)
    end

    local inFile, err = io.open(inputPath, "r")
    if not inFile then
        io.stderr:write("Error opening input file: " .. tostring(err) .. "\n")
        os.exit(1)
    end
    local source = inFile:read("*a")
    inFile:close()

    local ok, memOrErr = pcall(JohnnyAssembler.assemble, source)
    if not ok then
        io.stderr:write("Assembly Error: " .. tostring(memOrErr) .. "\n")
        os.exit(1)
    end

    local ramOutput = JohnnyAssembler.toRamString(memOrErr)
    if outputPath then
        local outFile, outErr = io.open(outputPath, "w")
        if not outFile then
            io.stderr:write("Error writing output file: " .. tostring(outErr) .. "\n")
            os.exit(1)
        end
        outFile:write(ramOutput)
        outFile:close()
        print("Successfully assembled '" .. inputPath .. "' -> '" .. outputPath .. "'")
    else
        io.write(ramOutput)
    end
end

return JohnnyAssembler
