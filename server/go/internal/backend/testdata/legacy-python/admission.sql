BEGIN TRANSACTION;
CREATE TABLE admitted (
                generation TEXT NOT NULL, player TEXT NOT NULL, peer INTEGER NOT NULL, epoch INTEGER NOT NULL DEFAULT 1, active INTEGER NOT NULL DEFAULT 1,
                PRIMARY KEY(generation, player), UNIQUE(generation, peer));
CREATE TABLE checkpoints (
                block TEXT PRIMARY KEY, revision INTEGER NOT NULL, world TEXT NOT NULL,
                payload TEXT NOT NULL, digest TEXT NOT NULL, saved_at REAL NOT NULL);
INSERT INTO "checkpoints" VALUES('grid-v1/6029/2424',1,'{"block_id":"grid-v1/6029/2424","collision":"dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd","engine":"test-engine","heightfield":"cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc","protocol":"block-net-v1","snapshot":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","water":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"}','{"alice":{"jump_held":false,"position":[1.0,-0.0,1e-05],"velocity":[0,1.5,0]}}','c7fccd167ff81aa697e3fcd880f1a5d5142fbed3c02c383a54ff62b8b4e01823',1000.0);
CREATE TABLE deployment (
                singleton INTEGER PRIMARY KEY CHECK(singleton=1), payload TEXT NOT NULL);
INSERT INTO "deployment" VALUES(1,'{"allocation":null,"boot_id":null,"generation":"ff32cc292b255cc1812c17aeedfa677c","host":"127.0.0.1","idle_sleep_seconds":0,"lease_until":1020.0,"port":17937,"ready":true,"world":{"block_id":"grid-v1/6029/2424","collision":"dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd","engine":"test-engine","heightfield":"cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc","protocol":"block-net-v1","snapshot":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","water":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"}}');
CREATE TABLE tickets (
                digest TEXT PRIMARY KEY, player TEXT NOT NULL, generation TEXT NOT NULL,
                world TEXT NOT NULL, expires REAL NOT NULL, consumed INTEGER NOT NULL DEFAULT 0, target_epoch INTEGER NOT NULL DEFAULT 1);
INSERT INTO "tickets" VALUES('40d16d8459e0046854a2cf490e1100c229100ec19bbd0137c76405e0783acea6','alice','ff32cc292b255cc1812c17aeedfa677c','{"block_id":"grid-v1/6029/2424","collision":"dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd","engine":"test-engine","heightfield":"cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc","protocol":"block-net-v1","snapshot":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","water":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"}',1045.0,0,1);
COMMIT;
