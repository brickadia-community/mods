--!nonstrict
-- An output byte stream for the encoders: single bytes go into a table, longer strings are
-- kept whole, and the result is joined once. Past the limit it fails instead of growing.

local Slice = require("./slice")

local schar, unpack, concat, sbyte, spack =
	string.char, table.unpack, table.concat, string.byte, string.pack

local Writer = {}
Writer.__index = Writer

local CHUNK = 4096

function Writer.new(limit: number)
	return setmetatable(
		{ parts = {}, np = 0, buf = table.create(CHUNK), nb = 0, total = 0, limit = limit },
		Writer
	)
end

function Writer:flush()
	local nb = self.nb
	if nb > 0 then
		self.np += 1
		self.parts[self.np] = schar(unpack(self.buf, 1, nb))
		self.nb = 0
	end
end

function Writer:over(extra: number)
	local total = self.total + extra
	self.total = total
	if total > self.limit then
		Slice.fail("output is over " .. self.limit .. " bytes")
	end
end

function Writer:u8(v: number)
	self:over(1)
	local nb = self.nb + 1
	self.buf[nb] = v
	self.nb = nb
	if nb >= CHUNK then
		self:flush()
	end
end

-- big-endian unsigned integers
function Writer:u16(v: number)
	self:u8(v // 256)
	self:u8(v % 256)
end

function Writer:u32(v: number)
	self:u8(v // 16777216)
	self:u8((v // 65536) % 256)
	self:u8((v // 256) % 256)
	self:u8(v % 256)
end

function Writer:str(s: string)
	local n = #s
	if n <= 16 then
		for i = 1, n do
			self:u8(sbyte(s, i))
		end
		return
	end
	self:over(n)
	self:flush()
	self.np += 1
	self.parts[self.np] = s
end

-- packs with string.pack and writes the bytes
function Writer:pack(fmt: string, v)
	local s = spack(fmt, v)
	for i = 1, #s do
		self:u8(sbyte(s, i))
	end
end

function Writer:result(): string
	self:flush()
	return concat(self.parts, "", 1, self.np)
end

return Writer
