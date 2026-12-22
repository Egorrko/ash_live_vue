// BEAM terms in JS. What cannot be exact is a Refuse, never "almost the same".
export class Refuse extends Error{}
export class Raise extends Error{}
export const stats={order:0}; export const cfg={strictOrder:true};
const refuse=m=>{throw new Refuse(m)}; export const raise=(m='error')=>{throw new Raise(m)};
class Atom{constructor(n){this.n=n}}
const atoms=new Map();
export const A=n=>{if(n==='true')return true;if(n==='false')return false;if(n==='nil')return null;let a=atoms.get(n);if(!a)atoms.set(n,a=new Atom(n));return a};
class Fl{constructor(v){this.v=v}} export const F=v=>new Fl(v); export {Fl};
const fl=v=>Number.isFinite(v)?new Fl(v):raise('arith');
export class T{constructor(a){this.a=a}}
export class C{constructor(h,t){this.h=h;this.t=t}} export const NIL=new(class Nil{});
export class M{constructor(m){this.m=m}}
export const cons=(xs,t)=>{for(let i=xs.length-1;i>=0;i--)t=new C(xs[i],t);return t}; export const list=xs=>cons(xs,NIL);
export const arr=l=>{const r=[];while(l instanceof C){r.push(l.h);l=l.t}if(l!==NIL)raise('badlist');return r};
const isA=x=>x===null||typeof x==='boolean'||x instanceof Atom; const an=x=>x===null?'nil':typeof x==='boolean'?String(x):x.n;
const int=x=>typeof x==='number'; const num=x=>int(x)||x instanceof Fl; const nv=x=>int(x)?x:x instanceof Fl?x.v:raise('arith');
const safe=r=>Number.isSafeInteger(r)?(r===0?0:r):refuse('bigint');
// a map key: primitives and atoms as they are, the rest as a string with a prefix no text has
const key=x=>x===null||typeof x!=='object'||x instanceof Atom?(typeof x==='function'?refuse('fun key'):x):'\uD800'+ser(x);
const ser=x=>int(x)?'i'+x:typeof x==='string'?'s'+x.length+':'+x:isA(x)?'a'+an(x)+';':x instanceof Fl?'f'+(Object.is(x.v,-0)?'-0':x.v)+';':x instanceof T?'t('+x.a.map(ser).join(',')+')':x===NIL?'[]':x instanceof C?'l('+ser(x.h)+'|'+ser(x.t)+')':x instanceof M?'m('+[...x.m.values()].map(([k,v])=>ser(k)+'='+ser(v)).sort().join(',')+')':refuse('key');
export const eq=(a,b)=>{for(;;){if(a===b)return true;if(a===null||b===null||typeof a!=='object'||typeof b!=='object')return false;
 if(a instanceof Fl)return b instanceof Fl&&Object.is(a.v,b.v);
 if(a instanceof C){if(!(b instanceof C)||!eq(a.h,b.h))return false;a=a.t;b=b.t;continue}
 if(a instanceof T)return b instanceof T&&a.a.length===b.a.length&&a.a.every((x,i)=>eq(x,b.a[i]));
 if(a instanceof M){if(!(b instanceof M)||a.m.size!==b.m.size)return false;for(const[k,e]of a.m){const f=b.m.get(k);if(!f||!eq(e[1],f[1]))return false}return true}
 return false}};
const rank=x=>num(x)?0:isA(x)?1:typeof x==='function'?refuse('cmp fun'):x instanceof T?5:x instanceof M?6:x===NIL?7:x instanceof C?7:8;
const cs=(a,b)=>{const n=Math.min(a.length,b.length);let i=0;while(i<n&&a.charCodeAt(i)===b.charCodeAt(i))i++;if(i===n)return a.length-b.length;if(i>0&&(a.charCodeAt(i-1)&0xFC00)===0xD800)i--;return a.codePointAt(i)-b.codePointAt(i)};
export const cmp=(a,b,ex=false)=>{for(;;){if(a===b)return 0;const r=rank(a),s=rank(b);if(r!==s)return r-s;
 if(r===0){if(ex&&int(a)!==int(b))return int(a)?-1:1;const x=nv(a),y=nv(b);return x<y?-1:x>y?1:ex&&!Object.is(x,y)?(Object.is(x,-0)?-1:1):0} if(r===1)return cs(an(a),an(b)); if(r===8)return cs(a,b);
 if(r===5){if(a.a.length!==b.a.length)return a.a.length-b.a.length;for(let i=0;i<a.a.length;i++){const c=cmp(a.a[i],b.a[i],ex);if(c)return c}return 0}
 if(r===7){if(a===NIL)return -1;if(b===NIL)return 1;const c=cmp(a.h,b.h,ex);if(c)return c;a=a.t;b=b.t;continue}
 if(a.m.size!==b.m.size)return a.m.size-b.m.size;const ka=[...a.m.values()].sort((x,y)=>kc(x[0],y[0])),kb=[...b.m.values()].sort((x,y)=>kc(x[0],y[0]));
 for(let i=0;i<ka.length;i++){const c=kc(ka[i][0],kb[i][0]);if(c)return c}for(let i=0;i<ka.length;i++){const c=cmp(ka[i][1],kb[i][1],ex);if(c)return c}return 0}};
const kc=(a,b)=>cmp(a,b,true);
// Order of a map: the BEAM defines it only up to 32 keys, and not for atoms
const ents=m=>{const e=[...m.m.values()];if(e.length<2)return e;if(e.length>32||e.filter(x=>isA(x[0])).length>1){stats.order++;if(cfg.strictOrder)refuse('map order')}return e.sort((x,y)=>kc(x[0],y[0]))};
const free=m=>[...m.m.values()]; // the order does not change the result
export const map=ps=>{const m=new Map();for(const p of ps)m.set(key(p[0]),p);return new M(m)};
const mm=m=>m instanceof M?m.m:raise('badmap');
export const mget=(m,k)=>{const e=m.m.get(key(k));return e?e[1]:undefined};
export const mput=(m,k,v)=>{const n=new Map(mm(m));n.set(key(k),[k,v]);return new M(n)};
export const mupd=(m,ps)=>{const n=new Map(mm(m));for(const p of ps){const k=key(p[0]);if(!n.has(k))raise('badkey');n.set(k,p)}return new M(n)};
export const isStruct=(m,s)=>m instanceof M&&mget(m,A('__struct__'))===s?m:raise('badstruct');
export const dot=(m,k)=>{if(m instanceof M){const v=mget(m,k);return v===undefined?raise('badkey'):v}return isA(m)&&m!==null&&typeof m!=='boolean'?refuse('module call'):raise('badmap')};
export const truthy=x=>x!==false&&x!==null; export const bool=x=>typeof x==='boolean'?x:raise('badbool');
export const guard=f=>{try{return f()===true}catch(e){if(e instanceof Refuse)throw e;return false}};
export const noClause=()=>raise('function_clause'),noCase=()=>raise('case_clause'),noCond=()=>raise('cond_clause'),noMatch=()=>raise('badmatch');
export const rescuable=e=>{if(e instanceof Refuse)throw e};
export const fun=(f,n)=>typeof f==='function'&&f.length===n?f:raise('badfun'); export const bin=x=>typeof x==='string'?x:raise('badbin');
const S=n=>A('Elixir.'+n), sname=m=>{const s=mget(m,A('__struct__'));return s===undefined?undefined:an(s)};
const range=m=>{const f=dot(m,A('first')),l=dot(m,A('last')),s=dot(m,A('step')),r=[];if(s>0)for(let i=f;i<=l;i+=s)r.push(i);else for(let i=f;i>=l;i+=s)r.push(i);return r};
export const iter=e=>{if(e===NIL||e instanceof C)return arr(e);if(e instanceof M){const s=sname(e);if(s===undefined)return ents(e).map(x=>new T(x));if(s==='Elixir.Range')return range(e);if(s==='Elixir.MapSet')return ents(dot(e,A('map'))).map(x=>x[0]);return refuse('enumerable '+s)}return typeof e==='function'?refuse('stream'):raise('protocol')};
export const into=(c,xs)=>{if(c===NIL)return list(xs);if(typeof c==='string')return c+xs.map(bin).join('');if(c instanceof C)return refuse('into list');const s=sname(c);if(s===undefined){const n=new Map(c.m);for(const x of xs){if(!(x instanceof T)||x.a.length!==2)raise();n.set(key(x.a[0]),x.a)}return new M(n)}if(s==='Elixir.MapSet')return mput(c,A('map'),xs.reduce((m,x)=>mput(m,x,NIL),dot(c,A('map'))));return refuse('into '+s)};
// --- numbers
const ar=(a,b,f)=>int(a)&&int(b)?safe(f(a,b)):fl(f(nv(a),nv(b))); const ii=(a,b)=>int(a)&&int(b)||raise('arith');
export const add=(a,b)=>ar(a,b,(x,y)=>x+y),sub=(a,b)=>ar(a,b,(x,y)=>x-y),mul=(a,b)=>ar(a,b,(x,y)=>x*y),sub1=a=>int(a)?safe(-a):fl(-nv(a)),add1=a=>(nv(a),a);
export const fdiv=(a,b)=>{const y=nv(b);nv(a);return y===0?raise('arith'):fl(nv(a)/y)};
export const erlang_div_2=(a,b)=>(ii(a,b),b===0?raise('arith'):safe(Math.trunc(a/b))===Math.trunc(a/b)&&Math.abs(a)<2**52?safe(Math.trunc(a/b)):safe(Number(BigInt(a)/BigInt(b)))),erlang_rem_2=(a,b)=>(ii(a,b),b===0?raise('arith'):safe(a%b));
const big=f=>(a,b)=>(ii(a,b),safe(Number(f(BigInt(a),BigInt(b)))));
export const erlang_band_2=big((a,b)=>a&b),erlang_bor_2=big((a,b)=>a|b),erlang_bxor_2=big((a,b)=>a^b),erlang_bsr_2=big((a,b)=>b>=0n?a>>b:a<<-b),erlang_bsl_2=big((a,b)=>b>64n?refuse('bigint'):b>=0n?a<<b:a>>-b);
export const erlang_abs_1=a=>int(a)?Math.abs(a):fl(Math.abs(nv(a))),erlang_floor_1=a=>int(a)?a:safe(Math.floor(nv(a))),erlang_ceil_1=a=>int(a)?a:safe(Math.ceil(nv(a))),erlang_trunc_1=a=>int(a)?a:safe(Math.trunc(nv(a))),erlang_float_1=a=>fl(nv(a));
export const erlang_round_1=a=>{if(int(a))return a;const v=nv(a),x=Math.abs(v),f=Math.floor(x);return safe(Math.sign(v)*(x-f>=0.5?f+1:f))};
export const math_pi_0=()=>F(Math.PI),math_sqrt_1=a=>nv(a)<0?raise('arith'):fl(Math.sqrt(nv(a))),math_floor_1=a=>fl(Math.floor(nv(a))),math_ceil_1=a=>fl(Math.ceil(nv(a))),math=(f,...a)=>fl(Math[f](...a.map(nv)));
export const eqn=(a,b)=>cmp0(a,b),nen=(a,b)=>!cmp0(a,b),ne=(a,b)=>!eq(a,b),lt=(a,b)=>cmp(a,b)<0,gt=(a,b)=>cmp(a,b)>0,le=(a,b)=>cmp(a,b)<=0,ge=(a,b)=>cmp(a,b)>=0;
const cmp0=(a,b)=>typeof a==='function'||typeof b==='function'?a===b:cmp(a,b)===0;
export const erlang_max_2=(a,b)=>cmp(a,b)>=0?a:b,erlang_min_2=(a,b)=>cmp(a,b)<=0?a:b,erlang_not_1=a=>!bool(a),erlang_xor_2=(a,b)=>bool(a)!==bool(b);
// --- types, tuples
export const erlang_is_atom_1=isA,erlang_is_binary_1=x=>typeof x==='string',erlang_is_bitstring_1=x=>typeof x==='string',erlang_is_boolean_1=x=>typeof x==='boolean',erlang_is_float_1=x=>x instanceof Fl,erlang_is_integer_1=int,erlang_is_number_1=num,erlang_is_list_1=x=>x===NIL||x instanceof C,erlang_is_map_1=x=>x instanceof M,erlang_is_tuple_1=x=>x instanceof T,erlang_is_function_1=x=>typeof x==='function',erlang_is_function_2=(x,n)=>typeof x==='function'&&x.length===n,erlang_is_pid_1=()=>false,erlang_is_reference_1=()=>false,erlang_is_port_1=()=>false;
export const erlang_is_map_key_2=(k,m)=>mm(m).has(key(k)),erlang_map_get_2=(k,m)=>{mm(m);const v=mget(m,k);return v===undefined?raise('badkey'):v},erlang_map_size_1=m=>mm(m).size;
const tup=t=>t instanceof T?t.a:raise('badtuple');
export const erlang_element_2=(i,t)=>int(i)&&i>=1&&i<=tup(t).length?t.a[i-1]:raise(),erlang_setelement_3=(i,t,v)=>{if(!(i>=1&&i<=tup(t).length))raise();const a=t.a.slice();a[i-1]=v;return new T(a)},erlang_tuple_size_1=t=>tup(t).length,erlang_tuple_to_list_1=t=>list(tup(t)),erlang_list_to_tuple_1=l=>new T(arr(l)),erlang_append_element_2=(t,x)=>new T([...tup(t),x]);
export const erlang_hd_1=l=>l instanceof C?l.h:raise(),erlang_tl_1=l=>l instanceof C?l.t:raise(),erlang_length_1=l=>{let n=0;while(l instanceof C){n++;l=l.t}return l===NIL?n:raise()};
export const append=(a,b)=>a===NIL?b:cons(arr(a),b),subtract=(a,b)=>{const x=arr(a);for(const y of arr(b)){const i=x.findIndex(z=>eq(z,y));if(i>=0)x.splice(i,1)}return list(x)};
export const erlang_atom_to_binary_1=a=>isA(a)?an(a):raise(),erlang_integer_to_binary_1=i=>int(i)?String(i):raise(),erlang_byte_size_1=s=>new TextEncoder().encode(bin(s)).length;
const pint=s=>/^[+-]?\d+$/.test(bin(s))?safe(Number(s)):raise(); export const erlang_binary_to_integer_1=pint,string_to_integer_1=pint;
// --- lists
const by=(i,x)=>x instanceof T&&x.a.length>=i?x.a[i-1]:undefined, srt=(xs,f)=>xs.sort(f);
export const lists_all_2=(f,l)=>{for(const x of arr(l))if(!bool(f(x)))return false;return true},lists_any_2=(f,l)=>{for(const x of arr(l))if(bool(f(x)))return true;return false},lists_foldl_3=(f,a,l)=>{for(;l instanceof C;l=l.t)a=f(l.h,a);return l===NIL?a:raise()},lists_foldr_3=(f,a,l)=>arr(l).reduceRight((x,y)=>f(y,x),a),lists_foreach_2=(f,l)=>{arr(l).forEach(x=>f(x));return A('ok')},lists_map_2=(f,l)=>list(arr(l).map(x=>f(x))),lists_filter_2=(f,l)=>list(arr(l).filter(x=>bool(f(x)))),lists_flatmap_2=(f,l)=>list(arr(l).flatMap(x=>arr(f(x))));
export const lists_flatten_1=l=>{const r=[],g=x=>{for(const y of arr(x))y===NIL||y instanceof C?g(y):r.push(y)};g(l);return list(r)},lists_mapfoldl_3=(f,a,l)=>{const r=[];for(const x of arr(l)){const t=f(x,a);if(!(t instanceof T)||t.a.length!==2)raise();r.push(t.a[0]);a=t.a[1]}return new T([list(r),a])};
export const lists_max_1=l=>l===NIL?raise():arr(l).reduce((a,x)=>cmp(x,a)>0?x:a),lists_min_1=l=>l===NIL?raise():arr(l).reduce((a,x)=>cmp(x,a)<0?x:a),lists_sum_1=l=>arr(l).reduce(add,0),lists_member_2=(x,l)=>arr(l).some(y=>eq(x,y)),lists_reverse_1=l=>{let r=NIL;for(;l instanceof C;l=l.t)r=new C(l.h,r);return l===NIL?r:raise()},lists_reverse_2=(l,t)=>{for(;l instanceof C;l=l.t)t=new C(l.h,t);return l===NIL?t:raise()};
export const lists_seq_3=(a,b,s)=>{ii(a,b);if(s===0||!int(s))raise();if(s>0?a-s>b:a-s<b)raise();const r=[];for(let i=a;s>0?i<=b:i>=b;i+=s)r.push(i);return list(r)},lists_seq_2=(a,b)=>lists_seq_3(a,b,1);
export const lists_sort_1=l=>list(srt(arr(l),(a,b)=>cmp(a,b))),lists_sort_2=(f,l)=>list(srt(arr(l),(a,b)=>bool(f(a,b))?(bool(f(b,a))?0:-1):1)),lists_usort_1=l=>list(srt(arr(l),cmp).filter((x,i,a)=>!i||cmp(a[i-1],x)!==0)),lists_keysort_2=(i,l)=>list(srt(arr(l),(a,b)=>{const x=by(i,a),y=by(i,b);return x===undefined||y===undefined?raise():cmp(x,y)}));
const kf=(k,i,l)=>arr(l).findIndex(x=>{const y=by(i,x);return y!==undefined&&cmp0(y,k)});
export const lists_keymember_3=(k,i,l)=>kf(k,i,l)>=0,lists_keyfind_3=(k,i,l)=>{const n=kf(k,i,l);return n<0?false:arr(l)[n]},lists_keydelete_3=(k,i,l)=>{const n=kf(k,i,l);return n<0?l:list(arr(l).toSpliced(n,1))},lists_keystore_4=(k,i,l,t)=>{const n=kf(k,i,l),a=arr(l);n<0?a.push(t):a.splice(n,1,t);return list(a)};
export const lists_append_1=l=>list(arr(l).flatMap(arr)),lists_append_2=append,lists_last_1=l=>l===NIL?raise():arr(l).at(-1),lists_nth_2=(n,l)=>{const a=arr(l);return n>=1&&n<=a.length?a[n-1]:raise()},lists_nthtail_2=(n,l)=>{while(n-->0)l=l instanceof C?l.t:raise();return l},lists_duplicate_2=(n,x)=>list(Array(n).fill(x)),lists_delete_2=(x,l)=>{const a=arr(l),i=a.findIndex(y=>eq(x,y));return i<0?l:list(a.toSpliced(i,1))},lists_split_2=(n,l)=>{const a=arr(l);return n<0||n>a.length?raise():new T([list(a.slice(0,n)),list(a.slice(n))])},lists_sublist_2=(l,n)=>n<0?raise():list(arr(l).slice(0,n)),lists_sublist_3=(l,s,n)=>s<1||n<0?raise():list(arr(l).slice(s-1,s-1+n)),lists_zip_2=(a,b)=>{const x=arr(a),y=arr(b);return x.length!==y.length?raise():list(x.map((v,i)=>new T([v,y[i]])))};
// --- maps
const from=ps=>new M(new Map(ps.map(p=>[key(p[0]),p])));
export const maps_find_2=(k,m)=>{mm(m);const v=mget(m,k);return v===undefined?A('error'):new T([A('ok'),v])},maps_get_2=(k,m)=>erlang_map_get_2(k,m),maps_get_3=(k,m,d)=>{mm(m);const v=mget(m,k);return v===undefined?d:v},maps_is_key_2=erlang_is_map_key_2,maps_put_3=(k,v,m)=>mput(m,k,v),maps_update_3=(k,v,m)=>mupd(m,[[k,v]]),maps_remove_2=(k,m)=>{const n=new Map(mm(m));n.delete(key(k));return new M(n)},maps_merge_2=(a,b)=>new M(new Map([...mm(a),...mm(b)]));
export const maps_fold_3=(f,a,m)=>{mm(m);for(const[k,v]of ents(m))a=f(k,v,a);return a},maps_from_list_1=l=>from(arr(l).map(x=>x instanceof T&&x.a.length===2?x.a:raise())),maps_from_keys_2=(l,v)=>from(arr(l).map(k=>[k,v])),maps_keys_1=m=>(mm(m),list(ents(m).map(e=>e[0]))),maps_values_1=m=>(mm(m),list(ents(m).map(e=>e[1]))),maps_to_list_1=m=>(mm(m),list(ents(m).map(e=>new T(e))));
export const maps_map_2=(f,m)=>(mm(m),from(free(m).map(([k,v])=>[k,f(k,v)]))),maps_filter_2=(f,m)=>(mm(m),from(free(m).filter(([k,v])=>bool(f(k,v))))),maps_without_2=(l,m)=>{const n=new Map(mm(m));for(const k of arr(l))n.delete(key(k));return new M(n)},maps_with_2=(l,m)=>{mm(m);return from(arr(l).map(k=>m.m.get(key(k))).filter(Boolean))},maps_take_2=(k,m)=>{mm(m);const v=mget(m,k);return v===undefined?A('error'):new T([v,maps_remove_2(k,m)])};
export const maps_iterator_1=m=>(mm(m),{it:ents(m),i:0}),maps_next_1=s=>s.i>=s.it.length?A('none'):new T([...s.it[s.i],{it:s.it,i:s.i+1}]);
export const sets_new_1=()=>map([]),sets_from_list_2=l=>maps_from_keys_2(l,NIL),sets_add_element_2=(x,s)=>mput(s,x,NIL),sets_del_element_2=maps_remove_2,sets_is_element_2=erlang_is_map_key_2,sets_size_1=erlang_map_size_1,sets_to_list_1=maps_keys_1,sets_union_2=maps_merge_2,sets_subtract_2=(a,b)=>new M(new Map([...mm(a)].filter(([k])=>!mm(b).has(k)))),sets_intersection_2=(a,b)=>new M(new Map([...mm(a)].filter(([k])=>mm(b).has(k))));
export const enumerable_reduce_3=(e,c,f)=>{for(const x of iter(e)){const t=an(c.a[0]);if(t==='halt')return new T([A('halted'),c.a[1]]);if(t==='suspend')refuse('suspend');c=f(x,c.a[1]);if(!(c instanceof T))raise()}const t=an(c.a[0]);return t==='suspend'?refuse('suspend'):new T([A(t==='halt'?'halted':'done'),c.a[1]])};
const size=e=>e instanceof M?(s=>s===undefined?e.m.size:s==='Elixir.MapSet'?mm(dot(e,A('map'))).size:iter(e).length)(sname(e)):iter(e).length;
export const enumerable_count_1=e=>new T([A('ok'),size(e)]),enumerable_member_2=(e,x)=>new T([A('ok'),e instanceof M&&sname(e)==='Elixir.MapSet'?mm(dot(e,A('map'))).has(key(x)):iter(e).some(y=>eq(x,y))]),enumerable_slice_1=e=>new T([A('ok'),size(e),(x=>list(iter(x)))]);
// --- strings
const seg=new Intl.Segmenter(undefined,{granularity:'grapheme'}), gr=s=>/^[\x20-\x7e\u0400-\u0482\u048a-\u052f]*$/.test(bin(s))?s.split(''):[...seg.segment(s)].map(x=>x.segment);
export const fstr=v=>{if(v===0)return Object.is(v,-0)?'-0.0':'0.0';const neg=v<0?'-':'',[m,e]=Math.abs(v).toExponential().split('e'),d=m.replace('.',''),p=+e+1,L=d.length,ex=()=>d[0]+'.'+(d.slice(1)||'0')+'e'+(p-1);if(Math.abs(v)>=2**53)return neg+ex();const cost=String(p-1).length+1+(L===1?2:1);if(p<=0)return neg+(2-p<=cost||p===0?'0.'+'0'.repeat(-p)+d:ex());if(p>=L)return neg+(p-L+2<=cost?d+'0'.repeat(p-L)+'.0':ex());return neg+d.slice(0,p)+'.'+d.slice(p)};
export const stringchars_to_string_1=x=>typeof x==='string'?x:int(x)?String(x):x===null?'':isA(x)?an(x):x instanceof Fl?fstr(x.v):x===NIL?'':x instanceof C?refuse('charlist'):undate(x)??(sname(x)!==undefined?refuse('String.Chars of a struct'):raise('protocol'));
const pats=p=>typeof p==='string'?[p]:p===NIL||p instanceof C?arr(p).map(bin):p instanceof M?refuse('regex'):raise();
export const string_contains_2=(s,p)=>pats(p).some(x=>bin(s).includes(x)),string_starts_with_2=(s,p)=>pats(p).some(x=>bin(s).startsWith(x)),string_ends_with_2=(s,p)=>pats(p).some(x=>bin(s).endsWith(x)),string_length_1=s=>gr(s).length,string_graphemes_1=s=>list(gr(s)),string_at_2=(s,i)=>gr(s).at(i)??null,string_valid_1=s=>bin(s).isWellFormed(),string_duplicate_2=(s,n)=>n<0?raise():bin(s).repeat(n),binary_copy_2=string_duplicate_2;
export const string_replace_3=(s,p,r)=>p instanceof Re?regex_replace_3(p,s,r):typeof p==='string'&&typeof r==='string'?(p===''?refuse('empty pattern'):bin(s).split(p).join(r)):refuse('replace');
const WS='[\\u0009-\\u000d\\u0020\\u0085\\u00a0\\u1680\\u2000-\\u200a\\u2028\\u2029\\u202f\\u205f\\u3000]', wt=new RegExp('^'+WS+'+|'+WS+'+$','g'), wsp=new RegExp('[\\u0009-\\u000d\\u0020\\u0085\\u1680\\u2000-\\u2006\\u2008-\\u200a\\u2028\\u2029\\u205f\\u3000]+');
export const string_trim_1=s=>bin(s).replace(wt,''),string_split_1=s=>list(bin(s).split(wsp).filter(x=>x!=='')),string_split_2=(s,p)=>p instanceof Re?regex_split_2(p,s):typeof p==='string'&&p!==''?list(bin(s).split(p)):refuse('split'),string_upcase_1=s=>/^[\x00-\x7f\u0400-\u045f]*$/.test(bin(s))?s.toUpperCase():refuse('upcase'),string_downcase_1=s=>/^[\x00-\x7f\u0400-\u045f]*$/.test(bin(s))?s.toLowerCase():refuse('downcase');
export const string_slice_3=(s,a,n)=>{const g=gr(s);if(!int(a)||!int(n)||n<0)raise();if(a<0)a=Math.max(a+g.length,0);return g.slice(a,a+n).join('')},string_slice_2=(s,r)=>{const g=gr(s);let f=dot(r,A('first')),l=dot(r,A('last')),st=dot(r,A('step'));if(st!==1)refuse('slice step');if(f<0)f=Math.max(f+g.length,0);if(l<0)l+=g.length;return g.slice(f,l+1<0?0:l+1).join('')},string_pad_leading_3=(s,n,p)=>gr(p).length!==1?refuse('pad'):p.repeat(Math.max(0,n-gr(s).length))+s;
export const integer_to_string_1=erlang_integer_to_binary_1,atom_to_string_1=erlang_atom_to_binary_1,integer_parse_1=s=>{const m=/^[+-]?\d+/.exec(bin(s));return m?new T([safe(Number(m[0])),s.slice(m[0].length)]):A('error')},integer_floor_div_2=(a,b)=>(ii(a,b),b===0?raise():safe(erlang_div_2(a,b)-(a%b!==0&&(a<0)!==(b<0)?1:0))),integer_mod_2=(a,b)=>(ii(a,b),b===0?raise():safe((r=>r!==0&&(r<0)!==(b<0)?r+b:r)(a%b)));
export const io_warn_1=()=>A('ok'),io_warn_once_3=()=>A('ok');
export const dyn=()=>refuse('dynamic module call');
export const erlang_binary_to_atom_1=s=>A(bin(s)),erlang_binary_to_existing_atom_1=erlang_binary_to_atom_1,enumerable_impl_for_1=e=>e===NIL||e instanceof C||e instanceof M?A('Elixir.Enumerable.Any'):null;
// exact decimal rounding of the binary value, a half goes away from zero (as Float.round)
export const float_round_2=(x,p)=>{if(int(x))x=F(x);if(!(x instanceof Fl)||!int(p)||p<0||p>15)raise('function_clause');const v=x.v;if(p===0)return F(Math.sign(v)*Math.round(Math.abs(v))||v*0);if(v===0||Math.abs(v)>=2**52)return x;let m=Math.abs(v),e=0;while(!Number.isInteger(m)){m*=2;e++}const n=BigInt(m)*10n**BigInt(p),d=1n<<BigInt(e);let q=n/d;if((n%d)*2n>=d)q++;const r=Number(q+'e-'+p);return F(v<0?-r:r)};
export const float_round_3=(x,p,mode)=>refuse('round mode'),float_to_string_1=x=>x instanceof Fl?fstr(x.v):raise();
export const access_get_3=(c,k,d)=>{if(c===null)return d;if(c instanceof M){if(sname(c)!==undefined)refuse('Access on struct');const v=mget(c,k);return v===undefined?d:v}if(c===NIL)return d;if(c instanceof C){if(!isA(k))return raise();const x=arr(c).find(y=>by(1,y)===k&&y.a.length===2);return x?x.a[1]:d}return raise('badaccess')};
export const access_get_and_update_3=(c,k,f)=>{if(!(c instanceof M)||sname(c)!==undefined)return c===null?raise():refuse('get_and_update');const v=mget(c,k),r=f(v===undefined?null:v);if(r instanceof T&&r.a.length===2)return new T([r.a[0],mput(c,k,r.a[1])]);return refuse('pop')};
class Ref{} export const erlang_make_ref_0=()=>new Ref(),kernel_inspect_1=()=>refuse('inspect'),kernel_inspect_2=()=>refuse('inspect');
const pw=(a,b,ok)=>{if(int(a)&&int(b)){if(b<0)raise('arith');if(b>1100&&Math.abs(a)>1)refuse('bigint');return safe(Number(BigInt(a)**BigInt(b)))}return ok?fl(Math.pow(nv(a),nv(b))):(nv(a),nv(b),refuse('inexact pow'))};
export const pow_strict=(a,b)=>pw(a,b,false),pow_approx=(a,b)=>pw(a,b,true);
export const enum_zip_2=(a,b)=>{const x=iter(a),y=iter(b);return list(x.slice(0,y.length).map((v,i)=>new T([v,y[i]])))};
export const erlang_iolist_to_binary_1=x=>typeof x==='string'?x:x===NIL?'':x instanceof C?erlang_iolist_to_binary_1(x.h)+erlang_iolist_to_binary_1(x.t):int(x)?refuse('iolist byte'):raise('badarg');

// --- regexes: see BothSides.Regex. Without /u PCRE sees bytes, so bytes here too
class Re{constructor(s,f,m){this.r=new RegExp(s,f+'g');this.bytes=m==='bytes'}}
const res=new Map();
export const regex=(s,f,m)=>{const k=m+f+s;let x=res.get(k);if(!x)res.set(k,x=new Re(s,f,m));return x};
const ascii=s=>/^[\x00-\x7f]*$/.test(s),utf=new TextEncoder(),un=new TextDecoder('utf-8',{fatal:true,ignoreBOM:true});
const feed=(e,s)=>e.bytes&&!ascii(bin(s))?Array.from(utf.encode(s),b=>String.fromCharCode(b)).join(''):bin(s);
const back=(e,s)=>{if(!e.bytes||ascii(s))return s;try{return un.decode(Uint8Array.from(s,c=>c.charCodeAt(0)))}catch{return refuse('invalid utf-8')}};
const re=e=>e instanceof Re?(e.r.lastIndex=0,e.r):raise();
const all=(e,s)=>{const x=[...feed(e,s).matchAll(re(e))];if(x.some(m=>m[0]===''))refuse('empty match');return x};
export const regex_match_2=(e,s)=>{const r=re(e);return r.test(feed(e,s))};
export const string_match_2=(s,e)=>typeof e==='string'?bin(s).includes(e):regex_match_2(e,s);
export const regex_run_2=(e,s)=>{const m=re(e).exec(feed(e,s));if(!m)return null;if(m.length>1&&/\)[*+{]/.test(e.r.source))refuse('captures in a loop');const a=[...m];while(a.at(-1)===undefined)a.pop();return list(a.map(x=>x===undefined?'':back(e,x)))};
// "\\1", "\\g{1}" are groups, "\\\\" is a backslash, any other backslash is itself
const template=s=>{const out=[];let i=0;for(const m of s.matchAll(/\\(?:g\{(\d+)\}|(\\)|(\d+)|(g\{))/g)){if(m[4])refuse('replacement');out.push(s.slice(i,m.index),m[2]??Number(m[1]??m[3]));i=m.index+m[0].length}out.push(s.slice(i));return out};
export const regex_replace_3=(e,s,to)=>{if(typeof to!=='string')refuse('replacement');const w=template(to),t=feed(e,s);let o='',i=0;for(const m of all(e,s)){o+=back(e,t.slice(i,m.index))+w.map(x=>typeof x==='string'?x:back(e,m[x]??'')).join('');i=m.index+m[0].length}return o+back(e,t.slice(i))};
export const regex_split_2=(e,s)=>{const t=feed(e,s),o=[];if(t==='')return list(['']);let i=0;for(const m of all(e,s)){o.push(back(e,t.slice(i,m.index)));i=m.index+m[0].length}o.push(back(e,t.slice(i)));return list(o)};
// --- dates: the ISO calendar only
const civil=(y,m,d)=>{y-=m<=2;const e=Math.floor(y/400),q=y-e*400,n=Math.floor((153*(m+(m>2?-3:9))+2)/5)+d-1;return e*146097+q*365+Math.floor(q/4)-Math.floor(q/100)+n};
const uncivil=z=>{const e=Math.floor(z/146097),o=z-e*146097,q=Math.floor((o-Math.floor(o/1460)+Math.floor(o/36524)-Math.floor(o/146096))/365),n=o-(365*q+Math.floor(q/4)-Math.floor(q/100)),p=Math.floor((5*n+2)/153),m=p<10?p+3:p-9;return [q+e*400+(m<=2),m,n-Math.floor((153*p+2)/5)+1]};
const long=(y,m)=>[31,y%4===0&&(y%100!==0||y%400===0)?29:28,31,30,31,30,31,31,30,31,30,31][m-1];
const iso=A('Elixir.Calendar.ISO'),DT=A('Elixir.Date'),mk=(y,m,d)=>map([[A('__struct__'),DT],[A('calendar'),iso],[A('year'),y],[A('month'),m],[A('day'),d]]);
const ymd=x=>{if(!(x instanceof M))raise();if(sname(x)!=='Elixir.Date'){if(mget(x,A('calendar'))!==undefined)refuse('not a Date');raise()}if(mget(x,A('calendar'))!==iso)refuse('calendar');return ['year','month','day'].map(k=>mget(x,A(k)))};
const okd=(y,m,d)=>y>=-9999&&y<=9999&&m>=1&&m<=12&&d>=1&&d<=long(y,m);
const two=n=>String(n).padStart(2,'0'),show=([y,m,d])=>(y<0?'-':'')+String(Math.abs(y)).padStart(4,'0')+'-'+two(m)+'-'+two(d);
const days=x=>civil(...ymd(x)),ofDays=z=>{const [y,m,d]=uncivil(z);if(y<-9999||y>9999)refuse('year');return mk(y,m,d)};
const err=x=>new T([A('error'),A(x)]),oks=x=>new T([A('ok'),x]);
export const date_from_iso8601_1=s=>{const m=/^([+-]?)(\d{4})-(\d\d)-(\d\d)$/.exec(bin(s));if(!m||s.endsWith('\n'))return err('invalid_format');const y=(m[1]==='-'?-1:1)*m[2]||0;return okd(y,+m[3],+m[4])?oks(mk(y,+m[3],+m[4])):err('invalid_date')};
export const date_new_3=(y,m,d)=>{ii(y,m);ii(d,d);return okd(y,m,d)?oks(mk(y,m,d)):err('invalid_date')};
export const date=s=>{const r=date_from_iso8601_1(s);return an(r.a[0])==='ok'?r.a[1]:null};
export const undate=x=>x instanceof M&&sname(x)==='Elixir.Date'?show(ymd(x)):null;
export const date_to_iso8601_1=x=>show(ymd(x)),date_to_string_1=date_to_iso8601_1,date_add_2=(x,n)=>{ii(n,n);return ofDays(days(x)+n)},date_diff_2=(a,b)=>days(a)-days(b);
export const date_compare_2=(a,b)=>{const d=days(a)-days(b);return A(d<0?'lt':d>0?'gt':'eq')},date_before_2=(a,b)=>days(a)<days(b),date_after_2=(a,b)=>days(a)>days(b);
export const date_day_of_week_1=x=>((days(x)+2)%7+7)%7+1,date_days_in_month_1=x=>{const [y,m]=ymd(x);return long(y,m)},date_beginning_of_month_1=x=>{const [y,m]=ymd(x);return mk(y,m,1)},date_end_of_month_1=x=>{const [y,m]=ymd(x);return mk(y,m,long(y,m))};
