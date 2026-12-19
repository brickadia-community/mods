--!nonstrict
-- Checks query cases made by jq_cases.mjs: runs each filter on its input and compares every
-- output (as jq's tojson text) and the error, if any, with what jq gave. Returns a summary
-- line, then the first differences.
local ERR, COMPILE = "\1ERR", "\1COMPILE"

return function(Json, cases, maxNotes: number?): string
	local passed, failed, notes = 0, 0, {}
	local jq = { style = "jq" }
	for _, c in cases do
		local got = {}
		local okc, q = pcall(Json.compile, c[2])
		if not okc then
			got[1] = if Json.isError(q) and q.kind == "SyntaxError"
				then COMPILE
				else "\1FAIL " .. tostring(q)
		else
			local ok, res = pcall(function()
				return q:run(Json.decode(c[3]))
			end)
			local results = if ok then res elseif Json.isError(res) then res.results or {} else {}
			for i, v in results do
				local okE, text = pcall(Json.encode, v, jq)
				got[i] = if okE then text else "\1FAIL " .. tostring(text)
			end
			if not ok then
				if Json.isError(res) and res.kind == "QueryError" then
					got[#got + 1] = ERR .. Json.encode(res.value, jq)
				else
					got[#got + 1] = "\1FAIL " .. tostring(res)
				end
			end
		end
		local want = c[4]
		local same = #got == #want
		if same then
			for i = 1, #want do
				local a, b = got[i], want[i]
				if
					a ~= b
					and not (c[5] and string.sub(a, 1, 4) == ERR and string.sub(b, 1, 4) == ERR)
				then
					same = false
					break
				end
			end
		end
		if same then
			passed += 1
		else
			failed += 1
			if #notes < (maxNotes or 10) then
				table.insert(
					notes,
					string.format(
						"FAIL %s %s\n  in   %s\n  want %s\n  got  %s",
						c[1],
						c[2],
						string.sub(c[3], 1, 200),
						string.sub(table.concat(want, " "), 1, 300),
						string.sub(table.concat(got, " "), 1, 300)
					)
				)
			end
		end
	end
	return string.format("query: %d passed, %d failed\n", passed, failed)
		.. table.concat(notes, "\n")
end
