--!nonstrict
-- Checks codec cases made by codec_gen.mjs: decodes each text, encodes the value with
-- JavaScript's key order and the case's indent, and compares with what Node gave.
-- Returns a summary line, then the first differences.
return function(Json, cases): string
	local passed, failed, notes = 0, 0, {}
	for _, c in cases do
		local got
		local ok, v = pcall(Json.decode, c[1])
		if ok then
			local ok2, out = pcall(Json.encode, v, { order = "js", indent = c[2] })
			got = if ok2 then "ok:" .. out else "err:" .. tostring(out)
		else
			got = "err:" .. tostring(v)
		end
		if got == c[3] then
			passed += 1
		else
			failed += 1
			if #notes < 8 then
				table.insert(
					notes,
					string.format(
						"FAIL %q\n  want %q\n  got  %q",
						string.sub(c[1], 1, 200),
						string.sub(c[3], 1, 300),
						string.sub(got, 1, 300)
					)
				)
			end
		end
	end
	return string.format("codec: %d passed, %d failed\n", passed, failed)
		.. table.concat(notes, "\n")
end
