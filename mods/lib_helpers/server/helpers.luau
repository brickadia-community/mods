--!nonstrict
-- The server API: other mods require it as "@lib_helpers/server/api", and the game
-- freezes it for them.

local Budget = require("./budget")
local Cache = require("./cache")
local Chat = require("./chat")
local Codec = require("./codec")
local Coerce = require("./coerce")
local Components = require("./components")
local Config = require("./config")
local Freeze = require("./freeze")
local Hooks = require("./hooks")
local Keep = require("./keep")
local Kit = require("./kit")
local Log = require("./log")
local Owner = require("./owner")
local Quota = require("./quota")
local Rule = require("./rule")
local Share = require("./share")
local TestRunner = require("./test_runner")
local Text = require("./text")
local Ticker = require("./ticker")

local Helpers = {}

-- A Lua write to a string field keeps only its first 32,768 bytes.
Helpers.FIELD_BYTES = Text.FIELD_BYTES

Helpers.plain = Coerce.plain
Helpers.int = Coerce.int
Helpers.finite = Coerce.finite
Helpers.str = Coerce.str
Helpers.text = Coerce.text
Helpers.xy = Coerce.xy
Helpers.isFinite = Coerce.isFinite
Helpers.whole = Coerce.whole

Helpers.set = Kit.set
Helpers.fieldText = Text.fieldText
Helpers.isFieldText = Text.isFieldText
Helpers.isUtf8 = Text.isUtf8
Helpers.cut = Text.cut
Helpers.snippet = Text.snippet
Helpers.trim = Text.trim
Helpers.percentEncode = Text.percentEncode
Helpers.percentDecode = Text.percentDecode
Helpers.escapeMarkup = Text.escapeMarkup

Helpers.hex = Codec.hex
Helpers.unhex = Codec.unhex
Helpers.base64 = Codec.base64
Helpers.unbase64 = Codec.unbase64

-- A cache capped by count and by bytes: { count, bytes?, lru? }.
function Helpers.cache(options: Cache.Options)
	return Cache.new(options)
end

Helpers.alive = Components.alive
Helpers.typeName = Components.typeName

-- A map keyed by component that drops the entries of deleted components by itself.
function Helpers.componentMap(options: Components.Options?)
	return Components.map(options)
end

-- A list of hooks that can be disconnected together.
function Helpers.hooks()
	return Hooks.new()
end

-- Sends text to every player's chat, with its markup, which announce shows as plain text.
Helpers.messageAll = Chat.messageAll

-- The API of an optional dependency: pass it pcall(require, path), called in your own
-- module (require resolves the path against the module that calls it). Gives the API, or
-- nil when the world doesn't load that mod.
function Helpers.optional(ok: boolean, api: any): any
	return if ok then api else nil
end

-- Whether err is the error a too-deep recursion raises.
function Helpers.isStackOverflow(err: any): boolean
	return type(err) == "string"
		and (
			string.find(err, "stack overflow", 1, true) ~= nil
			or string.find(err, "C stack", 1, true) ~= nil
		)
end

-- How many keys table t has.
function Helpers.count(t: { [any]: any }): number
	local n = 0
	for _ in t do
		n += 1
	end
	return n
end

function Helpers.gates(options: Kit.Options)
	return Kit.new(options)
end

function Helpers.ticker(fn: () -> (), options: Ticker.Options?)
	return Ticker.new(fn, options)
end

function Helpers.perTick(limit: number)
	return Budget.perTick(limit)
end

Helpers.frame = Budget.frame
Helpers.logger = Log.logger

-- A share of the per-tick time pool all mods draw on, for work outside the gate runner.
function Helpers.share(mod: string, options: Share.Options?)
	return Share.get(mod, options)
end

-- One of lib_helpers' settings (see config.luau) as a value of its default's type.
Helpers.setting = Config.setting

-- A function that returns a game rule's values (see ../define/rules.luau): the fields of the
-- game mode's rule while a host has added it in Edit Game, else the fields' defaults.
Helpers.rule = Rule.reader

Helpers.ownerOf = Owner.of
-- restricted(x, { countPublic? }) and limitFor(x, normal, restricted, { countPublic? }),
-- where x is a component or an owner index
Helpers.restricted = Owner.restricted
Helpers.limitFor = Owner.limitFor

-- Deprecated: Helpers.restricted(owner) takes an owner index.
function Helpers.restrictedId(owner: number): boolean
	return Owner.restricted(owner)
end

-- Deprecated: whether the per-owner limits apply. Helpers.restricted and Helpers.limitFor
-- with { countPublic = true } apply the rule it was for.
Helpers.limitsEnforced = Owner.enforced

-- The memory quota of one mod: charge, set and release bytes held for a gate.
function Helpers.quota(mod: string)
	return Quota.forMod(mod)
end

Helpers.stats = Share.stats

-- Prints the stats, one line per mod and per owner, busiest first.
function Helpers.printStats(out: ((string) -> ())?)
	local lines = Share.report()
	local p = out or print
	for _, line in lines do
		p(line)
	end
	return table.concat(lines, "\n")
end

Helpers.freeze = Freeze.freeze

-- The value kept under key ("<modId>:<name>"), made with make() the first time: the next
-- build of the mod gets the same value after a content reload.
Helpers.keep = Keep.get

-- Registers a mod's in-game tests: load returns the tests function, as in
-- Helpers.addTests("my_mod", function() return require("./tests") end) in server.luau.
-- load runs only when the tests do. options.timeout is the time limit, in seconds, of runs
-- whose own options give none.
function Helpers.addTests(modId: string, load: () -> any, options: TestRunner.AddOptions?)
	TestRunner.add(modId, load, options)
end

-- Runs a mod's in-game tests and gives "<modId>: N passed, M failed" and the first
-- failures. The run spreads over ticks unless options.sync: one that goes past its first
-- tick, or whose tasks wait, gives "<modId>: running" and announces its summary when it
-- ends. A run past options.timeout seconds (60) ends with a failure.
function Helpers.test(modId: string, options: TestRunner.Options?): string
	return TestRunner.test(modId, options)
end

-- Runs Helpers.test for every mod that registered tests, plus the ids in extra, one after
-- another: a line per mod and a total, announced as they end unless options.sync.
function Helpers.testAll(extra: { string }?, options: TestRunner.Options?): string
	return TestRunner.testAll(extra, options)
end

return Helpers
