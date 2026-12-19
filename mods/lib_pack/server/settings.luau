--!strict
-- The Pack gates' limits.

return {
	-- Pack time all the gates together may use in one tick, in seconds. A run that needs
	-- more goes on in the next tick, and its gate fires Exec Out when it ends: a level 9
	-- Compress Text of 32,768 bytes of text takes about 40 ms in all, so about 14 ticks.
	tickSeconds = 0.003,

	-- The most bytes Unpack Array and Unpack Map decompress, so a small text can't unpack
	-- into a huge one.
	unpackBytes = 262144,
}
