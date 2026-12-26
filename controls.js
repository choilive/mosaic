// This bridge only exchanges control state and file metadata. No video or audio.
const sendMac=(action,fields={})=>window.webkit.messageHandlers.mosaic.postMessage({action,...fields});
let stream=null,wallFull=false,tokenCounter=0,queued=false,layoutPending=false;
const mounts=new Map();
function nativeTile(file){
 const el=document.createElement('div');
 el.className='surface';el.token=++tokenCounter;el.paused=true;
 el.duration=NaN;el.position=0;el.muted=true;el.volume=0.7;
 mounts.set(el.token,el);
 if(file.url)sendMac('feed',{token:el.token,url:file.url,resolve:!!file.provider});
 else sendMac('mount',{token:el.token,file:file.id});
 el.play=()=>{el.paused=false;syncWall();return Promise.resolve()};
 el.pause=()=>{el.paused=true;syncWall()};
 Object.defineProperty(el,'currentTime',{get(){return el.position},set(seconds){
  el.position=seconds;el.expected=seconds;el.seekUntil=performance.now()+1200;
  sendMac('seek',{token:el.token,seconds});el.onseeking?.()
 }});
 return el
}
function syncWall(){
 if(queued)return;queued=true;
 queueMicrotask(()=>{
  queued=false;
  sendMac('state',{tiles:slots.filter(s=>s.video&&!s.video.embedded).map(({video:v})=>({token:v.token,play:!v.paused,gain:v.muted?0:v.volume}))});
  updateLayout()
 })
}
function updateLayout(){
 if(layoutPending)return;layoutPending=true;
 queueMicrotask(()=>{
  layoutPending=false;
  const area=$('stage').getBoundingClientRect();
  let w=solo?innerWidth:area.width,h=solo?innerHeight:area.height;
  if(stream){w=Math.min(w,h*16/9);h=w*9/16}
  const x=solo?(innerWidth-w)/2:area.left+(area.width-w)/2;
  const y=solo?(innerHeight-h)/2:area.top+(area.height-h)/2;
  Object.assign(wall.style,{width:w+'px',height:h+'px'});
  if(solo)Object.assign(solo.el.style,{left:x+'px',top:y+'px',width:w+'px',height:h+'px'});
  sendMac('layout',{x,y,w,h,cols:solo?1:cols,rows:solo?1:rows,fill:!solo&&wall.classList.contains('cover'),tokens:(solo?[solo]:slots).map(s=>s.video?.token||0)})
 })
}
new ResizeObserver(updateLayout).observe($('stage'));
window.addEventListener('resize',updateLayout);
function changeFull(active){
 wallFull=active;
 if(!active&&solo)clearTile();
 document.body.classList.toggle('clean',active);
 updateLayout();wake()
}
function fullscreen(){
 if(solo)return leaveTile();
 sendMac('full',{full:!wallFull})
}
function leaveTile(){
 clearTile();
 if(!returnToWall)sendMac('full',{full:false});
 updateLayout();wake()
}
function toggleTile(s){
 if(solo)return leaveTile();
 returnToWall=wallFull;solo=s;s.el.classList.add('solo');updateExpand(s);
 if(!wallFull)sendMac('full',{full:true});
 updateLayout();wake()
}
function endCast(msg){
 stream=null;$('cast').classList.remove('active');$('castName').textContent='Cast';
 $('devices').disabled=$('quality').disabled=$('startCast').disabled=false;
 $('stopCast').hidden=true;$('castStatus').textContent=msg;updateLayout();toast(msg)
}
function nativeEvent(event){
 switch(event.kind){
 case 'folder':load(event.files);return;
 case 'notice':toast(event.message);return;
 case 'full':changeFull(event.active);return;
 case 'progress':
  for(const [id,position,duration] of event.items){
   const v=mounts.get(id);if(!v)continue;
   v.duration=duration;
   if(v.expected==null||performance.now()>v.seekUntil||Math.abs(position-v.expected)<0.5){v.position=position;v.expected=null}
   v.ontimeupdate?.()
  }
  return;
 case 'resolving':mounts.get(event.token)?.resolving?.();return;
 case 'mounted':syncWall();return;
 case 'feedError':{
   const v=mounts.get(event.token), f=slots.find(s=>s.video===v)?.file;
   if(f?.provider==='YouTube'&&/^[A-Za-z0-9_-]{11}$/.test(event.videoID||''))f.embed='https://www.youtube.com/embed/'+event.videoID+'?autoplay=1&mute=1&playsinline=1';
   v?.feedError?.(event.message);return
 }
 case 'ended':mounts.get(event.token)?.onended?.();return;
 case 'failed':mounts.get(event.token)?.onerror?.();return;
 case 'devices':{
  const previous=$('devices').value;
  $('devices').replaceChildren(...event.items.map(i=>new Option(i.name,i.id)));
  if(event.items.some(i=>i.id===previous))$('devices').value=previous;
  if(!stream)$('castStatus').textContent=event.items.length?'Ready to connect.':'Looking for Cast devices on this network…';
  return
 }
 case 'discoveryError':$('castStatus').textContent=event.message;return;
 }
 if(!stream||event.id!==stream.id)return;
 if(event.kind==='error')return endCast(event.message);
 if(event.kind==='localAudio'){stream.localAudio=true;toast('TV audio unavailable. Sound stays on the Mac.');return}
 $('castStatus').textContent=event.message;
 if(event.kind==='playing'){
  $('castName').textContent=stream.localAudio?'Casting · Mac audio':'Casting';
  $('castDialog').close();toast(event.message)
 }
}
$('cast').onclick=()=>{
 $('castDialog').showModal();
 if(feeds.length)toast('Live stream audio stays on the Mac.');
 if(!stream){$('castStatus').textContent='Looking for devices…';sendMac('discover')}
};
$('castDialog').onclose=()=>sendMac('endDiscovery');
$('startCast').onclick=()=>{
 if(slots.some(s=>s.video?.embedded))return $('castStatus').textContent='Site players cannot be cast. Use direct HLS links for those tiles.';
 if(!slots.some(s=>s.file))return $('castStatus').textContent='Open a folder or stream first.';
 const device=$('devices').value;
 if(!device)return $('castStatus').textContent='Select a TV on your local network.';
 stream={id:crypto.randomUUID()};
 $('startCast').disabled=$('devices').disabled=$('quality').disabled=true;
 $('stopCast').hidden=false;$('castStatus').textContent='Connecting and buffering…';
 $('castName').textContent='Connecting…';$('cast').classList.add('active');updateLayout();
 sendMac('connect',{device,id:stream.id,height:Number($('quality').value)})
};
$('stopCast').onclick=()=>{sendMac('stop');endCast('Casting stopped')};
