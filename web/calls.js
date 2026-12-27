// Browser-only media. Flutter owns session state and authenticates signaling.
(() => {
  const randomId = () => Array.from(crypto.getRandomValues(new Uint8Array(16)),
    b => b.toString(16).padStart(2,'0')).join('');
  let stop, dial;
  window.rippleStop = () => { stop?.(); stop = dial = null; };
  window.rippleDial = (...args) => dial?.(...args);
  window.rippleStart = (base, token, protect, notify) => {
    window.rippleStop();
    let socket, current, reconnect, stopped=false, ready=false, queue=Promise.resolve();
    const notifyAndroid = event => window.RippleAlerts?.event(event);
    const signal = (call, type, data) => protect(JSON.stringify({
      id:call.id, peer:call.peer, remote:call.remote, kind:call.kind, type, ...data
    }));
    const send = obj => {
      if (socket?.readyState===WebSocket.OPEN) socket.send(JSON.stringify(obj));
    };
    const toast = message => notify(message);
    const finished=new Set();
    function end(c, reason, hangup=false) {
      if (!c || c!==current) return;
      if (c.incoming) notifyAndroid('dismiss');
      current=null;
      queue=Promise.resolve();
      if (hangup) send({type:'hangup',id:c.id});
      clearInterval(c.tick);
      clearInterval(c.ring);
      clearTimeout(c.timeout);
      clearTimeout(c.lost);
      c.pc?.close();
      c.local?.getTracks().forEach(track=>track.stop());
      for (const v of c.ui.querySelectorAll('video')) {
        v.pause(); v.srcObject=null;
      }
      c.ui.close(); c.ui.remove();
      if (reason) toast(reason);
    }
    function fail(c,e) {
      const permissions=['NotAllowedError','NotFoundError','NotReadableError'].includes(e?.name);
      end(c,permissions ? 'Check camera and microphone access.' : 'Could not establish a verified call.',true);
    }
    function button(c,label,action,color) {
      const b=document.createElement('button');
      b.type='button'; b.textContent=label; b.onclick=action;
      if (color) b.style.background=color;
      c.controls.append(b);
      return b;
    }
    function countdown(c) {
      const t=Math.floor((Date.now()-c.started)/1000);
      c.status.textContent='Connected · '+Math.floor(t/60)+':'+String(t%60).padStart(2,'0');
    }
    function show(c) {
      const el=document.createElement('dialog');
      el.className='ripple-call';
      el.setAttribute('aria-label','Ripple call');
      el.innerHTML='<header></header><h2></h2><p role="status"></p><section><video autoplay playsinline></video><video muted autoplay playsinline></video></section><footer></footer>';
      document.body.append(el);
      c.ui=el;
      c.status=el.querySelector('p');
      c.controls=el.querySelector('footer');
      [c.remoteVideo,c.preview]=el.querySelectorAll('video');
      c.preview.muted=true;
      el.querySelector('header').textContent=(c.incoming?'Incoming ':'Outgoing ')+c.kind+' call';
      el.querySelector('h2').textContent='@'+c.peer;
      el.querySelector('section').hidden=true;
      c.status.textContent=c.incoming?'Incoming call…':'Calling…';
      el.oncancel=e=>{e.preventDefault(); end(c,null,true);};
      if (c.incoming) {
        button(c,'Accept',async()=>{
          if (c.accepting) return;
          c.accepting=true;
          notifyAndroid('dismiss');
          clearInterval(c.ring);
          c.controls.replaceChildren();
          button(c,'End call',()=>end(c,null,true),'#bf3145');
          c.status.textContent='Connecting…';
          try {
            c.challenge=randomId();
            const box=await signal(c,'accept',{clear:c.challenge});
            if (current===c) send({type:'accept',id:c.id,box});
          } catch(e){ fail(c,e); }
        },'#137a55');
        button(c,'Decline',()=>end(c,null,true),'#bf3145');
        const chime=()=>{
          if (!audio || audio.state!=='running') return;
          const osc=audio.createOscillator(), gain=audio.createGain();
          osc.frequency.value=650;
          gain.gain.value=0.07;
          gain.gain.exponentialRampToValueAtTime(0.001,audio.currentTime+0.55);
          osc.connect(gain).connect(audio.destination);
          osc.start(); osc.stop(audio.currentTime+0.6);
        };
        chime(); c.ring=setInterval(chime,2100);
      } else button(c,'Cancel',()=>end(c,null,true),'#bf3145');
      el.showModal();
      c.timeout=setTimeout(()=>end(c,'Call timed out.',true),80000);
    }
    function controls(c) {
      c.controls.replaceChildren();
      const mute=button(c,'Mute',()=>{
        const track=c.local?.getAudioTracks()[0];
        if (track) {track.enabled=!track.enabled; mute.textContent=track.enabled?'Mute':'Unmute';}
      });
      if (c.kind==='video') {
        const camera=button(c,'Camera off',()=>{
          const track=c.local?.getVideoTracks()[0];
          if (track) {track.enabled=!track.enabled; camera.textContent=track.enabled?'Camera off':'Camera on';}
        });
        const flip=button(c,'Switch camera',async()=>{
          const old=c.local?.getVideoTracks()[0];
          if (!old) return;
          flip.disabled=true;
          try {
            const devices=(await navigator.mediaDevices.enumerateDevices()).filter(d=>d.kind==='videoinput');
            if (devices.length<2) throw Error();
            const index=devices.findIndex(d=>d.deviceId===old.getSettings().deviceId);
            const deviceId=devices[(index+1)%devices.length].deviceId;
            const stream=await navigator.mediaDevices.getUserMedia({video:{deviceId:{exact:deviceId}}});
            const next=stream.getVideoTracks()[0];
            try {
              if (c!==current) throw Error();
              next.enabled=old.enabled;
              await c.pc.getSenders().find(s=>s.track===old).replaceTrack(next);
              if (c!==current) throw Error();
              c.local.removeTrack(old); c.local.addTrack(next); old.stop();
              c.preview.srcObject=c.local;
            } catch(e) { next.stop(); throw e; }
          } catch {flip.textContent='Camera unavailable';}
          finally {flip.disabled=false;}
        });
      }
      button(c,'End call',()=>end(c,null,true),'#bf3145');
    }
    async function relay(c, payload) {
      const clear=JSON.stringify({challenge:c.challenge,...payload});
      const box=await signal(c,'signal',{clear});
      if (current===c) send({type:'signal',id:c.id,box});
    }
    async function connect(c,m) {
      if (c.pc) return;
      if (!c.incoming) {
        c.challenge=await signal(c,'accept',{box:m.box});
        if (!/^[0-9a-f]{32}$/.test(c.challenge)) throw Error();
      } else if (!c.accepting) throw Error();
      if (c!==current) return;
      c.status.textContent='Connecting…';
      const pc=c.pc=new RTCPeerConnection({iceServers:m.ice});
      c.pending=[];
      pc.onicecandidate=e=>{
        if (e.candidate) relay(c,{candidate:e.candidate.toJSON()}).catch(err=>fail(c,err));
      };
      pc.ontrack=e=>{
        if (c!==current) return;
        c.remoteVideo.srcObject=e.streams[0];
        c.remoteVideo.play().catch(()=>{
          if (c!==current || c.resume) return;
          c.resume=button(c,'Play sound',async()=>{
            try {await c.remoteVideo.play(); c.resume.remove(); c.resume=null;} catch {}
          });
        });
      };
      pc.onconnectionstatechange=()=>{
        if (current!==c) return;
        if (pc.connectionState==='connected') {
          clearTimeout(c.lost); clearTimeout(c.timeout);
          if (!c.started) {
            c.started=Date.now(); send({type:'connected',id:c.id});
            c.tick=setInterval(()=>countdown(c),1000); countdown(c);
          }
        } else if (pc.connectionState==='failed') end(c,'Call connection failed.',true);
        else if (pc.connectionState==='disconnected') {
          clearTimeout(c.lost);
          c.lost=setTimeout(()=>end(c,'Connection lost.',true),10000);
        }
      };
      const local=await navigator.mediaDevices.getUserMedia({audio:true,
        video:c.kind==='video'?{facingMode:'user',width:{ideal:1280},height:{ideal:720}}:false});
      if (c!==current) {local.getTracks().forEach(t=>t.stop());return;}
      c.local=local;
      controls(c);
      for (const track of local.getTracks()) pc.addTrack(track,local);
      if (c.kind==='video') {
        c.ui.querySelector('section').hidden=false;
        c.preview.srcObject=local;
      }
      if (!c.incoming) {
        await pc.setLocalDescription(await pc.createOffer());
        await relay(c,{description:pc.localDescription.toJSON()});
      }
    }
    async function receive(m) {
      if (stopped) return;
      if (m.type==='ready') {ready=true;notifyAndroid('online');return;}
      if (m.type==='invite') {
        if (current || typeof m.box!=='string') return send({type:'hangup',id:m.id});
        const c={id:m.id,kind:m.kind,peer:m.peer,remote:m.publicKey,incoming:true};
        const sent=Number(await signal(c,'invite',{box:m.box}));
        if (!Number.isFinite(sent) || Math.abs(Date.now()-sent)>120000) throw Error();
        if (stopped || current || !ready || finished.has(m.id)) return send({type:'hangup',id:m.id});
        current=c; show(c); notifyAndroid(c.kind==='video'?'video':'voice'); return;
      }
      const c=current;
      if (!c || m.id!==c.id) return;
      if (m.type==='accepted') return connect(c,m);
      if (m.type!=='signal' || !c.pc || typeof m.box!=='string') return;
      const packet=JSON.parse(await signal(c,'signal',{box:m.box}));
      if (current!==c || packet.challenge!==c.challenge) throw Error();
      const pc=c.pc;
      if (packet.description) {
        if (pc.remoteDescription || packet.description.type!==(c.incoming?'offer':'answer')) throw Error();
        await pc.setRemoteDescription(packet.description);
        for (const candidate of c.pending) await pc.addIceCandidate(candidate);
        c.pending=[];
        if (c.incoming) {
          await pc.setLocalDescription(await pc.createAnswer());
          await relay(c,{description:pc.localDescription.toJSON()});
        }
      } else if (packet.candidate) {
        if (pc.remoteDescription) await pc.addIceCandidate(packet.candidate);
        else if (c.pending.length<128) c.pending.push(packet.candidate);
      }
    }
    const outcomes={busy:'Already in a call.',unavailable:'Call unavailable.',missed:'No answer.',
      declined:'Call declined.',failed:'Call ended before connecting.',elsewhere:'Answered elsewhere.',ended:'Call ended.'};
    function open() {
      if (stopped) return;
      const url=new URL(base+'/calls/socket',location.href);
      url.protocol=url.protocol==='https:'?'wss:':'ws:';
      const ws=socket=new WebSocket(url);
      ws.onopen=()=>send({type:'auth',token,alerts:!!window.RippleAlerts});
      ws.onmessage=e=>{
        if (stopped || ws!==socket) return;
        const m=JSON.parse(e.data);
        if (m.type==='message') { notifyAndroid('message'); return; }
        // End immediately even when a permission prompt is still waiting.
        if (m.type==='end') {
          if (current?.id===m.id && current.incoming && m.reason==='missed') notifyAndroid('missed');
          finished.add(m.id);
          if (finished.size>128) finished.delete(finished.values().next().value);
          if (!current && m.reason==='missed') toast('Missed call');
          if (current?.id===m.id) end(current,current.incoming && m.reason==='missed'
            ? 'Missed call from @'+current.peer : outcomes[m.reason]);
          return;
        }
        queue=queue.then(()=>receive(m)).catch(err=>{
          if (current?.id===m.id) fail(current,err);
          else if (m.id) send({type:'hangup',id:m.id});
        });
      };
      ws.onclose=e=>{
        if (stopped || ws!==socket) return;
        notifyAndroid(e.code===4001?'stop':'offline');
        ready=false;
        if (current) end(current,'Call disconnected.');
        if (!stopped && e.code!==4001) reconnect=setTimeout(open,2500);
      };
    }
    let audio;
    function enableSound() {
      try {audio ??= new AudioContext(); audio.resume().catch(()=>{});} catch {}
    }
    document.addEventListener('pointerdown',enableSound);
    dial=async(peer,remote,kind)=>{
      if (!ready) return toast('Call service reconnecting. Try again shortly.');
      if (current) return;
      if (!navigator.mediaDevices?.getUserMedia) return toast('Calls need HTTPS or localhost.');
      const c=current={peer,remote,kind,id:randomId(),incoming:false};
      show(c);
      try {
        const box=await signal(c,'invite',{clear:String(Date.now())});
        if (current===c) send({type:'invite',id:c.id,peer,kind,box});
      } catch(e){fail(c,e);}
    };
    stop=()=>{
      stopped=true;
      notifyAndroid('stop');
      document.removeEventListener('pointerdown',enableSound);
      audio?.close();
      clearTimeout(reconnect);
      end(current,null,true);
      socket?.close();
      window.removeEventListener('pagehide',stop);
    };
    window.addEventListener('pagehide',stop);
    open();
  };
})();
