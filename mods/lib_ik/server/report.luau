--!nonstrict
-- Writes to the outputs of gates, tells players what is wrong with one, and prints errors.

local Report = {}

-- Puts a red text on a gate that shows its Error output.
function Report.label(gate: any)
	if gate.Labeled then
		return
	end
	gate.Labeled = true
	if Component.TextDisplay:Get(gate.brick) then
		return
	end
	local show = Component.TextDisplay:Attach(gate.brick)
	if not show then
		return
	end
	show.text = gate.Error
	show.font = Content.Font.Get("RobotoMono")
	show.color = ByteColor(255, 40, 40)
	show.outlineColor = ByteColor(0, 0, 0)
	show.outlineWidth = 4
	show.lineHeight = 6
	show.anchor, show.offset = Vector2(0.5, 1), Vector3(0, 48, 0)
	show.billboard = Enum.TextFacing.Full
	show.material = Enum.TextMaterial.Unlit
	gate:Connect(gate.type.Error, show, Component.TextDisplay.text)
end

-- Gives an output of a gate a value, but only a new one, since whatever is wired to it runs every
-- time. Without a gate it does nothing.
function Report.set(gate: any?, output: string, value: any)
	if gate and gate[output] ~= value then
		gate[output] = value
	end
end

-- Tells what is wrong with a gate, or that nothing is with "".
function Report.say(gate: any, wrong: string)
	if gate.Error ~= wrong then
		gate.Error = wrong
		Report.label(gate)
	end
end

-- when an error was last printed, by its text
local printed: { [string]: number } = {}

-- Prints an error, at most once a minute.
function Report.complain(what: string, e: any)
	local text, now = tostring(e), os.clock()
	if now - (printed[text] or -math.huge) > 60 then
		printed[text] = now
		print(`lib_ik: {what}: {text}`)
	end
end

return Report
