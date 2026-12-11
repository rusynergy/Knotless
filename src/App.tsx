import { FragmentPanel, defaultFragment, type FragmentSettings } from './fragment';
import { QrScanner, ShareServer } from './qr';
import { version } from '../package.json';
import { selectInitialCore } from './core-selection';
import { DnsPanel, defaultDns, type DnsSettings } from './dns';
import { useCallback, useEffect, useRef, useState } from 'react';
import { listen } from '@tauri-apps/api/event';
import { Camera, Share2, Activity, ArrowDownToLine, ArrowUpRight, Check, Cpu, Globe2, LoaderCircle, Moon, Network, Plus, Power, RefreshCw, Search, Settings2, ShieldCheck, Sun, Terminal, Trash2, X, Zap } from 'lucide-react';
import { buildConfig, compileRouting, DEFAULT_RULES, needsLegacyCoreHint, parseVless, type Server } from './domain';
import { command, desktop, type Core, type Probe, type RuntimeStatus, type Telemetry } from './bridge';
import { errorText, languages, translator, type Language, type MessageKey } from './i18n';
import { mergeSubscriptionServers, subscriptionServers, type Subscription } from './subscriptions';
import { happProfile, type RoutingProfile } from './routing-profiles';

type Page = 'servers' | 'routing' | 'core' | 'logs' | 'settings';
type Result = { tcp?:number; tcpError?:string; https?:Probe; error?:string; busy?:boolean };
type Log = { at:string; text:string; error:boolean };
function read<T>(key:string,fallback:T):T { try { return JSON.parse(localStorage.getItem(`knotless.${key}`) || 'null') ?? fallback; } catch { return fallback; } }
const emptyTelemetry:Telemetry={session:'',downRate:0,upRate:0,downloaded:0,uploaded:0,available:false,health:'',detail:'',checkedAt:0};
const pages=[{id:'servers',icon:Globe2},{id:'routing',icon:Network},{id:'core',icon:Cpu},{id:'logs',icon:Terminal}] as const;
function bytes(n:number) { const i=Math.min(3,Math.floor(Math.log(Math.max(1,n))/Math.log(1024)));return `${(n/1024**i).toFixed(i?1:0)} ${['B','KB','MB','GB'][i]}`; }
function Traffic({data,samples,t}:{data:Telemetry;samples:Telemetry[];t:ReturnType<typeof translator>}) {
  const peak=Math.max(1024,...samples.flatMap(s=>[s.downRate,s.upRate]));
  const points=(key:'downRate'|'upRate')=>samples.map((s,i)=>`${(60-samples.length+i)*5},${70-s[key]/peak*65}`).join(' ');
  return <div className="traffic-panel"><div className="traffic-rates"><div><small>↓ {t('download')}</small><strong>{data.available?`${bytes(data.downRate)}/s`:'—'}</strong></div><div><small>↑ {t('upload')}</small><strong>{data.available?`${bytes(data.upRate)}/s`:'—'}</strong></div></div><svg viewBox="0 0 300 76" role="img" aria-label={t('traffic')}><path d="M0 70H300 M0 35H300" stroke="#ffffff15"/><polyline points={points('downRate')} fill="none" stroke="#c1f18b" strokeWidth="2"/><polyline points={points('upRate')} fill="none" stroke="#8ebce6" strokeWidth="2"/></svg><small>{data.available?`${t('total')}: ↓ ${bytes(data.downloaded)} · ↑ ${bytes(data.uploaded)}`:t('trafficUnavailable')}</small></div>;
}
export default function App(){
  const [update,setUpdate]=useState<string|null>(null);
  useEffect(()=>{
    if(!desktop)return;
    let active=true;
    const check=()=>command<string|null>('check_app_update').then(value=>{if(active)setUpdate(value);}).catch(()=>{});
    check();
    const timer=window.setInterval(check,6*60*60*1000);
    return ()=>{active=false;window.clearInterval(timer);};
  },[]);
  const [page,setPage]=useState<Page>('servers');
  const [servers,setServers]=useState<Server[]>(()=>read('servers',[]));
  const [selected,setSelected]=useState(()=>read('selected',''));
  const [routing,setRouting]=useState(()=>read('routing',DEFAULT_RULES));const [draft,setDraft]=useState(routing);
  const [routingProfiles,setRoutingProfiles]=useState(()=>read<RoutingProfile[]>('routingProfiles',[]));
  const [routingProfileId,setRoutingProfileId]=useState(()=>read('routingProfileId',''));
  const [profileName,setProfileName]=useState('');
  const [routingUrl,setRoutingUrl]=useState('');
  const [routingLoading,setRoutingLoading]=useState(false);
  const routingLoad=useRef(0);
  const [theme,setTheme]=useState(()=>read('theme','dark'));
  const [language,setLanguage]=useState<Language>(()=>{const l=read<Language>('language','ru');return languages.includes(l)?l:'ru';});const langRef=useRef(language);langRef.current=language;const t=translator(language);
  const [cores,setCores]=useState<Core[]>([]);const [core,setCore]=useState(()=>read('core',''));
  const [runtime,setRuntime]=useState<RuntimeStatus>({running:false,core:null,socksPort:10808,httpPort:10809,mode:'',name:'',busy:false,elevated:false});
  const [mode,setMode]=useState<'proxy'|'tun'>(()=>read('mode','tun'));
  const [minimizeToTray,setMinimizeToTray]=useState(()=>read('minimizeToTray',true));const [autoReconnect,setAutoReconnect]=useState(()=>read('autoReconnect',true));
  const [telemetry,setTelemetry]=useState(emptyTelemetry);const [samples,setSamples]=useState<Telemetry[]>([]);const sampleTime=useRef(0);
  const [subscriptions,setSubscriptions]=useState<Subscription[]>([]);const subGeneration=useRef(0);const [subBusy,setSubBusy]=useState('');
  const [subscriptionsReady,setSubscriptionsReady]=useState(false);
  const importedProfiles=subscriptions.flatMap(sub=>{
    if(!sub.routingHeader)return [];
    try {return [happProfile(sub.routingHeader,`sub:${sub.id}`,sub.name)];}
    catch {return [];}
  });
  const selectedRoutingProfile=[...routingProfiles,...importedProfiles].find(profile=>profile.id===routingProfileId);
  const managedRouting=routingProfileId.startsWith('sub:');
  const [results,setResults]=useState<Record<string,Result>>({});const [logs,setLogs]=useState<Log[]>([]);const [notice,setNotice]=useState('');const [busy,setBusy]=useState(false);const [batchBusy,setBatchBusy]=useState(false);
  const [modal,setModal]=useState<'server'|'subscription'|'share'|null>(null);const [importText,setImportText]=useState('');const [importError,setImportError]=useState('');const [subName,setSubName]=useState('');const [subUrl,setSubUrl]=useState('');const [sendHwid,setSendHwid]=useState(true);const [autoUpdate,setAutoUpdate]=useState(true);const [intervalHours,setIntervalHours]=useState(24);
  const [sharing,setSharing]=useState<Server|null>(null);const [scanning,setScanning]=useState(false);
  useEffect(()=>{setScanning(false);},[modal]);
  const [query,setQuery]=useState('');const [sort,setSort]=useState('name');const [release,setRelease]=useState('');const [releases,setReleases]=useState<string[]>([]);
  const [fragment,setFragment]=useState<FragmentSettings>(()=>read('fragment',defaultFragment));
  const [dns,setDns]=useState<DnsSettings>(()=>read('dns',defaultDns));
  const [testUrl,setTestUrl]=useState(()=>read('testUrl','https://www.gstatic.com/generate_204'));const [expected,setExpected]=useState(()=>read('expected',204));
  const picked=servers.find(s=>s.id===selected);
  const addLog=useCallback((text:string,error=false)=>setLogs(v=>[{at:new Date().toLocaleTimeString(),text,error},...v].slice(0,150)),[]);
  const fail=useCallback((e:unknown)=>{const m=errorText(e,langRef.current);setNotice(m);addLog(m,true);},[addLog]);
  const applyRouting=useCallback(async(source:string,id:string)=>{
    const compiled=compileRouting(source);
    if(desktop)await command('apply_connection_settings',{
      routing:{domainStrategy:compiled.domainStrategy||'AsIs',rules:compiled.rules},
      defaultTag:compiled.defaultTag,
    });
    setRouting(source);
    setRoutingProfileId(id);
    localStorage.setItem('knotless.routing',JSON.stringify(source));
    localStorage.setItem('knotless.routingProfileId',JSON.stringify(id));
  },[]);
  const managedSource=selectedRoutingProfile?.source;
  const lastManagedSync=useRef('');
  useEffect(()=>{
    if(!managedRouting||!subscriptionsReady||busy||runtime.busy)return;
    const source=managedSource ?? read('customRouting',DEFAULT_RULES);
    if(managedSource===routing){lastManagedSync.current='';return;}
    const key=JSON.stringify([routingProfileId,source]);
    if(lastManagedSync.current===key)return;
    lastManagedSync.current=key;
    setBusy(true);
    applyRouting(source,managedSource===undefined?'':routingProfileId)
      .then(()=>setDraft(source)).catch(fail).finally(()=>setBusy(false));
  },[managedRouting,subscriptionsReady,busy,runtime.busy,managedSource,routing,routingProfileId,applyRouting,fail]);
  const receiveTelemetry=useCallback((data:Telemetry)=>{setTelemetry(data);const now=Date.now();if(now-sampleTime.current>=900){sampleTime.current=now;setSamples(old=>[...(old.at(-1)?.session===data.session?old:[]),data].slice(-60));}},[]);
  const loadCores=useCallback(async(preserveSelection=false)=>{const list=await command<Core[]>('list_cores');setCores(list);const seen=read<string>('bundledCore','');setCore(current=>preserveSelection&&current&&list.some(c=>c.version===current)?current:selectInitialCore(current,list,seen));const bundled=list.find(c=>c.bundled)?.version;if(bundled)localStorage.setItem('knotless.bundledCore',JSON.stringify(bundled));},[]);
  const loadSubscriptions=useCallback(async()=>{const generation=++subGeneration.current;const list=await command<Subscription[]>('list_subscriptions');const updates=new Map<string,Server[]>();for(const sub of list){try{const parsed=await subscriptionServers(sub);updates.set(sub.id,parsed.servers);if(parsed.skipped)sub.error='subscriptionPartial';}catch(e){sub.error=String(e).replace(/^Error: /,'');}}if(generation!==subGeneration.current)return;setSubscriptions(list);setSubscriptionsReady(true);setServers(current=>mergeSubscriptionServers(current,list.map(s=>s.id),updates));},[]);
  useEffect(()=>{for(const [key,value] of Object.entries({servers,selected,core,mode,theme,language,minimizeToTray,autoReconnect}))localStorage.setItem(`knotless.${key}`,JSON.stringify(value));document.documentElement.dataset.theme=theme;document.documentElement.lang=language;},[servers,selected,core,mode,theme,language,minimizeToTray,autoReconnect]);
  useEffect(()=>{if(!selected||!servers.some(s=>s.id===selected))setSelected(servers[0]?.id||'');},[servers,selected]);
  useEffect(()=>{if(desktop)command('set_language',{language}).catch(fail);},[language,fail]);
  useEffect(()=>{if(desktop)command('set_auto_reconnect',{enabled:autoReconnect}).catch(fail);},[autoReconnect,fail]);
  useEffect(()=>{if(desktop)command('set_window_behavior',{minimizeToTray}).catch(fail);},[minimizeToTray,fail]);
  useEffect(()=>{if(!desktop)return;let profile=null;if(picked&&core)try{profile={version:core,config:buildConfig(picked,routing,false,fragment),mode,dns,name:picked.name};}catch{}command('set_connection_profile',{profile}).catch(fail);},[picked,core,routing,mode,dns,fragment,fail]);
  useEffect(()=>{if(!desktop)return;const stops=[listen<RuntimeStatus>('runtime-status',e=>setRuntime(e.payload)),listen<string>('knotless-error',e=>fail(e.payload)),listen<MessageKey>('connection-health',e=>addLog(translator(langRef.current)(e.payload),e.payload==='proxyPathFailed'||e.payload==='systemPathFailed')),listen<Telemetry>('telemetry',e=>receiveTelemetry(e.payload)),listen('subscriptions-changed',()=>loadSubscriptions().catch(fail))];loadCores().catch(fail);loadSubscriptions().catch(fail);const poll=()=>{command<RuntimeStatus>('runtime_status').then(setRuntime).catch(fail);command<Telemetry>('telemetry').then(receiveTelemetry).catch(()=>{});};poll();const timer=setInterval(poll,2500);const visible=()=>{if(!document.hidden){poll();loadSubscriptions().catch(fail);}};document.addEventListener('visibilitychange',visible);return()=>{clearInterval(timer);document.removeEventListener('visibilitychange',visible);stops.forEach(p=>p.then(stop=>stop()).catch(()=>{}));};},[fail,receiveTelemetry,loadCores,loadSubscriptions]);
  useEffect(()=>{if(!modal)return;setImportError('');const previous=document.activeElement as HTMLElement|null;const handler=(e:KeyboardEvent)=>{if(e.key==='Escape'&&!subBusy)setModal(null);if(e.key==='Tab'){const nodes=Array.from(document.querySelectorAll<HTMLElement>('.modal button:not(:disabled), .modal input, .modal textarea, .modal select'));const first=nodes[0],last=nodes.at(-1);if(e.shiftKey&&document.activeElement===first){e.preventDefault();last?.focus();}else if(!e.shiftKey&&document.activeElement===last){e.preventDefault();first?.focus();}}};window.addEventListener('keydown',handler);return()=>{window.removeEventListener('keydown',handler);previous?.focus();};},[modal,subBusy]);
  async function connect(){setBusy(true);try{if(runtime.running){await command('disconnect');addLog(t('disconnected'));}else{if(!picked)throw new Error(t('noServer'));if(!core)throw new Error(t('noCore'));await command('connect',{version:core,config:buildConfig(picked,routing,false,fragment),mode,dns,name:picked.name});addLog(`${t('checking')}: ${picked.name}`);}setRuntime(await command<RuntimeStatus>('runtime_status'));}catch(e){fail(e);}finally{setBusy(false);}}
  async function importServers(){try{if(modal==='subscription'){setSubBusy('new');await command('add_subscription',{name:subName,url:subUrl.trim(),sendHwid,autoUpdate,intervalHours});await loadSubscriptions();setSubName('');setSubUrl('');}else{const lines=importText.split(/\r?\n/).map(s=>s.trim()).filter(Boolean);if(!lines.length)throw new Error(t('linksHint'));const parsed=lines.map(parseVless);const existing=new Set(servers.map(s=>JSON.stringify(s.outbound)));const fresh=parsed.filter(s=>{const key=JSON.stringify(s.outbound);if(existing.has(key))return false;existing.add(key);return true;});if(!fresh.length)throw new Error(t('duplicate'));setServers(s=>[...s,...fresh]);if(fresh.some(needsLegacyCoreHint)){setNotice(t('legacyCoreHint'));addLog(t('legacyCoreHint'));}setImportText('');}addLog(t('imported'));setModal(null);}catch(e){setImportError(errorText(e,language));}finally{setSubBusy('');}}
  async function subscriptionAction(id:string,action:'refresh'|'remove'|'configure',changes:Partial<Subscription>={}){setSubBusy(id);try{const sub=subscriptions.find(s=>s.id===id)!;
    if(action==='remove'&&routingProfileId===`sub:${id}`){
      const fallback=read('customRouting',DEFAULT_RULES);
      await applyRouting(fallback,'');
      setDraft(fallback);
    }
    await command(`${action}_subscription`,action==='configure'?{id,autoUpdate:sub.autoUpdate,intervalHours:sub.intervalHours,sendHwid:sub.sendHwid,...changes}:{id});await loadSubscriptions();}catch(e){fail(e);await loadSubscriptions().catch(()=>{});}finally{setSubBusy('');}}
  async function testServer(server:Server){setResults(r=>({...r,[server.id]:{busy:true}}));const result:Result={};await Promise.all([command<number>('tcp_probe',{host:server.host,port:server.port}).then(ms=>{result.tcp=ms;}).catch(e=>{result.tcpError=errorText(e,language);}),(core?command<Probe>('https_probe',{version:core,config:buildConfig(server,'',true,fragment),url:testUrl,expected}):Promise.reject(t('noCore'))).then(p=>{result.https=p;}).catch(e=>{result.error=errorText(e,language);})]);setResults(r=>({...r,[server.id]:result}));addLog(`${server.name}: HTTPS ${result.https?`${result.https.ms} ${t('ms')}`:result.error}`,!!result.error);}
  async function testAll(){setBatchBusy(true);try{for(const server of servers)await testServer(server);}finally{setBatchBusy(false);}}
  async function changeCore(version:string,install=false){
    setBusy(true);
    try {
      if(install){
        await command('install_core',{version});
        await loadCores(true);
        addLog(`${t('installed')}: ${version}`);
      }
      if(desktop)await command('apply_connection_settings',{version});
      setCore(version);
    } catch(e){fail(e);} finally{setBusy(false);}
  }
  async function selectRouting(id:string){
    const profile=[...routingProfiles,...importedProfiles].find(item=>item.id===id);
    const source=profile?.source ?? read('customRouting',DEFAULT_RULES);
    routingLoad.current++;
    setRoutingLoading(false);
    setBusy(true);
    try {
      if(!routingProfileId && id) localStorage.setItem('knotless.customRouting', JSON.stringify(routing));
      await applyRouting(source,id);
      setDraft(source);
      setProfileName('');
    } catch(e){fail(e);} finally{setBusy(false);}
  }
  async function saveRouting(asProfile=false){
    setBusy(true);
    try {
      const current=asProfile?undefined:routingProfiles.find(profile=>profile.id===routingProfileId);
      const profile=current ? {...current,source:draft} : asProfile ?
        {id:crypto.randomUUID(),name:profileName.trim(),source:draft} : undefined;
      await applyRouting(draft,profile?.id ?? '');
      if(profile){
        if(!routingProfileId) localStorage.setItem('knotless.customRouting', JSON.stringify(routing));
        const next=[...routingProfiles.filter(item=>item.id!==profile.id),profile];
        setRoutingProfiles(next);
        localStorage.setItem('knotless.routingProfiles',JSON.stringify(next));
        setProfileName('');
      }else localStorage.setItem('knotless.customRouting',JSON.stringify(draft));
      addLog(t('saved'));
    } catch(e){fail(e);} finally{setBusy(false);}
  }
  async function deleteRouting(){
    setBusy(true);
    try {
      const fallback=read('customRouting',DEFAULT_RULES);
      await applyRouting(fallback,'');
      setDraft(fallback);
      const next=routingProfiles.filter(item=>item.id!==routingProfileId);
      setRoutingProfiles(next);
      localStorage.setItem('knotless.routingProfiles',JSON.stringify(next));
    } catch(e){fail(e);} finally{setBusy(false);}
  }
  async function loadRoutingUrl(){
    const generation=++routingLoad.current;
    setRoutingLoading(true);
    try {
      const source=await command<string>('fetch_routing_text',{url:routingUrl.trim()});
      if(generation!==routingLoad.current)return;
      compileRouting(source);
      setDraft(source);
    } catch(e){if(generation===routingLoad.current)fail(e);}
    finally{if(generation===routingLoad.current)setRoutingLoading(false);}
  }
  const visible=servers.filter(s=>`${s.name} ${s.host}`.toLowerCase().includes(query.toLowerCase())).sort((a,b)=>sort==='name'?a.name.localeCompare(b.name):(results[a.id]?.https?.ms??Infinity)-(results[b.id]?.https?.ms??Infinity));
  let routingError='';let ruleCount=0;try{ruleCount=compileRouting(draft).rules.length;}catch(e){routingError=language==='ru'?String(e).replace(/^Error: /,''):`${t('invalidRule')} (${String(e).match(/Строка (\d+)/)?.[1]||''})`;}
  const statusKey:MessageKey=!runtime.running?'disconnected':telemetry.health==='healthy'?'connected':telemetry.health==='degraded'?'degraded':telemetry.health==='recovering'?'recovering':'checking';
  const languageSelect=(compact=false)=><select className={compact?'language-compact':''} aria-label={t('language')} value={language} onChange={e=>setLanguage(e.target.value as Language)}><option value="ru">{compact?'RU':'Русский'}</option><option value="en">{compact?'EN':'English'}</option><option value="zh">中文</option></select>;
  const themeButton=<button className="icon-button" aria-label={t('theme')} onClick={()=>setTheme(theme==='dark'?'light':'dark')}>{theme==='dark'?<Sun size={16}/>:<Moon size={16}/>}</button>;
  return <div className="app-shell"><aside className="sidebar"><a className="brand" href="#" onClick={e=>{e.preventDefault();setPage('servers');}}><img className="brand-symbol" src={new URL('../src-tauri/icons/icon.svg',import.meta.url).href} alt=""/><span>Knotless<span className="brand-sub">FREEDOM, CONNECTED.</span></span></a><nav>{pages.map(p=><button key={p.id} className={`nav-item ${page===p.id?'active':''}`} onClick={()=>setPage(p.id)}><p.icon size={19}/>{t(p.id)}{p.id==='servers'&&<span className="nav-count">{servers.length}</span>}</button>)}</nav><div className="sidebar-bottom"><div className="core-mini"><span className="tiny-dot"/><div>Xray-core<small>{core||t('notInstalled')}</small></div><button className="icon-button" aria-label={t('core')} onClick={()=>setPage('core')}><ArrowUpRight size={16}/></button></div><button className={`nav-item ${page==='settings'?'active':''}`} onClick={()=>setPage('settings')}><Settings2 size={19}/>{t('settings')}</button><div className="sidebar-footer"><span>v{version}</span>{update&&<button className="icon-button" aria-label={t('downloadUpdate')+' v'+update} title={t('downloadUpdate')+' v'+update} onClick={()=>command('open_app_update',{version:update}).catch(fail)}><ArrowDownToLine size={16}/></button>}{languageSelect(true)}{themeButton}</div></div></aside>
  <main><div className="page-content">{notice&&<div className="notice" role="alert"><span>{notice}</span><button className="icon-button" aria-label={t('close')} onClick={()=>setNotice('')}><X size={16}/></button></div>}
  {page==='servers'&&<><section className={`connection-card ${runtime.running?'connected':''}`}><div className="connection-copy"><div className="status-label"><span className="tiny-dot"/>{t(runtime.running?(runtime.mode==='tun'?'tunActive':'proxyActive'):'ready')}</div><h2>{t(statusKey)}</h2><p>{runtime.running?runtime.name:t('chooseServer')}</p>{runtime.running&&telemetry.detail&&<p className="health-detail">{t(telemetry.detail==='SYSTEM_PATH_FAILED'?'systemPathFailed':'proxyPathFailed')}</p>}<div className="connection-actions"><button className="connect-button" disabled={busy||runtime.busy||(!runtime.running&&(!picked||!core))} onClick={connect}>{busy||runtime.busy?<LoaderCircle className="spin" size={18}/>:<Power size={18}/>} {t(runtime.running?'disconnect':'connect')}</button><span>{runtime.running?`Xray ${runtime.core}`:picked?.name||t('noServer')}<small>{runtime.running?t(runtime.mode==='tun'?'tun':'proxy'):core?`Xray ${core}`:t('noCore')}</small></span></div></div>{runtime.running?<Traffic data={telemetry} samples={samples} t={t}/>:<div className="orbit-art" aria-hidden="true"><div className="orbit o1"/><div className="orbit o2"/><div className="orbit o3"/><div className="orbit o4"/><div className="orbit-core"><ArrowUpRight size={46} strokeWidth={1.3}/></div><span className="orbit-point p1"/><span className="orbit-point p2"/></div>}</section>
  <section className="server-panel"><div className="section-heading"><h2>{t('myServers')} <span>{servers.length}</span></h2><div className="section-actions"><button className="secondary" disabled={!servers.length||batchBusy||!desktop} onClick={testAll}><Activity size={15}/>{t('checkAll')}</button><button className="secondary" onClick={()=>setModal('subscription')}><Plus size={15}/>{t('addSubscription')}</button><button className="primary" onClick={()=>setModal('server')}><Plus size={15}/>{t('addServer')}</button></div></div><div className="table-toolbar"><label className="search"><Search size={17}/><input aria-label={t('search')} placeholder={t('search')} value={query} onChange={e=>setQuery(e.target.value)}/></label><select aria-label={t('sort')} value={sort} onChange={e=>setSort(e.target.value)}><option value="name">{t('byName')}</option><option value="https">{t('byHttps')}</option></select></div>
  <div className="table-scroll"><table><thead><tr><th>{t('server')}</th><th>{t('protocol')}</th><th title={t('tcpDirectHint')}>TCP</th><th>{t('httpsVia')}</th><th/></tr></thead><tbody>{visible.map(s=>{const r=results[s.id];return <tr key={s.id} className={selected===s.id?'selected':''}><td><button className="server-select" onClick={()=>setSelected(s.id)}><span className="radio-dot">{selected===s.id&&<span/>}</span><span className="server-avatar"><Globe2 size={20}/></span><span><strong>{s.name}</strong><small>{s.host}:{s.port}</small>{s.subscriptionId&&<small>{subscriptions.find(v=>v.id===s.subscriptionId)?.name}</small>}</span></button></td><td><span className="protocol-tag">{s.protocol}</span><small className="transport">{s.security.toUpperCase()} · {s.transport}</small></td><td title={r?.tcpError||t('tcpDirectHint')} className={r?.tcp!==undefined?'latency':'muted'}>{r?.busy?'…':r?.tcp!==undefined?`${r.tcp} ${t('ms')}`:r?.tcpError?t('error'):'—'}</td><td><div title={r?.error} className={r?.https?'test-ok':r?.error?'test-error':'muted'}>{r?.busy?<LoaderCircle size={14} className="spin"/>:r?.https?<><Check size={13}/>{r.https.ms} {t('ms')} <span className="http-code">HTTP {r.https.status}</span></>:t(r?.error?'testFailed':'untested')}</div></td><td><div className="row-actions"><button className="icon-button" title={t('share')} aria-label={`${t('share')} ${s.name}`} onClick={()=>{setSharing(s);setModal('share');}}><Share2 size={16}/></button><button className="icon-button" aria-label={`${t('test')} ${s.name}`} disabled={r?.busy||batchBusy||!desktop} onClick={()=>testServer(s)}><Zap size={16}/></button>{!s.subscriptionId&&<button className="icon-button delete" aria-label={`${t('remove')} ${s.name}`} disabled={runtime.running||r?.busy||batchBusy} onClick={()=>setServers(v=>v.filter(x=>x.id!==s.id))}><Trash2 size={15}/></button>}</div></td></tr>;})}</tbody></table></div>{!visible.length&&<div className="empty-state"><Globe2 size={30}/><h3>{t(servers.length?'noResults':'empty')}</h3><p>{t('emptyHint')}</p></div>}<div className="table-footnote"><ShieldCheck size={15}/>{t('tcpHint')}</div></section>
  {!!subscriptions.length&&<section className="panel subscriptions"><div className="section-heading"><h2>{t('subscriptions')}</h2></div>{subscriptions.map(sub=><div className="subscription-row" key={sub.id}><div className="subscription-info"><strong>{sub.name}</strong><small>{t('updated')}: {sub.updatedAt?new Date(sub.updatedAt*1000).toLocaleString(language):'—'}</small>{sub.error&&<p className="validation invalid">{errorText(sub.error,language)}</p>}</div><div className="subscription-options"><label><input type="checkbox" checked={sub.sendHwid} disabled={!!subBusy} onChange={e=>subscriptionAction(sub.id,'configure',{sendHwid:e.target.checked})}/> HWID</label><label><input type="checkbox" checked={sub.autoUpdate} disabled={!!subBusy} onChange={e=>subscriptionAction(sub.id,'configure',{autoUpdate:e.target.checked})}/>{t('autoUpdate')}</label><select aria-label={t('interval')} value={sub.intervalHours} disabled={!!subBusy} onChange={e=>subscriptionAction(sub.id,'configure',{intervalHours:Number(e.target.value)})}>{[1,6,12,24,48,168].map(h=><option key={h} value={h}>{h} {t('hours')}</option>)}</select><button className="icon-button" aria-label={`${t('refresh')} ${sub.name}`} disabled={!!subBusy} onClick={()=>subscriptionAction(sub.id,'refresh')}><RefreshCw size={16} className={subBusy===sub.id?'spin':''}/></button><button className="icon-button delete" aria-label={`${t('remove')} ${sub.name}`} disabled={!!subBusy||runtime.running||runtime.busy} onClick={()=>subscriptionAction(sub.id,'remove')}><Trash2 size={15}/></button></div></div>)}</section>}</>}
  {page==='routing'&&<section className="panel"><div className="section-heading"><h2>{t('routingEditor')}</h2><span className="pill">{t('basicSyntax')}</span></div><p className="panel-description">{t('routingHint')}</p><div className="install-row">
    <select aria-label={t('routingProfile')} value={routingProfileId} disabled={busy||runtime.busy} onChange={e=>selectRouting(e.target.value)}>
      <option value="">{t('customRouting')}</option>
      {managedRouting&&!selectedRoutingProfile&&<option value={routingProfileId}>{t('subscriptionRouting')}</option>}
      {routingProfiles.map(profile=><option key={profile.id} value={profile.id}>{profile.name}</option>)}
      {importedProfiles.map(profile=><option key={profile.id} value={profile.id}>{profile.name} · {t('subscriptionRouting')}</option>)}
    </select>
    {routingProfileId&&!managedRouting&&<button className="secondary" disabled={busy||runtime.busy} onClick={deleteRouting}><Trash2 size={16}/>{t('deleteProfile')}</button>}
  </div>
  {!managedRouting&&<label className="field-label">{t('routingUrl')}
    <div className="install-row">
      <input type="url" placeholder="https://…" value={routingUrl} disabled={routingLoading} onChange={e=>setRoutingUrl(e.target.value)}/>
      <button className="secondary" disabled={!desktop||routingLoading||busy||!routingUrl.trim()} onClick={loadRoutingUrl}>{t('loadRoutingUrl')}</button>
    </div>
  </label>}
  <textarea className="code-editor" spellCheck={false} aria-label={t('routingEditor')} value={draft} readOnly={managedRouting} disabled={busy||routingLoading} onChange={e=>setDraft(e.target.value)}/>
  <div className={`validation ${routingError?'invalid':''}`}>{routingError||`${t('valid')} · ${t('rules')}: ${ruleCount}`}</div>
  {!managedRouting&&<div className="editor-actions">
    <button className="primary" disabled={!!routingError||draft===routing||busy||runtime.busy||routingLoading} onClick={()=>saveRouting()}><Check size={16}/>{t(draft===routing?'saved':'save')}</button>
    <button className="secondary" disabled={busy||routingLoading} onClick={()=>setDraft(DEFAULT_RULES)}>{t('reset')}</button>
  </div>}
  <label className="field-label">{t('routingProfileName')}
    <div className="install-row">
      <input value={profileName} maxLength={120} onChange={e=>setProfileName(e.target.value)}/>
      <button className="secondary" disabled={!!routingError||!profileName.trim()||busy||runtime.busy||routingLoading} onClick={()=>saveRouting(true)}>{t('saveRoutingProfile')}</button>
    </div>
  </label><div className="help-grid"><div><strong>{t('domains')}</strong><code>domain(domain: example.com) -&gt; proxy</code><code>domain(geosite:category-ads) -&gt; block</code></div><div><strong>{t('networks')}</strong><code>ip(geoip:private) -&gt; direct</code><code>port(443) -&gt; proxy</code></div></div><p className="muted small">{t('routingSupport')}</p></section>}
  {page==='core'&&<><section className="panel"><div className="section-heading"><h2>{t('installedCores')}</h2><button className="secondary" onClick={()=>loadCores(true).catch(fail)}><RefreshCw size={15}/>{t('refresh')}</button></div>{cores.length?cores.map(c=><div className="core-row" key={c.version}><div className="core-icon"><Cpu size={24}/></div><div><strong>Xray-core {c.version}</strong><small>{navigator.platform.includes('Mac')?'macOS':'Windows'}</small></div><button className={core===c.version?'selected-core':'secondary'} disabled={busy||runtime.busy||core===c.version} onClick={()=>changeCore(c.version)}>{core===c.version&&<Check size={15}/>} {t(core===c.version?'selected':'select')}</button></div>):<div className="compact-empty">{t('noCores')}</div>}</section><section className="panel"><div className="section-heading"><h2>{t('addVersion')}</h2><button className="secondary" disabled={busy} onClick={async()=>{setBusy(true);try{const v=await command<string[]>('list_releases');setReleases(v);setRelease(v[0]||'');}catch(e){fail(e);}finally{setBusy(false);}}}><RefreshCw size={15}/>{t('getReleases')}</button></div><p className="panel-description">{t('coreHint')}</p><div className="install-row"><select aria-label={t('chooseVersion')} value={release} onChange={e=>setRelease(e.target.value)}><option value="">{t('chooseVersion')}</option>{releases.map(v=><option key={v}>{v}</option>)}</select><button className="primary" disabled={!release||busy||runtime.busy} onClick={()=>changeCore(release,true)}>{busy?<LoaderCircle className="spin" size={16}/>:<ArrowDownToLine size={16}/>} {t('install')}</button></div><p className="muted small">{t('coreNext')}</p></section></>}
  {page==='logs'&&<section className="panel"><div className="section-heading"><h2>{t('events')} <span>{logs.length}</span></h2><button className="secondary" disabled={!logs.length} onClick={()=>setLogs([])}><Trash2 size={15}/>{t('clear')}</button></div>{logs.length?<div className="log-list">{logs.map((l,i)=><div key={i} className={l.error?'log-error':''}><time>{l.at}</time><span>{l.error?'ERROR':'INFO'}</span><p>{l.text}</p></div>)}</div>:<div className="compact-empty">{t('noEvents')}</div>}</section>}
  {page==='settings'&&<><section className="panel"><h2>{t('mode')}</h2><div className="setting-row"><strong>{t('mode')}</strong><select value={mode} aria-label={t('mode')} disabled={runtime.running||runtime.busy||busy} onChange={e=>setMode(e.target.value as 'tun'|'proxy')}><option value="proxy">{t('proxy')}</option><option value="tun">{t('tun')}</option></select></div><p className="panel-description">{t(navigator.platform.includes('Mac')?'macTunHint':'tunHint')}</p>{mode==='tun'&&!navigator.platform.includes('Mac')&&(!runtime.elevated?<button className="primary" disabled={runtime.running||runtime.busy||busy||!desktop} onClick={()=>command('restart_as_admin').catch(fail)}>{t('elevate')}</button>:<p className="validation">{t('elevated')}</p>)}</section><FragmentPanel value={fragment} language={language} onSave={v=>{localStorage.setItem('knotless.fragment',JSON.stringify(v));setFragment(v);addLog(t('saved'));}}/><DnsPanel value={dns} language={language} running={runtime.running} onSave={value=>{setDns(value);localStorage.setItem('knotless.dns',JSON.stringify(value));addLog(t('saved'));}}/><section className="panel"><h2>{t('health')}</h2><p className="panel-description">{t('healthHint')}</p><label className="setting-row"><div><strong>{t('autoReconnect')}</strong><p>{t('autoReconnectHint')}</p></div><input type="checkbox" checked={autoReconnect} onChange={e=>setAutoReconnect(e.target.checked)}/></label></section><section className="panel"><h2>{t('appearance')}</h2><div className="setting-row"><strong>{t('language')}</strong>{languageSelect()}</div><div className="setting-row"><strong>{t(theme==='dark'?'dark':'light')}</strong>{themeButton}</div></section><section className="panel"><h2>{t('windowBehavior')}</h2><label className="setting-row"><div><strong>{t('minimize')}</strong><p>{t('minimizeHint')}</p></div><input type="checkbox" checked={minimizeToTray} onChange={e=>setMinimizeToTray(e.target.checked)}/></label><p className="panel-description">{t('trayHint')}</p></section><section className="panel"><h2>{t('httpsVia')}</h2><p className="panel-description">{t('testHint')}</p><label className="field-label">{t('testUrl')}<input value={testUrl} onChange={e=>setTestUrl(e.target.value)}/></label><label className="field-label">{t('expectedStatus')}<input type="number" min="200" max="299" value={expected} onChange={e=>setExpected(Number(e.target.value))}/></label><button className="primary" onClick={()=>{try{if(new URL(testUrl).protocol!=='https:'||expected<200||expected>299||!Number.isInteger(expected))throw new Error(t('invalidTest'));localStorage.setItem('knotless.testUrl',JSON.stringify(testUrl));localStorage.setItem('knotless.expected',JSON.stringify(expected));setNotice(t('saved'));}catch(e){fail(e);}}}>{t('save')}</button></section><section className="panel"><h2>{t('localPorts')}</h2><div className="port-grid"><div><small>SOCKS5</small><code>127.0.0.1:10808</code></div><div><small>HTTP</small><code>127.0.0.1:10809</code></div></div></section></>}
  </div></main>
  {modal&&<div className="modal-backdrop" onClick={e=>{if(e.target===e.currentTarget&&!subBusy)setModal(null);}}><section className="modal" role="dialog" aria-modal="true" aria-labelledby="import-title"><div className="section-heading"><h2 id="import-title">{t(modal==='share'?'share':modal==='server'?'importTitle':'addSubscription')}</h2><button className="icon-button" aria-label={t('close')} disabled={!!subBusy} onClick={()=>setModal(null)}><X size={20}/></button></div>{modal==='share'&&sharing?<ShareServer key={sharing.id} server={sharing} language={language}/>:modal==='server'?<><div className="qr-import-action"><button className="secondary" disabled={scanning} onClick={()=>setScanning(true)}><Camera size={16}/>QR</button></div>{scanning&&<QrScanner language={language} onStop={()=>setScanning(false)} onScan={text=>{setImportText(current=>current.trim()?`${current.trim()}\n${text}`:text);setImportError('');setScanning(false);}}/>}<p>{t('linksHint')}</p><textarea autoFocus aria-label={t('links')} className="import-input" spellCheck={false} placeholder="vless://…" value={importText} onChange={e=>setImportText(e.target.value)}/></>:<><p>{t('subscriptionHint')}</p><label className="field-label">{t('subscriptionName')}<input autoFocus value={subName} onChange={e=>setSubName(e.target.value)} maxLength={120}/></label><label className="field-label">{t('subscriptionUrl')}<input type="url" placeholder="https://…" value={subUrl} onChange={e=>setSubUrl(e.target.value)}/></label><label className="setting-row"><span>{t('hwid')}</span><input type="checkbox" checked={sendHwid} onChange={e=>setSendHwid(e.target.checked)}/></label><p className="modal-hint">{t('hwidHint')}</p><label className="setting-row"><span>{t('autoUpdate')}</span><input type="checkbox" checked={autoUpdate} onChange={e=>setAutoUpdate(e.target.checked)}/></label><label className="setting-row"><span>{t('interval')}</span><select value={intervalHours} onChange={e=>setIntervalHours(Number(e.target.value))}>{[1,6,12,24,48,168].map(h=><option key={h} value={h}>{h}</option>)}</select></label></>}{importError&&<p className="validation invalid" role="alert">{importError}</p>}<div className="modal-actions"><button className="secondary" disabled={!!subBusy} onClick={()=>setModal(null)}>{t(modal==='share'?'close':'cancel')}</button>{modal!=='share'&&<button className="primary" disabled={!!subBusy||scanning} onClick={importServers}>{subBusy?<LoaderCircle className="spin" size={16}/>:<Plus size={16}/>} {t('add')}</button>}</div></section></div>}
  </div>;
}
