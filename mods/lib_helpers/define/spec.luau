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
	-- a port with no physical port on the gate brick, wired through its omniport
	omni: boolean,
	default: any,
	tooltip: string?,
	extra: { [string]: any }?,
}

-- Settings a port call takes after its tooltip: label (the text on the port, when it isn't the
-- name with spaces between its words), readOnly (an array or map input whose variable the
-- gate only reads), omni (no physical port on the gate brick: the port is wired through the
-- brick's omniport), and any field settings, such as min or uiMax.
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
	local display, readOnly, omni, extra = nil, false, false, nil
	for k, v in options or {} do
		if k == "label" then
			display = v
		elseif k == "readOnly" then
			readOnly = v == true
		elseif k == "omni" then
			omni = v == true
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
		omni = omni,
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
		omni = false,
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

-- Where the game's gate bricks put their ports, in brick units: inputs along the -Y side and
-- outputs along the +Y side, PORT_SPACING apart along X, at PORT_SIDE_Y and PORT_Z.
local PORT_SPACING = 2
local PORT_SIDE_Y = 3.55
local PORT_Z = 1.2

-- One side's ports, exec ports first, centered along X with the first at +X.
local function placeSide(list: { any }, names: { string }, sign: number)
	local x = #names - 1
	for _, name in names do
		table.insert(list, {
			name = name,
			position = { x = x, y = sign * PORT_SIDE_Y, z = PORT_Z },
			normal = { x = 0, y = sign, z = 0 },
		})
		x -= PORT_SPACING
	end
end

-- The physical ports of a gate brick, for its BrickAsset's wirePorts: every field of fields
-- with a wire, except those named in omni, laid out as the game lays out its own gates.
-- Ports named in omni stay wireable through the brick's omniport. Nil when omni names none
-- of the fields, so the game lays out a port for every field itself.
function Spec.wirePorts(fields: { { [string]: any } }, omni: { [string]: boolean }): { any }?
	local sides: { [string]: { exec: { string }, data: { string } } } = {
		input = { exec = {}, data = {} },
		output = { exec = {}, data = {} },
	}
	local left = 0
	for _, f in fields do
		local side = sides[f.wire]
		if side then
			if omni[f.name] then
				left += 1
			else
				table.insert(if f.type == "exec" then side.exec else side.data, f.name)
			end
		end
	end
	if left == 0 then
		return nil
	end
	local list = {}
	for _, wire in { "input", "output" } do
		local side = sides[wire]
		local names = table.clone(side.exec)
		table.move(side.data, 1, #side.data, #names + 1, names)
		placeSide(list, names, if wire == "input" then -1 else 1)
	end
	return list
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
