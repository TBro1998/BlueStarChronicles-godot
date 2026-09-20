"""Transactional, replayable colony command journal. No acknowledged command lives only in RAM."""
import hashlib
import json
import sqlite3
import threading
import time
from .rules import DomainError, RULES, RULES_DIGEST, apply, initial, identifier, require


def canonical(value): return json.dumps(value, sort_keys=True, separators=(',', ':'), allow_nan=False)
def digest(value): return hashlib.sha256(canonical(value).encode()).hexdigest()


class Journal:
    def __init__(self, path, clock=time.time):
        self.clock=clock; self.lock=threading.RLock()
        self.db=sqlite3.connect(path, isolation_level=None, check_same_thread=False)
        self.db.execute('PRAGMA journal_mode=WAL');self.db.execute('PRAGMA synchronous=FULL')
        self.db.executescript('''
        CREATE TABLE IF NOT EXISTS colonies(block TEXT PRIMARY KEY, state TEXT NOT NULL, seq INTEGER NOT NULL,
          chain TEXT NOT NULL, mode TEXT NOT NULL, generation TEXT, lease REAL NOT NULL);
        CREATE TABLE IF NOT EXISTS events(block TEXT NOT NULL, seq INTEGER NOT NULL, command_id TEXT NOT NULL,
          command TEXT NOT NULL, prior TEXT NOT NULL, result TEXT NOT NULL, chain TEXT NOT NULL,
          PRIMARY KEY(block,seq), UNIQUE(block,command_id));
        ''')

    def close(self): self.db.close()

    def create(self, block, resources=None):
        with self.lock:
            if self.db.execute('SELECT 1 FROM colonies WHERE block=?',(block,)).fetchone(): return
            state=initial(int(self.clock()),resources)
            cmd={'type':'genesis','state':state}
            chain=digest({'prior':'','command':cmd,'result':digest(state)})
            self.db.execute('BEGIN IMMEDIATE')
            try:
                self.db.execute('INSERT INTO colonies VALUES(?,?,0,?,?,NULL,0)',(block,canonical(state),chain,'sleeping'))
                self.db.execute('INSERT INTO events VALUES(?,0,?,?,?,?,?)',(block,'genesis',canonical(cmd),'',digest(state),chain))
                self.db.execute('COMMIT')
            except Exception:self.db.execute('ROLLBACK');raise

    def row(self, block):
        row=self.db.execute('SELECT state,seq,chain,mode,generation,lease FROM colonies WHERE block=?',(block,)).fetchone()
        require(row is not None,'colony_missing')
        state=json.loads(row[0]);require(state['rules']==RULES['version'] and state.get('rules_digest')==RULES_DIGEST,'rules_migration_required')
        return state,*row[1:]

    def read(self, block):
        with self.lock:
            state,seq,chain,mode,generation,lease=self.row(block)
            return {'state':state,'sequence':seq,'chain':chain,'mode':mode,'generation':generation}

    def command(self, block, command_id, command, actor=None, generation=None, expected=None, system=False):
        identifier(command_id)
        with self.lock:
            self.db.execute('BEGIN IMMEDIATE')
            try:
                state,seq,chain,mode,current,lease=self.row(block)
                if not system:
                    require(actor is not None and (state['owner']==actor or (command.get('type')=='claim' and state['owner'] is None and command.get('owner')==actor)), 'owner_required')
                    require(command.get('type') in ('claim','register','assign','unregister','consume'),'command_forbidden')
                if generation is not None: require(mode=='active' and current==generation and lease>self.clock(),'writer_fenced')
                previous=self.db.execute('SELECT seq,command,result,chain FROM events WHERE block=? AND command_id=?',(block,command_id)).fetchone()
                if previous:
                    require(previous[1]==canonical(command),'command_id_conflict')
                    self.db.execute('COMMIT')
                    return {'sequence':previous[0],'state_hash':previous[2],'chain':previous[3],'replayed':True}
                require(expected is None or expected==seq,'sequence_conflict')
                updated=apply(state,command)
                result=digest(updated);newchain=digest({'prior':chain,'command':command,'result':result})
                self.db.execute('INSERT INTO events VALUES(?,?,?,?,?,?,?)',(block,seq+1,command_id,canonical(command),chain,result,newchain))
                self.db.execute('UPDATE colonies SET state=?,seq=?,chain=? WHERE block=?',(canonical(updated),seq+1,newchain,block))
                self.db.execute('COMMIT')
                return {'sequence':seq+1,'state_hash':result,'chain':newchain,'replayed':False}
            except Exception:
                if self.db.in_transaction:self.db.execute('ROLLBACK')
                raise

    def catch_up(self, block, through=None):
        with self.lock:
            state,seq,_,mode,_,_=self.row(block)
            if 'field' in state:
                return self.read(block) # Explicit release/fallback only; never double-advance.
            target=min(int(self.clock()) if through is None else through, state['cursor']+240*RULES['step_seconds'])
            target=state['cursor']+max(0,(target-state['cursor'])//RULES['step_seconds'])*RULES['step_seconds']
            if target>state['cursor']:
                self.command(block,'advance-'+str(target),{'type':'advance','through':target},system=True,expected=seq)
            return self.read(block)

    def field_command(self, block, command_id, command):
        """Server-stamped time with stable retry identity (client never supplies lease time)."""
        identifier(command_id)
        with self.lock:
            previous = self.db.execute('SELECT command FROM events WHERE block=? AND command_id=?', (block, command_id)).fetchone()
            if previous:
                old = json.loads(previous[0])
                require({k:v for k,v in old.items() if k != 'now'} == command, 'command_id_conflict')
                return self.command(block, command_id, old, system=True)
            return self.command(block, command_id, {**command, 'now': int(self.clock())}, system=True)

    def authority(self, block, generation, lease, sleeping=False):
        with self.lock:
            state,_,_,mode,previous,expires=self.row(block)
            require('field' not in state, 'field_executor_active')
            require(previous in (None,generation) or expires<=self.clock(),'authority_conflict')
            self.db.execute('UPDATE colonies SET mode=?,generation=?,lease=? WHERE block=?',('sleeping' if sleeping else 'active',generation,0 if sleeping else lease,block))

    def rebuild(self, block):
        """Explicit repair from verified events; never discard or rewrite journal entries."""
        with self.lock:
            self.db.execute('BEGIN IMMEDIATE')
            try:
                result=self.replay(block,repair=True)
                self.db.execute('COMMIT')
                return result
            except Exception:
                self.db.execute('ROLLBACK');raise

    def replay(self, block, repair=False):
        with self.lock:
            rows=self.db.execute('SELECT seq,command,prior,result,chain FROM events WHERE block=? ORDER BY seq',(block,)).fetchall()
            require(bool(rows),'colony_missing');chain='';state=None
            for expected,(seq,raw,prior,result,nextchain) in enumerate(rows):
                cmd=json.loads(raw)
                require(seq==expected and prior==chain,'event_chain_corrupt')
                state=cmd['state'] if seq==0 and cmd.get('type')=='genesis' else apply(state,cmd)
                require(digest(state)==result and digest({'prior':chain,'command':cmd,'result':result})==nextchain,'event_payload_corrupt')
                chain=nextchain
            if repair:
                require(state['rules']==RULES['version'] and state.get('rules_digest')==RULES_DIGEST,'rules_migration_required')
                self.db.execute('INSERT INTO colonies VALUES(?,?,?,?,?,NULL,0) ON CONFLICT(block) DO UPDATE SET state=excluded.state,seq=excluded.seq,chain=excluded.chain',
                                (block,canonical(state),rows[-1][0],chain,'sleeping'))
            current=self.read(block)
            require(state==current['state'] and chain==current['chain'] and rows[-1][0]==current['sequence'],'snapshot_mismatch')
            return current
