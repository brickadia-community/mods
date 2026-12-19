--!nonstrict
-- The RFC 9562 examples and ULID vectors (rfc9562.luau), and name vectors (names.luau),
-- whose answers come from Python's uuid module.
local Id = require("../id")

return function(T)
	local function eq(what: string, got, want)
		T.check(what, got == want, "got " .. T.show(got) .. ", want " .. T.show(want))
	end

	T.describe("rfc9562", function()
		for k, v in require("./rfc9562") do
			if v.op == "v3" then
				eq("v3 #" .. k, Id.uuid3(v.ns, v.name), v.want)
			elseif v.op == "v5" then
				eq("v5 #" .. k, Id.uuid5(v.ns, v.name), v.want)
			elseif v.op == "parse" then
				local r, err = Id.parse(v.input)
				if not r then
					T.check("parse " .. v.input, false, tostring(err))
				else
					eq("kind " .. v.input, r.kind, v.kind)
					eq("version " .. v.input, r.version, v.version)
					eq("variant " .. v.input, r.variant, v.variant)
					eq("time " .. v.input, r.time, v.time)
					eq("canonical " .. v.input, r.canonical, v.canonical)
				end
			elseif v.op == "ulidtime" then
				eq("ulidTime " .. v.input, Id.ulidTime(v.input), v.time)
			elseif v.op == "touuid" then
				eq("toUuid " .. v.input, Id.toUuid(v.input), v.want)
			elseif v.op == "cmp" then
				eq("compare " .. v.a .. " " .. v.b, Id.compare(v.a, v.b), v.want)
				eq("compare " .. v.b .. " " .. v.a, Id.compare(v.b, v.a), -v.want)
			elseif v.op == "invalid" then
				local accepted = Id.parse(v.input) ~= nil
					or Id.isValid(v.input)
					or Id.toUuid(v.input) ~= nil
					or Id.compare(v.input, Id.NIL) ~= nil
				T.check("refuses " .. string.format("%q", v.input), not accepted)
			end
		end
	end)

	T.describe("names", function()
		for k, v in require("./names") do
			eq("v3 #" .. k, Id.uuid3(v.ns, v.name), v.v3)
			eq("v5 #" .. k, Id.uuid5(v.ns, v.name), v.v5)
		end
	end)
end
