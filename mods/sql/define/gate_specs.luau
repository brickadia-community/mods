--!strict
-- Every sql gate, as plain data. define.luau turns each entry into a component and a
-- gate brick; server/gates.luau runs each id. Gates with exec = true also get an Exec input,
-- an Exec Out output and a Failed boolean output, which the ports lists leave out; one with
-- fires = true (SQL Trigger), which runs by itself, gets those two without the Exec input.
--
-- Each port is an In.*, Out.*, or Setting.* call from lib_helpers' define/spec module. A
-- component port takes a Component wire: the Database, Table, or Storage output of these
-- gates. An
-- array or map port takes an Array Var Ref or Map Var Ref wire, and readOnly = true marks
-- one the gate only reads. A Setting is a details-panel setting with no wire. An output's
-- default is what a failed run writes; outputs without one keep their value. A gate with
-- pages (the SQL Table Storage brick) also gets hidden, read-only text fields, Header and
-- Page1 up, which hold a table: pages lists how many each of its components holds.

local Spec = require("@lib_helpers/define/spec")
local In, Out, Setting = Spec.In, Spec.Out, Spec.Setting

export type Port = Spec.Port

export type Gate = {
	id: string,
	name: string,
	category: string,
	icon: string,
	exec: boolean,
	fires: boolean?,
	summary: string,
	tags: string,
	ports: { Port },
	pages: { number }?,
}

local CATEGORY = "Data - Database"

-- marks a port a gate doesn't always need: the gate brick has physical ports for the others,
-- and optional ones are wired from the gate's own wire menu
local OPTIONAL = { optional = true }

-- before, then Param 1 to Param 8, then after: the ports of the gates that take up to eight
-- text parameters
local function withParams(before: { Port }, after: { Port }): { Port }
	local ports = table.clone(before)
	table.insert(
		ports,
		In.str(
			"Param1",
			"",
			"Fills the first ? (or ?1) in SQL. Numbers in text become "
				.. "numbers in number columns. Empty is empty text, not NULL."
		)
	)
	for i, nth in { "second", "third", "fourth", "fifth", "sixth", "seventh" } do
		local n = tostring(i + 1)
		table.insert(
			ports,
			In.str("Param" .. n, "", `Fills the {nth} ? (or ?{n}) in SQL.`, OPTIONAL)
		)
	end
	table.insert(
		ports,
		In.str(
			"Param8",
			"",
			"Fills the eighth ? (or ?8) in SQL. A ? after the eighth is NULL.",
			OPTIONAL
		)
	)
	table.move(after, 1, #after, #ports + 1, ports)
	return ports
end

-- where in an input's text the last run's error is; text is how the tooltip names the input.
-- Its default is the field's, not one a failed run writes: gates.luau writes the port itself.
local function errorPosition(text: string): Port
	return Out.int(
		"ErrorPosition",
		nil,
		`Where in {text} the last error is, as the number of characters before it. Wire it into `
			.. "Get Substring's Start to see the place. -1 when the last run worked, or when the "
			.. "error has no one place.",
		{ optional = true, default = -1 }
	)
end

local gates: { Gate } = {
	{
		id = "database",
		name = "SQL Database",
		category = CATEGORY,
		icon = "database",
		summary = "Groups SQL Table gates into one database that SQL Query gates run SQL against.",
		tags = "database sql tables storage records data",
		exec = false,
		ports = {
			Setting.str("Label", "", "A label for this database. Only shown in the details panel."),
			Out.component(
				"Database",
				"Plugs into the Database input of SQL Table and SQL Query gates."
			),
			Out.int(
				"TableCount",
				nil,
				"SQL Table gates wired to this database whose storage is ready. "
					.. "0 when more than 32 are wired.",
				OPTIONAL
			),
			Out.str(
				"Error",
				nil,
				"A problem with the wired tables, such as two tables with one "
					.. "name, more than 32 tables, or a foreign key to a table that "
					.. "isn't wired. Empty when there is none."
			),
		},
	},
	{
		id = "table",
		name = "SQL Table",
		category = CATEGORY,
		icon = "table",
		summary = "Keeps one SQL table in a wired Map Var or SQL Table Storage brick, "
			.. "which saves with the world and copies with the build.",
		tags = "table sql rows storage map records",
		exec = false,
		ports = {
			In.component(
				"Database",
				"The Database output of a SQL Database gate. Empty: "
					.. "only the row gates can use this table."
			),
			In.component(
				"Storage",
				"The Storage output of a SQL Table Storage brick, or the Map Var Ref of a Map Var "
					.. "with Integer keys and String values, which holds the rows. Use an empty "
					.. "one for a new table."
			),
			Setting.str(
				"TableName",
				"",
				"The name CREATE TABLE gives an empty Storage. "
					.. "A filled Storage keeps the name it was created with, "
					.. "or the one ALTER TABLE ... RENAME TO gave it."
			),
			Setting.bool(
				"Compress",
				false,
				"Whether the table's pages are stored compressed, from its next write on. "
					.. "Needs the lib_pack mod."
			),
			Out.component(
				"Table",
				"Plugs into the Table input of SQL Get Row, SQL Set Row, "
					.. "SQL Delete Row and SQL Count Rows gates."
			),
			Out.int("RowCount", nil, "Rows in the table.", OPTIONAL),
			Out.bool("Ready", nil, "Whether Storage holds a table that can be read.", OPTIONAL),
			Out.str(
				"Error",
				nil,
				"Why Storage can't be read, or how many rows in "
					.. "it are unreadable. Empty when all is well."
			),
		},
	},
	{
		id = "table_storage",
		name = "SQL Table Storage",
		category = CATEGORY,
		icon = "hard-drive",
		summary = "Holds one SQL table in pages saved with the world, "
			.. "for the Storage input of a SQL Table gate.",
		tags = "table storage sql pages rows save data database",
		exec = false,
		-- Pages of up to 32,768 bytes, by component. A world whose save has a component with
		-- more than 100 saved fields doesn't load, so each component keeps 64: the brick's
		-- own holds Header and 63 pages beside its Storage output, and seven more hidden
		-- components hold 64 each. 511 pages of about 8 KB hold the 4 MiB a table may take,
		-- so a write sets one page of about 8 KB however big the table is. A different count
		-- needs a world load to take effect.
		pages = { 63, 64, 64, 64, 64, 64, 64, 64 },
		ports = {
			Out.component("Storage", "Plugs into the Storage input of a SQL Table gate."),
		},
	},
	{
		id = "query_simple",
		name = "SQL Query",
		category = CATEGORY,
		icon = "terminal",
		summary = "Runs one SQL statement on a database with up to eight "
			.. "text parameters and outputs its first value and counts.",
		tags = "query sql select insert update delete statement parameters",
		exec = true,
		ports = withParams({
			In.component("Database", "The Database output of a SQL Database gate."),
			In.str("SQL", "", "One statement, such as SELECT name FROM scores WHERE points > ?."),
		}, {
			Out.str("Error", nil, "Why the last run failed. Empty after a run that worked."),
			errorPosition("SQL"),
			Out.int("RowCount", nil, "Rows the statement returned.", OPTIONAL),
			Out.int("Changes", nil, "Rows the statement added, changed, or removed.", OPTIONAL),
			Out.int(
				"LastInsertId",
				nil,
				"The row id of the newest row added through this database.",
				OPTIONAL
			),
			Out.str(
				"Value",
				nil,
				"The first column of the first result row, as text. Empty when there is none."
			),
		}),
	},
	{
		id = "query",
		name = "SQL Query (Advanced)",
		category = CATEGORY,
		icon = "magnifying-glass",
		summary = "Runs one SQL statement on a database and "
			.. "writes the result rows to the wired variables.",
		tags = "query sql select insert update delete statement",
		exec = true,
		ports = {
			In.component("Database", "The Database output of a SQL Database gate."),
			In.str("SQL", "", "One statement, such as SELECT name FROM scores WHERE points > ?."),
			In.array(
				"Parameters",
				"An Array Var Ref whose elements fill each ? in order. "
					.. "Numbers in text become numbers in number columns.",
				{ readOnly = true }
			),
			In.map(
				"NamedParameters",
				"A Map Var Ref whose keys fill each :name.",
				{ readOnly = true, optional = true }
			),
			In.array(
				"Column1",
				"An Array Var Ref that gets the first result column. NULL becomes 0, "
					.. "empty text, false, or a zero vector or color. Emptied when no rows return."
			),
			In.array("Column2", "An Array Var Ref that gets the second result column.", OPTIONAL),
			In.array("Column3", "An Array Var Ref that gets the third result column.", OPTIONAL),
			In.array("Column4", "An Array Var Ref that gets the fourth result column.", OPTIONAL),
			In.map(
				"Row",
				"A Map Var Ref that gets the first result row as column name to value. NULL "
					.. "columns are left out; mixed types become text. Emptied when no rows "
					.. "return.",
				OPTIONAL
			),
			Out.str("Error", nil, "Why the last run failed. Empty after a run that worked."),
			errorPosition("SQL"),
			Out.int("RowCount", nil, "Rows the statement returned."),
			Out.int("Changes", nil, "Rows the statement added, changed, or removed.", OPTIONAL),
			Out.int(
				"LastInsertId",
				nil,
				"The row id of the newest row added through this database.",
				OPTIONAL
			),
			Out.str(
				"Value",
				nil,
				"The first column of the first result row, as text. Empty when there is none.",
				OPTIONAL
			),
		},
	},
	{
		id = "execute",
		name = "SQL Execute",
		category = CATEGORY,
		icon = "bolt",
		summary = "Runs one SQL statement that changes a database, such as "
			.. "INSERT or UPDATE, and outputs how many rows changed.",
		tags = "execute sql insert update delete create drop alter write statement",
		exec = true,
		ports = withParams({
			In.component("Database", "The Database output of a SQL Database gate."),
			In.str(
				"SQL",
				"",
				"One statement, such as UPDATE scores SET points = ? WHERE player = ?. "
					.. "A SELECT runs, but its rows are dropped."
			),
		}, {
			Out.str("Error", nil, "Why the last run failed. Empty after a run that worked."),
			errorPosition("SQL"),
			Out.int("Changes", nil, "Rows the statement added, changed, or removed."),
			Out.int(
				"LastInsertId",
				nil,
				"The row id of the newest row added through this database.",
				OPTIONAL
			),
		}),
	},
	{
		id = "query_one",
		name = "SQL Query One",
		category = CATEGORY,
		icon = "crosshairs",
		summary = "Runs one SQL statement on a database and outputs the "
			.. "first eight columns of its first result row as text.",
		tags = "query one first row single lookup sql select value",
		exec = true,
		ports = withParams({
			In.component("Database", "The Database output of a SQL Database gate."),
			In.str(
				"SQL",
				"",
				"One statement, such as SELECT name, points FROM scores WHERE id = ?."
			),
		}, {
			Out.str("Error", nil, "Why the last run failed. Empty after a run that worked."),
			errorPosition("SQL"),
			Out.bool("Found", nil, "Whether the statement returned a row."),
			Out.str(
				"Value1",
				nil,
				"The first column of the first result row, as text. "
					.. "Empty when it is NULL or missing, or when no row returns."
			),
			Out.str("Value2", nil, "The second column of the first result row, as text.", OPTIONAL),
			Out.str("Value3", nil, "The third column of the first result row, as text.", OPTIONAL),
			Out.str("Value4", nil, "The fourth column of the first result row, as text.", OPTIONAL),
			Out.str("Value5", nil, "The fifth column of the first result row, as text.", OPTIONAL),
			Out.str("Value6", nil, "The sixth column of the first result row, as text.", OPTIONAL),
			Out.str(
				"Value7",
				nil,
				"The seventh column of the first result row, as text.",
				OPTIONAL
			),
			Out.str("Value8", nil, "The eighth column of the first result row, as text.", OPTIONAL),
		}),
	},
	{
		id = "query_one_advanced",
		name = "SQL Query One (Advanced)",
		category = CATEGORY,
		icon = "bullseye",
		summary = "Runs one SQL statement with wired parameters and "
			.. "writes its first result row to the wired Map Var.",
		tags = "query one first row single lookup sql select map",
		exec = true,
		ports = {
			In.component("Database", "The Database output of a SQL Database gate."),
			In.str("SQL", "", "One statement, such as SELECT * FROM scores WHERE name = ?."),
			In.array(
				"Parameters",
				"An Array Var Ref whose elements fill each ? in order. "
					.. "Numbers in text become numbers in number columns.",
				{ readOnly = true }
			),
			In.map(
				"NamedParameters",
				"A Map Var Ref whose keys fill each :name.",
				{ readOnly = true, optional = true }
			),
			In.map(
				"Row",
				"A Map Var Ref that gets the first result row as column name to value. NULL "
					.. "columns are left out; mixed types become text. Emptied when no rows return."
			),
			Out.str("Error", nil, "Why the last run failed. Empty after a run that worked."),
			errorPosition("SQL"),
			Out.bool("Found", nil, "Whether the statement returned a row."),
			Out.str(
				"Value",
				nil,
				"The first column of the first result row, as text. Empty when there is none.",
				OPTIONAL
			),
		},
	},
	{
		id = "get_row",
		name = "SQL Get Row",
		category = CATEGORY,
		icon = "table-list",
		summary = "Reads the row with Key from a table and writes it to the wired Map Var.",
		tags = "get read row lookup key fetch record",
		exec = true,
		ports = {
			In.component("Table", "The Table output of a SQL Table gate."),
			In.int("Key", 0, "The row id of the row to read."),
			In.map(
				"Row",
				"A Map Var Ref that gets the row as column name to value. "
					.. "NULL columns are left out; mixed types become text."
			),
			Out.bool("Found", nil, "Whether a row with Key exists."),
			Out.str("Error", nil, "Why the last run failed. Empty after a run that worked."),
		},
	},
	{
		id = "set_row",
		name = "SQL Set Row",
		category = CATEGORY,
		icon = "pen-to-square",
		summary = "Writes the columns in the wired Map Var to "
			.. "the row with Key, adding the row if needed.",
		tags = "set write save row upsert insert record",
		exec = true,
		ports = {
			In.component("Table", "The Table output of a SQL Table gate."),
			In.int("Key", 0, "The row id to write. 0 adds a new row with the next free id."),
			In.map(
				"Row",
				"A Map Var Ref of column name to value. Text is converted to each column's type.",
				{ readOnly = true }
			),
			Out.int("SavedKey", nil, "The row id written, which is new when Key is 0.", OPTIONAL),
			Out.str("Error", nil, "Why the last run failed. Empty after a run that worked."),
		},
	},
	{
		id = "delete_row",
		name = "SQL Delete Row",
		category = CATEGORY,
		icon = "trash-can",
		summary = "Removes the row with Key from a table.",
		tags = "delete remove row erase key record",
		exec = true,
		ports = {
			In.component("Table", "The Table output of a SQL Table gate."),
			In.int("Key", 0, "The row id of the row to remove."),
			Out.bool("Found", nil, "Whether a row was removed."),
			Out.str("Error", nil, "Why the last run failed. Empty after a run that worked."),
		},
	},
	{
		id = "count_rows",
		name = "SQL Count Rows",
		category = CATEGORY,
		icon = "hashtag",
		summary = "Counts the rows of a table, or only those that match a SQL condition.",
		tags = "count rows total size length filter where",
		exec = true,
		ports = {
			In.component("Table", "The Table output of a SQL Table gate."),
			In.str(
				"Where",
				"",
				"A SQL condition such as points > 10. Empty counts every row.",
				OPTIONAL
			),
			Out.int("Count", nil, "Rows counted."),
			Out.str("Error", nil, "Why the last run failed. Empty after a run that worked."),
			errorPosition("the Where text"),
		},
	},
	{
		id = "trigger",
		name = "SQL Trigger",
		category = CATEGORY,
		icon = "bell",
		summary = "Fires by itself when rows of a table are added, changed, or removed, and can "
			.. "run a SQL statement for each of those rows.",
		tags = "trigger event watch listen notify changed insert update delete log statement sql",
		exec = false,
		fires = true,
		ports = {
			In.component("Database", "The Database output of a SQL Database gate."),
			In.str(
				"Table",
				"",
				"The name of the table to watch, one of those wired to the database.",
				OPTIONAL
			),
			In.bool("OnInsert", true, "Whether to react when rows are added.", OPTIONAL),
			In.bool("OnUpdate", true, "Whether to react when rows are changed.", OPTIONAL),
			In.bool("OnDelete", true, "Whether to react when rows are removed.", OPTIONAL),
			In.str(
				"Columns",
				"",
				"Reacts only to updates that set one of these columns, such as price, stock. "
					.. "Empty: to every update.",
				OPTIONAL
			),
			In.str(
				"Statement",
				"",
				"One statement to run for each changed row before Exec Out fires. :event is "
					.. "insert, update, or delete, and :old_price and :new_price are the row's "
					.. "price before and after. Empty runs nothing.",
				OPTIONAL
			),
			Out.str("Event", nil, "What happened to the rows: insert, update, or delete."),
			Out.int("Rows", nil, "How many rows it happened to."),
			Out.int("RowId", nil, "The row id of the first of those rows.", { label = "Row ID" }),
			Out.str(
				"Error",
				nil,
				"Why the table can't be watched, why Statement failed, or that changes were "
					.. "dropped because too many were waiting. Empty when all is well."
			),
			errorPosition("Statement"),
		},
	},
	{
		id = "quote_name",
		name = "SQL Quote Name",
		category = CATEGORY,
		icon = "quote-left",
		summary = "Puts Identifier in double quotes for SQL, doubling "
			.. "each double quote inside, so any text works as a name.",
		tags = "quote name identifier escape table column sql",
		exec = false,
		ports = {
			In.str(
				"Identifier",
				"",
				"A table, column, or index name. Values belong in Parameters instead."
			),
			Out.str(
				"Quoted",
				"",
				"Identifier ready to join into SQL text. "
					.. "Empty when the result would pass 32,768 bytes."
			),
			Out.str("Error", nil, "Why Identifier can't be quoted. Empty when it can."),
		},
	},
}

return gates
