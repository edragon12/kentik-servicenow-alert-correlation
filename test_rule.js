const fs=require('fs'),assert=require('assert');const src=fs.readFileSync(__dirname+'/correlation_rule.js','utf8').trim().replace(/;$/,'');
let db;// Like ServiceNow: getValue('type') is an ID, only the display value is the name.
const rec=a=>({type:{getDisplayValue:()=>a.type},getValue:k=>k=='additional_info'?JSON.stringify(a.info):k=='type'?'id-'+a.type.length:a[k],getUniqueValue:()=>a.id});
class GlideDateTime{addSeconds(){}}
class GlideRecord{constructor(){this.i=-1;this.x=null}addQuery(f,o,v){if(f=='sys_id')this.x=v}query(){this.r=db.filter(a=>a.id!=this.x)}next(){return ++this.i<this.r.length}get type(){return rec(this.r[this.i]).type}getValue(k){return rec(this.r[this.i]).getValue(k)}getUniqueValue(){return this.r[this.i].id}}
const run=a=>JSON.parse(new Function('currentAlert','GlideRecord','GlideDateTime','return '+src)(rec(a),GlideRecord,GlideDateTime));
const A=(id,tier,type='Are you Down',headend='sw')=>({id,type,info:{headend,tier}});
const s=A('sw','core'),e=A('er','dist'),m=A('ap','dist');
for(const o of [[s,e,m],[s,m,e],[e,s,m],[m,s,e],[e,m,s],[m,e,s]]){db=[];const parent={};for(const a of o){db.push(a);const r=run(a);for(const c of r.SECONDARY||[])parent[c]=r.PRIMARY[0]}assert.deepEqual(parent,{er:'sw',ap:'sw'})}
db=[A('traf','core','High Traffic'),m];assert.deepEqual(run(m),{});assert.deepEqual(run(db[0]),{});
db=[m];assert.deepEqual(run(m),{});
db=[A('o','core','Are you Down','other'),m];assert.deepEqual(run(m),{});
db=[s,A('t2','dist','High Traffic')];assert.deepEqual(run(s),{});
console.log('all pass');
