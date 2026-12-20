--!strict
-- train_signals' fixed values. The docs' "Fixed values" table lists the ones a player sees.
-- Rail coloring, and the acceleration and braking of trains whose Train Controller sets
-- none, come from the Train Settings rule instead (rule.luau).

return {
	-- Time the mod may spend per tick, in seconds, out of lib_helpers' shared time pool:
	-- building the rail network, checking it for changes, finding trains, and following
	-- them. Work past it waits for the next tick.
	tickSeconds = 0.003,

	-- Seconds between two checks of every known rail mount for added or removed rails. A
	-- check reads each mount's wires a few hundred at a time, within tickSeconds.
	sweepSeconds = 2,

	-- Seconds between two scans of the world's grids for trains.
	trainScanSeconds = 1,

	-- Ticks between two looks at a train: near a limit point or holding a junction, moving,
	-- and standing still.
	pollFast = 1,
	pollMoving = 4,
	pollStill = 10,

	-- The share of the acceleration the speed ramps up at, a little under it so the
	-- measured speed, which wavers by a few percent, stays within it.
	rampShare = 0.95,

	-- A curve drags a train behind its ramp, and once the drag ends its followers would
	-- close the gap faster than its acceleration. When the gap grows more than rampLagStuds
	-- studs per second over the train's usual gap, the ramp falls back toward the train's
	-- speed plus that much, at no more than the braking rate. The usual gap starts at
	-- rampLagShare of the acceleration (in seconds) and is learned on straight track over
	-- about rampLagSeconds. It never falls back within rampMountSeconds of travel of a mount,
	-- where the rails kick a train's speed, nor for a train under rampFallMinSpeed studs per
	-- second or one that is slowing, so a train never stalls in a curve.
	rampLagStuds = 0.75,
	rampLagShare = 0.8,
	rampLagSeconds = 2,
	rampMountSeconds = 0.4,
	rampFallMinSpeed = 8,

	-- Seconds between two logged speed samples of a train.
	speedSampleSeconds = 0.5,

	-- Distances below are for full-size rail mounts. On Micro Rail Mounts they shrink with
	-- the mount: a fifth of the size.

	-- Studs a train stops short of a signal it may not pass.
	marginStuds = 6,

	-- Studs a train reserves past what it needs to stop, so it rarely slows on a free line.
	reserveExtraStuds = 20,

	-- The braking rate a train starts with before the mod has measured one, per second: a
	-- motor follower slowing toward a lower speed loses this share of the difference each
	-- second. Measured rates replace it; trains then use brakingShare of the slowest one seen.
	brakingRate = 1.0,
	brakingShare = 0.7,

	-- Units between two points of a rail's sampled curve (10 units are a stud).
	sampleUnits = 20,

	-- Side of a cell of the rails' spatial index, in units.
	cellUnits = 400,

	-- Units a rail follower may sit from its rail and still count as on it.
	snapUnits = 80,

	-- Rails that cross or touch with no mount between them share a block, unless their
	-- heights there differ by more than this many units (a bridge over the other rail).
	crossingHeight = 200,

	-- Studs between the center lines of two rails below which trains on them would touch:
	-- the width of the widest car. Rails that come this close with no mount between them
	-- share a block, as rails that cross do: rails side by side, and rails that meet or
	-- part without a mount. Rails at one mount don't count, since the mount joins them, and
	-- nor do points the track joins within twice this distance.
	clearanceStuds = 6,

	-- Studs in a car length, the unit of the routing penalties below.
	carStuds = 40,

	-- Route costs: a path costs its rail length plus these penalties, in car lengths.
	routing = {
		-- an occupied block: this many times its length, over its distance in blocks
		occupied = 2,
		-- a train arriving at a Station or a signal in a block
		arriving = 15,
		-- a train waiting at a signal: this, plus waitingPerSecond per second waited, up to
		-- waitingMax
		waiting = 15,
		waitingPerSecond = 1,
		waitingMax = 140,
		-- a train parked at a Station, and one whose Station name has no other open Station
		parked = 70,
		parkedOnly = 140,
		-- a train that is stuck: no path, no Station, or driven by hand and standing still
		stuck = 1000,
		-- a signal with Force Red on
		forceRed = 140,
		-- a Station on the path that isn't the one the train goes to
		stopOnPath = 285,
		-- each other train on its way to the Station a path ends at, or standing there:
		-- Factorio's train arriving at a stop, counted from when its route ends there, so
		-- trains sent to Stations that share a name spread over them even with no Limit
		heading = 15,
		-- a new route replaces the current one only when it costs at most this share of it
		switchShare = 0.9,
		-- seconds a "no path" or "every Station full" result is kept before searching again
		retrySeconds = 5,
	},

	-- Seconds between two fresh route searches for a train held at a Chain Signal, and for
	-- a train on its way to a Station.
	rerouteWaitSeconds = 2,
	rerouteSeconds = 10,

	-- Block colors, as RGB bytes. Neighboring blocks get different colors.
	palette = {
		{ 230, 80, 70 },
		{ 70, 150, 230 },
		{ 90, 200, 90 },
		{ 240, 200, 60 },
		{ 170, 100, 220 },
		{ 240, 140, 50 },
		{ 60, 200, 200 },
		{ 230, 110, 180 },
	},
}
