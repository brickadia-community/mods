--!nonstrict
-- The texts' tests: every text the mod hands the game (gate names, summaries, search tags,
-- port labels, and tooltips, the Rail Block Color Tool's texts, and the /trains command's)
-- fits the game's 256-byte cap on source text, and so does every Error a gate can show,
-- those built from a long name included.

local Spec = require("@lib_helpers/define/spec")

local MAX_BYTES = 256

-- Every text in the gates of specs, as { where, text } pairs.
local function texts(specs: { any }): { { where: string, text: string } }
	local out = {}
	local function add(where: string, s: string?)
		if s then
			table.insert(out, { where = where, text = s })
		end
	end
	for _, g in specs do
		add(`{g.id} name`, g.name)
		add(`{g.id} summary`, g.summary)
		add(`{g.id} tags`, g.tags)
		add(`{g.id} category`, g.category)
		for _, entry in g.ports do
			if entry.exec then
				add(`{g.id}.{entry.exec} label`, Spec.label(entry.exec))
				add(`{g.id}.{entry.exec} tooltip`, entry.tip)
			else
				local p = Spec.port(entry)
				add(`{g.id}.{p.name} label`, p.display)
				add(`{g.id}.{p.name} tooltip`, p.tooltip)
			end
		end
	end
	return out
end

-- A name far over any cap, of multibyte letters, so a cut that splits one shows.
local LONG = string.rep("Ö", 200)

return function(T)
	local describe, it, expect = T.describe, T.it, T.expect

	local function noneOver(list: { { where: string, text: string } })
		local over = {}
		for _, t in list do
			if #t.text > MAX_BYTES then
				table.insert(over, `{t.where}: {#t.text} bytes`)
			end
			if not utf8.len(t.text) then
				table.insert(over, `{t.where}: not UTF-8`)
			end
		end
		expect(#list > 0).toBe(true)
		expect(table.concat(over, ", ")).toBe("")
	end

	describe("gate specs", function()
		for _, file in { "gate_specs", "train_specs" } do
			it(`keeps every text in {file} at {MAX_BYTES} bytes or less`, function()
				local specs = if file == "gate_specs"
					then require("../../define/gate_specs")
					else require("../../define/train_specs")
				noneOver(texts(specs))
			end)
		end
		it(
			`keeps the color tool's and the /trains command's texts at {MAX_BYTES} bytes or less`,
			function()
				local Texts = require("../../define/texts")
				noneOver({
					{ where = "color tool name", text = Texts.colorTool.name },
					{ where = "color tool category", text = Texts.colorTool.category },
					{ where = "color tool summary", text = Texts.colorTool.summary },
					{ where = "/trains description", text = Texts.trainsCommand },
				})
			end
		)
	end)

	describe("Train Controller ports", function()
		it("keep their places: Waiting For, the newest, comes last", function()
			local names = {}
			for _, g in require("../../define/train_specs") :: { any } do
				if g.id == "train_controller" then
					for _, entry in g.ports do
						table.insert(names, entry.exec or Spec.port(entry).name)
					end
				end
			end
			expect(table.concat(names, " ")).toBe(
				"Station PreviousCar TrainName TopSpeed Acceleration Braking BranchUp BranchDown "
					.. "NextCar Arrived Blocked LastStation SecondsAtStation Speed HeldTopSpeed "
					.. "DistanceToStation Failed Error Departed FrontOffset WaitingFor"
			)
		end)
	end)

	describe("error messages", function()
		it(`keep every fixed message at {MAX_BYTES} bytes or less`, function()
			local list = {}
			for file, messages in
				{
					control = require("../control").MESSAGES,
					signals = require("../signals").MESSAGES,
					stations = require("../stations").MESSAGES,
				}
			do
				for key, text in messages do
					table.insert(list, { where = `{file} {key}`, text = text })
				end
			end
			noneOver(list)
		end)
		it(`keep messages built from a long name at {MAX_BYTES} bytes or less`, function()
			local Stations = require("../stations")
			local Control = require("../control")
			local label = Control.trainLabel({ id = 1, name = LONG })
			noneOver({
				{ where = "no track", text = Stations.noTrack(LONG) },
				{ where = "all full", text = Stations.allFull(LONG) },
				{ where = "train label", text = label },
				{ where = "room at", text = Stations.roomAt(LONG) },
				{ where = "way to", text = Stations.wayTo(LONG) },
				{
					where = "controller error",
					text = Stations.controllerError(LONG, Stations.allFull(LONG)),
				},
				{ where = "reserved by", text = `The next junction is reserved by {label}.` },
			})
		end)
		it("start a controller's Error with the train's name, cut short", function()
			local Stations = require("../stations")
			local e = Stations.controllerError("ExampleTrain", "No junction is ahead of the train.")
			expect(e).toBe("ExampleTrain: No junction is ahead of the train.")
			expect(Stations.controllerError("ExampleTrain", "")).toBe("")
			expect(Stations.controllerError(nil, "Stopped.")).toBe("Stopped.")
			local long = Stations.controllerError(LONG, "Stopped.")
			expect(#long <= MAX_BYTES).toBe(true)
			expect(string.find(long, "…: Stopped.", 1, true) ~= nil).toBe(true)
		end)
	end)
end
