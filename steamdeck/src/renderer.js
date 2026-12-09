const $ = (selector) => document.querySelector(selector);
const state = { items: [], folders: [], path: [], queue: [], playing: null, player: null, playbackQueue: [], playbackIndex: 0, shuffle: false, progress: {}, durations: {}, settings: {}, loading: false, gesture: false, pendingPlay: null, token: 0 };
const list = $("#list"), playerBox = $("#player"), notice = $("#notice"), connection = $("#connection");
const escape = (value) => String(value ?? "").replace(/[&<>"']/g, (character) => ({ "&":"&amp;", "<":"&lt;", ">":"&gt;", '"':"&quot;", "'":"&#39;" })[character]);
const glyph = (name) => `<i data-lucide="${name}" aria-hidden="true"></i>`;
const icon = (name, title, action = "") => `<button class="icon" aria-label="${escape(title)}" title="${escape(title)}" data-action="${action}">${glyph(name)}</button>`;
const icons = () => lucide.createIcons({ attrs: { "stroke-width": 1.5 } });
const reader = (item) => /\.(pdf|epub|cbz|cbr)$/i.test(item.sort_key);
const kind = (item) => { let folder = state.folders.find((value) => value.id === item.folder_id); while (folder) { if (folder.media_kind) return folder.media_kind; folder = state.folders.find((value) => value.id === folder.parent_id); } return reader(item) ? "document" : item.content_type.startsWith("video/") ? "video" : "podcast"; };
const available = (item) => item.localURL || item.isAvailable !== false && state.online;
const pending = (item) => ["queued", "downloading"].includes(item.status.state);
const canQueue = (items) => items.length > 0 && items.every((item) => !reader(item) && available(item) && kind(item) === kind(state.playing || items[0]));
const currentID = () => state.path.at(-1)?.id || null;
const siblings = (item) => state.items.filter((value) => value.folder_id === item.folder_id);
const folderContents = (id) => { const ids = new Set([id]); let changed = true; while (changed) { changed = false; for (const folder of state.folders) if (ids.has(folder.parent_id) && !ids.has(folder.id)) { ids.add(folder.id); changed = true; } } return state.items.filter((item) => ids.has(item.folder_id)); };
const percent = (item) => Math.min(100, 100 * (item.status.downloaded || 0) / Math.max(item.status.expected || item.size || 0, 1));
const bar = (value, watched = false) => `<div class="progress ${watched ? "watched" : ""}"><i style="width:${Math.max(0, Math.min(100, value))}%"></i></div>`;
const bytes = (value) => `${((value || 0) / 1024 ** 2).toFixed(1)} MB`;
const clock = (value) => Number.isFinite(value) ? `${Math.floor(value / 60)}:${String(Math.floor(value % 60)).padStart(2, "0")}` : "0:00";
const report = (error) => { notice.textContent = error.message || String(error); };
const download = (items) => window.bjorn.downloadBatch(items.map((item) => item.id)).catch(report);
const remove = (items) => Promise.all(items.filter((item) => item.localURL).map((item) => window.bjorn.remove(item.id))).catch(report);
const haptic = () => { navigator.vibrate?.(12); for (const pad of navigator.getGamepads?.() || []) pad?.vibrationActuator?.playEffect("dual-rumble", { duration:40, strongMagnitude:.35, weakMagnitude:.35 }).catch(() => {}); };
function showDialog(id) { const dialog = $(id); if (document.fullscreenElement === playerBox) playerBox.append(dialog); else document.body.append(dialog); if (!dialog.open) dialog.showModal(); icons(); }
function closeDialog() { const dialog = document.querySelector("dialog[open]"); if (dialog) dialog.close(); else if (document.fullscreenElement) document.exitFullscreen(); else if (state.path.length) { state.path.pop(); render(); } }
function queueItems(items) {
  if (!canQueue(items)) return;
  if (!state.playbackQueue.length) { state.playbackQueue = [items[0]]; state.playbackIndex = 0; play(items[0]); if (items.length === 1) return; }
  state.playbackQueue.push(...items.filter((item) => !state.playbackQueue.some((queued) => queued.id === item.id)));
  if ($("#playbackDialog").open) openPlaybackQueue();
}
function shuffleQueue() { const tail = state.playbackQueue.slice(state.playbackIndex + 1); for (let i = tail.length - 1; i > 0; i--) { const j = Math.floor(Math.random() * (i + 1)); [tail[i], tail[j]] = [tail[j], tail[i]]; } state.playbackQueue.splice(state.playbackIndex + 1, tail.length, ...tail); }
function startQueue(item) { if (!available(item)) return; if (reader(item)) { play(item); return; } state.playbackQueue = kind(item) === "music" ? siblings(item).slice(siblings(item).indexOf(item)).filter((value) => kind(value) === "music" && available(value)) : [item]; state.playbackIndex = 0; if (state.shuffle && kind(item) === "music") shuffleQueue(); play(item); }
function nextPlayback(offset = 1) { const index = state.playbackQueue.findIndex((item) => item.id === state.playing?.id) + offset; const next = state.playbackQueue[index]; if (next) { state.playbackIndex = index; play(next); } }

async function refresh() {
  if (state.loading || state.gesture) return; state.loading = true;
  try {
    const data = await window.bjorn.load(); Object.assign(state, { items:data.items, folders:data.folders, online:data.online, queue:data.queue || [], progress:data.progress || state.progress, durations:data.durations || state.durations });
    connection.className = data.online ? data.transport === "local" ? "local" : "online" : "offline";
    connection.title = data.online ? data.transport === "local" ? "Conectado por Bonjour" : "Conectado pelo Tailscale" : "Offline";
    connection.setAttribute("aria-label", connection.title); connection.innerHTML = glyph(data.online ? "wifi" : "wifi-off");
  } catch (error) { state.online = false; connection.className = "offline"; report(error); }
  finally { state.loading = false; render(); }
}
function render() {
  if (state.gesture) return;
  const focused = document.activeElement.closest?.(".row")?.dataset.id;
  $("#location").textContent = state.path.at(-1)?.name || "Biblioteca";
  $("#crumbs").innerHTML = `<button data-home>Biblioteca</button>${state.path.map((folder) => `<span>›</span><button data-folder="${escape(folder.id)}">${escape(folder.name)}</button>`).join("")}`;
  $("[data-home]").onclick = () => { state.path = []; render(); };
  document.querySelectorAll("[data-folder]").forEach((button) => button.onclick = () => { state.path = state.path.slice(0, state.path.findIndex((folder) => folder.id === button.dataset.folder) + 1); render(); });
  const folders = state.folders.filter((folder) => folder.parent_id === currentID()).sort((a,b) => a.name.localeCompare(b.name, "pt-BR", { numeric:true }));
  const media = state.items.filter((item) => item.folder_id === currentID());
  list.replaceChildren(...folders.map((folder) => libraryRow(folder, true)), ...media.map((item) => libraryRow(item, false)));
  if (!folders.length && !media.length) list.innerHTML = `<p class="notice">${state.loading ? "Carregando biblioteca…" : "Nenhum arquivo nesta pasta"}</p>`;
  if (focused) [...list.children].find((row) => row.dataset.id === focused)?.focus({ preventScroll:true });
  renderQueue(); icons();
}
function libraryRow(value, folder) {
  const contents = folder ? folderContents(value.id) : [value], item = folder ? null : value;
  const unavailable = item && !available(item), scheduled = contents.length && contents.every((entry) => entry.localURL || pending(entry)), busy = contents.some(pending);
  const row = document.createElement("div"); row.className = `row ${unavailable ? "unavailable" : ""} ${state.playing?.id === value.id ? "playing" : ""}`; row.dataset.id = value.id; row.tabIndex = 0;
  const imageURL = !folder && item.streamURL && (item.content_type.startsWith("video/") ? `${item.streamURL}/thumbnail?revision=${encodeURIComponent(item.revision || "")}` : item.thumbnail_id ? item.streamURL.replace(`/api/media/${item.id}`, `/api/media/${item.thumbnail_id}`) : null);
  const thumb = folder ? glyph("folder") : imageURL ? `<img alt="" loading="lazy" src="${escape(imageURL)}" />` : glyph(reader(item) ? "file-text" : kind(item) === "music" ? "music-2" : item.content_type.startsWith("audio/") ? "headphones" : "film");
  const watched = item && kind(item) !== "music" && state.durations[item.id] ? (state.progress[item.id] || 0) / state.durations[item.id] : 0;
  const action = busy ? icon("circle-x", "Cancelar download", "cancel") : !scheduled && !unavailable ? icon(item?.status.state === "failed" ? "download-cloud" : "download", item?.status.state === "failed" ? "Tentar novamente" : "Baixar", "download") : "";
  row.innerHTML = `<div class="swipe-reveal" aria-hidden="true"><span>${glyph("list-plus")} Enfileirar</span><span>Remover ${glyph("trash-2")}</span></div><div class="row-content"><div class="thumb">${thumb}</div><div class="details"><div class="title">${escape(folder ? value.name : item.title)}</div><div class="sub">${item?.subtitle_error ? escape(item.subtitle_error) : unavailable ? "Indisponível offline" : folder ? `${contents.filter((entry) => entry.localURL).length}/${contents.length} disponíveis offline` : item.status.state === "failed" ? escape(item.status.error || "Falha no download") : item.localURL ? item.localSize == null ? "Disponível offline" : `Disponível offline · ${storageBytes(item.localSize)}` : reader(item) ? "Abrir no leitor do sistema" : bytes(item.size)}</div>${item && pending(item) ? bar(percent(item)) : ""}${watched >= .9 ? '<span class="chip">Visto</span>' : watched > 0 ? bar(watched * 100, true) : ""}</div><div class="actions">${action}</div></div>`;
  const open = () => { if (folder) { state.path.push(value); render(); } else startQueue(item); };
  let consumed = false;
  row.onclick = (event) => { if (consumed) { consumed = false; return; } if (!event.target.closest("button")) open(); };
  row.onkeydown = (event) => { if (event.target !== row) return; if (["Enter"," "].includes(event.key)) { event.preventDefault(); open(); } if (["ContextMenu","F10"].includes(event.key)) { event.preventDefault(); contextMenu(value, folder); } };
  row.querySelector('[data-action="download"]')?.addEventListener("click", () => download(contents));
  row.querySelector('[data-action="cancel"]')?.addEventListener("click", () => window.bjorn.cancel(contents.map((entry) => entry.id)));
  row.oncontextmenu = (event) => { event.preventDefault(); contextMenu(value, folder); };
  installGestures(row, contents, () => contextMenu(value, folder), () => { consumed = true; });
  if (item) { row.draggable = !unavailable; row.ondragstart = () => { state.dragging = item; }; row.ondragover = (event) => event.preventDefault(); row.ondrop = async (event) => { event.preventDefault(); const source = state.dragging; state.dragging = null; if (!source || source.id === item.id || source.folder_id !== item.folder_id || source.server_id !== item.server_id) return; const ordered = siblings(item); ordered.splice(ordered.findIndex((entry) => entry.id === source.id),1); ordered.splice(ordered.findIndex((entry) => entry.id === item.id),0,source); try { await window.bjorn.reorder(item.folder_id,ordered.map((entry) => entry.id)); await refresh(); } catch (error) { report(error); } }; }
  return row;
}
function contextMenu(value, folder) {
  const contents = folder ? folderContents(value.id) : [value]; $("#contextTitle").textContent = folder ? value.name : value.title;
  const actions = [["Abrir", () => folder ? (state.path.push(value), render()) : startQueue(value)]];
  if (!folder && value.localURL && value.content_type.startsWith('video/')) actions.push(["Abrir no player do sistema", () => window.bjorn.openDocument(value.id).then((error) => { if (error) report(error); })]);
  if (canQueue(contents)) actions.push(["Adicionar à fila de reprodução", () => queueItems(contents)]);
  if (contents.some(pending)) actions.push(["Priorizar download", () => window.bjorn.prioritize(contents.find(pending).id)], ["Cancelar downloads", () => window.bjorn.cancel(contents.map((item) => item.id))]);
  actions.push([folder ? "Baixar tudo" : "Baixar arquivo", () => download(contents)]);
  if (!folder) actions.push(["Baixar este e todos adiante", () => download(siblings(value).slice(siblings(value).indexOf(value)))]);
  if (contents.some((item) => item.localURL)) actions.push(["Remover downloads", () => remove(contents)]);
  $("#contextItems").replaceChildren(...actions.map(([title, action]) => { const button = document.createElement("button"); button.textContent = title; button.onclick = () => { $("#contextDialog").close(); action(); }; return button; })); showDialog("#contextDialog");
}
function installGestures(row, items, menu, consumed) {
  let start, timer, armed = false, offset = 0;
  const content = row.querySelector(".row-content"), reveal = row.querySelector(".swipe-reveal");
  const reset = () => { clearTimeout(timer); start = null; offset = 0; armed = false; state.gesture = false; content.style.transform = ""; };
  row.onpointerdown = (event) => { if (event.pointerType !== "touch" || event.target.closest("button")) return; start = { x:event.clientX, y:event.clientY }; state.gesture = true; row.setPointerCapture(event.pointerId); timer = setTimeout(() => { consumed(); reset(); menu(); },500); };
  row.onpointermove = (event) => { if (!start) return; const x = event.clientX-start.x, y = event.clientY-start.y; if (Math.abs(x)+Math.abs(y)>10) clearTimeout(timer); if (Math.abs(y)>Math.abs(x)) { reset(); return; } if (Math.abs(x)<10) return; const allowed = x>0 ? canQueue(items) : items.some((item) => item.localURL); if (!allowed) return; event.preventDefault(); offset = Math.max(-100,Math.min(100,x)); content.style.transform = `translateX(${offset}px)`; reveal.classList.toggle("delete",offset<0); const next = Math.abs(offset)>=72; if (next && !armed) haptic(); armed = next; };
  row.onpointerup = () => { const action = armed ? offset>0 ? () => queueItems(items) : () => remove(items) : null; if (Math.abs(offset)>10) consumed(); reset(); if (action) { action(); render(); } };
  row.onpointercancel = reset;
}

let controlsTimer;
function showControls() { playerBox.classList.remove("controls-hidden"); clearTimeout(controlsTimer); controlsTimer = setTimeout(() => { if (document.fullscreenElement === playerBox && !state.player?.paused && !document.querySelector("dialog[open]") && !playerBox.querySelector("input:active,select:active,:focus-visible")) playerBox.classList.add("controls-hidden"); },3000); }
function setSpeed(rate) { if (!state.player) return; state.player.playbackRate = rate; $("#speedRange").value = rate; playerBox.querySelector('[data-control="speed"]').textContent = `${rate.toFixed(2).replace(/0$/,'').replace(/\.0$/,'')}×`; $("#speedPresets").querySelectorAll("button").forEach((button) => button.classList.toggle("active",Number(button.dataset.rate)===rate)); }
function tracks() {
  const box = playerBox.querySelector(".tracks"); if (!box) return;
  const hls = state.hls, media = state.player;
  const groups = [["Áudio",hls?.audioTracks || [...(media.audioTracks || [])],"audio"],["Legendas",hls?.subtitleTracks || [...media.textTracks],"subtitle"]];
  box.innerHTML = groups.filter(([,options]) => options.length).map(([title,options,type]) => `<label>${title}<select data-track="${type}">${type==='subtitle' ? '<option value="-1">Desativadas</option>' : ''}${options.map((track,i) => `<option value="${i}">${escape(track.name || track.label || track.lang || track.language || `${title} ${i+1}`)}</option>`).join('')}</select></label>`).join('');
  box.querySelectorAll("select").forEach((select) => { const subtitle = select.dataset.track === "subtitle"; select.value = subtitle ? hls ? hls.subtitleTrack : [...media.textTracks].findIndex((track) => track.mode==='showing') : hls ? hls.audioTrack : [...media.audioTracks].findIndex((track) => track.enabled); select.onchange = () => { const index = Number(select.value); if (hls) { if (subtitle) { hls.subtitleTrack=index; hls.subtitleDisplay=index>=0; } else hls.audioTrack=index; } else [...(subtitle ? media.textTracks : media.audioTracks)].forEach((track,i) => { if (subtitle) track.mode = i===index ? 'showing' : 'disabled'; else track.enabled=i===index; }); }; });
}
async function useHLS(item) {
  const media = state.player, token = state.token; const url = await window.bjorn.playbackURL(item.id,true); if (!url || token!==state.token) return;
  const position = media.currentTime, paused = media.paused; state.hls?.destroy();
  if (!Hls.isSupported()) { notice.textContent = "HLS indisponível neste sistema"; return; }
  const hls = new Hls({ maxBufferLength:30, subtitlePreference:{lang:'pt-BR'} }); state.hls = hls; hls.loadSource(url); hls.attachMedia(media);
  hls.on(Hls.Events.MANIFEST_PARSED, () => { media.currentTime=position; const index = hls.subtitleTracks.findIndex((track) => /^(pt|por)/i.test(track.lang || '')); if (index>=0) hls.subtitleTrack=index; tracks(); if (!paused) media.play().catch(report); });
  hls.on(Hls.Events.AUDIO_TRACKS_UPDATED,tracks); hls.on(Hls.Events.SUBTITLE_TRACKS_UPDATED,tracks);
  hls.on(Hls.Events.ERROR, (_,data) => { if (data.fatal) { notice.textContent="Não foi possível carregar as trilhas do servidor. A cópia offline permanece intacta."; hls.destroy(); if (state.hls===hls) state.hls=null; window.bjorn.playbackURL(item.id).then((fallback) => { if (token!==state.token) return; media.src=fallback; media.onloadedmetadata=()=>{media.currentTime=position;if(!paused)media.play().catch(report);}; }); } });
}
async function play(item) {
  if (reader(item)) { if (item.localURL) return window.bjorn.openDocument(item.id).then((error)=>{if(error)report(error);}); state.pendingPlay=item.id; notice.textContent="Abrir assim que baixar"; return window.bjorn.download(item.id,true); }
  if (state.playing?.id===item.id && state.player) { state.player.paused ? state.player.play().catch(report) : state.player.pause(); return; }
  const token=++state.token; state.player?.pause(); state.hls?.destroy(); state.hls=null;
  const url=await window.bjorn.playbackURL(item.id); if(token!==state.token || !url)return; if(!item.localURL)window.bjorn.download(item.id,true);
  state.playing=item; const audio=item.content_type.startsWith('audio/'); playerBox.hidden=false;
  playerBox.querySelectorAll('dialog').forEach((dialog)=>document.body.append(dialog));
  playerBox.innerHTML=`<div class="stage"><${audio?'audio':'video'} preload="metadata" crossorigin="anonymous" playsinline></${audio?'audio':'video'}><div class="buffering">${glyph('loader-circle')} Carregando…</div></div><div class="player-ui"><h1 class="player-title">${escape(item.title)}</h1><input class="seek" type="range" min="0" max="1" step=".001" value="0" aria-label="Posição de reprodução"/><div class="controls">${icon('skip-back','Anterior','previous')}${icon('play','Reproduzir ou pausar','toggle')}${icon('skip-forward','Próximo','next')}${icon('list-music','Fila de reprodução','queue')}<button data-control="speed">1×</button>${icon('maximize','Tela cheia','fullscreen')}<span class="time"></span></div><div class="tracks"></div>${audio?'':'<button class="load-tracks">Áudio e legendas do servidor</button>'}</div>`;
  const media=playerBox.querySelector(audio?'audio':'video'); state.player=media; media.src=url; const slider=playerBox.querySelector('.seek'), buffer=playerBox.querySelector('.buffering'); let lastSaved=0;
  const savePosition=()=>{if(media.duration>0){state.progress[item.id]=media.currentTime;state.durations[item.id]=media.duration;window.bjorn.saveProgress(item.id,media.currentTime,media.duration);}};
  const position=await window.bjorn.progress(item.id); if(token!==state.token)return;
  media.onloadedmetadata=()=>{if(kind(item)!=='music' && position>0 && position/media.duration<.9)media.currentTime=Math.min(position,media.duration);tracks();}; if(media.readyState>=1)media.onloadedmetadata();
  const updatePlayIcon=()=>{playerBox.querySelector('[data-action="toggle"]').innerHTML=glyph(media.paused?'play':'pause');icons();};
  media.onwaiting=media.onstalled=()=>{buffer.hidden=false;}; media.onplaying=()=>{buffer.hidden=true;updatePlayIcon();showControls();}; media.oncanplay=()=>{buffer.hidden=true;}; media.onpause=()=>{savePosition();updatePlayIcon();showControls();};
  media.ontimeupdate=()=>{slider.value=media.duration?media.currentTime/media.duration:0;playerBox.querySelector('.time').textContent=`${clock(media.currentTime)} / ${clock(media.duration)}`;if(Math.abs(media.currentTime-lastSaved)>=10){lastSaved=media.currentTime;savePosition();}};
  media.onended=()=>{savePosition();window.bjorn.complete(item.id);render();if(state.settings.autoplay!==false)nextPlayback();};
  media.onerror=()=>{buffer.hidden=true;notice.textContent=item.localURL?'Não foi possível reproduzir o arquivo local':'Reproduzir assim que baixar';if(!item.localURL)state.pendingPlay=item.id;};
  slider.oninput=()=>{if(Number.isFinite(media.duration))media.currentTime=Number(slider.value)*media.duration;showControls();};
  playerBox.querySelector('[data-action="toggle"]').onclick=()=>media.paused?media.play().catch(report):media.pause(); playerBox.querySelector('[data-action="previous"]').onclick=()=>nextPlayback(-1);playerBox.querySelector('[data-action="next"]').onclick=()=>nextPlayback();playerBox.querySelector('[data-action="queue"]').onclick=openPlaybackQueue;playerBox.querySelector('[data-action="fullscreen"]').onclick=()=>playerBox.requestFullscreen().catch(report);playerBox.querySelector('[data-control="speed"]').onclick=()=>showDialog('#speedDialog');playerBox.querySelector('.load-tracks')?.addEventListener('click',()=>useHLS(item));
  playerBox.querySelector('.stage').onclick=showControls;playerBox.onpointermove=showControls;playerBox.onfocusin=showControls; setSpeed(1);icons();
  media.play().catch((error)=>{if(error.name==='AbortError')return;notice.textContent='Use o botão reproduzir para iniciar';buffer.hidden=true;});
  if(navigator.mediaSession){navigator.mediaSession.metadata=new MediaMetadata({title:item.title});for(const [action,handler]of Object.entries({play:()=>media.play().catch(report),pause:()=>media.pause(),nexttrack:()=>nextPlayback(),previoustrack:()=>nextPlayback(-1),seekto:({seekTime})=>{media.currentTime=seekTime;}}))navigator.mediaSession.setActionHandler(action,handler);}
  render();
}
function renderQueue() { const active=state.items.filter(pending), queue=$("#queue");queue.hidden=!active.length;if(active.length){const first=active.find((item)=>item.status.state==='downloading')||active[0];queue.innerHTML=`${escape(first.title)} · ${active.filter((item)=>item.status.state==='downloading').length}/6 ativos · ${active.filter((item)=>item.status.state==='queued').length} aguardando${bar(percent(first))}`;} }
function openQueue() {
  const entries=[...state.items.filter((item)=>item.status.state==='downloading'),...state.queue.map((id)=>state.items.find((item)=>item.id===id)).filter(Boolean),...state.items.filter((item)=>item.status.state==='failed')];
  $("#queueItems").innerHTML=entries.length?entries.map((item)=>`<div class="queue-item"><span>${escape(item.title)}</span><div class="sub">${item.status.state==='queued'?'Aguardando':item.status.state==='failed'?'Falhou':`${bytes(item.status.downloaded)} / ${bytes(item.status.expected)}`}</div>${bar(percent(item))}<div class="queue-actions"><button data-priority="${item.id}">Priorizar</button><button data-cancel="${item.id}">Remover da fila</button></div></div>`).join(''):'<p class="notice">Fila vazia</p>';
  $("#queueItems").querySelectorAll('[data-priority]').forEach((button)=>button.onclick=()=>window.bjorn.prioritize(button.dataset.priority));$("#queueItems").querySelectorAll('[data-cancel]').forEach((button)=>button.onclick=()=>window.bjorn.remove(button.dataset.cancel));showDialog('#queueDialog');
}
function openPlaybackQueue() {
  $("#playbackItems").innerHTML=`${kind(state.playing||{content_type:''})==='music'?`<button id="shuffle" class="wide">Ordem aleatória: ${state.shuffle?'ativada':'desativada'}</button>`:''}${state.playbackQueue.map((item,index)=>`<div class="queue-item"><span>${index+1}. ${escape(item.title)}${item.id===state.playing?.id?' · tocando':''}</span><div class="queue-actions"><button data-play="${item.id}">Tocar</button><button data-remove="${index}">Remover</button></div></div>`).join('')||'<p>Fila vazia</p>'}`;
  $("#shuffle")?.addEventListener('click',()=>{state.shuffle=!state.shuffle;if(state.shuffle)shuffleQueue();openPlaybackQueue();});$("#playbackItems").querySelectorAll('[data-play]').forEach((button)=>button.onclick=()=>{const item=state.playbackQueue.find((value)=>value.id===button.dataset.play);state.playbackIndex=state.playbackQueue.indexOf(item);play(item);});$("#playbackItems").querySelectorAll('[data-remove]').forEach((button)=>button.onclick=()=>{state.playbackQueue.splice(Number(button.dataset.remove),1);state.playbackIndex=Math.max(0,state.playbackQueue.findIndex((item)=>item.id===state.playing?.id));openPlaybackQueue();});showDialog('#playbackDialog');
}
const focusable=()=>[...(document.querySelector('dialog[open]')||document).querySelectorAll('.row,button:not([disabled]),input,select')].filter((element)=>element.getClientRects().length&&!element.closest('[hidden],dialog:not([open])'));
function focusStep(direction){showControls();const targets=focusable(),index=targets.indexOf(document.activeElement);targets[(index+direction+targets.length)%targets.length]?.focus();}
function nudge(direction){const input=document.activeElement;if(input?.matches('input[type=range],input[type=number]')){input[direction>0?'stepUp':'stepDown']();input.dispatchEvent(new Event('input',{bubbles:true}));return true;}if(input?.matches('select')){input.selectedIndex=Math.max(0,Math.min(input.length-1,input.selectedIndex+direction));input.dispatchEvent(new Event('change'));return true;}return false;}
const gamepad={buttons:[],vertical:0,lastMove:0};
function pollGamepad(now){const pad=[...(navigator.getGamepads?.()||[])].find(Boolean);if(pad){const once=(i,action)=>{const pressed=!!pad.buttons[i]?.pressed;if(pressed&&!gamepad.buttons[i]){showControls();action();}gamepad.buttons[i]=pressed;};once(0,()=>{const target=document.activeElement;if(target?.matches('input[type=checkbox]'))target.click();else target?.click();});once(1,closeDialog);once(2,()=>{const row=document.activeElement.closest?.('.row');if(row){const folder=state.folders.find((value)=>value.id===row.dataset.id);contextMenu(folder||state.items.find((value)=>value.id===row.dataset.id),!!folder);}});once(3,()=>playerBox.hidden?null:playerBox.requestFullscreen().catch(report));once(9,openPlaybackQueue);once(8,openQueue);once(12,()=>focusStep(-1));once(13,()=>focusStep(1));once(14,()=>nudge(-1)||closeDialog());once(15,()=>nudge(1)||focusStep(1));const vertical=Math.abs(pad.axes[1]||0)>.65?Math.sign(pad.axes[1]):0;if(vertical&&(!gamepad.vertical||now-gamepad.lastMove>220)){focusStep(vertical);gamepad.lastMove=now;}gamepad.vertical=vertical;}requestAnimationFrame(pollGamepad);}
document.querySelectorAll('[data-close]').forEach((button)=>button.onclick=()=>button.closest('dialog').close());document.querySelectorAll('dialog').forEach((dialog)=>dialog.addEventListener('close',showControls));document.addEventListener('keydown',(event)=>{if(event.key==='Escape'){event.preventDefault();closeDialog();}});document.addEventListener('fullscreenchange',showControls);
$("#connection").onclick=refresh;$("#queue").onclick=openQueue;$("#quotaButton").onclick=()=>showDialog('#quotaDialog');
const storageBytes = (value) => {
  const [size, unit] = value >= 1e9 ? [value / 1e9, "GB"] : value >= 1e6 ? [value / 1e6, "MB"]
    : value >= 1e3 ? [value / 1e3, "kB"] : [value, "B"];
  return `${size.toLocaleString("pt-BR", { maximumFractionDigits: 1 })} ${unit}`;
};
async function openStorage() {
  showDialog("#storageDialog");
  const content = $("#storageItems");
  content.textContent = "Medindo arquivos…";
  try {
    const usage = await window.bjorn.storageUsage();
    const totals = [[usage.complete ? "Total medido" : "Total parcial", usage.total], ["Downloads", usage.downloads],
      ["Cache", usage.cache], ["Arquivos temporários", usage.temporary], ["Arquivos sem registro", usage.untracked], ["Outros dados do app", usage.other]];
    content.innerHTML = `<dl>${totals.map(([label, value]) => `<div class="setting"><dt>${label}</dt><dd>${storageBytes(value)}</dd></div>`).join("")}</dl>
      <h3>Downloads por item</h3>`;
    if (!usage.items.length) content.insertAdjacentHTML("beforeend", "<p>Nenhum download encontrado.</p>");
    for (const item of usage.items) {
      const row = document.createElement("div");
      row.className = "setting";
      row.innerHTML = `<span>${escape(item.title || "Item sem título no catálogo")} · ${storageBytes(item.size)}</span><button>Remover</button>`;
      row.querySelector("button").onclick = async () => {
        if (!window.confirm("Remover a cópia deste dispositivo?")) return;
        try { await window.bjorn.remove(item.id); await openStorage(); } catch (error) { report(error); }
      };
      content.append(row);
    }
  } catch {
    content.textContent = "Não foi possível medir o armazenamento.";
  }
}
$("#storageButton").onclick = openStorage;
$("#storageRefresh").onclick = openStorage;
function setQuota(value){state.settings.quotaGB=value;$("#quotaButton").textContent=value?`${value} GB`:'Sem limite';if(value){$("#quotaGB").value=value;$("#quotaRange").value=value;}window.bjorn.saveSettings({quotaGB:value}).catch(report);}
for(const id of ['#quotaGB','#quotaRange'])$(id).oninput=(event)=>{const value=Number(event.target.value);if(Number.isInteger(value)&&value>=1&&value<=900)setQuota(value);};$("#unlimited").onclick=()=>{setQuota(0);$("#quotaDialog").close();};
$("#speedRange").oninput=(event)=>setSpeed(Number(event.target.value));$("#speedPresets").innerHTML=[1,1.5,2,3,4].map((rate)=>`<button data-rate="${rate}">${rate}×</button>`).join('');$("#speedPresets").querySelectorAll('button').forEach((button)=>button.onclick=()=>setSpeed(Number(button.dataset.rate)));
$("#save").onclick=async()=>{state.settings={...state.settings,...Object.fromEntries(['manualServer','privateServers'].map((key)=>[key,$(`#${key}`).value])),autoSync:$('#autoSync').checked,autoplay:$('#autoplay').checked};await window.bjorn.saveSettings(state.settings);refresh();};$('#autoplay').onchange=()=>{state.settings.autoplay=$('#autoplay').checked;window.bjorn.saveSettings({autoplay:state.settings.autoplay});};
let downloadRender;
window.bjorn.onDownload((update)=>{state.queue=update.queue||[];state.items=state.items.map((item)=>({...item,localURL:update.localURLs[item.id]||null,localSize:update.localSizes[item.id]??null,status:update.localURLs[item.id]?{state:'downloaded'}:update.downloads[item.id]||{state:'notDownloaded'}}));const next=state.items.find((item)=>item.id===state.pendingPlay&&item.localURL);if(next){state.pendingPlay=null;if(reader(next))window.bjorn.openDocument(next.id);else{state.playing=null;play(next);}}if(!downloadRender)downloadRender=setTimeout(()=>{downloadRender=null;const focus=document.activeElement;const row=focus.closest?.('.row')?.dataset.id;const action=focus.dataset?.action;const priority=focus.dataset?.priority;const cancel=focus.dataset?.cancel;render();if($('#queueDialog').open)openQueue();if(row&&action)[...list.querySelectorAll('.row')].find(element=>element.dataset.id===row)?.querySelector(`[data-action="${action}"]`)?.focus({preventScroll:true});else if(priority||cancel)document.querySelector(`[data-${priority?'priority':'cancel'}="${priority||cancel}"]`)?.focus({preventScroll:true});},250);});
window.addEventListener('beforeunload',()=>{if(state.player&&state.playing)window.bjorn.saveProgress(state.playing.id,state.player.currentTime,state.player.duration);});
requestAnimationFrame(pollGamepad);(async()=>{state.settings=await window.bjorn.settings();for(const key of ['manualServer','privateServers'])$(`#${key}`).value=state.settings[key]||'';$('#autoSync').checked=state.settings.autoSync;$('#autoplay').checked=state.settings.autoplay!==false;$('#quotaButton').textContent=state.settings.quotaGB?`${state.settings.quotaGB} GB`:'Sem limite';if(state.settings.quotaGB){$('#quotaGB').value=state.settings.quotaGB;$('#quotaRange').value=state.settings.quotaGB;}icons();list.innerHTML='<p class="notice">Carregando biblioteca…</p>';refresh();})();setInterval(refresh,15000);
