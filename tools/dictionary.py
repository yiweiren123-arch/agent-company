"""Generate the field dictionary and local inspector from the executable contract."""
import argparse
import collections
import html
import json
import re
import sqlite3
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sql = (ROOT / "schema/company.sql").read_text(encoding="utf8")
lance = json.loads((ROOT / "schema/lance.json").read_text(encoding="utf8"))
db = sqlite3.connect(":memory:")
db.executescript(sql)
assert not db.execute("PRAGMA foreign_key_check").fetchall()
names = {t for t, in db.execute("select name from sqlite_master where type='table' and name not like 'sqlite_%'")}
spec = {}
for group, name, desc, body in re.findall(r"-- @ (.+?) \| (\w+) \| ([^\n]+)\nCREATE TABLE \w+ \(\n([\s\S]*?)\n\) STRICT;", sql):
    meta = dict(re.findall(r"^  (\w+) .+? -- (.+)$",body,re.M))
    rows, targets = [], collections.defaultdict(list)
    for _,col,typ,required,default,pk in db.execute('pragma table_info('+name+')'):
        flags = ('PK'+str(pk)) if pk else ('必填' if required else '可空')
        if default is not None:
            flags += ' / 默认 '+default
        rows.append([col,typ,flags,meta[col]])
    for fid,pos,target,col,dest,*_ in db.execute('pragma foreign_key_list('+name+')'):
        if dest is None:
            dest=sorted((r[5],r[1]) for r in db.execute('pragma table_info('+target+')') if r[5])[pos][1]
        targets[(fid,target)].append((col,dest))
    links = [(t,', '.join(v[0] for v in values),', '.join(v[1] for v in values)) for (_,t),values in reversed(list(targets.items()))]
    uniques=[]
    for index in db.execute("pragma index_list("+name+")"):
        if index[3]=="u":
            uniques.append(', '.join(r[2] for r in db.execute('pragma index_info('+index[1]+')')))
    spec[name] = dict(group=group,desc=desc.strip(),rows=rows,links=links,unique=uniques,sql=db.execute("select sql from sqlite_master where name=?",(name,)).fetchone()[0])
assert set(spec)==names
for name,p in lance["projections"].items():
    cols = {**lance["common"],**p['columns']}
    assert set(p['key'])<=cols.keys()
    rows = [[k,t.rstrip('?'),'键' if k in p["key"] else ('可空' if t.endswith('?') else '必填'),d] for k,(t,d) in cols.items()]
    spec['lance_'+name]=dict(group="Lance",desc=p['desc'],rows=rows,links=[],unique=[],src=p['source'],acl=p['audience'])
groups=["边界","需求","执行","成果","验收","发布","Lance"]
views = dict(current_reviews="每件成果两条审批线各自最后一次裁决。",current_checks="每个对象和用例的最近实测，排除 reported。",current_employees="按员工和空间取得最近一次任用。",version_info="将逻辑对象的类型、键和标题补入具体版本。",local_pass="已封存、双方批准、无阻塞且所声明用例已通过。没有声明用例的普通对象仍可审核。",approved_units="排除组合，另检查采用的公司来源仍有授权。",eligible_bundles="所有成员有效、至少有产物、Skill、测试各一项的组合。",current_publications="每个发布键的最后一次指针事件，保留停用状态。",production_catalog="当前已发布、仍有资格、未停用的精确版本。")
assert set(views)=={r[0] for r in db.execute("SELECT name FROM sqlite_master WHERE type='view'")}
def dictionary():
    lines=['# 数据字典 · RFC 0001','',f'{len(names)} 张 SQLite 业务表，{sum(len(v["links"]) for v in spec.values())} 组外键，{len(views)} 个视图，{len(lance["projections"])} 张 Lance 投影。由 [DDL](../schema/company.sql) 与 [投影契约](../schema/lance.json) 生成。','',
           'PK 后的数字表示复合主键顺序。时间以 UTC 保存。每一条关系都列出完整列组，包含空间键。枚举、约束和触发器以 DDL 为准。','']
    for g in groups:
        lines += ['**'+g+'**　'+' · '.join(f'[{k}](#{k})' for k,v in spec.items() if v["group"]==g),'']
    for g in groups:
        lines+=['## '+g,'']
        for k, v in spec.items():
            if v["group"]!=g: continue
            lines += ['### '+k,'', v['desc'],'']
            if 'src' in v:
                lines+=['来源　'+v['src'],'','可见范围　'+v['acl'],'']
            lines+=['| 字段 | 类型 | 约束 | 语义 |','|---|---|---|---|']
            for col,ty,flags,d in v["rows"]:
                lines.append(f'| {chr(96)}{col}{chr(96)} | {chr(96)}{ty}{chr(96)} | {flags} | {d} |')
            lines+=['']
            for u in v['unique']: lines+=['- 唯一组合　('+u+')']
            for t,a,b in v['links']: lines+=['- ('+a+') → ['+t+'](#'+t+') ('+b+')']
            if v['links'] or v['unique']: lines+=['']
    lines+=['## SQL 视图','']+['- **'+k+'**　'+v for k,v in views.items()]
    return '\n'.join(lines)+'\n'

def browser():
    template=(ROOT/'tools/inspector.tpl').read_text(encoding='utf8')
    def esc(s):
        return html.escape(s,quote=True)
    blocks=[]; index=[]
    for group in groups:
        index.append('<h3>'+group+'</h3>')
        for name,t in spec.items():
            if t['group']!=group:continue
            index.append(f'<a href="#{name}">{name}</a>')
            b=[f'<article id="{name}"><small>{group}　/　'+('Lance' if group=='Lance' else 'SQLite')+'</small>',f'<h2>{name}</h2><p>{esc(t["desc"])}</p>']
            if 'acl' in t:
                b+=['<p>来源　'+esc(t['src'])+'</p><p>可见范围　'+esc(t['acl'])+'</p>']
            b+=['<table><thead><tr><th>字段</th><th>类型</th><th>约束</th><th>语义</th></tr></thead><tbody>']
            for r in t["rows"]:
                b.append('<tr>'+''.join('<td>'+esc(c)+'</td>' for c in r)+'</tr>')
            b+=['</tbody></table>']
            if t['unique']: b+=['<p>另有唯一约束　'+esc('　/　'.join(t['unique']))+'</p>']
            if t['links']: b+=['<h3>引用上游</h3>']+[f'<a class="edge" href="#{dest}">({a}) → {dest} ({d})</a>' for dest,a,d in t['links']]
            back=[f'<a class="edge" href="#{key}">{key} ({a}) → ({b1})</a>' for key,obj in spec.items() for dest,a,b1 in obj['links'] if dest==name]
            if back: b+=['<h3>被哪些表引用</h3>']+back
            if 'sql' in t: b+=['<details><summary>展开建表语句与枚举</summary><pre>'+esc(t['sql'])+'</pre></details>']
            blocks.append(''.join(b)+'</article>')
    return template.replace('<!--INDEX-->', ''.join(index)).replace('<!--BLOCKS-->','\n'.join(blocks))

if __name__=="__main__":
    check=argparse.ArgumentParser()
    check.add_argument("--check",action="store_true")
    check=check.parse_args().check
    for filename,content in [('docs/dictionary.md',dictionary()), ('review.html',browser())]:
        out=ROOT/filename
        if check:
            assert out.read_text(encoding="utf8")==content,filename+' needs regeneration'
        else:
            out.parent.mkdir(exist_ok=True)
            out.write_text(content,encoding="utf8",newline='\n')
    print(f"{len(names)} tables / {sum(len(x['links']) for x in spec.values())} FKs / {len(views)} views / {len(spec)-len(names)} projections")
