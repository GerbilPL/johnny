--[[
JIC: (De)Compresses Johnny RAM files.
Dual-mode: usable both as a Lua module (`require("jic")`) and from the CLI.

Bit format (MSB-first):
  - 0 + 15-bit value (1..19999)       : 16 bits
  - 11                                :  2 bits (value = 0)
  - 10 + 10-bit N (1..1023) + <value> : 12 bits + encoded value

Header (13 bytes, big-endian):
  - magic       : 4 bytes ("JIC\0")
  - payload_len : uint16 (compressed payload length in bytes)
  - pad_bits    : uint8  (bit 7 for CRLF line endings, bits 0..2 for 0..7 trailing zero bits in last payload byte)
  - crc32       : uint32 (CRC-32 of the compressed payload)
]]

local JIC        = {}

local MAGIC      = "JIC\0"
local HEADER_FMT = ">c4I2BI4"
local HEADER_LEN = string.packsize(HEADER_FMT) -- 11 bytes
local FLAG_CRLF  = 0x80                        -- bit 7 of flags_and_pad byte
local PAD_MASK   = 0x07                        -- bits 0..2 of flags_and_pad byte
local MAX_REPEAT = 1023
local MAX_VALUE  = 19999

-- Pure-Lua CRC-32 (IEEE 802.3, polynomial 0xEDB88320)

local crc_table  = {}
for i = 0, 255 do
  local c = i
  for _ = 1, 8 do
    if (c & 1) == 1 then
      c = 0xEDB88320 ~ (c >> 1)
    else
      c = c >> 1
    end
  end
  crc_table[i] = c
end

---@param data string
---@return integer
function JIC.crc32(data)
  local crc = 0xFFFFFFFF
  for i = 1, #data do
    local b = data:byte(i)
    crc = crc_table[(crc ~ b) & 0xFF] ~ (crc >> 8)
  end
  return (crc ~ 0xFFFFFFFF) & 0xFFFFFFFF
end

local function new_bitwriter()
  return { buf = 0, nbits = 0, bytes = {} }
end

local function bw_write(bw, value, width)
  bw.buf = (bw.buf << width) | (value & ((1 << width) - 1))
  bw.nbits = bw.nbits + width
  while bw.nbits >= 8 do
    bw.nbits = bw.nbits - 8
    bw.bytes[#bw.bytes + 1] = string.char((bw.buf >> bw.nbits) & 0xFF)
    bw.buf = bw.buf & ((1 << bw.nbits) - 1)
  end
end

local function bw_flush(bw)
  local pad = 0
  if bw.nbits > 0 then
    pad = 8 - bw.nbits
    bw.bytes[#bw.bytes + 1] = string.char((bw.buf << pad) & 0xFF)
    bw.buf, bw.nbits = 0, 0
  end
  return table.concat(bw.bytes), pad
end

local function new_bitreader(data)
  return { data = data, pos = 1, buf = 0, nbits = 0 }
end

local function br_read(br, width)
  while br.nbits < width do
    local byte = br.data:byte(br.pos)
    if not byte then return nil end
    br.pos = br.pos + 1
    br.buf = (br.buf << 8) | byte
    br.nbits = br.nbits + 8
  end
  br.nbits = br.nbits - width
  local val = (br.buf >> br.nbits) & ((1 << width) - 1)
  br.buf = br.buf & ((1 << br.nbits) - 1)
  return val
end


local function write_value(bw, val)
  if val == 0 then
    bw_write(bw, 0x3, 2) -- 11
  else
    if val < 1 or val > MAX_VALUE then
      error(("JIC value out of range (1..%d): %s"):format(MAX_VALUE, tostring(val)))
    end
    bw_write(bw, val, 16) -- leading 0 bit + 15-bit value
  end
end

local function write_run(bw, val, count)
  while count > 0 do
    local chunk = math.min(count, MAX_REPEAT)
    if chunk == 1 or (val == 0 and chunk < 8) then
      -- Raw 0 is 2 bits; RLE 0 is 14 bits -> only worth RLE at 8+
      for _ = 1, chunk do
        write_value(bw, val)
      end
    else
      bw_write(bw, 0x2, 2)    -- 10
      bw_write(bw, chunk, 10) -- N
      write_value(bw, val)    -- coded value
    end
    count = count - chunk
  end
end

---Compresses Johnny RAM text into a JIC binary string.
---Returns `saved_bytes, blob` on success, or `-1, nil` if output is larger than input.
---@param source string
---@return integer saved_bytes
---@return string|nil blob
function JIC.compress(source)
  local uses_crlf = source:find("\r\n", 1, true) ~= nil
  local values = {}
  for line in source:gmatch("[^\r\n]+") do
    local n = tonumber(line)
    if n then
      values[#values + 1] = n
    end
  end

  local bw = new_bitwriter()
  local i = 1
  local total = #values

  while i <= total do
    local val = values[i]
    local j = i + 1
    while j <= total and values[j] == val do
      j = j + 1
    end
    write_run(bw, val, j - i)
    i = j
  end

  local payload, pad_bits = bw_flush(bw)
  local flags_and_pad = pad_bits | (uses_crlf and FLAG_CRLF or 0)
  local checksum = JIC.crc32(payload)
  local header = string.pack(HEADER_FMT, MAGIC, #payload, flags_and_pad, checksum)
  local result = header .. payload
  local saved = #source - #result

  if saved < 0 then
    return -1, nil
  end
  return saved, result
end

---Decompresses a JIC binary string back into Johnny RAM text.
---Validates magic header, payload length, and CRC-32 checksum.
---@param blob string
---@return string|nil text
---@return string|nil err
function JIC.decompress(blob)
  if #blob < HEADER_LEN then
    return nil, "file too short"
  end

  local magic, payload_len, flags_and_pad, expected_crc = string.unpack(HEADER_FMT, blob)
  if magic ~= MAGIC then
    return nil, "invalid magic header"
  end

  local uses_crlf = (flags_and_pad & FLAG_CRLF) ~= 0
  local pad_bits  = flags_and_pad & PAD_MASK

  if pad_bits > 7 then
    return nil, "invalid padding bit count"
  end

  local payload = blob:sub(HEADER_LEN + 1, HEADER_LEN + payload_len)
  if #payload ~= payload_len then
    return nil, "truncated payload"
  end

  local actual_crc = JIC.crc32(payload)
  if actual_crc ~= expected_crc then
    return nil, ("CRC mismatch (expected 0x%08X, got 0x%08X)"):format(expected_crc, actual_crc)
  end

  local total_bits = payload_len * 8 - pad_bits
  local bits_read = 0
  local br = new_bitreader(payload)
  local out = {}

  local function read(w)
    if bits_read + w > total_bits then return nil end
    bits_read = bits_read + w
    return br_read(br, w)
  end

  while bits_read < total_bits do
    local first = read(1)
    if not first then break end

    if first == 0 then
      local val = read(15)
      if not val then return nil, "unexpected EOF reading value" end
      out[#out + 1] = tostring(val)
    else
      local cmd = read(1)
      if not cmd then return nil, "unexpected EOF reading command" end

      if cmd == 1 then
        out[#out + 1] = "0"
      else
        local count = read(10)
        local nf = read(1)
        if not count or not nf then return nil, "unexpected EOF reading repeat" end

        local val
        if nf == 0 then
          val = read(15)
          if not val then return nil, "unexpected EOF reading repeat value" end
        else
          local ncmd = read(1)
          if ncmd ~= 1 then return nil, "invalid nested repeat command" end
          val = 0
        end

        for _ = 1, count do
          out[#out + 1] = tostring(val)
        end
      end
    end
  end

  local eol = uses_crlf and "\r\n" or "\n"
  return table.concat(out, eol) .. eol, nil
end

-- CLI Entry Point

local function is_main()
  if type(arg) ~= "table" or not arg[0] then return false end
  local src = debug.getinfo(1, "S").source
  return src == "@" .. arg[0]
end

local function read_file(path, mode)
  local f, err = io.open(path, mode)
  if not f then return nil, err end
  local data = f:read("*a")
  f:close()
  return data, nil
end

local function write_file(path, data, mode)
  local f, err = io.open(path, mode)
  if not f then return false, err end
  f:write(data)
  f:close()
  return true, nil
end

local function main(argv)
  local mode = "compress"
  local input_path, output_path

  local idx = 1
  if argv[1] == "-d" or argv[1] == "--decompress" then
    mode = "decompress"
    idx = 2
  elseif argv[1] == "-c" or argv[1] == "--compress" then
    mode = "compress"
    idx = 2
  end

  input_path  = argv[idx]
  output_path = argv[idx + 1]

  if not input_path then
    io.stderr:write("Usage:\n")
    io.stderr:write("  jic.lua [-c] <input.ram> [output.jic]\n")
    io.stderr:write("  jic.lua  -d  <input.jic> [output.ram]\n")
    os.exit(1)
  end

  if mode == "compress" then
    local source, err = read_file(input_path, "rb")
    if not source then
      io.stderr:write("Error opening input file: " .. tostring(err) .. "\n")
      os.exit(1)
    end

    local saved, result = JIC.compress(source)
    if saved == -1 then
      io.stderr:write("Aborted: compressed output would be larger than source.\n")
      os.exit(0)
    end

    if output_path then
      local ok, werr = write_file(output_path, result, "wb")
      if not ok then
        io.stderr:write("Error writing output file: " .. tostring(werr) .. "\n")
        os.exit(1)
      end
      print(("Compressed '%s' -> '%s' (%d bytes saved)"):format(input_path, output_path, saved))
    else
      io.write(result)
    end
  else
    local blob, err = read_file(input_path, "rb")
    if not blob then
      io.stderr:write("Error opening input file: " .. tostring(err) .. "\n")
      os.exit(1)
    end

    local text, derr = JIC.decompress(blob)
    if not text then
      io.stderr:write("Decompression error: " .. tostring(derr) .. "\n")
      os.exit(1)
    end

    if output_path then
      local ok, werr = write_file(output_path, text, "wb")
      if not ok then
        io.stderr:write("Error writing output file: " .. tostring(werr) .. "\n")
        os.exit(1)
      end
      print(("Decompressed '%s' -> '%s'"):format(input_path, output_path))
    else
      io.write(text)
    end
  end
end

if is_main() then
  main(arg)
end

return JIC
