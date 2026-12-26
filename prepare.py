from pathlib import Path
s=Path('Mosaic.html').read_text()
s=s[:s.index('<!-- HLS-BEGIN -->')]+s[s.index('<!-- HLS-END -->')+len('<!-- HLS-END -->'):]
s=s.replace('<button id="help"', '''<button id="cast" title="Cast the video wall to a TV"><svg viewBox="0 0 24 24"><path d="M3 8V4h18v15h-7 M3 12a8 8 0 0 1 8 8 M3 16a4 4 0 0 1 4 4 M3 20h.1"/></svg><b id="castName">Cast</b></button>
<button id="help"''')
s=s.replace('<dialog id="settings">','''<dialog id="castDialog">
<div class="row" style="margin-top:0"><h2>Cast video wall</h2><form method="dialog" class="push"><button class="icon" data-icon="close" aria-label="Close"></button></form></div>
<label>Chromecast<select id="devices"></select></label>
<label>Output quality<select id="quality"><option value="720">720p · 5 Mbps</option><option selected value="1080">1080p · 10 Mbps</option><option value="2160">4K · 24 Mbps (experimental)</option></select></label>
<p id="castStatus" role="status"></p>
<p>Stream audio stays on the Mac. Site players cannot be cast. Use the same Wi-Fi and allow Local Network access. Keep Mosaic open and visible. The TV trails playback by several seconds.</p>
<button class="primary" id="startCast">Start casting</button><button hidden id="stopCast">Stop casting</button>
</dialog>
<dialog id="settings">''')
s=s.replace('</style>','''#castDialog select{display:block;width:100%;background:#101114;border:1px solid #43464e;padding:10px;border-radius:8px;margin:6px 0 16px}
#castDialog button:not(.icon){width:100%}#castStatus{color:var(--green)}
</style>''')
a=s.index('<p>Connect your computer');b=s.index('</details>',a)
s=s[:a]+'''<p>Open a folder or streams and choose <b>Cast</b>. Select your TV and start at 1080p. Use 720p for older receivers. Live stream audio stays on the Mac. Folder audio can play on the TV. Expanding a tile changes the TV view too.</p>
<p>Keep the Mac awake and Mosaic visible. Click <b>Cast → Stop casting</b> to return audio to the Mac.</p>
''' +s[b:]
s=s.replace('</style>', '''html,body,#wall,.clean #wall,.tile:not(:empty),.clean .tile:not(:empty){background:transparent}
header,footer{background:#0d0e10}
#stage{display:flex;justify-content:center;align-items:center}
#wall{gap:0;flex:none}
.surface{position:absolute;inset:0}
.tile:not(:empty){border-radius:0;box-shadow:inset 0 0 0 2px #0d0e10}
.clean .tile:not(:empty){box-shadow:none}
.tile.solo{right:auto;bottom:auto}
.clean .tile:empty{background:black}
</style>''')
s=s.replace("const v=s.video=document.createElement('video');","const v=s.video=nativeTile(f);")
a=s.index(' v.onended=v.onerror=v.ontimeupdate=null;')
b=s.index('function start(s)',a)
s=s[:a]+""" mounts.delete(v.token);sendMac('release',{token:v.token});s.el.replaceChildren();
}
"""+s[b:]
s=s.replace(' v.src=s.url=URL.createObjectURL(f);','').replace("function refresh(){","function refresh(){\n syncWall();")
s=s.replace("document.querySelectorAll('.open').forEach(b=>b.onclick=()=>$('files').click());","document.querySelectorAll('.open').forEach(b=>b.onclick=()=>sendMac('folder'));")
s=s.replace("s.video.volume=+e.target.value});","s.video.volume=+e.target.value});syncWall();")
s=s.replace("previous=solo;","previous=solo;\n if(previous)previous.el.removeAttribute('style');")
s=s[:s.index("function leaveTile()")]+s[s.index("let idleTimer;"):]
s=s[:s.index("document.onfullscreenchange=")]+s[s.index("wall.onpointermove="):]
s=s.replace('document.fullscreenElement','wallFull').replace("querySelector('video')","querySelector('.surface')")
s=s.replace("wall.classList.toggle('cover')?'Fill':'Fit';","wall.classList.toggle('cover')?'Fill':'Fit';\n$('fit').addEventListener('click',updateLayout);")
s=s.replace('resize(cols,rows);\n</script>',Path('controls.js').read_text()+'\nresize(cols,rows);\n</script>')
Path('Mosaic.app/Contents/Resources/Wall.html').write_text(s)
