"""Contract examples only. Every test uses a fresh in-memory database and synthetic identifiers."""
from pathlib import Path
import re
import sqlite3
import unittest

ROOT = Path(__file__).resolve().parents[1]
SQL = (ROOT/"schema/company.sql").read_text(encoding="utf8")
D, HASH = "2026-01-01T00:00:00Z", "a"*64


class Design(unittest.TestCase):
    def setUp(self):
        self.db = sqlite3.connect(":memory:")
        self.addCleanup(self.db.close)
        self.db.executescript(SQL)
        self.q = self.db.execute
        for who, kind in [("o","owner"),("l","employee"),("w","employee")]:
            self.put("actors",who,kind,who,D)
        self.jobs = {}
        for s in ("org","cafe","other"):
            self.put("scopes",s,"company" if s=="org" else "project",s,s,"repo://"+s)
            for who, access in [("o","owner"),("l","leader"),("w","worker")]:
                self.put("memberships",s,who,access,1)
            self.put("sessions",s,"chat","mock",s,"design","test",None,D,None,"open")
            for n, msg in enumerate(["p","ask","ok","revoke"],1):
                self.put("prompts",s,msg,"chat","m"+msg,n,"o","Owner","design","private://"+msg,HASH,D,D,"private")
            self.put("milestones",s,"m","Movement","consistent","p",D,None,None)
            self.put("tasks",s,"task","m",None,"art","turn","no jump","approved shape","active")
            self.put("task_prompts",s,"task","p","request")
            self.version(s,"profile","profile")
            for who in ("w","l"):
                self.jobs[s,who] = self.put("employee_events",None,s,who,"active","profile","o","hired",None,"p",D)
            for run,who,purpose in [("make","w","build"),("qa","l","test"),("sign","l","review")]:
                self.runrow(s,run,who,purpose)

    def put(self, table, *argv):
        return self.q("INSERT INTO "+table+" VALUES("+",".join("?"*len(argv))+")",argv).lastrowid

    def runrow(self,s,key,who,purpose):
        self.put("runs",s,key,"task","p","request",who,self.jobs[s,who],None,purpose,"model","harness",D,D,"succeeded",10,"ok")

    def version(self,s,key,kind,item=None,origin="seed",run=None,sealed=True,digest=HASH,revision=None):
        item=item or key
        if not self.q("select 1 from items where scope_id=? and item_id=?",(s,item)).fetchone():
            self.put("items",s,item,kind,"art/"+item,item)
        if revision is None and origin!="historical":
            revision=self.q("select coalesce(max(revision_no),0)+1 from versions where scope_id=? and item_id=?",(s,item)).fetchone()[0]
        self.put("versions",s,key,item,key,revision,origin,run,"message:x","asset:"+key if digest else None,digest,"{}","sample",D)
        if sealed:
            self.put("seals",s,key,HASH,D)

    def approve(self,s,key,share=0):
        self.put("reviews",None,s,key,"leader","approve","l",None,"sign",0,"review",D)
        return self.put("reviews",None,s,key,"owner","approve","o","ok",None,share,"accepted",D)

    def withdraw(self,s,key):
        self.put("reviews",None,s,key,"owner","withdraw","o","revoke",None,0,"reset",D)

    def bundle(self,s="cafe",key="b1",skill="skill"):
        for v,kind in [("art","animation"),("test","test"),(skill,"skill"),("proof","report")]:
            if not self.q("select 1 from versions where scope_id=? and version_id=?",(s,v)).fetchone():
                self.version(s,v,kind,origin="run",run="qa" if v=="proof" else "make")
                if v!="proof":
                    self.approve(s,v)
        self.version(s,key,"bundle",item="set",origin="run",run="make",sealed=False)
        for parent,role in [("art","component"),(skill,"skill"),("test","required_test")]:
            self.put("version_links",s,key,parent,role,"fixture")
        self.put("seals",s,key,HASH,D)

    def check(self,key="b1",result="pass"):
        self.put("checks",None,"cafe",key,"test","qa",result,"proof","frame pairs",D)

    def publish(self,key="b1",op="publish"):
        self.put("publications",None,"cafe","set",key,op,"ok","fixture",D)

    def live(self):
        return self.q("select version_id from production_catalog where scope_id='cafe'").fetchall()

    def ready(self,key="b1"):
        self.bundle(key=key)
        self.check(key)
        self.approve("cafe",key)
        self.publish(key)

    def test_integrity(self):
        self.ready()
        self.assertEqual(self.q("pragma foreign_keys").fetchone(),(1,))
        self.assertEqual(self.q("pragma foreign_key_check").fetchall(),[])
        self.assertEqual(self.q("pragma integrity_check").fetchone(),("ok",))
        self.assertEqual(self.live(),[("b1",)])

    def test_source_dedupe_and_many_intents(self):
        self.put("task_prompts","cafe","task","p","approve")
        self.put("task_prompts","cafe","task","ask","follow_up")
        self.assertEqual(self.q("select count(distinct prompt_id) from task_prompts where scope_id='cafe'").fetchone(),(2,))
        with self.assertRaises(sqlite3.IntegrityError):
            self.put("prompts","cafe","new","chat","mp",6,"o","o","t","loc",HASH,None,D,"private")

    def test_scope_isolation(self):
        self.version("other","secret","art")
        with self.assertRaises(sqlite3.IntegrityError):
            self.put("run_inputs","cafe","make","secret","context")
        with self.assertRaises(sqlite3.IntegrityError):
            self.put("version_links","cafe","secret","profile","baseline","wrong project")

    def test_cycles_and_immutable(self):
        for v in ("a","b","c"):
            self.version("cafe",v,"art",sealed=False)
        for child,parent in [("b","a"),("c","b")]:
            self.put("version_links","cafe",child,parent,"derived_from","branch")
        with self.assertRaisesRegex(sqlite3.IntegrityError,"cycle"):
            self.put("version_links","cafe","a","c","derived_from","bad")
        with self.assertRaisesRegex(sqlite3.IntegrityError,"immutable"):
            self.q("update versions set label='overwrite'")

    def test_seal_locks_plan(self):
        self.bundle()
        with self.assertRaisesRegex(sqlite3.IntegrityError,"sealed"):
            self.put("version_links","cafe","b1","profile","component","extra")
        with self.assertRaisesRegex(sqlite3.IntegrityError,"immutable"):
            self.q("delete from version_links")

    def test_no_original_no_approval(self):
        self.version("cafe","missing","animation",origin="historical",sealed=False,digest=None)
        with self.assertRaises(sqlite3.IntegrityError):
            self.put("seals","cafe","missing",HASH,D)
        with self.assertRaises(sqlite3.IntegrityError):
            self.approve("cafe","missing")

    def test_self_review_rejected(self):
        self.version("cafe","mine","art",origin="run",run="sign")
        with self.assertRaisesRegex(sqlite3.IntegrityError,"independent"):
            self.approve("cafe","mine")

    def test_reported_is_not_measured(self):
        self.bundle()
        self.approve("cafe","b1")
        self.put("checks",None,"cafe","b1","test",None,"reported",None,"35 claimed",D)
        with self.assertRaisesRegex(sqlite3.IntegrityError,"eligible"):
            self.publish()
        with self.assertRaises(sqlite3.IntegrityError):
            self.put("checks",None,"cafe","b1","test","qa","pass","art","bad",D)

    def test_approval_scope(self):
        self.bundle()
        self.check()
        self.put("reviews",None,"cafe","b1","leader","approve","l",None,"sign",0,"verified",D)
        with self.assertRaisesRegex(sqlite3.IntegrityError,"eligible"):
            self.publish()
        self.assertEqual(self.live(),[])

    def test_newer_and_rollback(self):
        self.ready()
        self.bundle(key="b2")
        self.assertEqual(self.live(),[("b1",)])
        self.check("b2")
        self.approve("cafe","b2")
        self.assertEqual(self.live(),[("b1",)])
        self.publish("b2")
        self.withdraw("cafe","b2")
        self.assertEqual(self.live(),[])
        self.publish("b1","rollback")
        self.assertEqual(self.live(),[("b1",)])
        self.publish("b1","disable")
        self.assertEqual(self.live(),[])

    def test_test_failure_stops_live(self):
        self.ready()
        self.check(result="fail")
        self.assertEqual(self.live(),[])
        with self.assertRaises(sqlite3.IntegrityError):
            self.put("run_inputs","cafe","make","b1","bundle")

    def test_skill_withdrawn(self):
        self.ready()
        self.withdraw("cafe","skill")
        self.assertEqual(self.live(),[])
        with self.assertRaises(sqlite3.IntegrityError):
            self.put("run_inputs","cafe","make","skill","skill")

    def test_company_adoption_and_revocation(self):
        self.version("org","common","skill")
        rid=self.approve("org","common",1)
        self.version("cafe","copy","skill",origin="adopt",sealed=False)
        self.put("transfers","org","common","cafe","copy","adopt",rid,"pinned",D)
        self.put("seals","cafe","copy",HASH,D)
        self.approve("cafe","copy")
        self.bundle(skill="copy")
        self.check()
        self.approve("cafe","b1")
        self.publish()
        self.assertEqual(self.live(),[("b1",)])
        self.withdraw("org","common")
        self.assertEqual(self.live(),[])

    def test_promotion_needs_new_content_and_review(self):
        self.version("cafe","draft","test")
        rid=self.approve("cafe","draft",1)
        for key,digest in [("verbatim",HASH),("general","b"*64)]:
            self.version("org",key,"test",origin="promote",sealed=False,digest=digest)
        with self.assertRaises(sqlite3.IntegrityError):
            self.put("transfers","cafe","draft","org","verbatim","promote",rid,"bad",D)
        self.put("transfers","cafe","draft","org","general","promote",rid,"sanitized",D)
        self.put("seals","org","general",HASH,D)
        self.assertEqual(self.q("select * from approved_units where scope_id='org'").fetchall(),[])

    def test_termination_preserves_old_runs(self):
        self.version("org","proof","report",origin="run",run="qa")
        self.put("employee_events",None,"org","w","terminated","profile","o","case","proof","revoke",D)
        with self.assertRaisesRegex(sqlite3.IntegrityError,"unavailable"):
            self.runrow("cafe","new","w","build")
        self.assertEqual(self.q("select count(*) from runs where employee_id='w'").fetchone(),(3,))

    def test_delivery_and_reverse_lookup(self):
        self.ready()
        self.version("cafe","msg","reply",origin="run",run="make")
        self.put("deliveries","cafe","d","task","make","msg","preview",D)
        self.put("delivery_items","cafe","d","b1","sample")
        data=self.q("""select r.trigger_id,r.employee_id,d.reply_id
          from delivery_items di join deliveries d using(scope_id,delivery_id)
          join versions v on v.scope_id=di.scope_id and v.version_id=di.version_id
          join runs r on r.scope_id=v.scope_id and r.run_id=v.run_id
          where di.scope_id='cafe' and di.delivery_id='d'""").fetchall()
        self.assertEqual(data,[("p","w","msg")])


    def latest(self,scope="cafe",key="art/turn"):
        script=(ROOT/"schema/queries.sql").read_text(encoding="utf8")
        stmt=re.search(r"-- \[latest_skill\].*?\n([^;]+);",script,re.S).group(1)
        row=self.q(stmt,dict(scope=scope,key=key)).fetchone()
        return row[2] if row else None

    def test_latest_skill_and_production_are_independent(self):
        self.version("cafe","V2.9","skill",item="turn",revision=9)
        self.approve("cafe","V2.9")
        self.bundle(skill="V2.9")
        self.check()
        self.approve("cafe","b1")
        self.publish()
        self.version("cafe","V2.10","skill",item="turn",revision=10)
        self.version("cafe","V2.11","skill",item="turn",revision=11)
        self.assertEqual(self.latest(),"V2.9")
        self.approve("cafe","V2.10")
        self.approve("cafe","V2.9")
        self.assertEqual(self.latest(),"V2.10")
        self.assertEqual(self.live(),[("b1",)])
        self.withdraw("cafe","V2.10")
        self.assertEqual(self.latest(),"V2.9")
        self.withdraw("cafe","V2.9")
        self.assertIsNone(self.latest())
        self.assertEqual(self.live(),[])

    def test_latest_skill_excludes_unknown_order_blocked_and_foreign(self):
        self.version("cafe","legacy","skill",item="turn",origin="historical")
        self.approve("cafe","legacy")
        self.version("other","external","skill",item="turn",revision=100)
        self.approve("other","external")
        self.assertIsNone(self.latest())
        self.bundle()
        self.version("cafe","new","skill",item="turn",revision=2)
        self.approve("cafe","new")
        self.assertEqual(self.latest(),"new")
        self.check(key="new",result="blocked")
        self.assertIsNone(self.latest())
        self.assertIsNone(self.latest(key="art/art"))
        with self.assertRaises(sqlite3.IntegrityError):
            self.version("cafe","duplicate","skill",item="turn",revision=2)

    def test_queries(self):
        self.ready()
        self.put("task_prompts","cafe","task","ask","follow_up")
        self.put("incidents","cafe","I","art","ask",None,None,"source:x","jump",None,D)
        self.put("incident_actions","cafe","I","test","test","adjacent frames")
        params=dict(scope="cafe",key="art/set",prompt="p",version="b1",employee="w",milestone="m")
        script=(ROOT/"schema/queries.sql").read_text(encoding="utf8")
        queries=dict(re.findall(r"-- \[(\w+)\].*?\n([^;]+);",script,re.S))
        self.assertEqual(len(queries),9)
        output={k:self.q(stmt,params).fetchall() for k,stmt in queries.items()}
        self.assertEqual({r[5] for r in output["resolve"]},{"skill","art","test"})
        self.assertEqual({r[0] for r in output["trace"]},{"skill","art","test","b1"})
        self.assertEqual(output["milestone"],[("m",2,0,1,0)])
        self.assertEqual(self.q(queries["incident"],dict(params,version="art")).fetchone()[3],"w")
        self.assertEqual(len(self.q(queries["review"],dict(params,prompt="ok")).fetchall()),4)
        self.assertEqual(output["employee"][0][-1],1)
        self.assertIn("b1",{row[6] for row in output["impact"]})

    def test_block_cross_project_and_unapproved_exchange(self):
        self.version("org","x","skill")
        source=self.approve("org","x")
        self.version("cafe","y","skill",origin="adopt",sealed=False)
        with self.assertRaisesRegex(sqlite3.IntegrityError,"exchange"):
            self.put("transfers","org","x","cafe","y","adopt",source,"no grant",D)
        self.version("other","x","skill")
        other=self.approve("other","x",1)
        with self.assertRaises(sqlite3.IntegrityError):
            self.put("transfers","other","x","cafe","y","adopt",other,"cross",D)
        with self.assertRaises(sqlite3.IntegrityError):
            self.put("seals","cafe","y",HASH,D)

    def test_project_suspension_is_local(self):
        self.put("employee_events",None,"cafe","w","suspended",None,"o","case",None,"p",D)
        with self.assertRaisesRegex(sqlite3.IntegrityError,"unavailable"):
            self.runrow("cafe","local","w","build")
        self.runrow("other","permitted","w","build")

    def test_missing_scope_and_orphan(self):
        with self.assertRaises(sqlite3.IntegrityError):
            self.put("run_inputs","cafe","make","unknown","candidate")
        with self.assertRaises(sqlite3.IntegrityError):
            self.put("task_prompts","cafe","task","missing","request")

    def test_historical_source_and_approval_are_distinct(self):
        self.version("cafe","unknown","animation",origin="historical",sealed=False,digest=None)
        self.put("prompt_refs","cafe","p","unknown","reported_result","session:message")
        self.assertEqual(self.q("select count(*) from approved_units").fetchone(),(0,))


if __name__ == "__main__":
    unittest.main(verbosity=2)
