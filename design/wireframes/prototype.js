'use strict';
/* Offline signer prototype. Synthetic data only; no storage, no network. */
const $=s=>document.querySelector(s);
const esc=s=>String(s).replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));

/* ───────── Fixtures ───────── */
const F={
to:'utest1qz8f5k3w9mx2d7ry4n6hj0pc3tvs8ale5ug2wk9q7xd4mf6ny3rz0jh8tc5pv2sk7ew9lq4ud6xg3ma8fn5hr0yz2tc7wj4ks9pd6vq3ex8lu5ng0my2fa7rh4zt9cw6jk3ds8qv5pe0lx',
own:'utest1h4k9mz2qx7w3f8dn5r0ty6pj1cv9ae4lu7gs2wk8qm3xd5nf0hy6rz9tc4jp7vs2ke8wl3qu5dg0xm6af9nh2ry7zt4cw1jk8ds3qv6pe9lx0ug5mf2ha',
tex:'textest1r8dq3m6zv9k2xw5fh7ny0tc4js8pl3ua6gkz2',
eph:'tmJ7wXq2Rk9VbN4sLd8Hc3Fy6Tp1Ge5Ua',
txid:'7c3e9a1f5b2d84c60e7f19a3b5d2c8e4f6a0b9d1c3e5f7a92b4d6e8f0a1c3e5d'};
const M1='Invoice 2026-118 — thanks!',M2='Pay invoice ‮8102‬ today';
const HEX=Array.from({length:512},(_,i)=>['f5','01','2a'][i]||'00').join(' ');
const bytes=s=>new TextEncoder().encode(s).length;
const PAYMENTS=[
{id:'1',amount:20000000,fee:10000,change:4990000,actions:2,to:F.to,memo:M1},
{id:'2',amount:35000000,fee:15000,change:4985000,actions:3,to:F.to.replace('qz8f','d7ry'),memo:M2},
{id:'3',amount:10000000,fee:10000,change:1990000,actions:2,to:F.to.replace('qz8f','m6hj'),memo:'Invoice 2026-120'}
];
const batchAmount=PAYMENTS.reduce((sum,p)=>sum+p.amount,0);
const batchFee=PAYMENTS.reduce((sum,p)=>sum+p.fee,0);

/* ───────── Icons (24px grid, round 1.75 stroke) ───────── */
const IC={
back:'<path d="M15 5l-7 7 7 7"/>',close:'<path d="M6 6l12 12M18 6 6 18"/>',chev:'<path d="M9.5 6l6 6-6 6"/>',
home:'<path class="fillable" d="M4.5 10.2 12 4l7.5 6.2V19a1 1 0 0 1-1 1H15v-5.5H9V20H5.5a1 1 0 0 1-1-1z"/>',
shield:'<path class="fillable" d="M12 3.5 5 6.2v5.3c0 4.3 2.9 7.6 7 9 4.1-1.4 7-4.7 7-9V6.2z"/>',
sliders:'<path d="M4 7h9M17 7h3M4 17h3M11 17h9"/><circle class="fillable" cx="15" cy="7" r="2"/><circle class="fillable" cx="9" cy="17" r="2"/>',
qr:'<rect x="4" y="4" width="6" height="6" rx="1.2"/><rect x="14" y="4" width="6" height="6" rx="1.2"/><rect x="4" y="14" width="6" height="6" rx="1.2"/><path d="M14 14h2.5v2.5H14zM17.5 17.5H20V20h-2.5zM14 20h1M20 14v1"/>',
scan:'<path d="M4 9V6.5A2.5 2.5 0 0 1 6.5 4H9M15 4h2.5A2.5 2.5 0 0 1 20 6.5V9M20 15v2.5a2.5 2.5 0 0 1-2.5 2.5H15M9 20H6.5A2.5 2.5 0 0 1 4 17.5V15"/>',
check:'<path d="M5 12.5l4.5 4.5L19 7.5"/>',
checkc:'<circle cx="12" cy="12" r="8.5"/><path d="M8.2 12.2l2.6 2.6 5-5.2"/>',
circle:'<circle cx="12" cy="12" r="8.5" stroke-dasharray="2.5 2.6"/>',
alert:'<path d="M10.3 4.6 3.2 17.3A2 2 0 0 0 5 20.2h14a2 2 0 0 0 1.8-2.9L13.7 4.6a2 2 0 0 0-3.4 0z"/><path d="M12 9.5v4.2M12 16.8v.1"/>',
stop:'<path d="M8.6 3.5h6.8l5.1 5.1v6.8l-5.1 5.1H8.6l-5.1-5.1V8.6z"/><path d="M12 8v4.8M12 15.9v.1"/>',
info:'<circle cx="12" cy="12" r="8.5"/><path d="M12 11v5M12 8v.1"/>',
lock:'<rect x="5" y="10.5" width="14" height="9.5" rx="2.2"/><path d="M8.5 10.5V8a3.5 3.5 0 0 1 7 0v2.5M12 14.5v2"/>',
key:'<circle cx="8" cy="15.5" r="3.5"/><path d="M10.5 13 19 4.5M16 7.5l2.5 2.5M13.5 10l2 2"/>',
eye:'<path d="M2.8 12S6.2 5.8 12 5.8 21.2 12 21.2 12 17.8 18.2 12 18.2 2.8 12 2.8 12z"/><circle cx="12" cy="12" r="2.8"/>',
addr:'<path d="M4 7h16M4 12h9M4 17h6"/><path d="M14.5 16.5l2.2 2.2 3.8-4.2"/>',
camera:'<path d="M4 8.5A1.5 1.5 0 0 1 5.5 7h2l1.5-2h6l1.5 2h2A1.5 1.5 0 0 1 20 8.5v9a1.5 1.5 0 0 1-1.5 1.5h-13A1.5 1.5 0 0 1 4 17.5z"/><circle cx="12" cy="12.8" r="3.3"/>',
memo:'<path d="M6.5 3.5h7.5l4 4v12a1 1 0 0 1-1 1H6.5a1 1 0 0 1-1-1v-15a1 1 0 0 1 1-1z"/><path d="M13.5 3.5v4.5H18M9 13h6M9 16.5h4"/>',
update:'<path d="M12 4v10.5M7.5 10 12 14.5 16.5 10M5 19.5h14"/>',
trash:'<path d="M4.5 7h15M9.5 7V4.8h5V7M6.5 7l.9 12.2a1 1 0 0 0 1 .9h7.2a1 1 0 0 0 1-.9L17.5 7"/>',
device:'<rect x="7" y="3" width="10" height="18" rx="2.2"/><path d="M11 17.8h2"/>',
list:'<path d="M10 7h10M10 12h10M10 17h10"/><path d="M4 7l1.2 1.2L7.5 6M4 12l1.2 1.2L7.5 11M4 17l1.2 1.2L7.5 16"/>',
down:'<path d="M12 5v14M6.5 13.5 12 19l5.5-5.5"/>',
right:'<path d="M5 12h14M13.5 6.5 19 12l-5.5 5.5"/>',
swap:'<path d="M5 9h13.5M15 5.5 18.5 9 15 12.5M19 15H5.5M9 11.5 5.5 15 9 18.5"/>',
fp:'<path d="M7.5 18.5c1-1.8 1.5-3.8 1.5-6.5a3 3 0 0 1 6 0c0 1.2-.1 2.4-.3 3.5M12 12c0 3-.6 5.6-2 8M6 15.2c.3-1 .5-2.1.5-3.2a5.5 5.5 0 0 1 9.6-3.6M18 11c.1.8.1 1.6 0 2.5M14.6 17.8c-.3.9-.7 1.7-1.1 2.4"/>',
moon:'<path d="M19.5 14.5A7.5 7.5 0 0 1 9.5 4.5a7.5 7.5 0 1 0 10 10z"/>',
sun:'<circle cx="12" cy="12" r="3.8"/><path d="M12 3v1.8M12 19.2V21M3 12h1.8M19.2 12H21M5.6 5.6l1.3 1.3M17.1 17.1l1.3 1.3M5.6 18.4l1.3-1.3M17.1 6.9l1.3-1.3"/>',
panel:'<rect x="3.5" y="4.5" width="17" height="15" rx="2.5"/><path d="M14.5 4.5v15"/>',
clock:'<circle cx="12" cy="12" r="8.5"/><path d="M12 7.5V12l3 2"/>',
wallet:'<path d="M4.5 7.5A2.5 2.5 0 0 1 7 5h10.5v3"/><rect x="4.5" y="8" width="15" height="11" rx="2.2"/><path d="M15.5 13.5h1"/>',
};
const ic=(n,c='')=>`<svg class="ic ${c}" viewBox="0 0 24 24" aria-hidden="true">${IC[n]}</svg>`;

/* ───────── Signet ring: engraved edge, face, accent arc ───────── */
const TICKS=(()=>{let s='';for(let i=0;i<72;i++){const a=i*5*Math.PI/180,mj=i%6===0,r1=mj?50.5:52,r2=55;s+=`<line class="tick${mj?' major':''}" x1="${(60+r1*Math.sin(a)).toFixed(2)}" y1="${(60-r1*Math.cos(a)).toFixed(2)}" x2="${(60+r2*Math.sin(a)).toFixed(2)}" y2="${(60-r2*Math.cos(a)).toFixed(2)}"/>`;}return s;})();
const arc=(r,a0,a1)=>{const p=a=>[(60+r*Math.sin(a*Math.PI/180)).toFixed(2),(60-r*Math.cos(a*Math.PI/180)).toFixed(2)];const[x0,y0]=p(a0),[x1,y1]=p(a1);return `<path class="arc" d="M${x0} ${y0}A${r} ${r} 0 ${a1-a0>180?1:0} 1 ${x1} ${y1}"/>`;};
const GLYPH={
scan:'<g class="glyph" transform="translate(42 42) scale(1.5)"><path d="M4 9V6.5A2.5 2.5 0 0 1 6.5 4H9M15 4h2.5A2.5 2.5 0 0 1 20 6.5V9M20 15v2.5a2.5 2.5 0 0 1-2.5 2.5H15M9 20H6.5A2.5 2.5 0 0 1 4 17.5V15"/><path d="M8.5 12h7" opacity=".9"/></g>',
seal:'<g class="glyph"><circle cx="60" cy="60" r="18" class="engr"/><path d="M51 60.5l6 6 12-13" stroke-width="2.6"/></g>',
lock:'<g class="glyph" transform="translate(45 45) scale(1.25)"><rect x="5" y="10.5" width="14" height="9.5" rx="2.2"/><path d="M8.5 10.5V8a3.5 3.5 0 0 1 7 0v2.5"/></g>',
mark:'<g class="glyph"><path d="M56 45 45 56M64 45 75 56M75 64 64 75M56 75 45 64" class="engr in"/><path d="M60 50 70 60 60 70 50 60Z" stroke-width="1.6"/><path d="M60 56 64 60 60 64 56 60Z" stroke-width="1.2"/></g>',
none:''};
const RING=(g='mark',{solid=false,cls='',accent=[-38,38]}={})=>`<svg class="ring ${cls}" viewBox="0 0 120 120" aria-hidden="true"><g class="ticks">${TICKS}</g><circle class="band" cx="60" cy="60" r="57.5"/>${accent==='full'?'<circle class="arc" cx="60" cy="60" r="57.5"/>':accent?arc(57.5,accent[0],accent[1]):''}<circle class="face${solid?' solid':''}" cx="60" cy="60" r="44"/><circle class="engr" cx="60" cy="60" r="40.5"/>${GLYPH[g]}</svg>`;

/* ───────── Formatting ───────── */
const zparts=z=>{const s=String(z).padStart(9,'0');let f=s.slice(-8).replace(/0+$/,'');if(f.length<4)f=f.padEnd(4,'0');return [Number(s.slice(0,-8)).toLocaleString('en-US')+'.'+f,'ZEC'];};
const Z=z=>`<span class="num">${zparts(z).join(' ')}</span>`;
const ZZ=z=>`<span class="num">${z.toLocaleString('en-US')} zats</span>`;
const AMT=(z,k='')=>{const[n,u]=zparts(z);return `<p class="amt ${k}"><span class="amt-n">${n}</span><span class="amt-u">${u}</span></p>`;};
const A=a=>{const m=a.match(/^((?:u|utest|textest|tex)1)(.+)$/),[h,b]=m?[m[1],m[2]]:['',a];return `<span class="addr">${h?`<span class="hrp">${h}</span> `:''}${b.match(/.{1,4}/g).join(' ')}</span>`;};
const memo=s=>esc(s).replace(/[\u0000-\u001F\u007F‎‏؜‪-‮⁦-⁩]/g,c=>`<mark class="ctlch">U+${c.codePointAt(0).toString(16).toUpperCase().padStart(4,'0')}</mark>`);

/* ───────── Components ───────── */
const P=(t,k='')=>`<p${k?` class="${k}"`:''}>${t}</p>`;
const B=(t,g,k='')=>`<button type="button" class="btn ${k}" data-go="${g}">${t}</button>`;
const MK=(t,m,k='')=>`<button type="button" class="btn ${k}" data-mock="${esc(m)}">${t}</button>`;
const KIC={ok:'checkc',warn:'alert',bad:'stop',info:'info'};
const N=(k,l,t)=>`<div class="notice ${k}">${ic(KIC[k])}<p><strong>${l}</strong> ${t}</p></div>`;
/* Detail list: [label, value, opts] where opts: 'stack' | 'total' */
const R=r=>`<dl class="kv">${r.map(([d,v,o=''])=>`<div class="${o}"><dt>${d}</dt><dd>${v}</dd></div>`).join('')}</dl>`;
const G=(h,body,head)=>`<section class="sect">${head?`<h3 class="sect-h">${head}</h3>`:''}<div class="group">${h}${body||''}</div></section>`;
const ROW=({go,mock,icon,t,d,v,danger})=>`<button type="button" class="row${danger?' danger':''}" ${go?`data-go="${go}"`:`data-mock="${esc(mock)}"`}>${icon?`<span class="lead">${ic(icon)}</span>`:''}<span class="txt"><span class="t">${t}</span>${d?`<span class="d">${d}</span>`:''}</span>${v?`<span class="v">${v}</span>`:''}${ic('chev','chev')}</button>`;
const LIST=(rows,head)=>`<section class="sect">${head?`<h3 class="sect-h">${head}</h3>`:''}<div class="group">${rows.map(ROW).join('')}</div></section>`;
const ADDR=(label,a,tag='')=>`<div class="addrbox"><div class="addrbox-h"><span>${label}</span>${tag?`<span class="tag">${tag}</span>`:''}</div>${A(a)}</div>`;
const STATUS=(k,t,txt,extra='',i='')=>`<div class="status-s"><span class="badge ${k}">${ic(i||{ok:'check',warn:'alert',bad:'stop',info:'info'}[k])}</span><h3 class="ttl">${t}</h3>${txt?`<p class="lede">${txt}</p>`:''}${extra}</div>`;
const ASIDE=(t,i='info')=>`<div class="aside">${ic(i)}<p>${t}</p></div>`;
const VER=t=>`<span class="sub verified">${ic('check')}${t}</span>`;
const QR=(t,cap)=>`<div class="qr" role="img" aria-label="Placeholder, not a QR code: ${t}"><span>Not a QR code<small>${cap||t}</small></span></div>`;
const HANDOFF=(icon,t,sub,items)=>`<div class="handoff"><div class="handoff-h"><span class="lead">${ic(icon)}</span><div><strong>${t}</strong><span>${sub}</span></div></div><ul>${items.map(([i,x])=>`<li>${ic(i)}<span>${x}</span></li>`).join('')}</ul></div>`;
const NOPART='No signed response was exported. Any in-memory partial result is discarded.';
const EXP='Set in the request. This phone can’t see the current block height.';
const CK=['OS updates are installed','Wi‑Fi, mobile data, Bluetooth and NFC are off','This phone will be used only as a signer','No one else can see this screen'];
const PRO={sb:['Your key is protected by StrongBox, a separate security chip.','Android StrongBox','Measured on this phone'],tee:['Your key is protected by the phone’s secure processing area (TEE).','Android TEE','Measured on this phone'],ios:['Your key stays on this iPhone and needs your passcode.','iOS Keychain','This device only · passcode required']};
const NAT={create:['Write down your recovery words','On the protected screen you’ll see 24 words. Write them on paper, in order.',[['eye','Screenshots, recording and app-switcher previews are blocked or covered where the OS allows.'],['close','There is no copy button.']]],restore:['Enter your recovery words','You’ll type your words on a protected keyboard.',[['lock','Third-party keyboards, autofill, suggestions and clipboard are off where the OS allows.'],['eye','Make sure no one can see your screen.']]],view:['View your recovery words','After your screen lock, your words appear on the protected screen.',[['eye','Make sure no one can see your screen.'],['lock','The words hide when you leave the app.']]]};
const texCo='<p><strong>After Vizor scans both signed steps:</strong></p><ul><li>Vizor checks both signatures and finalizes both transactions before anything is sent. Cancelling before this has no chain effect.</li><li>Vizor sends step 1, then step 2.</li><li>If submission of step 1 is unknown, Vizor must reconcile whether it was accepted before continuing or paying again.</li><li>If step 1 is accepted and step 2 fails or is unknown, the payment is incomplete. In this example, 1.0001 ZEC may be at a temporary address in your wallet. Don’t pay again.</li><li>No verified automatic resume exists. Only Vizor reconciles chain state. This box is proposed guidance, not a quote of current UI copy.</li></ul>';
const E1={session:['This request’s session ended','Show the request again in Vizor and scan it.','clock'],acct:['This request is for a different account','It doesn’t spend from Account 0 on this phone. In Vizor, check which wallet created it.','wallet'],net:['This request is for mainnet','This signer is set up for testnet. Create the payment in a testnet wallet in Vizor.','swap'],pool:['This signer can’t sign these funds','The request uses a transaction or pool that this build doesn’t support. Use a compatible wallet in Vizor.','stop'],plan:['The 2 steps don’t match','Step 2 doesn’t spend the output step 1 creates, or the steps disagree on account, network or amount. Create the payment again in Vizor.','stop'],conflict:['Transactions in this batch conflict','Two transactions try to spend the same funds, or disagree on account or network. Create a new batch in Vizor.','stop'],bad:['This request can’t be read','It’s damaged or incomplete. Show it again in Vizor and scan it.','stop'],sig:['The final check failed','After unlock, this phone checked the request again and it didn’t match. The result was discarded. Create a new request in Vizor.','stop']};
const CMP={net:[['Request','Mainnet'],['This signer','Testnet']],acct:[['Request','Another account'],['This phone','Account 0']]};
const E2={denied:['Screen lock wasn’t confirmed','Go back to the review and approve again if you still want to sign.'],cancel:['You cancelled signing','The review is still open if you want to approve again.'],bg:['Signing stopped when the app left the screen','For safety, the approval ended. Scan the request again from Vizor.'],timeout:['The approval timed out','Scan the request again from Vizor to start over.'],lock:['Your phone paused screen-lock attempts','Wait until your phone allows another try, then scan the request again.']};
E2.partial=['The batch stopped before completion','No response was exported. Check the new request in Vizor and scan it again; no partial result is reusable.'];
const batchCo='<p>Vizor verifies every signed transaction against the original ordered batch before submitting anything. Independent transactions can be accepted or fail separately. Vizor tracks each result and reconciles unknown submission before retrying; this signer never knows chain status. The response is all-or-nothing at export, not an atomic on-chain payment.</p>';
const reviewTarget=()=>intent==='batch'?'BAT-01':intent==='tex'?'TEX-01':intent==='multi'?'MUL-01':'REV-01';
const batchRows=()=>PAYMENTS.map(p=>ROW({go:'BAT-02:'+p.id,icon:openedPayments.has(p.id)?'checkc':'circle',t:'Payment '+p.id,d:`${openedPayments.has(p.id)?'Details opened':'Not opened yet'} · Fee ${Z(p.fee)}`,v:Z(p.amount)})).join('');

/* Shared screen parts */
const SETB=()=>G(R([['Network','Testnet'],['Account','Account 0'],['Review timeout','5 minutes'],['App version','<span class="num">0.0.0</span>']]),'','Wallet')+ASIDE('The network is fixed in this build. Theme and text size follow your phone’s settings.');
const SETA=()=>LIST([{go:'SET-02',icon:'update',t:'Update guide',d:'How to update without going online'},{go:'LCK-01',icon:'lock',t:'Lock now'}],'Maintenance')+`<section class="sect"><h3 class="sect-h">Remove wallet</h3><div class="group">${ROW({go:'SET-03:erase',icon:'trash',t:'Erase wallet from this phone',d:'Only your recovery phrase can restore it',danger:1})}${ROW({go:'SET-03:retire',icon:'device',t:'Retire this phone',d:'Erase, then reset the phone',danger:1})}</div></section>`;
const stepState=n=>openedSteps.has(n)?`<span class="state on">${ic('check')}Details opened</span>`:`<span class="state">${ic('circle')}Not opened yet</span>`;
const RAIL=()=>`<ol class="rail" aria-label="How the payment moves">
<li><span class="node"></span><p class="pt"><span>From</span><strong>Account 0 · shielded</strong></p></li>
<li><span class="num-b${openedSteps.has('1')?' on':''}" aria-hidden="true">1</span><button type="button" class="step" data-go="TEX-02:1"><span class="step-t">Step 1 · Funding</span><span class="step-d">${Z(100010000)} to a temporary address in this wallet</span><span class="step-f">Fee ${Z(4e4)}</span>${stepState('1')}${ic('chev','chev')}</button></li>
<li><span class="node"></span><p class="pt"><span>Temporary address</span><strong>Owned by this wallet</strong></p></li>
<li><span class="num-b${openedSteps.has('2')?' on':''}" aria-hidden="true">2</span><button type="button" class="step" data-go="TEX-02:2"><span class="step-t">Step 2 · Payment</span><span class="step-d">${Z(1e8)} from that address to the recipient</span><span class="step-f">Fee ${Z(1e4)}</span>${stepState('2')}${ic('chev','chev')}</button></li>
<li><span class="node end"></span><p class="pt"><span>To</span><strong>TEX recipient</strong></p></li></ol>`;
const openedText=()=>openedSteps.size===2?'Step 1 and step 2':openedSteps.size?`Step ${[...openedSteps][0]} only`:'Neither step';

/* ───────── Routes ───────── */
/* bar: 'large' (tab root), 'bare' (no visible bar title); h: displayed title; close: back is a discard; dock: sticky action zone */
const S=[
{id:'ONB-01',f:'Onboarding',t:'Welcome',c:'P',bar:'bare',dock:1,
b:()=>`<div class="home-center welcome">${RING('mark',{cls:'mark'})}<div class="wm"><p class="wordmark">Offline signer</p>${P('This phone keeps your wallet key and signs only payments you review here.','lede')}</div></div>`+`<div class="pair"><div>${ic('device')}<strong>This phone</strong><span>Keeps the key. Signs after your review.</span></div><div class="via">${ic('swap')}<span>QR only</span></div><div>${ic('wallet')}<strong>Vizor</strong><span>Prepares payments and sends them.</span></div></div>`+ASIDE('The two apps exchange data only through QR codes on screen.','qr'),
a:()=>B('Get started','ONB-02','primary'),
n:['The signet-ring mark is a layout placeholder, not a logo or final brand. The Vizor helmet belongs to the companion.','“Offline signer” is a working label; seal-* identifiers stay technical.','Young Serif appears only on this wordmark and the locked cover.']},
{id:'ONB-02',f:'Onboarding',t:'Prepare this phone',c:'P',back:()=>checklistOrigin,dock:1,
b:()=>`<div class="hero intro"><h3 class="ttl">Before you create a wallet</h3>${P('This app can’t see your radios or OS state, so this is your checklist.','lede')}</div>`+`<fieldset id="chk" class="chk"><legend>Confirm each one</legend><div class="group">${CK.map((x,i)=>`<label><input type="checkbox" name="c${i}"><span>${x}</span></label>`).join('')}</div></fieldset><p id="chk-err" class="err" hidden></p>`+ASIDE('Airplane mode alone may leave Wi‑Fi or Bluetooth on. Check each one.'),
a:()=>'<button type="button" class="btn primary" data-act="chk">Continue</button>',
n:['A user checklist only. It is never presented as proof that radios are off.','Validates on submit: the first unchecked item gets focus and the error text.','Whether answers persist is undecided; this page keeps them in memory only.']},
{id:'ONB-03',f:'Onboarding',t:'Key protection',c:'P',back:'ONB-02',dock:1,v:[['sb','Android · StrongBox'],['tee','Android · TEE'],['ios','iOS · Keychain'],['no','Unsupported']],
b:v=>v==='no'?STATUS('bad','Can’t create a wallet on this phone','It can’t keep a wallet key behind the required platform protection and screen lock.')+ASIDE('Set a screen lock, then check again. If the result doesn’t change, use a supported phone.'):STATUS('ok','Protection profile detected',PRO[v][0])+G(R([['Protection',`${PRO[v][1]}<small>${PRO[v][2]}</small>`],['Unlock for signing','Fresh screen-lock check<small>For every approved request</small>'],['Backups','Key excluded<small>From cloud backup and device transfer</small>']]))+N('warn',v==='tee'?'Support decision pending.':'Device validation required.',v==='tee'?'Whether TEE-only Android phones are supported isn’t decided.':'A detected profile alone doesn’t establish device acceptance.'),
a:v=>v==='no'?MK('Open screen lock settings','In the product this opens OS security settings. The prototype stays on this page.','primary')+B('Check again','ONB-03:no','quiet'):B('Continue','VLT-01','primary'),
sim:[['re-check reports StrongBox','ONB-03:sb']],
n:['Result comes from a measured native key-property check on this device, not a requested flag or a model list. The result here is simulated.','Software or unknown protection can’t create a vault; no weaker fallback is offered.','Not a hardware Zcash signing claim. The seed is decrypted into native memory only during authorized signing.']},
{id:'VLT-01',f:'Wallet setup',t:'Set up wallet',c:'P',back:'ONB-03',dock:1,
b:()=>`<div class="hero intro"><h3 class="ttl">Create a wallet or restore one</h3>${P('Either way, your recovery words are handled on a protected screen built for them, separate from the rest of the app.','lede')}</div>`+G(R([['New wallet','24 recovery words<small>Generated on this phone</small>'],['Restore','From your recovery phrase<small>Same account and addresses</small>']])),
a:()=>B('Create a new wallet','VLT-02:create','primary')+B('Restore from recovery phrase','VLT-02:restore','quiet'),
n:['New seed: native CSPRNG with 256 bits of entropy (ZIP 32). “24 words” is an assumption (D7).','Restore re-derives the same account and receiving addresses. It doesn’t restore secrecy after exposure.']},
{id:'VLT-02',f:'Wallet setup',t:'Recovery words',c:'P',back:v=>v==='view'?'SEC-01':vaultOrigin,dock:1,v:[['create','Create: show words'],['restore','Restore: enter words'],['view','View words from Security']],
b:v=>`<div class="hero intro"><h3 class="ttl">${NAT[v][0]}</h3>${P(NAT[v][1],'lede')}</div>`+HANDOFF('shield','Protected screen','Opens separately from this app’s screens',NAT[v][2]),
a:v=>B('Open protected screen',{create:'VLT-03',restore:'VLT-03',view:'SEC-01'}[v],'primary')+B('Cancel',v==='view'?'SEC-01':vaultOrigin,'quiet'),
n:['Stand-in for the native recovery-word screen (NAT-SEED). “Open protected screen” jumps to the state after it closes.','Words exist only in native UI and memory. Never in Dart, MethodChannel, logs, clipboard, snapshots or backups.','Android: secure window, overlay defenses, keyboard limits. iOS: snapshot cover, recording handling. Both need physical verification.','Viewing requires a fresh screen-lock check.']},
{id:'VLT-03',f:'Wallet setup',t:'Confirm your backup',c:'P',back:()=>`VLT-02:${vaultMode}`,dock:1,v:[['ask','Confirm'],['bad','Words didn’t match'],['ok','Confirmed']],
b:v=>({ask:`<div class="hero intro"><h3 class="ttl">Check your paper backup</h3>${P('Before you can sign, confirm a few words from your paper backup. This also happens on the protected screen.','lede')}</div>`+HANDOFF('list','Backup check','On the protected screen',[['check','You’ll be asked for a few words by position.'],['lock','Only the result returns to this app.']]),bad:STATUS('bad','The words didn’t match','Check the word order on your paper backup and try again. Nothing is lost.'),ok:STATUS('ok','Backup confirmed','You can now sign payments. Keep the paper somewhere safe and offline.')})[v],
a:v=>v==='ok'?B('Continue','HOME-01','primary'):B(v==='bad'?'Try again':'Confirm on protected screen','VLT-03:ok','primary')+B('Show words again',`VLT-02:${vaultMode}`,'quiet'),
sim:[['words don’t match','VLT-03:bad']],
n:['Backup confirmation comes before routine signing; the tabs stay unavailable until then.','Comparison is native; Dart receives only the result.']},
{id:'VLT-04',f:'Recovery',t:'Wallet key',c:'P',dock:1,v:[['inv','Key invalidated'],['bad','Data unreadable'],['miss','Key missing'],['exp','Phrase may be exposed']],
b:v=>({inv:STATUS('bad','The wallet key is no longer available','Screen-lock or biometric changes can invalidate protection, depending on the platform profile. Restore from your recovery phrase to keep signing.'),bad:STATUS('bad','Wallet data on this phone can’t be read','No signed response is available. Restore from your recovery phrase to keep signing.'),miss:STATUS('bad','There’s no wallet key on this phone','Keys never move with backups or device transfer. Restore from your recovery phrase.'),exp:STATUS('warn','Restoring doesn’t make a seen phrase secret again','If someone may have seen your recovery phrase, move your funds to a fresh wallet instead.')+`<section class="sect"><h3 class="sect-h">Move to a fresh wallet</h3><div class="group pad"><ol class="steps-n"><li>Prepare a fresh wallet on another signer and verify its backup.</li><li>Pair it with Vizor and verify its receiving address.</li><li>Use this wallet to move funds with Vizor.</li><li>Keep this wallet until the move is confirmed in Vizor.</li></ol></div></section>`})[v],
a:v=>v==='exp'?MK('Plan a wallet move','Prepare another offline signer and confirm its backup. Pair its account with Vizor, verify the new receiving address, then use the old wallet to move funds. Reconcile all payments before retiring the old wallet. This prototype does not replace the current wallet.','primary')+B('Back to key problem','VLT-04:inv','quiet'):B('Restore from recovery phrase','VLT-02:restore','primary')+B('My phrase may be exposed','VLT-04:exp','quiet'),
n:['Never suggests reinstalling or deleting the app as a repair.','A key fault and possible exposure have different procedures; the exposure path never overwrites the only usable vault.','Reached when the OS reports invalidation at unlock or signing (see SGN-01 events).']},
{id:'LCK-01',f:'Home and security',t:'Locked',c:'U',bar:'bare',dock:1,
b:()=>`<div class="home-center centered">${RING('lock',{cls:'mark',accent:null})}<p class="wordmark sm">Offline signer</p>${P('Locked. Unlock to see your account.','lede')}${P('Signing still asks for your screen lock every time.','fine')}</div>`,
a:()=>B('Unlock','HOME-01','primary'),
n:['Open decision D5: whether an app-level lock exists apart from per-request key unlock.','App unlock would use the OS prompt without seed access. “Unlock” jumps to Home.','The same cover hides content in the app switcher (NAT-SNAP).']},
{id:'HOME-01',f:'Home and security',t:'Home',h:'Account 0',bar:'large',c:'P',tab:'home',v:[['idle','Idle'],['signed','After signing']],
b:v=>`<div class="home-meta"><span class="pill"><span class="dot" aria-hidden="true"></span>Offline mode</span><span class="pill">Testnet</span></div>`+(v==='signed'?N('ok','Signed on this phone at 14:02.','Check Vizor to see what happened next. This note clears when the app locks.'):'')+`<div class="home-center"><button type="button" class="dial" data-go="SCN-01:transaction">${RING('scan',{solid:true})}<span><span class="dial-t">Scan signing request</span><span class="dial-d">Show the request in Vizor, then scan it here</span></span></button></div>`+ASIDE('Offline mode is how you use this phone. The app can’t confirm that every radio is off.'),
a:()=>LIST([{go:'ACC-01',icon:'qr',t:'Show account to Vizor',d:'Pair this account as watch-only'},{go:'SCN-01:address',icon:'addr',t:'Verify a receiving address',d:'Check an address Vizor shows you'}]),
n:['No balance, price, history, sync or chain status: the signer has no network and can’t know them.','The scan dial is the single primary action; account and address tasks are secondary rows.','The signed note is transient local status, never chain status.','The current prototype has only synthetic review, camera and probe actions.']},
{id:'SEC-01',f:'Home and security',t:'Security',bar:'large',c:'P',tab:'sec',
b:()=>`<div class="hero prof"><span class="badge ${profile?'ok':'info'}">${ic('shield')}</span><div><p class="eyebrow">Key protection</p><p class="prof-v">${profile?PRO[profile][1]:'Not checked yet'}</p>${profile?P(PRO[profile][2],'fine'):''}</div></div>`+G(R([['Unlock for signing','Fresh screen-lock check<small>For every approved request</small>'],['Network access',profile==='ios'?'No app-level switch on iOS':profile?'No Internet permission':'Depends on platform'],['Phone radios','Your checklist<small>The app can’t check them</small>'],['Recovery phrase',backupConfirmed?'Backup confirmed in this walkthrough':'Backup not confirmed']])),
a:()=>LIST([{go:'VLT-02:view',icon:'key',t:'View recovery phrase',d:'Needs your screen lock'},{go:'ONB-02',icon:'list',t:'Review device checklist'},{go:'LCK-01',icon:'lock',t:'Lock now'}]),
n:['On iOS the network row reads “No app-level switch on iOS” because there is no general network permission.','Profile values are simulated here; device acceptance requires native and physical verification.','“in this walkthrough” keeps the backup state tied to this prototype session.']},
{id:'ACC-01',f:'Account',t:'Show account',c:'P',back:'HOME-01',dock:1,
b:()=>STATUS('warn','This QR is private','It contains a viewing key. Anyone who scans it can see this account’s incoming and outgoing shielded payments, amounts and memos. It can’t spend funds.')+G(R([['Account','Account 0'],['Network','Testnet'],['Contains','Unified full viewing key<small>Orchard</small>']]))+ASIDE('Show it only to Vizor on your own device, where no one else can see or photograph the screen.','eye'),
a:()=>B('Show account QR','ACC-02','primary')+B('Cancel','HOME-01','quiet'),
n:['Explicit reveal action, as required by the signer boundaries.','A UFVK reveals activity for its included receiver types and has no birthday (ZIP 316).','Account, network and receiver disclosure is product policy, not a mandated signer screen.']},
{id:'ACC-02',f:'Account',t:'Account QR',c:'P',back:'ACC-01',dock:1,
b:()=>`<div class="hero centered"><p class="eyebrow">Account 0 · Testnet</p><h3 class="ttl">Scan this in Vizor</h3></div>`+QR('account export','Account viewing key')+G(R([['Contains','Viewing key<small>Orchard</small>'],['Wallet birthday','Not in this QR<small>Vizor asks where to start scanning</small>']]))+ASIDE('The code hides when you leave this screen.','eye'),
a:()=>B('Done','HOME-01','primary'),
n:['The QR hides when the app leaves the screen.','Open decision D3: birthday handoff. The signer can’t know chain height or the first-receive height.','Real export is missing in the prototype.']},
{id:'RCV-01',f:'Account',t:'Receiving address',c:'P',back:'HOME-01',dock:1,v:[['ok','Belongs to this wallet'],['no','Not this wallet'],['net','Wrong network']],
b:v=>({ok:STATUS('ok','Belongs to this wallet','Account 0, address 7. You can share it to receive.'),no:STATUS('bad','Not from this wallet','Don’t share it as your own. In Vizor, open Receive again and verify the new address.'),net:STATUS('bad','Wrong network','This is a mainnet address. This signer is set up for testnet.')})[v]+ADDR('Scanned from Vizor’s Receive screen',F.own),
a:()=>B('Done','HOME-01','primary')+B('Scan another address','SCN-01:address','quiet'),
n:['Ownership is derived locally for the exact scanned address, including rotated addresses.','The scan step reuses SCN-02 camera states with an address purpose.','Addresses are private wallet data: no logs or history.']},
{id:'SCN-01',f:'Scan and review',t:'Camera',c:'I',back:'HOME-01',dock:1,v:[['ask','Ask'],['denied','Denied']],
b:v=>v==='ask'?STATUS('info','Allow camera access',`To read ${scanPurpose==='address'?'a receiving address':'signing requests'} from Vizor, this app needs the camera.`,'','camera')+G(R([['Images','Stay on this phone<small>Never saved</small>'],['Reads','QR codes only']])):STATUS('bad','Camera access is off','Turn on Camera for Offline signer in system settings, then return here.','','camera'),
a:v=>v==='ask'?B('Allow camera','SCN-02','primary')+B('Not now','HOME-01','quiet'):MK('Open system settings','In the product this opens the app’s OS permission page. The prototype stays on this page.','primary')+B('Back to home','HOME-01','quiet'),
sim:[['OS prompt denied','SCN-01:denied']],
n:['Native Android/iOS camera ingress exists; physical camera acceptance isn’t verified.','The OS permission dialog is native (NAT-PERM).']},
{id:'SCN-02',f:'Scan and review',t:'Scan request',c:'I',back:'HOME-01',close:1,dock:1,v:[['scanning','Scanning'],['type','Not a request'],['big','Too large'],['cam','Camera error']],
b:v=>v==='scanning'?`<div class="vf" aria-hidden="true">${ic('scan')}</div>`+(scanPurpose==='address'?`<div class="hero centered intro"><h3 class="ttl sm">Show the receiving-address QR</h3>${P('This scan verifies ownership. It doesn’t approve a payment.','fine')}</div>`:`<div class="meter"><div class="meter-h"><label for="qp">Received QR parts</label><span>12 of 18</span></div><progress id="qp" max="18" value="12">12 of 18</progress>${P('Hold steady. Parts can arrive in any order.','fine')}</div>`):({type:STATUS('bad','This QR isn’t the expected type',`In Vizor, show ${scanPurpose==='address'?'the receiving address':'the payment’s signing request'}, then scan again.`),big:STATUS('bad','This QR is too large','No complete payload was accepted. Show a compatible QR in Vizor and scan again.'),cam:STATUS('bad','The camera stopped','Close other apps that may use the camera, then scan again.')})[v],
a:v=>v==='scanning'?B('Cancel scan','HOME-01'):B('Scan again','SCN-02:scanning','primary')+B('Cancel','HOME-01','quiet'),
sim:v=>v==='scanning'?(scanPurpose==='address'?[['owned address read','RCV-01:ok'],['other wallet address read','RCV-01:no'],['wrong-network address read','RCV-01:net'],['wrong QR type','SCN-02:type']]:[['ordinary request read','REV-01'],['independent batch read','BAT-01:new'],['multiple-recipient request read','MUL-01'],['TEX payment read','TEX-01'],['request rejected','ERR-01'],['wrong QR type','SCN-02:type']]):[],
n:['QR parts are transport frames, not payment steps.','Reassembly, decoded bytes and parse time are bounded (docs/QR_TRANSPORT.md).','Backgrounding stops the camera and discards partial parts.','The viewfinder is a stand-in; no camera runs.']},
{id:'REV-01',f:'Scan and review',t:'Review payment',c:'P',back:'HOME-01',close:1,dock:1,v:[['std','Standard'],['memo','Memo needs attention']],
b:v=>(v==='memo'?N('warn','Check the memo.','It contains hidden text-direction characters. Open it to see them marked.'):'')+`<div class="hero"><p class="eyebrow">Send</p>${AMT(25e6)}${P('to a shielded address','hero-sub')}</div>`+ADDR('To',F.to,'Shielded · Orchard')+G(R([['Recipient gets',Z(25e6)],['Network fee',Z(1e4)],['Total leaving Account 0',Z(25010000),'total'],['Change',`${Z(14990000)}<small>Returns to Account 0</small>${VER('Verified on this phone')}`]])+ROW({go:'REV-02:ord',icon:'info',t:'Fee details',d:'How the fee is computed'}))+G(ROW({go:`REV-03:${v==='memo'?'bidi':'text'}`,icon:'memo',t:'View memo',d:v==='memo'?'Contains hidden direction marks':'Text',v:`<span class="num">${bytes(v==='memo'?M2:M1)} bytes</span>`})+R([['From','Account 0 · Testnet'],['Expiry height','<span class="num">3,412,880</span>']]))+`<div class="asides">${ASIDE(EXP,'info')}${ASIDE('This review closes after 5 minutes without activity.','clock')}</div>`,
a:()=>B('Approve and sign','SGN-01:ord','primary')+B('Discard request','HOME-01','quiet'),
sim:[['review timed out','ERR-02:timeout'],['app backgrounded','ERR-02:bg']],
n:['Proposed Orchard review example, not the current Ironwood-only core profile. Source pool must come from the parsed PCZT.','Every value must be derived from the parsed PCZT and verified ownership; host labels are ignored.','“Approve and sign” is the deliberate approval. The OS prompt after it is key access only.','The prototype implements immutable synthetic review and discard with a shared 120-second scan/review deadline. The 5-minute inactivity timer here is a proposal; approval and signing are missing.','Back (×) discards the request, like Discard.']},
{id:'REV-02',f:'Scan and review',t:'Fee details',c:'P',back:v=>v==='tex'?'TEX-01':'REV-01',dock:1,v:[['ord','Ordinary'],['tex','TEX (2 transactions)']],
b:v=>(v==='ord'?`<div class="hero"><p class="eyebrow">Network fee</p>${AMT(1e4)}${P(ZZ(1e4),'hero-sub')}</div>`+G(`<div class="pad stack-s"><p class="eyebrow">How it’s computed</p><p class="eq"><b>2</b><i>logical actions ×</i><b>5,000</b><i>zats</i><i>=</i><b>10,000 zats</b></p></div>`):`<div class="hero"><p class="eyebrow">Total network fee · 2 transactions</p>${AMT(5e4)}${P(ZZ(5e4),'hero-sub')}</div>`+G(R([['Step 1 · Funding',`${Z(4e4)}<small>8 logical actions × 5,000 zats</small>`],['Step 2 · Payment',`${Z(1e4)}<small>2 logical actions × 5,000 zats</small>`],['Total network fee',`${Z(5e4)}<small>${ZZ(5e4)}</small>`,'total']])))+ASIDE(v==='tex'?'Each fee is recomputed on this phone from its own transaction.':'Recomputed on this phone from the transaction.','check')+N('warn','Offline limit.','This phone can’t check whether the network accepts this fee today. If Vizor changes a fee, it creates a new request and you review it again.'),
a:v=>B('Back to review',v==='tex'?'TEX-01':'REV-01','primary'),
n:['ZIP 317 conventional fee: 5,000 zats × max(2, logical actions). Ironwood fee revision support isn’t verified.','No fee slider, congestion pricing or fee oracle.','Example fees are synthetic.']},
{id:'REV-03',f:'Scan and review',t:'Memo',c:'P',back:'REV-01',dock:1,v:[['text','Plain text'],['bidi','Hidden direction marks'],['bin','Not text']],
b:v=>v==='bin'?N('warn','This memo isn’t text.','All 512 bytes are shown as hex.')+`<section class="sect"><h3 class="sect-h">512 of 512 bytes</h3><p class="hex">${HEX}</p></section>`:(v==='bidi'?N('warn','2 hidden direction marks.','They’re shown as labels so they can’t reorder the text.'):'')+`<section class="sect"><h3 class="sect-h"><span class="num">${bytes(v==='bidi'?M2:M1)} of 512 bytes</span></h3><p class="memo"><bdi>${memo(v==='bidi'?M2:M1)}</bdi></p></section>`,
a:()=>B('Back to review','REV-01','primary'),
n:['Memo text is escaped and bidi-isolated; control and direction characters render as visible code-point labels.','The prototype already offers “Inspect all 512 memo bytes”.']},
{id:'BAT-01',f:'Payment batch (proposed)',t:'Review batch',c:'U',back:'HOME-01',close:1,dock:1,
b:()=>`<div class="hero"><p class="eyebrow">3 separate transactions</p>${AMT(batchAmount)}${P('total sent to 3 recipients','hero-sub')}</div>`+N('warn','Not one atomic payment.','Vizor may submit all three, but each transaction can be accepted, fail or remain unknown separately.')+G(R([['Recipients get',Z(batchAmount)],['Network fees, 3 transactions',Z(batchFee)],['Total leaving Account 0',Z(batchAmount+batchFee),'total']])+ROW({go:'BAT-04:all',icon:'info',t:'Fee details',d:'Each transaction is recomputed separately'}))+`<section class="sect"><h3 class="sect-h">Transactions</h3><div class="group">${batchRows()}</div></section>`+G(R([['From','Account 0'],['Network','Testnet'],['Spend relationship','Independent<small>Disjoint inputs required</small>']]))+`<div class="asides">${ASIDE('This review closes after 5 minutes without activity.','clock')}${ASIDE('All values come from the three parsed transactions. Host labels and totals are ignored.','check')}</div>`,
a:()=>B('Continue to approval','BAT-03','primary')+B('Discard batch','HOME-01','quiet'),
sim:[['conflicting spends detected','ERR-01:conflict'],['review timed out','ERR-02:timeout'],['app backgrounded','ERR-02:bg']],co:batchCo,
n:['UNRESOLVED: protocol v1 carries one PCZT. There is no batch envelope, ordered manifest or multi-transaction response today.','The proposed manifest binds the order and exact bytes, locally derived reviews, account, network, fees, change, expiry and required signatures for all three transactions.','Each transaction is independent; no output from one funds another. Duplicate or conflicting spends fail the whole batch.','Aggregate totals never replace per-transaction disclosure.']},
{id:'BAT-02',f:'Payment batch (proposed)',t:'Transaction detail',c:'U',back:'BAT-01',dock:1,v:[['1','Payment 1'],['2','Payment 2'],['3','Payment 3']],
b:v=>{const p=PAYMENTS[Number(v)-1];return `<nav class="seg" aria-label="Transactions">${PAYMENTS.map(x=>`<button type="button" data-go="BAT-02:${x.id}"${x.id===v?' aria-current="page"':''}>${x.id}</button>`).join('')}</nav><div class="hero"><p class="eyebrow">Transaction ${p.id} of 3</p>${AMT(p.amount)}${P('to one shielded recipient','hero-sub')}</div>${ADDR('To',p.to,'Shielded · Orchard')}${G(R([['Recipient gets',Z(p.amount)],['Network fee',Z(p.fee)],['Total debit',Z(p.amount+p.fee),'total'],['Change',`${Z(p.change)}<small>Returns to Account 0</small>${VER('Verified on this phone')}`]])+ROW({go:'BAT-04:'+p.id,icon:'info',t:'Fee details',d:`${p.actions} logical actions`}))}${G(ROW({go:'BAT-05:'+p.id,icon:'memo',t:'View memo',d:p.id==='2'?'Contains hidden direction marks':'Text',v:`<span class="num">${bytes(p.memo)} bytes</span>`})+R([['From','Account 0'],['Network','Testnet'],['Expiry height',`<span class="num">${3412880+Number(p.id)*4}</span>`]]))}${ASIDE(EXP,'info')}`;},
a:v=>Number(v)<3?B(`Next: transaction ${Number(v)+1}`,'BAT-02:'+(Number(v)+1),'primary')+B('Back to batch','BAT-01','quiet'):B('Back to batch','BAT-01','primary')+B('Previous: transaction 2','BAT-02:2','quiet'),
n:['Opening this screen records only that the details were opened. It is not proof that they were read or understood.','Recipient, amount, fee, change, memo and expiry are derived and bound separately for this transaction.','Orchard is an illustrative future fixture. The current core accepts only one bounded Ironwood transaction with one external output.']},
{id:'BAT-03',f:'Payment batch (proposed)',t:'Approve batch',c:'U',back:'BAT-01',dock:1,
b:()=>`<div class="hero"><p class="eyebrow">Approve 3 separate transactions</p>${AMT(batchAmount+batchFee)}${P(`${Z(batchAmount)} to recipients plus ${Z(batchFee)} in fees`,'hero-sub')}</div><section class="sect"><h3 class="sect-h">Details opened: ${openedPayments.size} of 3</h3><div class="group">${batchRows()}</div></section>`+ASIDE(openedPayments.size===3?'One fresh screen-lock check unlocks signing only for this exact ordered batch. Any change requires a new review.':'Open every transaction before approving. Opening a screen doesn’t mean its contents were understood, so read each one.',openedPayments.size===3?'lock':'info')+N('warn','Three on-chain outcomes.','The signed response is all-or-nothing, but the three independent transactions are not atomic when Vizor submits them.'),
a:()=>{const next=PAYMENTS.find(p=>!openedPayments.has(p.id));return (next?B(`Open transaction ${next.id} details`,'BAT-02:'+next.id,'primary'):B('Approve 3-transaction batch','SGN-01:batch','primary'))+B('Back to batch','BAT-01','quiet');},co:batchCo,
n:['The gate counts opened detail screens, not comprehension or a cryptographic review event.','A versioned immutable ordered manifest and one operation-scoped native authorization are proposed; neither exists in the current protocol/mobile app.','New scan, discard, lock, background, timeout or validation/signing failure invalidates the entire batch authorization and opened state.']},
{id:'BAT-04',f:'Payment batch (proposed)',t:'Fee details',c:'U',back:v=>v==='all'?'BAT-01':'BAT-02:'+v,dock:1,v:[['all','All transactions'],['1','Payment 1'],['2','Payment 2'],['3','Payment 3']],
b:v=>{const ps=v==='all'?PAYMENTS:[PAYMENTS[Number(v)-1]],total=ps.reduce((sum,p)=>sum+p.fee,0);return `<div class="hero"><p class="eyebrow">${v==='all'?'Total network fee · 3 transactions':`Transaction ${v} network fee`}</p>${AMT(total)}${P(ZZ(total),'hero-sub')}</div>${G(R(ps.map(p=>[`Transaction ${p.id}`,`${Z(p.fee)}<small>${p.actions} logical actions × 5,000 zats</small>`]).concat(v==='all'?[['Total network fee',`${Z(batchFee)}<small>${ZZ(batchFee)}</small>`,'total']]:[])))}${ASIDE('Each fee is recomputed on this phone from its own transaction.','check')}${N('warn','Offline limit.','This phone can’t check whether the network accepts these fees today. A fee change creates a new batch to review.')}`;},
a:v=>B('Back to '+(v==='all'?'batch':`transaction ${v}`),v==='all'?'BAT-01':'BAT-02:'+v,'primary'),
n:['ZIP 317 conventional fee examples are synthetic; Ironwood fee revision support is unverified.','The aggregate is a sum of separately recomputed transaction fees, not one batch fee.']},
{id:'BAT-05',f:'Payment batch (proposed)',t:'Transaction memo',c:'U',back:v=>'BAT-02:'+v,dock:1,v:[['1','Payment 1'],['2','Payment 2'],['3','Payment 3']],
b:v=>{const p=PAYMENTS[Number(v)-1],hidden=v==='2';return (hidden?N('warn','2 hidden direction marks.','They’re shown as labels so they can’t reorder the text.'):'')+`<div class="hero intro"><p class="eyebrow">Transaction ${v} memo</p><h3 class="ttl sm">${bytes(p.memo)} of 512 bytes</h3></div><section class="sect"><p class="memo"><bdi>${memo(p.memo)}</bdi></p></section>${ASIDE('This memo is bound to transaction '+v+' in the ordered batch.','lock')}`;},
a:v=>B('Back to transaction '+v,'BAT-02:'+v,'primary'),
n:['Memo text is escaped and bidi-isolated. Control and direction characters are visible code-point labels.','Returning preserves the current batch, opened-detail state and transaction position.']},
{id:'MUL-01',f:'Multiple recipients (proposed)',t:'Review payment',c:'U',back:'HOME-01',close:1,dock:1,
b:()=>`<div class="hero"><p class="eyebrow">1 transaction · 3 recipients</p>${AMT(65e6)}${P('total sent in one transaction','hero-sub')}</div>`+PAYMENTS.map((p,i)=>`<section class="sect"><h3 class="sect-h">Recipient ${i+1} · ${Z(p.amount)}</h3>${ADDR('To',p.to,'Shielded · Orchard')}<div class="group pad"><p class="eyebrow">Memo</p><p class="memo"><bdi>${memo(p.memo)}</bdi></p></div></section>`).join('')+G(R([['Recipients get',Z(65e6)],['Network fee',`${Z(25000)}<small>5 logical actions × 5,000 zats</small>`],['Total leaving Account 0',Z(65025000),'total'],['Change',`${Z(4975000)}<small>Returns to Account 0</small>${VER('Verified on this phone')}`],['From','Account 0 · Testnet'],['Expiry height','<span class="num">3,412,896</span>']]))+ASIDE(EXP,'info')+N('info','One transaction, not a batch.','The recipients share one transaction ID, one fee, one expiry and one on-chain outcome.'),
a:()=>B('Approve and sign','SGN-01:multi','primary')+B('Discard request','HOME-01','quiet'),
sim:[['review timed out','ERR-02:timeout'],['app backgrounded','ERR-02:bg']],
n:['UNSUPPORTED: the current core requires exactly one external output and one internal change output.','A future bounded multi-output policy must derive and bind every full recipient, amount and exact memo from one PCZT.','This is one transaction and therefore one on-chain outcome; it must never be described as batch signing.','The fee basis is one synthetic example, not a fee oracle.']},
{id:'TEX-01',f:'TEX payment (proposed)',t:'Review payment',c:'U',back:'HOME-01',close:1,dock:1,
b:()=>`<div class="hero"><p class="eyebrow">Pay · 2 linked transactions</p>${AMT(1e8)}${P('to a TEX address, which accepts only transparent funds','hero-sub')}</div>`+ADDR('To',F.tex,'TEX')+G(R([['Recipient gets',Z(1e8)],['Network fees, both steps',Z(5e4)],['Total leaving Account 0',Z(100050000),'total']])+ROW({go:'REV-02:tex',icon:'info',t:'Fee details',d:'Per-step fees'}))+`<section class="sect"><h3 class="sect-h">How it moves</h3>${RAIL()}</section>`+N('warn','Not a single transfer.','Vizor sends step 1, then step 2. If step 2 doesn’t go through, funds can wait at the temporary address. Check Vizor before paying again.')+G(R([['From','Account 0 · Testnet'],['Expiry, step 1','<span class="num">3,412,880</span>'],['Expiry, step 2','<span class="num">3,412,880</span>']]))+`<div class="asides">${ASIDE(EXP,'info')}${ASIDE('This review closes after 5 minutes without activity.','clock')}</div>`,
a:()=>B('Continue to approval','TEX-03','primary')+B('Discard payment','HOME-01','quiet'),
sim:[['steps don’t match','ERR-01:plan']],co:texCo,
n:['UNRESOLVED: the signer supports neither transparent inputs, TEX nor linked plans today.','Standard (ZIP 320): shielded-to-TEX funds a wallet-owned ephemeral transparent output, then spends it. It mandates no prompt count.','Vizor today: two PCZTs; step 2 bound to step 1 txid:vout.','The internal 1.0001 ZEC movement appears on step 1 only and is not added to the total.','Each step row shows whether its details were opened. Opening is not comprehension.']},
{id:'TEX-02',f:'TEX payment (proposed)',t:'Payment step',c:'U',back:'TEX-01',dock:1,v:[['1','Step 1 · Funding'],['2','Step 2 · Payment']],
b:v=>`<nav class="seg" aria-label="Payment steps"><button type="button" data-go="TEX-02:1"${v==='1'?' aria-current="page"':''}>1 · Funding</button><button type="button" data-go="TEX-02:2"${v==='2'?' aria-current="page"':''}>2 · Payment</button></nav>`+(v==='1'?
`<div class="hero"><p class="flowline">Account 0 ${ic('right')} Temporary address</p>${AMT(100010000,'md')}${P('Recipient amount plus the step 2 fee','hero-sub')}</div>`+
ADDR('To',F.eph,'Temporary · this wallet')+
G(R([['From','Account 0 · Orchard'],['Fee',`${Z(4e4)}<small>8 logical actions × 5,000 zats</small>`],['Change',`Returns to Account 0${VER('Verified on this phone')}`]]))+
ASIDE('The temporary address is derived from this wallet and verified on this phone.','check')+
`<section class="technical"><h3 class="sect-h">Transaction details</h3>${R([['Kind','Shielded to transparent'],['Authorization','Orchard spend'],['Expiry height','<span class="num">3,412,880</span>']])}${ASIDE(EXP)}</section>`:
`<div class="hero"><p class="flowline">Temporary address ${ic('right')} TEX recipient</p>${AMT(1e8,'md')}${P('The amount the recipient gets','hero-sub')}</div>`+
ADDR('To',F.tex,'TEX')+
G(R([['From','Temporary address · this wallet'],['Spends',`Step 1, output 0<small>Transaction ID computed on this phone</small>`],['Fee',`${Z(1e4)}<small>2 logical actions × 5,000 zats</small>`],['Change','None']]))+
`<section class="technical"><h3 class="sect-h">Transaction details</h3>${ADDR('Full source address',F.eph,'Temporary · this wallet')}${R([['Kind','Transparent to TEX'],['Authorization','Transparent signature<small>Not supported today</small>'],['Expiry height','<span class="num">3,412,880</span>']])}${ADDR('Step 1 transaction ID',F.txid)}${ASIDE(EXP)}</section>`),
a:v=>v==='1'?B('Next: step 2','TEX-02:2','primary')+B('Back to payment','TEX-01','quiet'):B('Back to payment','TEX-01','primary')+B('Previous: step 1','TEX-02:1','quiet'),
n:['Payment steps are transactions, not QR rounds or camera frames.','Orchard is an illustrative future fixture. Actual source pool and authorization type must be derived from each PCZT; current core review accepts an Ironwood-only testnet profile.','The dependency outpoint is computed locally, never taken from the host.','The current compact shielded-only response can’t express step 2’s transparent signature.']},
{id:'TEX-03',f:'TEX payment (proposed)',t:'Approve payment',c:'U',back:'TEX-01',dock:1,v:[['batch','Proposed: one approval'],['rounds','Vizor today: two rounds']],
b:v=>v==='batch'?`<div class="hero"><p class="eyebrow">Approve 2 linked transactions</p>${AMT(100050000)}${P('leaves Account 0: 1.0000 ZEC to the TEX address plus 0.0005 ZEC in fees','hero-sub')}</div>`+`<section class="sect"><h3 class="sect-h">Step details opened: ${openedText()}</h3><div class="group">${ROW({go:'TEX-02:1',icon:openedSteps.has('1')?'checkc':'circle',t:'Step 1 · Funding',d:`${openedSteps.has('1')?'Details opened':'Not opened yet'} · Fee ${Z(4e4)}`})}${ROW({go:'TEX-02:2',icon:openedSteps.has('2')?'checkc':'circle',t:'Step 2 · Payment',d:`${openedSteps.has('2')?'Details opened':'Not opened yet'} · Fee ${Z(1e4)}`})}</div></section>`+ASIDE(openedSteps.size===2?'One screen-lock check unlocks signing for both steps of this exact plan. If anything changes, you review it again.':'Open both step details before approving. Opening a screen doesn’t mean its contents were understood, so read each one.',openedSteps.size===2?'lock':'info'):`<div class="hero"><p class="eyebrow">How Vizor works today</p><h3 class="ttl">Two separate approvals</h3>${P('Vizor’s current Keystone flow uses two QR rounds. Step 1 is reviewed and approved, then Vizor presents step 2 for a separate review and approval.','lede')}</div>`+G(R([['First round','Step 1 of 2 · Funding'],['Fee',Z(4e4)],['Second round','Step 2 of 2 · Payment<small>Presented by Vizor later</small>']]))+ASIDE('This is a reference. It can’t start signing from here.'),
a:v=>(v==='batch'?(openedSteps.size===2?B('Approve 2-transaction payment','SGN-01:tex','primary'):B(`Open step ${openedSteps.has('1')?'2':'1'} details`,`TEX-02:${openedSteps.has('1')?'2':'1'}`,'primary')):MK('About the two-round flow','This reference describes Vizor today. It cannot authorize the proposed batch or enter its signing flow.'))+B('Back to payment','TEX-01','quiet'),
co:texCo,
n:['OPEN DECISION D1: batch approval needs a versioned plan binding ordered exact PCZTs, effects, reviews, account, network, expiry, dependency outpoint, destination and aggregate fee, plus transparent signing and a security review.','Not ZIP-mandated and not current mobile behavior.','“Two rounds” mirrors Vizor’s current Keystone flow and has no signing action.','D2: whether both steps must be opened before approval. The primary action opens the next missing step instead of being disabled.']},
{id:'SGN-01',f:'Sign',t:'Unlock to sign',c:'P',bar:'bare',dock:1,v:[['ord','Ordinary'],['multi','Multiple recipients'],['batch','Independent batch'],['tex','TEX']],
b:v=>{const label={ord:'Payment approved',multi:'1 transaction · 3 recipients approved',batch:'3-transaction batch approved',tex:'2-transaction payment approved'}[v],total={ord:25010000,multi:65025000,batch:batchAmount+batchFee,tex:100050000}[v];return `<div class="hero intro top"><p class="eyebrow">${label}</p>${AMT(total,'md')}${P('Your screen lock confirms it’s you. It doesn’t check the payment; your review did that.','fine')}</div>`+`<div class="os" role="group" aria-labelledby="os-t"><span class="grab" aria-hidden="true"></span><span class="glyph">${ic('fp')}</span><strong id="os-t">Unlock the signing key</strong>${P(v==='batch'?'One fresh check unlocks signing only for this exact ordered batch.':'Use your screen lock to continue. Shown by your phone’s system.','fine')}</div>`;},
a:()=>B('Cancel','ERR-02:cancel','quiet'),
sim:v=>[['unlock succeeds','SGN-02:'+v],['unlock denied','ERR-02:denied'],['app backgrounded','ERR-02:bg'],['prompt timed out','ERR-02:timeout'],['key invalidated','VLT-04:inv']],
n:['The sheet is a stand-in for the OS prompt (NAT-AUTH). This prototype never asks for a passcode or biometrics.','The native owner binds account, exact request bytes, review, expiry and one-use authorization to a fresh platform key access. For a batch, that scope is the exact ordered manifest.','Cancel, backgrounding or timeout ends this authorization.','Showing a review never opens this prompt by itself.']},
{id:'SGN-02',f:'Sign',t:'Signing',c:'P',bar:'bare',v:[['ord','Ordinary'],['multi','Multiple recipients'],['batch','Independent batch'],['tex','TEX']],
b:v=>`<div class="home-center centered">${RING('mark',{cls:'mark spin',accent:[-40,40]})}<h3 class="ttl">Signing…</h3>${P('Keep this app open. This takes a few seconds.','lede')}</div>`+(v==='tex'?`<div class="group"><ol class="prog"><li>${ic('check','done')}<span>Step 1 of 2</span><em>Signed</em></li><li>${ic('clock')}<span>Step 2 of 2</span><em>Signing</em></li></ol></div>`:v==='batch'?`<div class="group"><ol class="prog"><li>${ic('check','done')}<span>Transaction 1 of 3</span><em>Signed</em></li><li>${ic('clock')}<span>Transaction 2 of 3</span><em>Signing</em></li><li>${ic('circle')}<span>Transaction 3 of 3</span><em>Waiting</em></li></ol></div>`:''),
sim:v=>[['signing completes','SGN-03:'+v],['check after unlock fails','ERR-01:sig'],...(v==='batch'?[['batch signing stops','ERR-02:partial']]:[]),['app backgrounded','ERR-02:bg']],
n:['Local step progress only; it says nothing about broadcast or mining.','The seed exists only in native memory here; buffers are cleared before the response appears.','No automatic retry or re-sign after an error.']},
{id:'SGN-03',f:'Sign',t:'Show to Vizor',c:'P',dock:1,v:[['ord','Ordinary'],['multi','Multiple recipients'],['batch','Independent batch'],['tex','TEX']],
b:v=>{const count=v==='tex'?2:v==='batch'?3:1,what=count===1?'signed response':`response with ${count} signed transactions`;return `<div class="hero centered intro"><h3 class="ttl">Scan this in Vizor</h3>${P('Open the signing screen in Vizor and point it here.','lede')}</div>`+QR(what,`Signed response${count>1?` · ${count} transactions`:''}`)+ASIDE(count>1?`One complete response with ${count} signed transactions. It may take several QR parts.`:'The response may take several QR parts.','qr');},
a:v=>B('Vizor scanned it','SGN-04:'+v,'primary')+B('Discard response','HOME-01','quiet'),
n:['The response QR is missing in the prototype; this placeholder is intentionally unscannable.','A display problem never causes silent re-signing. The response isn’t kept after leaving this screen.','Vizor verifies the response against its original PCZT.']},
{id:'SGN-04',f:'Sign',t:'Signed',c:'P',bar:'bare',dock:1,v:[['ord','Ordinary'],['multi','Multiple recipients'],['batch','Independent batch'],['tex','TEX']],
b:v=>{const title=v==='tex'?'Both steps signed':v==='batch'?'All 3 transactions signed':'Signed',copy=v==='tex'?'Vizor checks them, then sends step 1 and step 2 in order. This phone can’t see whether they reach the network.':v==='batch'?'Vizor checks the complete batch, then may submit each transaction. This phone can’t see any network outcome.':'This phone’s part is done. Vizor checks the signature, then sends the payment.';return `<div class="home-center centered">${RING('seal',{cls:'mark lg',accent:'full'})}<h3 class="ttl">${title}</h3>${P(copy,'lede')}</div>`+(['tex','batch'].includes(v)?N('warn','Signed does not mean sent.','Check every transaction in Vizor before retrying or paying again.'):'');},
a:()=>B('Back to home','HOME-01:signed','primary'),
co:v=>v==='tex'?texCo:v==='batch'?batchCo:'',
n:['The signer ends at Signed. Proving, broadcast, confirmation and partial-submission recovery belong to Vizor.','The seal impression reuses the ring with a full accent arc; it never implies Sent or Confirmed.']},
{id:'ERR-01',f:'Errors',t:'Can’t sign',c:'P',back:'HOME-01',close:1,dock:1,v:[['session','Session ended'],['acct','Other account'],['net','Other network'],['pool','Unsupported funds'],['plan','Steps don’t match'],['conflict','Batch transactions conflict'],['bad','Can’t be read'],['sig','Check after unlock failed']],
b:v=>STATUS('bad',E1[v][0],E1[v][1],'',E1[v][2])+(CMP[v]?`<div class="compare" role="group" aria-label="Mismatch"><div><span>${CMP[v][0][0]}</span><strong>${CMP[v][0][1]}</strong></div><div class="ne" aria-hidden="true">≠</div><div><span>${CMP[v][1][0]}</span><strong>${CMP[v][1][1]}</strong></div></div>`:'')+ASIDE(NOPART,'lock'),
a:()=>B('Back to home','HOME-01','primary'),
n:['All rejections happen before approval, except the check after unlock.','No automatic retry or re-sign. No partial signature leaves the phone.','The prototype rejects malformed or unsupported synthetic input today; binding to a real vault account is missing.']},
{id:'ERR-02',f:'Errors',t:'Signing stopped',c:'P',back:'HOME-01',close:1,dock:1,v:[['denied','Unlock denied'],['cancel','Cancelled'],['bg','App backgrounded'],['timeout','Timed out'],['lock','Too many attempts'],['partial','Batch stopped']],
b:v=>STATUS(['denied','cancel'].includes(v)?'info':'bad',E2[v][0],E2[v][1])+ASIDE(NOPART,'lock'),
a:v=>(['denied','cancel'].includes(v)?B('Back to review',reviewTarget(),'primary'):B('Scan request again','SCN-01:transaction','primary'))+B('Back to home','HOME-01','quiet'),
n:['The authorization is consumed or invalidated and can’t sign a later request.','For a TEX plan or independent batch, no partial response leaves the phone. In-memory partial signatures are discarded.','D6: whether denial or cancel keeps the review session or requires a rescan.']},
{id:'SET-01',f:'Settings',t:'Settings',bar:'large',c:'P',tab:'set',b:SETB,a:SETA,
n:['Erase and retire require explicit confirmation and a tested recovery path.','Theme and text size follow the OS; no in-app setting.']},
{id:'SET-02',f:'Settings',t:'Update guide',c:'P',back:'SET-01',dock:1,
b:()=>N('warn','No update lane is approved yet.','No Android or iOS distribution lane has been accepted. Don’t reconnect this signer or install an arbitrary package to work around that.')+`<section class="sect"><h3 class="sect-h">When a procedure exists</h3><div class="group pad"><ol class="steps-n"><li>Before any update, confirm your paper backup.</li><li>On an online device, get the release and verify its signing identity against an independently trusted reference.</li><li>Use the documented platform procedure only after offline installation and key continuity have been verified.</li><li>If the key becomes unavailable, use the recovery flow. Don’t delete or reinstall the app as a repair.</li></ol></div></section>`,
a:()=>B('Done','SET-01','primary'),
n:['D9: Android removable-media sideload and iOS lanes are candidates, not decided.','Fingerprint verification method and trust anchor are undecided.']},
{id:'SET-03',f:'Settings',t:'Settings',bar:'large',c:'P',tab:'set',back:'SET-01',dlg:1,v:[['erase','Erase wallet'],['retire','Retire phone']],b:SETB,a:SETA,
n:['Dialog route: Escape or Cancel closes it and returns focus.','Deletes app-owned custody material only. iOS Keychain survival after deletion must be observed.','Retirement after possible exposure needs a fresh wallet first.']}
];
const map=Object.fromEntries(S.map(s=>[s.id,s]));
const CAP={I:['impl','Implemented in review prototype (synthetic only)'],P:['prop','Proposed · not implemented'],U:['open','Unresolved · needs a decision']};
const FLOW=[['HOME-01',id=>/^(HOME|SEC|ACC|RCV|LCK)/.test(id)],['ONB-01',id=>/^(ONB|VLT-0[123])/.test(id)],['SCN-01:transaction',id=>/^(SCN|REV)/.test(id)||(/^SGN/.test(id)&&intent==='ord')],['BAT-01:new',id=>/^BAT/.test(id)||(/^SGN/.test(id)&&intent==='batch')],['MUL-01',id=>/^MUL/.test(id)||(/^SGN/.test(id)&&intent==='multi')],['TEX-01',id=>/^TEX/.test(id)||(/^(SGN|REV-02)/.test(id)&&intent==='tex')],['ERR-01:net',id=>/^ERR/.test(id)],['VLT-04',id=>id==='VLT-04'],['SET-01',id=>/^SET/.test(id)]];

/* ───────── State and routing (behavior preserved) ───────── */
const dlg=$('#dlg');let cur='',vv='',last=null,dialogReturn='',profile='',vaultMode='create',vaultOrigin='VLT-01',checklistOrigin='ONB-01',reviewState='std',backupConfirmed=false,scanPurpose='transaction',intent='ord',batchItem='1';
const openedSteps=new Set(),openedPayments=new Set();
const fn=(x,v)=>typeof x==='function'?x(v):x;
function go(g,focus=true){let [id,v]=g.split(':');
const requestedVariant=v;
if(id==='SCN-01'&&!v)scanPurpose='transaction';
if(id==='SCN-01'&&['address','transaction'].includes(v)){scanPurpose=v;v='ask';}
const s=map[id];if(!s)return;
// Fee and memo round trips omit a variant; retain the exact ordinary review.
if(id==='REV-01'&&!v)v=reviewState;
v=s.v?(s.v.some(x=>x[0]===v)?v:s.v[0][0]):'';
if(['HOME-01','LCK-01','ONB-01','SCN-01'].includes(id)){openedSteps.clear();openedPayments.clear();batchItem='1';intent='ord';reviewState='std';}
if(id==='ONB-01'){profile='';backupConfirmed=false;vaultMode='create';checklistOrigin='ONB-01';}
if(id==='ONB-02'&&cur==='SEC-01')checklistOrigin='SEC-01';
if(id==='ONB-02'&&cur==='ONB-01')checklistOrigin='ONB-01';
if(id==='ONB-03'&&v!=='no')profile=['sb','tee','ios'].includes(v)?v:'sb';
if(id==='ONB-03'&&v==='no')profile='';
if(id==='VLT-02'&&['create','restore'].includes(v)){vaultMode=v;backupConfirmed=false;if(cur==='VLT-04')vaultOrigin='VLT-04:'+vv;else if(cur!=='VLT-03')vaultOrigin='VLT-01';}
if(id==='VLT-03'&&v==='ok')backupConfirmed=true;
if(id==='REV-01'){intent='ord';reviewState=['std','memo'].includes(v)?v:reviewState;v=reviewState;}
if(id==='MUL-01')intent='multi';
if(id.startsWith('BAT-'))intent='batch';
if(id==='BAT-01'&&requestedVariant==='new'){openedPayments.clear();batchItem='1';}
if(id==='BAT-02'){batchItem=v;openedPayments.add(v);}
if(id.startsWith('TEX-'))intent='tex';
if(id.startsWith('SGN-'))intent=v;
if(id==='TEX-02')openedSteps.add(v==='2'?'2':'1');
if(id==='ERR-01'||id==='VLT-04'){openedSteps.clear();openedPayments.clear();batchItem='1';}
if(id==='ERR-02'&&!['denied','cancel'].includes(v)){openedSteps.clear();openedPayments.clear();batchItem='1';}
if(id==='SGN-01'&&v==='tex'&&openedSteps.size!==2){go('TEX-03:batch',focus);return;}
if(id==='SGN-01'&&v==='batch'&&openedPayments.size!==3){go('BAT-03',focus);return;}
if(id==='SET-03')dialogReturn='SET-03:'+(v==='retire'?'retire':'erase');
cur=id;vv=v;render(focus);history.replaceState(null,'','#'+cur+(vv?':'+vv:''));}

/* ───────── Rendering ───────── */
const TABS=[['home','HOME-01','Home','home'],['sec','SEC-01','Security','shield'],['set','SET-01','Settings','sliders']];
$('#tabs').innerHTML=TABS.map(([k,g,l,i])=>`<button type="button" data-go="${g}" data-tab="${k}">${ic(i)}<span>${l}</span></button>`).join('');
$('#ws-mark').outerHTML=RING('mark').replace('class="ring "','class="ring" id="ws-mark"');
function render(focus){const s=map[cur],ph=$('#phone');
const bar=$('#appbar');bar.className='appbar'+(s.bar?' '+s.bar:'');
$('#scr-title').textContent=cur==='SCN-02'&&scanPurpose==='address'?'Scan receiving address':(s.h||s.t);
const bk=fn(s.back,vv),b=$('#back');b.hidden=!bk||s.bar==='large';if(bk)b.dataset.go=bk;
b.setAttribute('aria-label',s.close?'Close':'Back');b.innerHTML=ic(s.close?'close':'back');
$('#scr').innerHTML=s.b(vv);const act=$('#act');act.innerHTML=s.a?s.a(vv):'';act.className='act'+(s.dock?' dock':' flow');
ph.classList.toggle('tabbed',!!s.tab);
const tb=$('#tabs');tb.hidden=!s.tab;tb.querySelectorAll('button').forEach(x=>x.dataset.tab===s.tab?x.setAttribute('aria-current','page'):x.removeAttribute('aria-current'));
$('#view').scrollTop=0;
$('#route').value=cur;
const vs=$('#variant');vs.innerHTML=(s.v||[['','Single state']]).map(([k,l])=>`<option value="${k}">${l}</option>`).join('');vs.disabled=!s.v;vs.value=vv;
document.querySelectorAll('.ws-flows button').forEach(x=>{const f=FLOW.find(r=>r[0]===x.dataset.go);f&&f[1](cur)?x.setAttribute('aria-current','true'):x.removeAttribute('aria-current');});
$('#a-id').textContent=cur+(vv?' · '+vv:'');
const cp=$('#a-cap');cp.className='cap '+CAP[s.c][0];cp.textContent=CAP[s.c][1];
$('#a-back').textContent=bk||'None';
$('#a-notes').innerHTML=(s.n||[]).map(x=>`<li>${x}</li>`).join('');
const sm=fn(s.sim,vv)||[];$('#a-sim').innerHTML=sm.length?sm.map(([l,g])=>`<button type="button" data-go="${g}">${l}</button>`).join(''):'<p>No simulated events on this screen.</p>';
const co=fn(s.co,vv);$('#a-co').hidden=!co;$('#a-co-b').innerHTML=co||'';
$('#live').textContent=`Showing ${cur}, ${s.t}`;
if(focus)$('#scr-title').focus({preventScroll:true});
if(s.dlg)openReset(vv);}
function placeDlg(){if(!dlg.open)return;const narrow=matchMedia('(max-width:31.99rem)').matches;if(narrow){dlg.style.cssText='';return;}const r=$('#phone').getBoundingClientRect(),w=dlg.offsetWidth,h=dlg.offsetHeight;dlg.style.margin='0';dlg.style.left=Math.max(8,r.left+(r.width-w)/2)+'px';dlg.style.top=Math.max(8,Math.min(r.top+(r.height-h)/2,innerHeight-h-8))+'px';}
function openDlg(t,body,acts){if(dlg.open)return;last=document.activeElement;$('#dlg-t').textContent=t;$('#dlg-b').innerHTML=body;$('#dlg-a').innerHTML=acts;dlg.style.setProperty('--ts',$('#phone').style.getPropertyValue('--ts')||1);dlg.showModal();placeDlg();}
function openReset(v){const r=v==='retire';openDlg(r?'Retire this phone?':'Erase wallet from this phone?',P(r?'This erases the wallet from this app. Then reset the phone in system settings. If anyone may have seen your recovery phrase, create a new wallet on another signer and move your funds first.':'This deletes the wallet key and account data from this app. Your funds stay on the network, and only your recovery phrase can restore access.')+'<label class="chk1"><input type="checkbox" id="rc" aria-describedby="rc-err"><span>I have my recovery phrase on paper and checked it</span></label><p id="rc-err" class="err" hidden>'+ic('stop')+'<span>Confirm that you have your recovery phrase. Without it, this wallet can’t be restored.</span></p>','<button type="button" class="btn danger" data-act="erase">'+(r?'Erase and retire':'Erase wallet')+'</button><button type="button" class="btn quiet" data-close autofocus>Cancel</button>');}
dlg.addEventListener('close',()=>{if(cur==='SET-03'){cur='SET-01';vv='';render(false);history.replaceState(null,'','#SET-01');}const opener=dialogReturn?document.querySelector(`#act [data-go="${dialogReturn}"]`):null;(opener||(last&&last.isConnected?last:$('#scr-title'))).focus();dialogReturn='';});
const barH=()=>document.documentElement.style.setProperty('--bar-h',$('.ws-bar').offsetHeight+'px');
addEventListener('resize',()=>{placeDlg();barH();});barH();
function checkList(){const bx=[...document.querySelectorAll('#chk input')],miss=bx.filter(x=>!x.checked),er=$('#chk-err');bx.forEach(x=>{x.removeAttribute('aria-describedby');x.setAttribute('aria-invalid',String(!x.checked))});
if(miss.length){er.hidden=false;er.innerHTML=`${ic('stop')}<span>Check all ${bx.length} items to continue. ${miss.length} not checked yet.</span>`;miss[0].setAttribute('aria-describedby','chk-err');miss[0].focus();}else go(checklistOrigin==='SEC-01'?'SEC-01':'ONB-03');}
function erase(){const rc=$('#rc');if(!rc.checked){$('#rc-err').hidden=false;rc.setAttribute('aria-invalid','true');rc.focus();return;}dlg.close();go('ONB-01');$('#live').textContent='Simulated: wallet erased. Showing first run.';}
document.addEventListener('click',e=>{const t=e.target.closest('button');if(!t)return;
if(t.dataset.go)go(t.dataset.go);
else if(t.dataset.mock!==undefined)openDlg('Not in this prototype',P(esc(t.dataset.mock)),'<button type="button" class="btn primary" data-close>Close</button>');
else if(t.dataset.act==='chk')checkList();
else if(t.dataset.act==='erase')erase();
else if(t.hasAttribute('data-close'))dlg.close();});
const rs=$('#route');[...new Set(S.map(s=>s.f))].forEach(f=>{const g=document.createElement('optgroup');g.label=f;S.filter(s=>s.f===f).forEach(s=>{const o=document.createElement('option');o.value=s.id;o.textContent=`${s.id} · ${s.t}`;g.append(o)});rs.append(g)});
rs.addEventListener('change',e=>go(e.target.value,false));
$('#variant').addEventListener('change',e=>go(cur+':'+e.target.value,false));
$('#ts').addEventListener('change',e=>{const p=$('#phone');p.style.setProperty('--ts',e.target.value);p.classList.toggle('big-text',Number(e.target.value)>=2);});
const th=$('#theme');function setTheme(t){const r=document.documentElement;r.classList.add('no-tr');r.dataset.theme=t;const n=t==='dark'?'light':'dark';th.innerHTML=ic(n==='light'?'sun':'moon');th.setAttribute('aria-label',`Switch to ${n} theme`);void r.offsetHeight;requestAnimationFrame(()=>r.classList.remove('no-tr'));}
th.addEventListener('click',()=>setTheme(document.documentElement.dataset.theme==='dark'?'light':'dark'));
setTheme(matchMedia('(prefers-color-scheme: light)').matches?'light':'dark');
const nt=$('#notes-t'),ws=$('#ws');function setNotes(open){nt.setAttribute('aria-expanded',String(open));nt.setAttribute('aria-label',open?'Hide reviewer notes':'Show reviewer notes');nt.innerHTML=ic('panel');$('#notes-b').hidden=!open;ws.classList.toggle('notes-closed',!open);}
nt.addEventListener('click',()=>setNotes(nt.getAttribute('aria-expanded')!=='true'));
setNotes(matchMedia('(min-width:72rem)').matches);
window.addEventListener('hashchange',()=>{const h=decodeURIComponent(location.hash.slice(1));if(map[h.split(':')[0]])go(h,false);});
const h0=decodeURIComponent(location.hash.slice(1));go(map[h0.split(':')[0]]?h0:'HOME-01',false);
