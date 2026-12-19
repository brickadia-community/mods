-- Fires every exec gate's trigger.
local Y = 3000
for _, x in { 180, 260, 340, 400, 460, 560, 620, 720, 780 } do
	compOf(at(x, Y), "MapVar"):Exec()
end
return "fired"
