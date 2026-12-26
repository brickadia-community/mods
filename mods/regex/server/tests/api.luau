--!nonstrict
-- Hand-written checks of the Lua API's argument handling and its compile cache.

local Regex = require("../regex")

-- the kind of the RegexError f(...) raises, or what it raised instead
local function kind(f, ...): string
	local ok, err = pcall(f, ...)
	if ok then
		return "(no error)"
	end
	return if Regex.isError(err) then err.kind else "LUA " .. tostring(err)
end

local function has(s: string, source: string): boolean
	return Regex.new(source):test(s)
end

return function(T)
	local describe, it, expect = T.describe, T.it, T.expect

	describe("api", function()
		it("flags holding a slash never reuse another pattern's cache entry", function()
			Regex.new("a/b", "g")
			expect(kind(Regex.new, "b", "g/a")).toBe("SyntaxError")
			expect(kind(Regex.check, "b", "g/a")).toBe("SyntaxError")
			expect(Regex.new("a/b", "g").source).toBe("a\\/b")
		end)
		it("check raises a TypeError for arguments that aren't strings", function()
			expect(kind(Regex.check, nil)).toBe("TypeError")
			expect(kind(Regex.check, "a", 5)).toBe("TypeError")
			expect(Regex.check("(a)(?<b>b)")).toBe(2)
			expect(Regex.check("a", nil)).toBe(0)
		end)
		it("references to unset groups and lookarounds with many groups count", function()
			local text = string.rep("a", 2000)
			local function under(source: string): string
				return kind(Regex.budget, { steps = 20000 }, function()
					return Regex.new(source):test(text)
				end)
			end
			expect(under(string.rep("\\1", 1000) .. "[q](.)")).toBe("Budget")
			expect(under("(?=[q]" .. string.rep("()", 1000) .. ")")).toBe("Budget")
			expect(under("(?!.[q]" .. string.rep("()", 1000) .. ").[q]")).toBe("Budget")
		end)
		it("characters passed over on the way to a match count", function()
			local text = string.rep("a", 16000)
			local re = Regex.new("[z]")
			expect(kind(Regex.budget, { steps = 5000 }, function()
				for _ = 1, 10 do
					re:test(text)
				end
			end)).toBe("Budget")
		end)
		it("so do characters passed over with the m flag", function()
			local text = string.rep("a", 16000)
			local re = Regex.new("^[#]", "m")
			expect(kind(Regex.budget, { steps = 5000 }, function()
				for _ = 1, 10 do
					re:test(text)
				end
			end)).toBe("Budget")
		end)
		it("a caught Budget error leaves no steps", function()
			local result = nil
			Regex.budget({ steps = 1000 }, function()
				pcall(has, string.rep("a", 30) .. "b", "(a+)+$")
				result = kind(has, "a", "a")
			end)
			expect(result).toBe("Budget")
		end)
		it("a group in a lookaround costs little", function()
			local text = string.rep("a", 2000)
			expect(Regex.budget({ steps = 11000 }, function()
				return #Regex.replaceAll(text, Regex.new("(?=(b)?)z|a$", "g"), "")
			end)).toBe(1999)
		end)
		it("calls that wait at the same time keep their own output limits", function()
			local limited = nil
			local first = coroutine.create(function()
				limited = kind(Regex.budget, function()
					return Regex.replace("aXb", Regex.new("X"), function()
						coroutine.yield()
						return string.rep("-", 500)
					end, { outputBytes = 20 })
				end)
			end)
			local second = coroutine.create(function()
				Regex.budget({ outputBytes = 1000 }, coroutine.yield)
			end)
			coroutine.resume(first)
			coroutine.resume(second)
			coroutine.resume(first)
			coroutine.close(second)
			expect(limited).toBe("RangeError")
		end)
		it("a budget whose function waits leaves other calls alone", function()
			local result = nil
			local waiting = coroutine.create(function()
				result = table.pack(pcall(Regex.budget, { steps = 40 }, function()
					has("a", "a")
					coroutine.yield()
					return has("aab", "a+b")
				end))
			end)
			coroutine.resume(waiting)
			expect(kind(has, string.rep("a", 500) .. "b", "a+b")).toBe("(no error)")
			coroutine.resume(waiting)
			expect(result[1] and result[2]).toBe(true)
			expect(kind(has, string.rep("a", 500) .. "b", "a+b")).toBe("(no error)")
		end)
		it("a budget whose thread is closed while it waits is forgotten", function()
			local waiting = coroutine.create(function()
				Regex.budget({ steps = 1 }, coroutine.yield)
			end)
			coroutine.resume(waiting)
			coroutine.close(waiting)
			expect(kind(has, string.rep("a", 500) .. "b", "a+b")).toBe("(no error)")
		end)
		it("a replacement that waits goes on with its own budget", function()
			local out = nil
			local waiting = coroutine.create(function()
				out = Regex.replace("aXbX", Regex.new("X", "g"), function()
					coroutine.yield()
					return "-"
				end)
			end)
			local other = coroutine.create(function()
				Regex.budget({ steps = 1 }, coroutine.yield)
			end)
			coroutine.resume(waiting)
			coroutine.resume(other)
			coroutine.resume(waiting)
			coroutine.resume(waiting)
			expect(out).toBe("a-b-")
			coroutine.close(other)
		end)
	end)
end
