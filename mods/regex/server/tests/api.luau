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
	end)
end
