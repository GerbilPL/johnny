--[[
================================================================================
  JOHNNY Assembly Formatter (johnny_fmt.lua)
================================================================================
  Opinionated formatter for JOHNNY assembly source files (.asm), modeled after
  `cargo fmt` / `rustfmt`. Safe to use standalone from the CLI or loaded as a
  Lua module (e.g., by johnny_disassembler.lua).

  Compatibility:
    Lua 5.1 - 5.5

  Defaults:
    - Indentation (tab width): 4 spaces
    - Mnemonic/directive column width: 6 chars
    - Inline comment column: 24 (0-based; minimum 2-space gap on long lines)
    - Max consecutive blank lines: 1
    - Uppercase mnemonics and directives (preserves label/operand casing)
    - `#ORG` directives at column 0
    - Block-aligns consecutive inline-labeled statements and `#DV` continuations
    - LF line endings, trimmed trailing whitespace, single trailing newline

  CLI Usage:
    lua johnny_fmt.lua <input.asm>                 Format to stdout
    lua johnny_fmt.lua <input.asm> <output.asm>    Format to output file
    lua johnny_fmt.lua -w <file1.asm> [file2...]   Format file(s) in-place
    lua johnny_fmt.lua --check <file1.asm> [...]   Exit 1 if any file needs fmt
    lua johnny_fmt.lua -                           Format stdin to stdout

  Options:
    -w, --write, -i, --in-place   Overwrite file(s) in-place (when changed)
        --check                   Check formatting without modifying files
    -t, --tab-width <n>           Indent width in spaces (default: 4)
        --mnemonic-width <n>      Min width for opcodes/directives (default: 6)
        --comment-col <n>         0-based inline comment column (default: 24; 0 disables)
        --max-blank-lines <n>     Max consecutive blank lines (default: 1)
        --indent-org              Indent #ORG lines by tab width
        --preserve-case           Keep original case for mnemonics/directives
        --lenient                 Allow non-standard tokens in operands
    -h, --help                    Show this help message

  Module Usage:
    local fmt = require("johnny_fmt")
    local formatted = fmt.format(asmSource, { tabWidth = 4 })
    local ok, diffLine = fmt.check(asmSource, { tabWidth = 4 })
================================================================================
--]]

local JohnnyFmt = {}

JohnnyFmt.DEFAULTS = {
    tabWidth = 4,
    mnemonicWidth = 6,
    commentColumn = 24,
    minCommentGap = 2,
    maxBlankLines = 1,
    indentOrg = false,
    preserveCase = false,
    lenient = false,
}

local function mergeOpts(opts)
    local cfg = {}
    for k, v in pairs(JohnnyFmt.DEFAULTS) do
        cfg[k] = v
    end
    if opts then
        for k, v in pairs(opts) do
            if v ~= nil then
                cfg[k] = v
            end
        end
    end
    return cfg
end

local function trimRight(s)
    return (s:gsub("%s+$", ""))
end

local function trim(s)
    return (s:match("^%s*(.-)%s*$"))
end

--- Splits a line into (codePart, commentPart).
-- Supports `;` and `//` single-line comments (matching johnny_assembler.lua).
function JohnnyFmt.splitComment(line)
    local len = #line
    for i = 1, len do
        local ch = line:sub(i, i)
        if ch == ";" then
            return line:sub(1, i - 1), trimRight(line:sub(i))
        elseif ch == "/" and i < len and line:sub(i + 1, i + 1) == "/" then
            return line:sub(1, i - 1), trimRight(line:sub(i))
        end
    end
    return line, nil
end

--- Normalizes spacing inside an operand/expression string.
function JohnnyFmt.formatExpr(rawArgs, lenient, lineNum)
    local src = trim(rawArgs or "")
    if src == "" then
        return ""
    end

    local tokens = {}
    local i = 1
    local len = #src
    while i <= len do
        local ch = src:sub(i, i)
        if ch == " " or ch == "\t" then
            i = i + 1
        elseif ch:match("%d") then
            local s, e = src:find("^%d+", i)
            table.insert(tokens, { kind = "num", val = src:sub(s, e) })
            i = e + 1
        elseif ch:match("[A-Za-z_]") then
            local s, e = src:find("^[A-Za-z_][A-Za-z0-9_]*", i)
            table.insert(tokens, { kind = "ident", val = src:sub(s, e) })
            i = e + 1
        elseif ch == "+" or ch == "-" then
            table.insert(tokens, { kind = "sign", val = ch })
            i = i + 1
        elseif ch == "*" or ch == "/" then
            table.insert(tokens, { kind = "op", val = ch })
            i = i + 1
        elseif ch == "(" or ch == ")" or ch == "," then
            table.insert(tokens, { kind = "punct", val = ch })
            i = i + 1
        else
            if not lenient then
                error(string.format(
                    "Line %d: Unexpected character '%s' in operand '%s'",
                    lineNum or 0, ch, src
                ))
            end
            table.insert(tokens, { kind = "raw", val = ch })
            i = i + 1
        end
    end

    local parts = {}
    local prevKind = nil
    local prevVal = nil

    for _, tok in ipairs(tokens) do
        local kind = tok.kind
        local val = tok.val

        if kind == "punct" and (val == "," or val == ")") then
            table.insert(parts, val)
            prevKind = kind
            prevVal = val

        elseif kind == "punct" and val == "(" then
            if prevKind ~= nil and prevVal ~= "(" and prevKind ~= "unary" then
                table.insert(parts, " ")
            end
            table.insert(parts, val)
            prevKind = kind
            prevVal = val

        elseif kind == "sign" then
            local isUnary = (prevKind == nil)
                or (prevKind == "op")
                or (prevKind == "unary")
                or (prevVal == "(")
                or (prevVal == ",")

            if isUnary then
                if prevKind == "op" or prevVal == "," then
                    table.insert(parts, " ")
                end
                table.insert(parts, val)
                prevKind = "unary"
                prevVal = val
            else
                table.insert(parts, " ")
                table.insert(parts, val)
                prevKind = "op"
                prevVal = val
            end

        elseif kind == "op" then
            if prevKind ~= nil then
                table.insert(parts, " ")
            end
            table.insert(parts, val)
            prevKind = "op"
            prevVal = val

        else
            -- num, ident, raw
            if prevKind ~= nil and prevVal ~= "(" and prevKind ~= "unary" then
                table.insert(parts, " ")
            end
            table.insert(parts, val)
            prevKind = kind
            prevVal = val
        end
    end

    return table.concat(parts)
end

local function parseLine(rawLine, lineNum, cfg)
    local line = rawLine:gsub("\r$", "")
    local codeRaw, comment = JohnnyFmt.splitComment(line)
    local hadLeadingWs = codeRaw:match("^[ \t]+") ~= nil
    local code = trim(codeRaw)

    if code == "" then
        if comment then
            return {
                kind = "comment_only",
                comment = comment,
                indented = hadLeadingWs,
                line = lineNum,
            }
        end
        return { kind = "blank", line = lineNum }
    end

    -- Consume zero or more leading labels: `label:`
    local labels = {}
    local rest = code
    while true do
        local lbl, after = rest:match("^([A-Za-z_][A-Za-z0-9_]*)%s*:%s*(.*)$")
        if not lbl then
            break
        end
        table.insert(labels, lbl)
        rest = after
    end

    rest = trim(rest)
    if rest == "" then
        return {
            kind = "label_only",
            labels = labels,
            comment = comment,
            line = lineNum,
        }
    end

    -- Parse directive (`#ORG`, `#DV`, `#TIMES`, or future custom `#DIR`) or mnemonic
    local head, tail = rest:match("^(#[A-Za-z_][A-Za-z0-9_]*)%s*(.*)$")
    local isDirective = (head ~= nil)
    if not head then
        head, tail = rest:match("^([A-Za-z_][A-Za-z0-9_]*)%s*(.*)$")
    end

    if not head then
        if not cfg.lenient then
            error(string.format("Line %d: Cannot parse statement '%s'", lineNum, rest))
        end
        return {
            kind = "raw",
            labels = labels,
            raw = rest,
            comment = comment,
            line = lineNum,
        }
    end

    local headOut = cfg.preserveCase and head or head:upper()
    local headUpper = head:upper()
    local formattedArgs = JohnnyFmt.formatExpr(tail, cfg.lenient, lineNum)
    local isOrg = isDirective and (headUpper == "#ORG")
    local isDv = isDirective and (headUpper == "#DV")

    return {
        kind = (#labels > 0) and "labeled_stmt" or "stmt",
        labels = labels,
        mnemonic = headOut,
        args = formattedArgs,
        isDirective = isDirective,
        isOrg = isOrg,
        isDv = isDv,
        comment = comment,
        line = lineNum,
    }
end

local function formatMnemonicAndArgs(entry, cfg)
    if entry.kind == "raw" then
        return entry.raw
    end
    if entry.args == "" then
        return entry.mnemonic
    end
    -- Keep `#ORG 30` compact (single space) unless it shares a line with a label
    if entry.isOrg and #entry.labels == 0 then
        return entry.mnemonic .. " " .. entry.args
    end
    local mnem = entry.mnemonic
    local pad = cfg.mnemonicWidth - #mnem
    if pad > 0 then
        return mnem .. string.rep(" ", pad) .. " " .. entry.args
    end
    return mnem .. " " .. entry.args
end

local function appendComment(codePart, comment, cfg)
    if not comment then
        return codePart
    end
    if cfg.commentColumn > 0 then
        local gap = cfg.commentColumn - #codePart
        if gap < cfg.minCommentGap then
            gap = cfg.minCommentGap
        end
        return codePart .. string.rep(" ", gap) .. comment
    end
    return codePart .. string.rep(" ", cfg.minCommentGap) .. comment
end

local function formatLabelPrefix(labels)
    local out = {}
    for _, lbl in ipairs(labels) do
        table.insert(out, lbl .. ":")
    end
    return table.concat(out, " ")
end

--- Formats a single line of JOHNNY assembly.
function JohnnyFmt.formatLine(rawLine, opts, lineNum)
    local cfg = mergeOpts(opts)
    local entry = parseLine(rawLine, lineNum or 1, cfg)
    local indent = string.rep(" ", cfg.tabWidth)

    if entry.kind == "blank" then
        return ""
    elseif entry.kind == "comment_only" then
        return entry.indented and (indent .. entry.comment) or entry.comment
    elseif entry.kind == "label_only" then
        return appendComment(formatLabelPrefix(entry.labels), entry.comment, cfg)
    elseif entry.kind == "labeled_stmt" then
        local lblStr = formatLabelPrefix(entry.labels)
        local stmtCol = math.max(cfg.tabWidth, #lblStr + 1)
        local code = lblStr .. string.rep(" ", stmtCol - #lblStr) .. formatMnemonicAndArgs(entry, cfg)
        return appendComment(code, entry.comment, cfg)
    else
        local stmt = formatMnemonicAndArgs(entry, cfg)
        local prefix = (entry.isOrg and not cfg.indentOrg) and "" or indent
        return appendComment(prefix .. stmt, entry.comment, cfg)
    end
end

--- Formats an entire JOHNNY assembly source string.
function JohnnyFmt.format(source, opts)
    local cfg = mergeOpts(opts)
    local indent = string.rep(" ", cfg.tabWidth)

    local normalized = source:gsub("\r\n", "\n"):gsub("\r", "\n")
    local entries = {}
    local lineNum = 0
    for line in (normalized .. "\n"):gmatch("([^\n]*)\n") do
        lineNum = lineNum + 1
        table.insert(entries, parseLine(line, lineNum, cfg))
    end

    -- Drop leading and trailing blank entries
    local first = 1
    while first <= #entries and entries[first].kind == "blank" do
        first = first + 1
    end
    local last = #entries
    while last >= first and entries[last].kind == "blank" do
        last = last - 1
    end

    if first > last then
        return ""
    end

    local out = {}
    local blankRun = 0
    local i = first

    while i <= last do
        local entry = entries[i]

        if entry.kind == "blank" then
            blankRun = blankRun + 1
            if blankRun <= cfg.maxBlankLines then
                table.insert(out, "")
            end
            i = i + 1

        elseif entry.kind == "comment_only" then
            blankRun = 0
            local prefix = entry.indented and indent or ""
            table.insert(out, prefix .. entry.comment)
            i = i + 1

        elseif entry.kind == "label_only" then
            blankRun = 0
            table.insert(out, appendComment(formatLabelPrefix(entry.labels), entry.comment, cfg))
            i = i + 1

        elseif entry.kind == "labeled_stmt" then
            blankRun = 0
            -- Group contiguous inline-labeled lines (plus continuation `#DV` lines)
            -- so their statements align cleanly to the same column.
            local block = {}
            local maxLabelLen = 0
            local prevWasDv = false

            while i <= last do
                local e = entries[i]
                if e.kind == "labeled_stmt" then
                    local lblStr = formatLabelPrefix(e.labels)
                    if #lblStr > maxLabelLen then
                        maxLabelLen = #lblStr
                    end
                    table.insert(block, { entry = e, lblStr = lblStr })
                    prevWasDv = e.isDv
                    i = i + 1
                elseif prevWasDv and e.kind == "stmt" and e.isDv then
                    table.insert(block, { entry = e, lblStr = "" })
                    i = i + 1
                else
                    break
                end
            end

            local stmtCol = math.max(cfg.tabWidth, maxLabelLen + 1)
            for _, item in ipairs(block) do
                local pad = stmtCol - #item.lblStr
                local code = item.lblStr .. string.rep(" ", pad) .. formatMnemonicAndArgs(item.entry, cfg)
                table.insert(out, appendComment(code, item.entry.comment, cfg))
            end

        else
            blankRun = 0
            local stmt = formatMnemonicAndArgs(entry, cfg)
            local prefix = (entry.isOrg and not cfg.indentOrg) and "" or indent
            table.insert(out, appendComment(prefix .. stmt, entry.comment, cfg))
            i = i + 1
        end
    end

    return table.concat(out, "\n") .. "\n"
end

--- Checks whether `source` is already formatted.
-- Returns (true, nil) if clean, or (false, infoTable) on first mismatch.
function JohnnyFmt.check(source, opts)
    local actual = source:gsub("\r\n", "\n"):gsub("\r", "\n")
    local expected = JohnnyFmt.format(source, opts)
    if actual == expected then
        return true, nil
    end

    local actualLines = {}
    local expectedLines = {}
    for line in (actual .. "\n"):gmatch("([^\n]*)\n") do
        table.insert(actualLines, line)
    end
    for line in (expected .. "\n"):gmatch("([^\n]*)\n") do
        table.insert(expectedLines, line)
    end

    local maxLen = math.max(#actualLines, #expectedLines)
    for idx = 1, maxLen do
        if actualLines[idx] ~= expectedLines[idx] then
            return false, {
                line = idx,
                actual = actualLines[idx] or "<EOF>",
                expected = expectedLines[idx] or "<EOF>",
                formatted = expected,
            }
        end
    end

    return false, { line = 1, actual = "", expected = "", formatted = expected }
end

-- ============================================================================
-- CLI Entrypoint
-- ============================================================================
local function printUsage()
    io.write([[
Usage:
  lua johnny_fmt.lua <input.asm>                 Print formatted output to stdout
  lua johnny_fmt.lua <input.asm> <output.asm>    Write formatted output to file
  lua johnny_fmt.lua -w <file1.asm> [file2...]   Format file(s) in-place
  lua johnny_fmt.lua --check <file1.asm> [...]   Check formatting (exit 1 on diff)
  lua johnny_fmt.lua -                           Read stdin, write stdout

Options:
  -w, --write, -i, --in-place   Overwrite file(s) in-place
      --check                   Verify formatting without modifying files
  -t, --tab-width <n>           Indent width in spaces (default: 4)
      --mnemonic-width <n>      Min width for opcodes/directives (default: 6)
      --comment-col <n>         0-based comment column (default: 24; 0 disables)
      --max-blank-lines <n>     Max consecutive blank lines (default: 1)
      --indent-org              Indent #ORG directives
      --preserve-case           Preserve original case on mnemonics/directives
      --lenient                 Allow non-standard characters in operands
  -h, --help                    Show this help message
]])
end

local function parseNonNegInt(flag, val)
    local n = tonumber(val)
    if not n or n < 0 or n ~= math.floor(n) then
        io.stderr:write(string.format("Error: %s expects a non-negative integer, got '%s'\n", flag, tostring(val)))
        os.exit(1)
    end
    return n
end

local function readFile(path)
    if path == "-" then
        return io.read("*a"), nil
    end
    local f, err = io.open(path, "rb")
    if not f then
        return nil, err
    end
    local content = f:read("*a")
    f:close()
    return content, nil
end

local function writeFile(path, content)
    local f, err = io.open(path, "wb")
    if not f then
        return false, err
    end
    f:write(content)
    f:close()
    return true, nil
end

local function runCli(argv)
    local opts = {}
    local files = {}
    local inPlace = false
    local checkMode = false
    local stopFlags = false

    local i = 1
    while i <= #argv do
        local a = argv[i]
        if stopFlags or a == "-" or a:sub(1, 1) ~= "-" then
            table.insert(files, a)
        elseif a == "--" then
            stopFlags = true
        elseif a == "-h" or a == "--help" then
            printUsage()
            os.exit(0)
        elseif a == "-w" or a == "--write" or a == "-i" or a == "--in-place" then
            inPlace = true
        elseif a == "--check" then
            checkMode = true
        elseif a == "--indent-org" then
            opts.indentOrg = true
        elseif a == "--preserve-case" then
            opts.preserveCase = true
        elseif a == "--lenient" then
            opts.lenient = true
        elseif a == "-t" or a == "--tab-width" then
            i = i + 1
            opts.tabWidth = parseNonNegInt(a, argv[i])
        elseif a == "--mnemonic-width" then
            i = i + 1
            opts.mnemonicWidth = parseNonNegInt(a, argv[i])
        elseif a == "--comment-col" then
            i = i + 1
            opts.commentColumn = parseNonNegInt(a, argv[i])
        elseif a == "--max-blank-lines" then
            i = i + 1
            opts.maxBlankLines = parseNonNegInt(a, argv[i])
        else
            io.stderr:write("Error: Unknown option '" .. a .. "'\n")
            os.exit(1)
        end
        i = i + 1
    end

    if #files == 0 then
        printUsage()
        os.exit(0)
    end

    if inPlace and checkMode then
        io.stderr:write("Error: --write and --check cannot be used together\n")
        os.exit(1)
    end

    if checkMode then
        local dirty = false
        for _, path in ipairs(files) do
            local src, err = readFile(path)
            if not src then
                io.stderr:write(string.format("Error opening '%s': %s\n", path, tostring(err)))
                os.exit(1)
            end
            local ok, clean, info = pcall(JohnnyFmt.check, src, opts)
            if not ok then
                io.stderr:write(string.format("Format error in '%s': %s\n", path, tostring(clean)))
                os.exit(1)
            end
            if not clean then
                dirty = true
                io.stderr:write(string.format(
                    "Diff in %s:%d:\n  - %s\n  + %s\n",
                    path, info.line, info.actual, info.expected
                ))
            end
        end
        os.exit(dirty and 1 or 0)
    end

    if inPlace then
        for _, path in ipairs(files) do
            if path == "-" then
                io.stderr:write("Error: Cannot use --write with stdin ('-')\n")
                os.exit(1)
            end
            local src, err = readFile(path)
            if not src then
                io.stderr:write(string.format("Error opening '%s': %s\n", path, tostring(err)))
                os.exit(1)
            end
            local ok, formatted = pcall(JohnnyFmt.format, src, opts)
            if not ok then
                io.stderr:write(string.format("Format error in '%s': %s\n", path, tostring(formatted)))
                os.exit(1)
            end
            if src ~= formatted then
                local wrote, writeErr = writeFile(path, formatted)
                if not wrote then
                    io.stderr:write(string.format("Error writing '%s': %s\n", path, tostring(writeErr)))
                    os.exit(1)
                end
                print("Formatted '" .. path .. "'")
            end
        end
        return
    end

    if #files > 2 then
        io.stderr:write("Error: Use -w/--write or --check when passing multiple files\n")
        os.exit(1)
    end

    local inputPath = files[1]
    local outputPath = files[2]
    local src, err = readFile(inputPath)
    if not src then
        io.stderr:write(string.format("Error opening '%s': %s\n", inputPath, tostring(err)))
        os.exit(1)
    end

    local ok, formatted = pcall(JohnnyFmt.format, src, opts)
    if not ok then
        io.stderr:write(string.format("Format error in '%s': %s\n", inputPath, tostring(formatted)))
        os.exit(1)
    end

    if outputPath then
        local wrote, writeErr = writeFile(outputPath, formatted)
        if not wrote then
            io.stderr:write(string.format("Error writing '%s': %s\n", outputPath, tostring(writeErr)))
            os.exit(1)
        end
        print(string.format("Formatted '%s' -> '%s'", inputPath, outputPath))
    else
        io.write(formatted)
    end
end

local function isMainScript(...)
    if type(arg) ~= "table" then
        return false
    end
    local modname = ...
    if type(modname) == "string" and package and package.loaded and package.loaded[modname] ~= nil then
        if debug and debug.getinfo and type(arg[0]) == "string" then
            local info = debug.getinfo(2, "S")
            if info and info.source == "@" .. arg[0] then
                return true
            end
        end
        return false
    end
    if debug and debug.getinfo and type(arg[0]) == "string" then
        local info = debug.getinfo(2, "S")
        if info and info.source and info.source:sub(1, 1) == "@" then
            return info.source == "@" .. arg[0]
        end
    end
    return true
end

if isMainScript(...) then
    runCli(arg)
end

return JohnnyFmt