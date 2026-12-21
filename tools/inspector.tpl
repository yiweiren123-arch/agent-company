<!doctype html>
<html lang="zh-CN"><head>
<meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<title>Agent Company · 架构与数据字典</title>
<style>
*{box-sizing:border-box}html{scroll-padding-top:22px}body{margin:0;background:#f7f7f2;color:#1b302b;font:15px/1.75 system-ui,"Microsoft YaHei",sans-serif}
main{max-width:1240px;padding:0 clamp(16px,4vw,56px) 60px;margin:auto}
header{display:flex;align-items:center;gap:16px;padding:24px 0;border-bottom:1px solid #cdd6cc}
header b{letter-spacing:1.5px;font:600 16px ui-monospace,monospace}header small{margin-left:auto}
h1,h2,h3,p{margin:0 0 10px}h1{font-size:clamp(26px,4vw,40px);letter-spacing:-.04em;line-height:1.35}
h2{font-size:24px;line-height:1.5;overflow-wrap:anywhere}h3{font-size:14px;margin:18px 0 5px}
small,.k{color:#34645b;font-size:12px;letter-spacing:.05em}a{color:#006755;text-underline-offset:4px}
.intro{padding:34px 0 18px}.intro p{max-width:780px;color:#456259}
.links{display:flex;flex-wrap:wrap;gap:6px 22px;font-size:14px}.lane{display:grid;grid-template-columns:1fr 1fr 1fr;gap:10px}
.lane section{border-top:3px solid #167664;padding:14px;background:#e7efea}.lane section:nth-child(2){background:#f3eadb;border-color:#95692e}.lane section:nth-child(3){background:#e7ecf5;border-color:#476799}
.lane a{display:inline-block;font-size:14px;font-weight:560}.lane b{display:block;font-size:16px;margin-bottom:4px}
.lane p{font-size:14px;margin:8px 0 0}.info{font-size:14px;margin:18px 0 25px}
.layout{display:grid;grid-template-columns:235px minmax(0,1fr);gap:24px;align-items:start}
nav{position:sticky;top:10px;max-height:calc(100vh - 22px);overflow:auto;padding-right:10px}
#navlinks a{display:block;text-decoration:none;padding:3px 8px;font:14px/1.65 ui-monospace,monospace;border-radius:4px}
#navlinks a:hover,#navlinks a.on{background:#dce9e1;color:#17423a}
#navlinks h3{margin:12px 0 2px;color:#51695f}
input{padding:10px;width:100%;border-radius:6px;border:1px solid #b0bfb7;font-size:15px;background:white}
article{background:white;border:1px solid #d6ded6;border-radius:9px;padding:clamp(14px,2.5vw,28px);margin-bottom:14px}
article:target{border-color:#167664}article h2{font-family:ui-monospace,monospace}
table{table-layout:fixed;width:100%;border-collapse:collapse;font-size:14px;margin:16px 0}
th,td{padding:8px 6px;text-align:left;overflow-wrap:anywhere;vertical-align:top;border-bottom:1px solid #e3e8e4}
th{background:#eef2ee;font-size:13px;color:#435d54}td:first-child{font-family:ui-monospace,monospace}
th:first-child{width:24%}th:nth-child(2){width:16%}th:nth-child(3){width:15%}
.edge{display:block;font:13px/1.6 ui-monospace,monospace;padding:4px 0;overflow-wrap:anywhere}
details{margin-top:16px}summary{cursor:pointer;color:#42594f;font-size:14px}pre{white-space:pre-wrap;overflow-wrap:anywhere;background:#f4f7f5;font-size:13px;padding:12px}
[hidden]{display:none!important}#empty{padding:12px;color:#80521c}
@media(max-width:760px){.lane,.layout{grid-template-columns:1fr}nav{position:static;max-height:none}#navlinks{max-height:195px;overflow:auto}th,td{font-size:12px;padding:6px 3px}header{flex-wrap:wrap}article{padding:12px}.edge{font-size:12px}}
</style>
</head><body><main>
<header><b>AGENT COMPANY</b><small>RFC 0001　/　评审草案</small></header>
<section class="intro"><h1>一次交付，怎样追溯到最初的要求？</h1>
<p>公司沉淀方法，项目保留自己的事实。猫咖是第一个接入案例。下面是表结构和关联方式，未导入任何项目数据。</p>
<div class="links"><a href="README.md">设计摘要</a><a href="docs/architecture.md">公司与项目边界</a><a href="docs/lineage.md">验收与血缘图</a><a href="docs/cafe.md">猫咖案例</a><a href="schema/company.sql">SQLite 契约</a></div></section>
<div class="lane">
<section><b>01　Owner 追溯结果</b><a href="#prompts">Prompt</a> → <a href="#task_prompts">意图</a> → <a href="#runs">执行</a> → <a href="#deliveries">交付</a><p>同一条“通过，接着做动画”可以触发两种不同的动作。</p></section>
<section><b>02　Leader 追查漏检</b><a href="#incidents">缺陷</a> → <a href="#incident_actions">处置</a> → <a href="#checks">实测</a> → <a href="#reviews">裁决</a><p>从相邻帧跳变查到失败样本、谁做了审核和新增的测试。</p></section>
<section><b>03　新 Agent 选择基准</b><a href="#publications">指针</a> → <a href="#version_links">依赖</a> → <a href="#versions">版本</a> → <a href="#run_inputs">使用</a><p>核实依赖后只拿到生效组合。上游撤回时停止推荐。</p></section>
</div>
<p class="info">27 张业务表 · 6 张 Lance 投影　　点击表名或外键跳转。PK 数字表示复合主键顺序。</p>
<div class="layout"><nav><input type="search" id="q" aria-label="查询表和字段" placeholder="查表名、字段或中文含义"><div id="navlinks"><!--INDEX--></div></nav>
<div><div id="empty" hidden>没有匹配项，请试试「审批」或「version_id」。</div><!--BLOCKS--></div></div>
</main>
<script>
const q=document.querySelector('#q'), rows=[...document.querySelectorAll('article')], links=[...document.querySelectorAll('#navlinks a')]
function filter(){
 const value=q.value.trim().toLowerCase()
 let count=0
 rows.forEach((r,i)=>{
  const fields=[r.id,r.querySelector('p').textContent,r.querySelector('table').textContent]
  const show=fields.join(' ').toLowerCase().includes(value)
  r.hidden=links[i].hidden=!show
  if(show)count++
 })
 document.querySelector('#empty').hidden=count>0
}
function highlight(){links.forEach(a=>a.classList.toggle('on',a.hash===location.hash))}
document.addEventListener('click', e=>{const a=e.target.closest('a[href^="#"]');if(a&&q.value){q.value='';filter()}})
q.addEventListener('input',filter)
window.addEventListener('hashchange',()=>{if(q.value){q.value='';filter()}highlight()})
highlight()
</script></body></html>
