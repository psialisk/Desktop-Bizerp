const {randomUUID,createHash}=require('node:crypto');
/** True only for a mutating request to the local workspace while the cached session is read-only. */
function readOnlyRequestBlocked({url,method,origin,readOnly}){
 if(!readOnly)return false;
 try{if(new URL(url).origin!==origin)return false;}catch{return false;}
 return !['GET','HEAD'].includes(String(method||'GET').toUpperCase());
}
// One request guard per persistent workspace session: local sign-ins reuse the same
// partition, so the guard reads a live flag instead of capturing each login.
const readOnlyLocks=new WeakMap();
const {networkTarget}=require('./network-window.cjs');
function connection(raw,cloudApi='https://bizerp-gnj.onrender.com/api'){
 const url=new URL(networkTarget(raw,'owner'));if(url.hostname==='bizerpsme.shop')url.hostname='www.bizerpsme.shop';const origin=url.origin;
 const official=['bizerpsme.shop','www.bizerpsme.shop','bizerp-gnj-fe.onrender.com'].includes(new URL(origin).hostname);
 if(official){const u=new URL(cloudApi);if(u.protocol!=='https:'||u.username||u.password||u.search||u.hash||u.pathname!=='/api')throw Error('Invalid shipped cloud API');}
 return {origin,api:official?cloudApi:origin+'/api'};
}
function credentialInput(raw){
 if(!raw||!['local','network'].includes(raw.mode)||!['owner','pos','customer'].includes(raw.kind))throw Error('Choose local or network and a login type');
 if(raw.mode==='local'&&raw.kind==='customer')throw Error('Customer Login requires a network business');
 if(typeof raw.email!=='string'||!raw.email.trim()||raw.email.length>190||typeof raw.password!=='string'||!raw.password||Buffer.byteLength(raw.password)>72)throw Error('Enter a valid email and password (at most 72 bytes)');
 // readOnly is decided by the main process from the cached entitlement; it must survive
 // this sanitising step or the request guard and the sync skip never see it.
 return {mode:raw.mode,kind:raw.kind,email:raw.email.trim(),password:raw.password,server:raw.server,workflowId:raw.workflowId,customerFoundation:['health','spa'].includes(raw.customerFoundation)?raw.customerFoundation:'property',readOnly:raw.readOnly===true};
}
async function jsonRequest(api,path,{token,body}={},fetcher=fetch){
 const response=await fetcher(api+path,{method:body?'POST':'GET',redirect:'error',signal:AbortSignal.timeout(20000),headers:{Accept:'application/json',...(body?{'Content-Type':'application/json'}:{}),...(token?{Authorization:'Bearer '+token}:{})},...(body?{body:JSON.stringify(body)}:{})});
 if(!response.ok){let message='Sign-in request failed (HTTP '+response.status+')';try{const value=await response.json();if(typeof value.message==='string')message=value.message.slice(0,300);}catch{}const error=Error(message);error.status=response.status;throw error;}
 const reader=response.body.getReader();let size=0;const chunks=[];try{while(true){const {done,value}=await reader.read();if(done)break;size+=value.length;if(size>4*1024*1024)throw Error('Sign-in response is too large');chunks.push(Buffer.from(value));}}finally{reader.releaseLock();}
 return JSON.parse(Buffer.concat(chunks).toString('utf8'));
}
async function authenticate(api,input,fetcher=fetch){
 const health=input.kind==='customer'&&['health','spa'].includes(input.customerFoundation);
 const prefix=input.kind==='owner'?'staff':input.kind==='customer'?'renter':'pos';
 const body={email:input.email,password:input.password,...(input.kind==='pos'?{industry:input.workflow.mode,workflowId:input.workflow.id,installationId:input.installationId}:{})};
 const result=await jsonRequest(api,health?'/customer-portal/login':'/auth/'+prefix+'/login',{body},fetcher);
 if(typeof result.accessToken!=='string'||result.accessToken.length>20000)throw Error('Server returned an invalid sign-in response');
 const actor=await jsonRequest(api,health?'/customer-portal/me':input.kind==='customer'?'/renter/me':'/auth/staff/me',{token:result.accessToken},fetcher);
 if(!actor.id||input.kind!=='customer'&&!['owner','manager','staff'].includes(actor.role))throw Error('Use a business account, not Super Admin');
 if(input.kind==='customer'&&!health)await jsonRequest(api,'/renter/me/foundation',{token:result.accessToken},fetcher);
 if(input.kind==='pos'){const session=await jsonRequest(api,'/pos/session',{token:result.accessToken},fetcher);if(session.workflowId!==input.workflow.id)throw Error('POS workflow changed; sign in again');}
 return {token:result.accessToken,actor,passwordChangeRequired:result.passwordChangeRequired===true};
}
async function ownerLanding(api,auth,preferred,fetcher=fetch){
 if(auth.passwordChangeRequired)return '/dashboard/profile';
 try{
  const foundation=await jsonRequest(api,'/foundation',{token:auth.token},fetcher);
  const home=require('./package-workspace/package-workspace.js').packageWorkspace(foundation,auth.actor,preferred);
  if(home.feature==='salon'){
   try{const {actor}=await jsonRequest(api,'/salon/context',{token:auth.token},fetcher);return home.href+'&view='+(actor.stylistOnly?'mine':!actor.owner&&actor.canCheckout?'cashier':'today');}catch{}
  }
  return home.href;
 }catch{return '/dashboard';}
}
// Electron rejects loadURL with ERR_ABORTED whenever the page answers with a redirect,
// even though the navigation itself succeeded. The workspace login routes redirect
// (/business-login, /staff-login and /pos-login all 307 to /user-login?portal=...), so
// only treat the abort as a failure when the view did not land on the workspace origin.
async function loadWorkspace(wc,url,origin,{timeoutMs=20000}={}){
 let lastStatus=200,timer;
 const trackStatus=(_event,_url,code)=>{lastStatus=code;};
 wc.on('did-navigate',trackStatus);
 try{
  await Promise.race([wc.loadURL(url),new Promise((_,reject)=>{timer=setTimeout(()=>{wc.stop?.();reject(Error('ERP website did not respond. Check the server address and connection.'));},timeoutMs);})]);
 }catch(error){
  if(error?.code!=='ERR_ABORTED')throw error;
  const landed=wc.isDestroyed?.()?'':wc.getURL();
  let sameOrigin=false;try{sameOrigin=Boolean(landed)&&new URL(landed).origin===origin;}catch{}
  if(!sameOrigin)throw error;
 }finally{
  clearTimeout(timer);
  wc.removeListener?.('did-navigate',trackStatus);
 }
 if(lastStatus>=400)throw Error('Workspace page unavailable (HTTP '+lastStatus+'). Check the ERP website address.');
}
// "Invalid credentials" alone cannot tell an owner whether the password, the signed grant, the licence or the
// cloud check refused them, so a local refusal names its gate and says what to do about that one.
const gates={grant:'the signed Desktop grant for this PC',licence:'the Desktop licence in the signed grant',cloud:'the cloud owner check',account:'this business account or its password'};
function localSignInFailure(e){const detail=String(e?.message||e||'Sign-in failed');if(e?.localState)return detail;const label=gates[e?.gate];if(!label)return detail;
 if(e.gate==='account')return 'Local sign-in refused by '+label+': '+detail+'. Signing in once through Connect to Network rewrites this account with the password the cloud accepts; use that same password here afterwards.';
 return 'Local sign-in refused by '+label+': '+detail;}
class WorkspaceLogin{
 constructor({WebContentsView,control,workspaces,runtime,cloudApi,onReturn,onCloudLogin}){Object.assign(this,{WebContentsView,control,workspaces,runtime,cloudApi,onReturn,onCloudLogin});this.active=null;this.opening=null;control.on('resize',()=>this.resize());}
 resize(){if(this.active){const [width,height]=this.control.getContentSize();this.active.view.setBounds({x:0,y:0,width,height});}}
 async login(raw){
  const input=credentialInput(raw);if(this.active||this.opening)throw Error('Sign out of the current workspace first');
  const local=input.mode==='local',rt=this.runtime();if(local)await require('./tenant-sync.cjs').selectOffline(rt,input.email);if(local&&!rt.ready)throw Error('This PC has no local business ready. Connect to the network once to prepare it here, or wait for local startup.');
  const target=local?{origin:rt.status().url,api:rt.status().url+'/api'}:connection(input.server,this.cloudApi);
  const workflows=require(require('node:path').join(rt.bundle,'backend/dist/modules/foundation/catalog.json')).counterWorkflows.filter(w=>w.status==='ready');
  const workflow=workflows.find(w=>w.id===input.workflowId)||workflows.find(w=>w.id===(local&&rt.v.localBusiness?.packageId==='water-refilling'?'water-desk':'retail'));
  const partition=local?'persist:water-'+rt.mode+'-'+input.kind:'network-'+createHash('sha256').update(target.origin+'|'+input.kind).digest('hex').slice(0,24);
  const view=new this.WebContentsView({webPreferences:{partition,...(local?{preload:require('node:path').join(__dirname,'workspace-preload.cjs'),additionalArguments:rt.v.cloudBinding?['--desktop-cloud-managed-staff']:[]} :{}),nodeIntegration:false,contextIsolation:true,sandbox:true,webSecurity:true}});
  const wc=view.webContents,entry={view,webContents:wc,parentWindow:this.control,networkWorkspace:!local,kind:input.kind,mode:input.mode,origin:target.origin,api:target.api,
   ...(local?{desktopContext:{origin:target.origin,store:rt.v.databases[rt.mode],mode:rt.mode,kind:input.kind}}:{}),isDestroyed:()=>wc.isDestroyed(),destroy:()=>this.close(entry)};
  this.opening=entry;
  const cameraOriginAllowed=(requester,url,mediaType)=>{try{const origin=new URL(url).origin,host=new URL(origin).hostname;return local&&!entry.networkWorkspace&&requester===wc&&origin===target.origin&&['127.0.0.1','localhost','[::1]'].includes(host)&&mediaType==='video';}catch{return false;}};
  wc.session.setPermissionCheckHandler((requester,permission,origin,details)=>permission==='media'&&cameraOriginAllowed(requester,details?.requestingUrl||origin,details?.mediaType));
  wc.session.setPermissionRequestHandler((requester,permission,done,details)=>done(permission==='media'&&details?.mediaTypes?.includes('video')===true&&!details?.mediaTypes?.includes('audio')&&cameraOriginAllowed(requester,details.requestingUrl,'video')));
  wc.setWindowOpenHandler(()=>({action:'deny'}));
  const guard=(event,url)=>{try{if(new URL(url).origin!==target.origin)event.preventDefault();}catch{event.preventDefault();}};
  wc.on('will-navigate',guard);wc.on('will-redirect',guard);
  if(local){let lock=readOnlyLocks.get(wc.session);if(!lock){lock={readOnly:false};readOnlyLocks.set(wc.session,lock);wc.session.webRequest.onBeforeRequest((details,done)=>{let allow=false;try{const u=new URL(details.url);allow=u.origin===target.origin||['blob:','data:'].includes(u.protocol); if(allow&&readOnlyRequestBlocked({url:details.url,method:details.method,origin:target.origin,readOnly:lock.readOnly}))allow=false;}catch{}done({cancel:!allow});});}lock.readOnly=input.readOnly===true;}
  const load=url=>loadWorkspace(wc,url,target.origin);
  try{
   // The bootstrap page only establishes this isolated web origin; never receive credentials in a remote preload.
   await load(target.origin+'/business-login');if(new URL(wc.getURL()).origin!==target.origin)throw Error('Workspace server redirected to another address');
   const installationId=await wc.executeJavaScript(`(()=>{let id=localStorage.getItem('business_erp_pos_installation');if(!/^[a-f0-9-]{36}$/i.test(id||'')){id=${JSON.stringify(randomUUID())};localStorage.setItem('business_erp_pos_installation',id);}return id})()`);
   if(local){const credentials=require('./local-credentials.cjs'),check=await credentials.state(rt,input);if(check.state!=='ready')throw credentials.failure(check.state,check);await require('./cloud-staff.cjs').verifyLocalAccess(rt,input);}
   let auth;try{auth=await authenticate(target.api,{...input,workflow,installationId});}catch(e){if(local&&e.status===401)throw require('./local-credentials.cjs').failure('wrong_secret',{identifier:input.email});if(local&&e.status===403){const refused=Error(String(e.message||'The local backend refused this account'));refused.localState='enrollment';throw refused;}if(!e.gate)e.gate='account';throw e;}entry.actor=auth.actor;if(local&&input.readOnly!==true)require('./tenant-sync.cjs').requestSync(rt);if(!local&&input.kind==='owner'){try{const prepared=await require('./tenant-sync.cjs').cloudLogin(rt,input,auth,target.api);if(prepared)rt.message('Cloud login and local tenant synchronization completed.');}catch(e){rt.message('Cloud login is ready. Local synchronization is pending: '+e.message);}if(auth.token&&typeof this.onCloudLogin==='function'){try{await this.onCloudLogin({api:target.api,token:auth.token,actor:auth.actor});}catch(e){rt.message('Signed in. Update registration is pending: '+e.message);}}}
   if(new URL(wc.getURL()).origin!==target.origin)throw Error('Workspace address changed during sign-in');
   const key=input.kind==='owner'?'staff_token':input.kind==='customer'?(['health','spa'].includes(input.customerFoundation)?'consumer_token':'renter_token'):'pos_token';
   await wc.executeJavaScript(`(()=>{for(const key of ['staff_token','pos_token','renter_token','consumer_token'])localStorage.removeItem(key);localStorage.setItem(${JSON.stringify(key)},${JSON.stringify(auth.token)});})()`);
   if(entry.desktopContext)entry.desktopContext.principalId=auth.actor.id;
   const preferred=input.kind==='owner'?await wc.executeJavaScript('localStorage.getItem('+JSON.stringify('primary-package:'+auth.actor.id)+')'):undefined;
   const home=input.kind==='owner'?await ownerLanding(target.api,auth,preferred):null;
   await load(target.origin+(input.kind==='owner'?home:input.kind==='customer'?(['health','spa'].includes(input.customerFoundation)?(input.customerFoundation==='spa'?'/discover/health/spa':'/discover/health'):'/renter-portal'):workflow.route));
   this.opening=null;this.active=entry;this.workspaces.add(entry);this.control.contentView.addChildView(view);this.resize();wc.focus();
   const navigate=(_event,url,mainFrame)=>{if(this.active!==entry||mainFrame===false||new URL(url).origin!==target.origin)return;const pathname=new URL(url).pathname;
    if(['/', '/business-login','/staff-login','/pos-login','/user-login','/renter-login','/customer-login/real-estate','/customer-login'].includes(pathname)){rt.message('The workspace asked for a sign-in again after Desktop signed in, so this local session was not accepted.');this.close(entry);}
   };
   wc.on('did-navigate',navigate);wc.on('did-navigate-in-page',navigate);
   return {signedIn:true};
  }catch(e){this.opening=null;await this.close(entry,false);throw Error(local?localSignInFailure(e):(e.message?.startsWith('Sign-in')?e.message:e.message||'Could not open the workspace'));}
 }
 async close(entry=this.active,notify=true){if(!entry)return;this.workspaces.delete(entry);if(this.active===entry){this.control.contentView.removeChildView(entry.view);this.active=null;}
  if(!entry.webContents.isDestroyed()){
   if(entry.networkWorkspace){await entry.webContents.session.clearStorageData();await entry.webContents.session.closeAllConnections();}
   else await entry.webContents.executeJavaScript(`for(const key of ['staff_token','pos_token','renter_token','consumer_token'])localStorage.removeItem(key);`).catch(()=>{});
   entry.webContents.close();
  }
  if(notify)this.onReturn({mode:entry.mode,kind:entry.kind});
 }
 async authorizeLocalUser(){const entry=this.active,rt=this.runtime();if(!entry||entry.networkWorkspace||!['owner','pos'].includes(entry.kind)||entry.desktopContext?.store!==rt.v.databases[rt.mode])throw Error('Sign in locally to use synchronization');if(new URL(entry.webContents.getURL()).origin!==entry.origin)throw Error('Local workspace changed');const key=entry.kind==='pos'?'pos_token':'staff_token',token=await entry.webContents.executeJavaScript('localStorage.getItem('+JSON.stringify(key)+')');const actor=await jsonRequest(entry.api,'/auth/staff/me',{token});if(actor.id!==entry.actor.id||!['owner','manager','staff'].includes(actor.role))throw Error('Local business identity required');return actor;}
 async authorizeOwner(){const entry=this.active,rt=this.runtime();if(!entry||entry.networkWorkspace||entry.kind!=='owner'||entry.desktopContext?.store!==rt.v.databases[rt.mode])throw Error('Sign in locally as Business Owner to use local tools');
  if(new URL(entry.webContents.getURL()).origin!==entry.origin)throw Error('Local workspace changed');const token=await entry.webContents.executeJavaScript('localStorage.getItem("staff_token")');
  const actor=await jsonRequest(entry.api,'/auth/staff/me',{token});if(actor.id!==entry.actor.id||actor.role!=='owner')throw Error('Local owner access required');return actor;
 }
}
module.exports={connection,credentialInput,authenticate,jsonRequest,ownerLanding,loadWorkspace,WorkspaceLogin,localSignInFailure,readOnlyRequestBlocked};
