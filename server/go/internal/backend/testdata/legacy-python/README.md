# Frozen rule vectors

`fixtures.json` supplies canonical encoding and domain-rule regression vectors.
The former SQLite database dumps and database-import tests have been removed:
existing development saves are intentionally discarded. New persistence tests
run against PostgreSQL.
