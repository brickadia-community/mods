--!nonstrict
-- When a db_* part last loaded (os.clock()). Each part sets it as it loads, and database.luau
-- builds the parts again when it has changed since the last build: one compare per call,
-- where comparing every part's make would cost one per part. Nothing here changes, so a
-- reload keeps it.
return { loaded = 0 }
