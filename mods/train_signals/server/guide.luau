--!strict
-- The /trains chat command (define/guide.luau): a short guide to the mod in a hint popup.
-- /trains alone shows the overview and sends the docs link to chat; /trains <topic> shows
-- that topic's page. The pages follow docs/README.md.

local Helpers = require("@lib_helpers/server/api")

local report = Helpers.logger()

local Guide = {}

Guide.COMMAND = "train_signals:trains"
Guide.DOCS = "https://mods.brickadia.dev/mods/train_signals/"
Guide.TOPICS =
	{ "signals", "chain", "junctions", "stations", "controller", "routing", "place", "tool" }

type Page = { title: string, text: string }

-- White, for names a player types or looks up: commands, topics, gates, and items.
local function white(name: string): string
	return `<color="fff">{name}</>`
end

-- Pastel yellow, for wire port and setting names.
local function port(name: string): string
	return `<color="ffe699">{name}</>`
end

-- Joins s's wrapped lines with spaces and keeps each blank line as a paragraph break. A
-- line starting with a step number, such as "2. ", starts a line of its own. Each [name]
-- turns white, and each *name* turns port yellow.
local function prose(s: string): string
	local paragraphs = {}
	for _, p in string.split((string.gsub(s, "\n[ \t]*\n", "\0")), "\0") do
		p = string.gsub(p, "%s*\n%s*(%d+%.%s)", "\1%1")
		p = string.gsub(string.gsub(p, "%s*\n%s*", " "), "^%s+", "")
		p = string.gsub(p, "\1", "\n")
		p = string.gsub(p, "%s+$", "")
		if p ~= "" then
			table.insert(paragraphs, p)
		end
	end
	local text = string.gsub(table.concat(paragraphs, "\n\n"), "%[([^%]]+)%]", white)
	return (string.gsub(text, "%*([^*]+)%*", port))
end

-- The overview's topic list, one line per topic, in Guide.TOPICS order.
local TOPIC_LINES: { [string]: string } = {
	signals = "Split the rails into blocks.",
	chain = "Signals for junctions, crossings, and two-way track.",
	junctions = "How trains pick a branch, and switching one yourself.",
	stations = "Where trains stop.",
	controller = "Drives a train from Station to Station.",
	routing = "How trains pick their way, and parking lots.",
	tool = "The Rail Block Color Tool: shows your blocks in color.",
	place = "The Rail Signal Tool: places signals for you.",
}

local function topicList(): string
	local lines = {}
	for _, name in Guide.TOPICS do
		table.insert(lines, `• {white(name)}: {TOPIC_LINES[name]}`)
	end
	return table.concat(lines, "\n")
end

local OVERVIEW: Page = {
	title = "Train Signals",
	text = prose([[
		[Rail Signals] and [Chain Signals] split your rails into blocks, and only one
		train can be in a block at a time. [Stations] mark where trains stop, and a
		[Train Controller] drives its train from Station to Station.

		Two tools in the item catalog help: the [Rail Signal Tool] places signals, and the
		[Rail Block Color Tool] shows your blocks in color.

		Type [/trains] and a topic, for example [/trains signals]:
	]]) .. "\n\n" .. topicList(),
}

local PAGES: { [string]: Page } = {
	signals = {
		title = "Rail Signals",
		text = prose([[
			To make a block:
			1. Place a [Rail Signal] next to a [rail mount].
			2. Wire its *Mount Branch* into the mount's *Forward Branch*. The track past the
			mount's front is now its own block.
			3. Wire *Color* into a light. Green: the block is free. Yellow: a train has
			reserved it. Red: a train is in it.

			A signal lets trains through one way only. For two-way track, put a second
			signal at the mount and wire it into *Backward Branch*.

			Keep [Rail Signals] at least one train length apart.
		]]),
	},
	chain = {
		title = "Chain Signals",
		text = prose([[
			[Chain Signal] In, [Rail Signal] Out: put a [Chain Signal] where trains go into
			a junction or crossing, and a [Rail Signal] on each track that leaves it. A
			train waits at the [Chain Signal] until it can get all the way through.

			On two-way single track, use [Chain Signals] going onto it and along it, and put
			the first [Rail Signal] past its end, where a train can wait. Put a branch's
			first signal at least 6 studs from the other track.

			Blue: only some of the ways ahead are free.
		]]),
	},
	junctions = {
		title = "Junctions",
		text = prose([[
			A train sent to a [Station] switches each junction it reaches to the branch its
			route takes. A train with no Station takes the branch the junction is set to.

			Put a [Chain Signal] before a junction and a [Rail Signal] on each track that
			leaves it, so a train only goes in when it can get all the way through.

			To switch a junction yourself, wire into its signal's *Branch Override*, not the
			rail mount: 0 is the leftmost branch, 1 the next, and -1 turns it off. A train
			with a Station still takes its route's branch. For a train you drive yourself,
			pulse its [Train Controller]'s *Branch Up* or *Branch Down*.

			While a train has a junction reserved, its branch can't change.
		]]),
	},
	stations = {
		title = "Stations",
		text = prose([[
			To make a Station:
			1. Place a [Station] by the [rail mount] where trains should stop.
			2. Wire the mount's *Train Nearby* into the Station's *Mount Nearby Train*.
			3. Set *Station Name*.
			4. Put a [Rail Signal] on the mount, and another one before it.

			Trains stop with their front at the mount, facing its forward direction, and
			arrive once they have come to a full stop. A train sent to a Station too close
			to stop at in time drives past it and comes back round. A train sent somewhere
			else just before its Station stops there first, then goes on.

			*Limit* is how many trains can head here at once. -1, the default, means no
			limit, and 0 closes the Station. When Stations share a name, trains go to the
			one with the highest *Priority* first.
		]]),
	},
	controller = {
		title = "Train Controller",
		text = prose([[
			Put a [Train Controller] on any car of a train, and set *Station* to send the
			train there. *Arrived* pulses once it has come to a full stop at its Station, and
			*Departed* when it leaves. *Blocked* turns on while it waits, and *Waiting For* names
			the train in its way or what else holds it up. *Speed Limit* shows the fastest it
			may go right now, and its *Name* shows in its errors.

			To make a schedule that stops 4 seconds at each Station:
			1. Place these gates on the train: [Array Variable], [Greater/Equal], [Edge
			Detector (Exec)], [Counter], [Get Array Element], [Clock], and [Buffer (Ticks)].
			2. Fill the [Array Variable] with the Station names.
			3. Wire the controller's *Seconds at Station* into the [Greater/Equal]'s *Input
			A*, and set *Input B* to 4.
			4. Wire its *Output* into the [Edge Detector (Exec)], and *On Rising Edge* into
			the Counter's *Exec*. Set *Count* to the number of Stations.
			5. Wire the Counter's *Output* into the [Get Array Element]'s *Index*, the
			[Array Variable] into its *Array Var Ref*, and the Clock's *Pulse* into its
			*Exec*.
			6. Wire its *Value* through the [Buffer (Ticks)] into the controller's
			*Station*.

			With *Station* empty, *Branch Up* and *Branch Down* switch the next junction
			ahead.
		]]),
	},
	routing = {
		title = "Routing",
		text = prose([[
			A train sent to a Station takes the shortest free way to the best Station with
			that name. Trains already heading for a Station count against it. Every 10
			seconds it checks for a better way, and at once when it stops at a [Chain
			Signal].

			To make a parking lot:
			1. Give each lane's [Station] the same *Station Name*.
			2. Put a [Chain Signal] before the lot.
			3. Put a [Rail Signal] at the start of each lane, and a [Chain Signal] at its
			end.

			Each train takes a lane no other train is heading for, or any free lane, or
			waits until one frees up. With *Limit* 1 on each lane, one lane holds one train
			and a train with every lane taken waits with *Blocked* on.
		]]),
	},
	tool = {
		title = "Rail Block Color Tool",
		text = prose([[
			To see your blocks:
			1. Get the [Rail Block Color Tool] from the item catalog or an [item spawner].
			2. Shoot a [rail mount] with it. Every mount on that track takes its block's
			color.

			Ctrl+Z undoes it. The track needs at least one signal.
		]]),
	},
	place = {
		title = "Rail Signal Tool",
		text = prose([[
			To place signals:
			1. Get the [Rail Signal Tool] from the item catalog or an [item spawner].
			2. Face the way trains should go, and shoot a [rail mount], or close to one. A
			[Rail Signal] goes up beside it, wired to the side trains leave by.
			3. Right click instead for a [Chain Signal].

			Shoot the same signal again to remove it, or with the other button to switch it.
			Ctrl+Z undoes a shot.
		]]),
	},
}

-- Other words for a topic
local ALIASES: { [string]: string } = { color = "tool", colors = "tool", junction = "junctions" }

-- The page for the text typed after /trains: its first word, with or without a final s.
-- Anything else gives the overview. Returns the page and whether it is the overview.
function Guide.page(args: string?): (Page, boolean)
	local word = string.lower(string.match(args or "", "^%s*(%S+)") or "")
	word = ALIASES[word] or word
	local page = PAGES[word] or PAGES[word .. "s"] or PAGES[(string.gsub(word, "s$", ""))]
	if word ~= "" and page then
		return page, false
	end
	return OVERVIEW, true
end

-- Shows player the page for args, and sends the docs link to chat with the overview. A
-- command run from the server console has no player, so the page goes to the log.
function Guide.show(player: any, args: string?)
	local page, overview = Guide.page(args)
	if not player then
		print(`{page.title}\n{page.text}`)
		return
	end
	player:Hint(page.title, page.text)
	if overview then
		player:Message(`Train Signals docs: <link="{Guide.DOCS}">{Guide.DOCS}</>`)
	end
end

-- Listens for /trains; safe to call again.
local subs = {}
function Guide.start()
	for _, sub in subs do
		pcall(function()
			sub:Disconnect()
		end)
	end
	subs = {}
	local command = Content.ChatCommand.Get(Guide.COMMAND)
	if not command then
		report("the /trains command isn't defined; load a world again")
		return
	end
	table.insert(
		subs,
		command.Called:Observe(function(ev)
			Guide.show(ev.player, ev.rawArgs)
		end)
	)
end

return Guide
