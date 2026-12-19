--!nonstrict
-- Checks that need no fixed answers: the shape and bits of new IDs, their order, and
-- round trips through the text forms.
local Id = require("../id")
local Crypto = require("../deps").crypto

local CROCKFORD = "0123456789ABCDEFGHJKMNPQRSTVWXYZ"
local UUID_SHAPE = "^%x%x%x%x%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%x%x%x%x%x%x%x%x$"
local ULID_SHAPE = "^[0-7][0-9A-HJKMNP-TV-Z]+$"
local P40 = 2 ^ 40
local CASES = 50
local BURST = 500

-- The value of characters i to j of a ULID.
local function b32(s: string, i: number, j: number): number
	local n = 0
	for k = i, j do
		n = n * 32 + string.find(CROCKFORD, string.sub(s, k, k), 1, true) - 1
	end
	return n
end

local function sign(a, b): number
	return if a < b then -1 elseif a > b then 1 else 0
end

return function(T)
	local describe, it, expect = T.describe, T.it, T.expect

	local function isUuid(u)
		expect(type(u)).toBe("string")
		expect(string.match(u, UUID_SHAPE)).never.toBeNil()
		expect(string.lower(u)).toBe(u)
	end

	local function isUlid(u)
		expect(type(u)).toBe("string")
		expect(u).toHaveLength(26)
		expect(string.match(u, ULID_SHAPE)).never.toBeNil()
	end

	describe("properties", function()
		it("uuid4 has the version 4 and RFC variant bits", function()
			local seen = {}
			for _ = 1, CASES do
				local u = Id.uuid4()
				isUuid(u)
				expect(string.sub(u, 15, 15)).toBe("4")
				expect("89ab").toContain(string.sub(u, 20, 20))
				local p = Id.parse(u)
				expect(p.version).toBe(4)
				expect(p.variant).toBe("rfc")
				expect(p.time).toBeNil()
				expect(seen[u]).toBeNil()
				seen[u] = true
			end
		end)

		it("uuid7 has the version 7 and RFC variant bits and the current time", function()
			local before = math.floor(Id.now())
			local made = {}
			for i = 1, CASES do
				made[i] = Id.uuid7()
			end
			local after = Id.now()
			for _, u in made do
				isUuid(u)
				expect(string.sub(u, 15, 15)).toBe("7")
				expect("89ab").toContain(string.sub(u, 20, 20))
				local p = Id.parse(u)
				expect(p.version).toBe(7)
				expect(p.variant).toBe("rfc")
				expect(p.time >= before).toBe(true)
				expect(p.time <= after + 1000).toBe(true)
			end
		end)

		it("uuid7 increases, and counts up by one within a millisecond", function()
			local prev = Id.uuid7()
			local same = 0
			for _ = 1, BURST do
				local u = Id.uuid7()
				expect(prev < u).toBe(true)
				expect(Id.compare(prev, u)).toBe(-1)
				if string.sub(u, 1, 13) == string.sub(prev, 1, 13) then
					same += 1
					local count = tonumber(string.sub(u, 16, 18), 16)
					expect(count).toBe(tonumber(string.sub(prev, 16, 18), 16) + 1)
				end
				prev = u
			end
			expect(same > 0).toBe(true)
		end)

		it("monotonic ulid increases by one within a millisecond", function()
			local before = math.floor(Id.now())
			local prev = assert(Id.ulid())
			local same = 0
			for _ = 1, BURST do
				local u = assert(Id.ulid())
				isUlid(u)
				expect(prev < u).toBe(true)
				expect(Id.compare(prev, u)).toBe(-1)
				if string.sub(u, 1, 10) == string.sub(prev, 1, 10) then
					same += 1
					local hi, lo = b32(prev, 11, 18), b32(prev, 19, 26)
					if lo == P40 - 1 then
						hi, lo = hi + 1, 0
					else
						lo += 1
					end
					expect(b32(u, 11, 18)).toBe(hi)
					expect(b32(u, 19, 26)).toBe(lo)
				end
				prev = u
			end
			expect(same > 0).toBe(true)
			expect(Id.ulidTime(prev) >= before).toBe(true)
			expect(Id.ulidTime(prev) <= Id.now() + 1000).toBe(true)
		end)

		it("non-monotonic ulid draws fresh bits", function()
			local seen = {}
			for _ = 1, CASES do
				local u = assert(Id.ulid({ monotonic = false }))
				isUlid(u)
				expect(Id.parse(u).kind).toBe("ulid")
				expect(seen[string.sub(u, 11)]).toBeNil()
				seen[string.sub(u, 11)] = true
			end
		end)

		it("parse, toUuid and toUlid round trip any 128 bits", function()
			local prevUuid, prevUlid
			for i = 1, CASES do
				local h = Crypto.hex(T.seeded(20261216, i).bytes(16))
				local u = string.format(
					"%s-%s-%s-%s-%s",
					string.sub(h, 1, 8),
					string.sub(h, 9, 12),
					string.sub(h, 13, 16),
					string.sub(h, 17, 20),
					string.sub(h, 21, 32)
				)
				local upper = string.upper(u)
				local l = Id.toUlid(u)
				isUlid(l)
				expect(Id.toUuid(l)).toBe(u)
				expect(Id.toUlid(string.lower(l))).toBe(l)
				expect(Id.toUuid("{" .. upper .. "}")).toBe(u)
				expect(Id.toUlid("urn:uuid:" .. u)).toBe(l)
				expect(Id.toUlid("URN:UUID:" .. upper)).toBe(l)
				local p = Id.parse(upper)
				expect(p.canonical).toBe(u)
				expect(p.version).toBe(tonumber(string.sub(u, 15, 15), 16))
				expect(Id.parse(l).canonical).toBe(l)
				expect(Id.ulidTime(l)).toBe(tonumber(string.sub(h, 1, 12), 16))
				expect(Id.compare(u, l)).toBe(0)
				if prevUuid then
					local order = sign(prevUuid, u)
					expect(Id.compare(prevUuid, u)).toBe(order)
					expect(Id.compare(prevUlid, l)).toBe(order)
					expect(sign(prevUlid, l)).toBe(order)
				end
				prevUuid, prevUlid = u, l
			end
		end)
	end)
end
