"""Exercise two independent Chrome profiles with fake devices and real encrypted signaling."""
import json
import os
import shutil
import time
import tempfile
import urllib.request
from subprocess import Popen, PIPE
from playwright.sync_api import sync_playwright

server = """
import {messenger} from './server/api.mjs';
import {createServer} from 'node:http';
import fs from 'node:fs';
const api=messenger(':memory:').listen(0,'127.0.0.1',()=>console.log(api.address().port));
createServer((req,res)=>{
  if(['/probe.js','/session.js','/calls.js'].includes(req.url)){
    res.setHeader('content-type','text/javascript');
    res.end(fs.readFileSync(req.url==='/probe.js'?'build/probe.js':'web'+req.url));
  } else if(req.url==='/calls.css'){
    res.setHeader('content-type','text/css');res.end(fs.readFileSync('web/calls.css'));
  } else {
    res.setHeader('content-type','text/html');
    res.end('<link rel="stylesheet" href="calls.css"><script src="session.js"></script><script src="calls.js"></script><script defer src="probe.js"></script>');
  }
}).listen(7357,'127.0.0.1');
"""
proc = Popen(['node','--input-type=module','-e',server], stdout=PIPE, text=True,
             env={**os.environ,'WEB_ORIGIN':'http://127.0.0.1:7357'})
base = 'http://127.0.0.1:'+proc.stdout.readline().strip()

def request(path, data=None, token=''):
    return json.load(urllib.request.urlopen(urllib.request.Request(
        base+'/'+path,json.dumps(data).encode() if data else None,
        headers={'Content-Type':'application/json','Authorization':'Bearer '+token})))

def page(browser,name):
    token = request('signup',{'name':name,'password':'testing-only'})['token']
    p = browser.new_page(viewport={'width':390,'height':780})
    p.set_default_timeout(20000)
    p.on('console',lambda m: print(name,m.text,flush=True))
    p.on('pageerror',lambda e: print(name,e,flush=True))
    p.goto('http://127.0.0.1:7357/')
    key = p.evaluate("""async ([base,token,name])=>{
      window.registerKey=async (url,t,publicKey)=>{
        const r=await fetch(url+'/keys',{method:'POST',headers:{Authorization:'Bearer '+t,
          'Content-Type':'application/json'},body:JSON.stringify({publicKey})});
        if (!r.ok) throw Error('key registration failed');
      };
      window.alertEvents=[];
      window.RippleAlerts={event:kind=>alertEvents.push(kind)};
      window.tracks=[];
      const gum=navigator.mediaDevices.getUserMedia.bind(navigator.mediaDevices);
      navigator.mediaDevices.getUserMedia=async opts=>{
        const stream=await gum(opts);
        tracks.push(...stream.getTracks());return stream;
      };
      const Native=RTCPeerConnection;
      window.RTCPeerConnection=class extends Native { constructor(opts){super(opts);window.pc=this;} };
      return await prepareCaller(base,token,name);
    }""",[base,token,name])
    return p,token,key

def button(p,label):
    p.get_by_role('button',name=label,exact=True).click()

try:
    with sync_playwright() as pl:
        with tempfile.TemporaryDirectory() as profile:
            def restart(action):
                ctx = pl.chromium.launch_persistent_context(profile, executable_path=shutil.which('google-chrome'))
                try:
                    p = ctx.new_page()
                    p.goto('http://127.0.0.1:7357/')
                    return p.evaluate('([base,action])=>probeSession(base,action)',[base,action])
                finally:
                    ctx.close()
            remembered = restart('signup')
            assert remembered and restart('restore') == remembered
            assert restart('logout') == remembered
            assert restart('restore') == ''
            print('PASS persistent session across Chrome restarts and logout',flush=True)
        browser=pl.chromium.launch(executable_path=shutil.which('google-chrome'),args=[
            '--use-fake-ui-for-media-stream','--use-fake-device-for-media-stream',
            '--autoplay-policy=no-user-gesture-required'])
        a,token,_=page(browser,'alice')
        b,_,key=page(browser,'bob')
        def place(kind):
            a.evaluate("([key,kind])=>window.rippleDial('bob',key,kind)",[key,kind])
            b.get_by_role('button',name='Accept').wait_for()
            assert b.evaluate("tracks.every(t=>t.readyState==='ended')")
        time.sleep(1)
        for kind in ['video','voice']:
            place(kind)
            assert b.evaluate("argumentsKind=>alertEvents.includes('online') && alertEvents.at(-1)===argumentsKind", kind)
            button(b,'Accept')
            b.wait_for_function("alertEvents.at(-1)==='dismiss'")
            for p in [a,b]:
                p.wait_for_function("window.pc?.connectionState==='connected'")
                p.wait_for_function("async()=>Array.from((await pc.getStats()).values()).some(s=>s.type==='inbound-rtp'&&s.kind==='audio'&&s.bytesReceived>0)")
                if kind=='video':
                    p.wait_for_function("document.querySelector('video').videoWidth>0")
                else:
                    assert p.evaluate("pc.getSenders().every(s=>s.track.kind==='audio')")
            button(a,'Mute')
            assert a.evaluate("!pc.getSenders().find(s=>s.track.kind==='audio').track.enabled")
            button(a,'Unmute')
            if kind=='video':
                button(b,'Camera off')
                assert b.evaluate("!pc.getSenders().find(s=>s.track.kind==='video').track.enabled")
                button(b,'Camera on')
            button(a,'End call')
            for p in [a,b]:
                p.wait_for_function("!document.querySelector('dialog')&&tracks.every(t=>t.readyState==='ended')")
            print('PASS',kind,flush=True)
            time.sleep(1.6)
        place('voice')
        button(b,'Decline')
        a.wait_for_function("!document.querySelector('dialog')")
        assert [r['status'] for r in request('calls',None,token)]==['declined','ended','ended']
        browser.close()
finally:
    proc.terminate()
    proc.wait()
