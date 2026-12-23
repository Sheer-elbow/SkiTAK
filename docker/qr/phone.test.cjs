const assert=require('node:assert/strict'),vm=require('node:vm');

const source=require('node:fs').readFileSync(
  require('node:path').join(__dirname,'../../dashboard/public/phone.html'),'utf8'
).split('<script>')[1].split('</script>')[0];

async function run(hash='',used=0){
let nodes={},clipboard='',record=used?{total_uses:used,sub:'Alpha'}:null,posts=0,requests=0;

let ctx={URL,atob,
Option:function(n,v){this.value=v},document:{cookie:'XSRF-TOKEN=abc',getElementById:id=>nodes[id]??={hidden:true,add(x){this.options??=[];
this.options.push(x)},removeAttribute(k){delete this[k]}}},
 navigator:{clipboard:{writeText:s=>clipboard=s}},
 window:{addEventListener(){}},
 location:{hash,protocol:'https:',hostname:'example.org',pathname:'/phone.html',origin:'https://example.org'},
 history:{replaceState(){ctx.location.hash=''}},setTimeout:()=>1,clearTimeout(){},
 fetch:async (path,opt)=>{
requests++;

let json;

if(path==='/api/users/all') json=['Alpha','administrator','inactive','other'].map(username=>({username,active:username!=='inactive',roles:[{name:username==='other'?'administrator':'user'}]}))
else if(opt.method==='POST'){
posts++;
assert.equal(opt.headers['X-XSRF-TOKEN'],'abc')
let body=JSON.parse(opt.body);
assert.equal(body.max,used+1)
let data={...body,aud:'OpenTAKServer',sub:'Alpha'}
record={...data,success:true,total_uses:used,qr_string:'tak://com.atakmap.app/enroll?host=example.org:8089&username=Alpha&token=mock.'+Buffer.from(JSON.stringify(data)).toString('base64url')+'.demo'}
}
json??=record;
return {status:json?200:404,ok:!!json,json:()=>json}
}};

await vm.runInNewContext(source,ctx);

if(hash){assert.equal(requests,0);
assert.equal(ctx.location.hash,'');
return nodes}
assert.equal(nodes.account.options.length,2);
nodes.account.value='Alpha';
nodes.account.onchange();
await nodes.issue.onclick();
assert.equal(posts,1);
assert.equal(nodes.send.hidden,false);
await nodes.send.onclick();
return clipboard.slice(clipboard.indexOf('#'))
}
(async()=>{for(let used of [0,2]){let hash=await run('',used),nodes=await run(hash);
assert.equal(nodes.name.textContent,'Alpha');
assert.equal(nodes.copy.hidden,false);
for(let bad of ['#bad',hash.replace('example.org','wrong.org'),hash.replace('Alpha','administrator')])assert.equal((await run(bad)).title.textContent,'Setup unavailable')}console.log('Passed: role filtering, CSRF, new and repeat invites, no recipient requests, malformed links, wrong host and mismatched username')})().catch(e=>{console.error(e);process.exitCode=1})