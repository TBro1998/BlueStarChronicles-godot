BEGIN TRANSACTION;
CREATE TABLE job (id INTEGER PRIMARY KEY CHECK(id=1), payload TEXT NOT NULL);
INSERT INTO "job" VALUES(1,'{"allocation": "allocation", "started": 1000.0, "state": "sleeping"}');
COMMIT;
