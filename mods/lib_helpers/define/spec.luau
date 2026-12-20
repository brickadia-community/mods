--!strict
-- Reads gate specs: the plain data tables a gate mod keeps in define/gate_specs.luau. The
-- define stage turns them into components (define/gates.luau) and the server runs them
-- (server/kit.luau); both read ports through this module, so they agree on every name.
--
-- A gate is { id, name, icon, summary, tags, ports, exec?, failed?, category? }. Each port
-- is built by an In, Out, or Setting call, such as In.int("Count", 1, "tooltip").

local Spec = {}

-- port kind -> the field type the game knows
Spec.KINDS = {
	string = "string",
	integer = "integer",
	number = "number",
	boolean = "boolean",
	vector = "Vector3",
	color = "Color",
	justification = "DisplayTextJustification",
	component = "Component",
	-- an Array Var Ref or Map Var Ref wire; the server checks the variable's kind
	array = "Component",
	map = "Component",
}

-- the variable kind each Var Ref port kind takes
Spec.VARS = {
	array = "ArrayVar",
	map = "MapVar",
}

export type Port = {
	name: string,
	display: string,
	kind: string,
	output: boolean,
	-- an array or map port whose variable the gate only reads
	readOnly: boolean,
	-- a details-panel setting with no wire
	setting: boolean,
	-- a port the gate doesn't always need: no physical port on the gate brick, wired from
	-- the gate's own wire menu
	optional: boolean,
	default: any,
	tooltip: string?,
	extra: { [string]: any }?,
}

-- Settings a port call takes after its tooltip: label (the text on the port, when it isn't the
-- name with spaces between its words), readOnly (an array or map input whose variable the
-- gate only reads), optional (a port the gate doesn't always need, with no physical port on
-- the gate brick: it is wired from the gate's own wire menu), and any field settings, such
-- as min or uiMax.
export type Options = { [string]: any }

-- The label of a port that doesn't set one: its name with a space between words, so
-- MiterLimit shows as "Miter Limit" and Param1 as "Param 1".
function Spec.label(name: string): string
	local s = string.gsub(name, "(%l)(%u)", "%1 %2")
	s = string.gsub(s, "(%a)(%d)", "%1 %2")
	return (string.gsub(s, "(%u)(%u%l)", "%1 %2"))
end

local function build(
	kind: string,
	output: boolean,
	setting: boolean,
	name: string,
	default: any,
	tooltip: string?,
	options: Options?
): Port
	assert(Spec.KINDS[kind], "unknown port kind " .. kind)
	local display, readOnly, optional, extra = nil, false, false, nil
	for k, v in options or {} do
		if k == "label" then
			display = v
		elseif k == "readOnly" then
			readOnly = v == true
		elseif k == "optional" or k == "omni" then
			-- omni is this option's old name
			optional = v == true
		else
			extra = extra or {}
			extra[k] = v
		end
	end
	assert(
		not readOnly or (Spec.VARS[kind] and not output),
		"only array and map inputs can be read only"
	)
	return {
		name = name,
		display = display or Spec.label(name),
		kind = kind,
		output = output,
		readOnly = readOnly,
		setting = setting,
		optional = optional,
		default = default,
		tooltip = tooltip,
		extra = extra,
	}
end

-- The port calls for one direction. Value ports take (name, default, tooltip?, options?);
-- component, array, and map ports have no default: (name, tooltip?, options?).
local function calls(output: boolean)
	local function value(kind: string)
		return function(name: string, default: any, tooltip: string?, options: Options?): Port
			return build(kind, output, false, name, default, tooltip, options)
		end
	end
	local function ref(kind: string)
		return function(name: string, tooltip: string?, options: Options?): Port
			return build(kind, output, false, name, nil, tooltip, options)
		end
	end
	return {
		str = value("string"),
		int = value("integer"),
		num = value("number"),
		bool = value("boolean"),
		vector = value("vector"),
		color = value("color"),
		justification = value("justification"),
		component = ref("component"),
		array = ref("array"),
		map = ref("map"),
	}
end

-- In.int("Count", 1, "How many."), Out.str("Error", "", "Why it failed.")
Spec.In = calls(false)
Spec.Out = calls(true)

-- A details-panel setting with no wire: Setting.str("Label", "", "Shown in the panel.")
Spec.Setting = {
	str = function(name: string, default: string, tooltip: string?, options: Options?): Port
		return build("string", false, true, name, default, tooltip, options)
	end,
	int = function(name: string, default: number, tooltip: string?, options: Options?): Port
		return build("integer", false, true, name, default, tooltip, options)
	end,
	num = function(name: string, default: number, tooltip: string?, options: Options?): Port
		return build("number", false, true, name, default, tooltip, options)
	end,
	bool = function(name: string, default: boolean, tooltip: string?, options: Options?): Port
		return build("boolean", false, true, name, default, tooltip, options)
	end,
}

-- A port as a gate spec lists it: built by In, Out, or Setting, or the older positional form
-- { name, display name, kind, default, tooltip, extra field settings }, where an "out_" prefix
-- on kind marks an output and "read_" a variable the gate only reads.
function Spec.port(p: any): Port
	if p.kind then
		return p
	end
	local kind = p[3] :: string
	local output = string.sub(kind, 1, 4) == "out_"
	local readOnly = string.sub(kind, 1, 5) == "read_"
	if output then
		kind = string.sub(kind, 5)
	elseif readOnly then
		kind = string.sub(kind, 6)
		assert(Spec.VARS[kind], "only array and map ports can be read_ ports, not " .. kind)
	end
	assert(Spec.KINDS[kind], "unknown port kind " .. kind)
	return {
		name = p[1],
		display = p[2],
		kind = kind,
		output = output,
		readOnly = readOnly,
		setting = false,
		optional = false,
		default = p[4],
		tooltip = p[5],
		extra = p[6],
	}
end

function Spec.ports(g: any): { Port }
	local list: { Port } = {}
	for k, p in g.ports do
		list[k] = Spec.port(p)
	end
	return list
end

-- The game's gate templates: one gate brick for each count of exec and data ports on each
-- side, up to 4 exec and 8 data ports a side, except these counts (inputs exec, inputs data,
-- outputs exec, outputs data), which have none.
local NO_TEMPLATE: { [string]: boolean } = {}
for counts in
	string.gmatch(
		"0,0,0,0 0,1,4,3 0,2,0,0 0,3,2,1 0,4,0,0 0,4,2,2 0,5,0,0 0,5,3,6 0,6,0,0 0,6,3,5 "
			.. "0,7,0,0 0,8,0,0 1,1,0,0 1,2,0,0 1,3,0,0 1,4,0,0 1,4,2,3 1,4,4,5 1,5,0,0 1,5,4,4 "
			.. "1,6,0,0 1,6,2,5 1,6,4,3 1,7,0,0 1,7,4,4 1,8,0,0 2,1,0,0 2,2,0,0 2,3,0,0 2,3,2,1 "
			.. "2,4,0,0 2,5,0,0 2,5,3,4 2,6,0,0 2,6,3,3 2,7,0,0 2,8,0,0 3,0,0,0 3,1,0,0 3,2,0,0 "
			.. "3,3,0,0 3,4,0,0 3,4,4,3 3,5,0,0 3,6,0,0 3,6,2,3 3,6,4,5 3,7,0,0 3,8,0,0 4,0,0,0 "
			.. "4,1,0,0 4,2,0,0 4,3,0,0 4,4,0,0 4,5,0,0 4,6,0,0 4,7,0,0 4,8,0,0",
		"%S+"
	)
do
	NO_TEMPLATE[counts] = true
end

-- Where a gate template puts one side's ports along X, first port first: exec is the side's
-- exec port count, n its port count, most the most ports either side has, half the brick's
-- half width, and input whether it is the input side.
local function templateSide(
	exec: number,
	n: number,
	most: number,
	half: number,
	input: boolean
): { number }
	local xs = {}
	for i = 0, n - 1 do
		local x
		if exec > 0 then
			x = if most >= 4 then half - 2 - 2 * i else 3 - 3 * i
		elseif n >= 4 then
			x = n - 1 - 2 * i
		elseif n == 1 then
			x = 0
		else
			local edge = if input then 3 else 2
			x = edge - 2 * edge * i / (n - 1)
		end
		table.insert(xs, x)
	end
	return xs
end

-- The gate template for a gate brick whose fields are fields, with a physical port for
-- each field with a wire except those named in optional, and those physical ports for its
-- BrickAsset's wirePorts, at the template's own places: inputs along the -Y side and
-- outputs along the +Y side, each side's exec ports first, then its data ports, in field
-- order. Ports named in optional are wired from the gate's own wire menu. Nil when optional
-- names none of the fields, or when the game has no template for the physical ports.
function Spec.template(
	fields: { { [string]: any } },
	optional: { [string]: boolean }
): (string?, { any }?)
	local sides: { [string]: { exec: { string }, data: { string } } } = {
		input = { exec = {}, data = {} },
		output = { exec = {}, data = {} },
	}
	local left = 0
	for _, f in fields do
		local side = sides[f.wire]
		if side then
			if optional[f.name] then
				left += 1
			else
				table.insert(if f.type == "exec" then side.exec else side.data, f.name)
			end
		end
	end
	if left == 0 then
		return nil, nil
	end
	local ins, outs = sides.input, sides.output
	local ie, ip, oe, op = #ins.exec, #ins.data, #outs.exec, #outs.data
	if ie > 4 or oe > 4 or ip > 8 or op > 8 or NO_TEMPLATE[`{ie},{ip},{oe},{op}`] then
		return nil, nil
	end
	local most = math.max(ie + ip, oe + op)
	local half = math.max(5, most + 1)
	local ports = {}
	for _, wire in { "input", "output" } do
		local side = sides[wire]
		local names = table.clone(side.exec)
		table.move(side.data, 1, #side.data, #names + 1, names)
		local input = wire == "input"
		local sign = if input then -1 else 1
		for i, x in templateSide(#side.exec, #names, most, half, input) do
			table.insert(ports, {
				name = names[i],
				position = { x = x, y = sign * 3.55, z = 1.2 },
				normal = { x = 0, y = sign, z = 0 },
			})
		end
	end
	return `base:bricks/gate_templates/ie{ie}_ip{ip}_oe{oe}_op{op}`, ports
end

-- Whether a gate is an exec gate: its own exec flag, else the mod's default.
function Spec.isExec(g: any, default: boolean?): boolean
	if g.exec ~= nil then
		return g.exec == true
	end
	return default == true
end

-- Exec gates get a Failed output unless the spec says failed = false.
function Spec.hasFailed(g: any, default: boolean?): boolean
	return Spec.isExec(g, default) and g.failed ~= false
end

return Spec
