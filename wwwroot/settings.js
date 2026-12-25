import { $, esc, icon, button, types, api, notice, heading, dialog } from './app.js'
import { updatesPanel, bindUpdates } from './updates.js'
import { backupPanel, bindBackup } from './backup.js'
import { encoderPanel, bindEncoder } from './encoder.js'
import { stereoFields, bindStereo } from './stereo.js'
import { systemView } from './system.js'
import { bindPath } from './iso.js'
import { writeTest } from './network.js'

const tabs = { general:['General','settings'], drives:['Drives','disc'], paths:['Destinations','folder'], audio:['Audio CDs','music'], jobs:['Automation','adjustments'], network:['Network & power','network'], tools:['Tools & processes','terminal-2'], system:['System','server'], backup:['Backup & Restore','database'], updates:['Updates','cloud-download'] }
export async function settings(activeTab) {
  const {config:c, available, mounted, drive_models, encoders, encoder_checks, audio_formats, local, tools, demo, tmdb} = await api('settings')
  if (!location.hash.startsWith('#settings')) return
  const restricted = local && !demo ? '' : 'disabled'
  const field = (k,title,attrs='',value=c[k]) => `<label class="d-block"><span class="form-label">${title}</span>
    <input class="form-control" name="${k}" value="${esc(value)}" ${attrs}></label>`
  const toggle = (k,title,attrs='',checked=c[k]) => `<label class="form-check form-switch">
    <input type="checkbox" class="form-check-input" name="${k}" ${checked?'checked':''} ${attrs}><span class="form-check-label">${title}</span></label>`
  const names = {windows:'Windows Reader', dd:'dd · uutils', off:'Off · Keep disc label', local:'Local disc metadata', tmdb:'Disc metadata and TMDB',
    imdb:'Disc metadata and IMDb', tmdb_imdb:'Disc metadata, TMDB and IMDb'}
  const select = (k,title,values) => `<label><span class="form-label">${title}</span><select class="form-select" name="${k}">
    ${values.map(v=>`<option value="${v}" ${v===c[k]?'selected':''}>${names[v] || v}</option>`).join('')}</select></label>`
  const pathField = (key,title) => `<div class="destination" data-folder="${key}">
    ${field('path_'+key,title,'placeholder="D:\\Rips or \\\\nas\\share"',c.paths[key])}
    <button type="button" class="btn btn-default" data-browse>${icon('folder-open')}Browse</button>
    <button type="button" class="btn btn-default" data-test="${key}" ${demo?'disabled':''}>Test write</button></div>`
  const outputs = key => {
    if (key==='vcd') return {iso:'ISO',mkv:'MKV · FFmpeg (Lossless)'}
    const normal = key==='bluray_3d' ? {iso:'ISO',mkv:'3D MKV · Automatic',mkv_2d:'2D MKV · MakeMKV'} : {iso:'ISO',mkv:'MKV · MakeMKV'}
    const label = key==='bluray_3d'?'2D MKV':'MKV'
    if (key.startsWith('bluray_')) normal.mkvmerge=label+' · MKVToolNix Direct'
    return {...normal,ffmpeg_copy:label+' · FFmpeg (Lossless)',ffmpeg_encode:label+' · FFmpeg (Compressed)'}
  }
  const videoFields = (key,title) => `<div class="video-destination">
    <label class="rowline"><b>${title}</b><select class="form-select" name="output_${key}" aria-label="${title} output">
      ${Object.entries(outputs(key)).map(([v,label])=>`<option value="${v}" ${c.video_formats[key]===v?'selected':''}>${label}</option>`).join('')}</select></label>
    ${pathField(key,title+' · ISO')}${pathField(key+'_mkv',title+' · MKV')}
    ${key==='bluray_uhd' ? `<div id="uhd-staging" hidden>
      ${toggle('uhd_stage_playlist','Automatically prepare a temporary copy if mkvmerge cannot identify a Dolby Vision playlist')}
      <p class="form-hint">Only for readable, full-length clips. Reserve space for both the temporary streams and the MKV in the destination. RipStation removes the temporary streams after the merge or if the job stops.</p>
    </div>` : ''}
    ${key==='bluray_3d' ? `<p id="base-info" class="form-hint" hidden>Uses the original 2D view and the regular Blu-ray MKV destination.</p>
    <div id="stereo">
      ${stereoFields(c,encoders)}
      ${toggle('bd3d_test','Test clip only')}
      ${field('bd3d_test_minutes','Test duration (minutes)','type="number" min="1" max="240" required')}
      <p class="form-hint" id="test-info" aria-live="polite"></p></div>` : ''}
    </div>`
  let letters = []
  function showDrives(detected, images, selected, models) {
    letters = [...new Set([...detected,...images,...selected])].sort()
    $('#drive-list').innerHTML = letters.map(d=>`<div class="rowline">${toggle('drive_'+d,'Drive '+d+':','',selected.includes(d))}
      <span class="tag ${images.includes(d)?'blue':''}">${images.includes(d)?'Mounted ISO':detected.includes(d)?demo?'Simulated':'Detected':'Disconnected'}</span></div>`).join('') || '<p>No optical drives found.</p>'
    showSpeeds(letters.filter(d=>!images.includes(d)),models)
  }
  $('#main').innerHTML = heading('Settings', '', demo?'<span class="tag amber">Simulation</span>':'') + `
    <div class="settings-layout">
      <div class="tabs card">${Object.entries(tabs).map(([id,[label,glyph]])=>`<button class="tab" data-tab="${id}">${icon(glyph)}${label}</button>`).join('')}</div>
      <form class="card" id="config">
        <section class="form-box" id="general"><h3>General</h3>
          ${field('name','Station name','required maxlength="50"')}
          ${field('retention','Keep daily logs (days)','type="number" min="1" max="365" required')}
          <h3>Movie names</h3>
          ${select('movie_naming','Identify movies',['off','local','tmdb','imdb','tmdb_imdb'])}
          <p class="form-hint">IMDb selects the first movie with a matching year, or the first dated film if the year is unknown. Use Change movie to pick another result during a rip.</p>
          <p class="form-hint">IMDb searches by title without a token. TMDB uses the title and any known year. Only the services you select receive a query. Change this setting on the station PC.</p>
          <div class="rowline"><span id="token-state" class="tag"></span>
            <button type="button" class="btn btn-default" id="manage-token" ${restricted}>${icon('settings')}Manage token</button></div>
          <p class="form-hint"><a class="icon-label" href="https://www.themoviedb.org/settings/api" target="_blank" rel="noopener noreferrer">Get a TMDB API Read Access Token ${icon('arrow-up-right')}</a></p>
          <p class="form-hint">This product uses the TMDB API but is not endorsed or certified by TMDB.</p>
        </section>
        <section class="form-box" id="drives">
          <div class="rowline"><h3>Monitored drives</h3><button type="button" class="btn btn-default" id="scan">${icon('refresh')}Refresh</button></div>
          <p class="sub">Selected drives start automatically after saving. Choose Mount ISO on the dashboard for a temporary drive. Refresh to select an ISO mounted in Windows.</p>
          <div id="drive-list"></div>
        </section>
        <section class="form-box" id="paths"><h3>Local and network destinations</h3>
          <p class="sub">Use a folder on the station, such as <code>D:\\Rips\\{LABEL}</code>, or a network share, such as <code>\\\\nas\\movies\\{LABEL}</code>. Leave a field empty to block that media type.</p>
          <p class="form-hint">Browse the station PC or enter a server such as <code>\\\\NAS</code>. Sign in temporarily or save credentials in Windows Credential Manager.</p>
          <p class="form-hint">Each video format has its own folder. Switching between ISO and MKV keeps both paths.</p>
          <p class="form-hint">Variables: {LABEL} {TYPE} {DRIVE} {DATE} {TIME} {YEAR}</p>
          <h3>Video discs</h3>
          <p class="form-hint">MKVToolNix Direct reads Blu-ray playlists without re-encoding or FFmpeg read retries. Full MKV jobs scan the saved files for timing gaps. See History → Video report. FFmpeg Compressed uses the 2D profile below. VCD and SVCD use one lossless MKV per video track.</p>
          ${field('min_minutes','Minimum title length for DVDs and Blu-rays (minutes)','type="number" min="0" max="240" required')}
          ${Object.keys(c.video_formats).map(k=>videoFields(k,types[k])).join('')}
          <div id="flat-profile" hidden>
            <h3>FFmpeg · 2D compression</h3>
            ${stereoFields(c,encoders,false,true)}
            ${toggle('video2d_test','Test clip only')}
            ${field('video2d_test_minutes','2D test duration (minutes)','type="number" min="1" max="240" required')}
            <p class="form-hint">Test mode saves only the beginning of the longest supported title. Use Jobs → Quality tests to compare multiple settings.</p>
          </div>
          <h3>Other media</h3>
          ${Object.keys(types).filter(k=>!(k in c.video_formats)).map(k=>pathField(k,types[k])).join('')}
          <p class="form-hint">Test write creates the directory if needed, verifies 1 MiB of random data and deletes the test file. The reported rate includes flushing the write.</p>
        </section>
        <section class="form-box" id="audio"><h3>Audio CDs</h3>
          <p class="sub">RipStation saves each audio track separately and skips data tracks on mixed-mode CDs. The first read requests maximum speed.</p>
          ${encoderPanel(c.format, audio_formats)}
          <p class="form-hint">Saving a format or quality change also updates active audio jobs. If encoding has started, the whole album is encoded again from the same WAV.</p>
          <label><span class="form-label">Total reads including the first</span>
            <select class="form-select" name="audio_passes">${[3,5,7].map(n=>`<option value="${n}" ${c.audio_passes===n?'selected':''}>${n} reads</option>`).join('')}</select>
          </label>
          ${toggle('audio_always','Always read multiple times')}
          <p class="form-hint">On · CUETools uses Burst with C2 off for every read. RipStation combines all reads by bit majority and checks the resulting WAV.</p>
          <p class="form-hint">Off · CUETools uses Secure mode and can finish after one verified read.</p>
          <p class="form-hint">In either mode, you choose which WAV to save if a verified CTDB repair differs from the bit majority.</p>
          <h3>Track tags and artwork</h3>
          <p class="form-hint">Track filenames use NN - Artist - Title. The two-digit number comes from the disc. If the track has no artist, RipStation uses the album artist or Unknown Artist.</p>
          ${toggle('audio_metadata','Look up album tags and front cover')}
          <p class="form-hint">Send the disc ID to MusicBrainz and look up the front cover in the Cover Art Archive. RipStation embeds available tags and artwork in each track and saves cover.jpg in the album folder. If a lookup fails, the rip continues with CUETools tags.</p>
          <h3>Repeat speeds</h3>
          <p class="form-hint">Automatic starts with SET CD SPEED. If the drive rejects it, RipStation tries SET STREAMING. If a read averages over 20% above the limit, RipStation tries SET STREAMING on the next repeat. Check the audio report for actual read rates.</p>
          <div id="audio-speeds"></div>
          <p class="form-hint">Temporary WAVs stay in the destination on your NAS or local drive. Allow up to 7.7 GB per 80-minute CD for seven reads, the combined WAV and a repair candidate, plus space for the final tracks.</p>
        </section>
        <section class="form-box" id="jobs"><h3>Automation</h3>
          <p class="sub">Saved automation changes apply to running jobs at the next check. Each job keeps its original destination and ISO reader. The audio output format can change until the album is saved.</p>
          <div class="cols">
            ${field('max_encode_jobs','Maximum concurrent encode jobs','type="number" min="1" max="10" required')}
            ${field('max_copy_jobs','Maximum concurrent copy jobs','type="number" min="1" max="10" required')}
          </div>
          <p class="form-hint"><strong>Encode</strong> covers 2D video compression, 3D SBS and quality tests on CPU or GPU. <strong>Copy</strong> covers ISO imaging, MakeMKV, lossless FFmpeg, video CDs and audio CDs, including track conversion.</p>
          <p class="form-hint">Drives, mounted ISOs and disc folders share both limits. By default, one encode and four copies can run together. Lowering a limit lets active jobs finish.</p>
          ${toggle('eject_success','Eject after success')}
          ${toggle('eject_error','Eject after a failed job')}
          ${toggle('keep_partial','Keep incomplete files for inspection')}
          <p class="form-hint">RipStation removes its empty audio and video work folders at startup and after each attempt, even when this option is on.</p>
          <div class="cols">${field('retries','Additional attempts','type="number" min="0" max="10" required')}${field('timeout','Stall timeout (seconds)','type="number" min="10" max="3600" required')}</div>
          <p class="form-hint">New discs get 10 seconds to become ready, then up to 10 access retries 10 seconds apart. These checks do not count toward job retries. Regular retries wait 5 seconds. Network ISO retries resume at the last confirmed 512 MiB section. Three consecutive disc checks that fail 5 seconds apart stop the job.</p>
          <p class="form-hint">For a full 2D Blu-ray copy with FFmpeg Lossless, enable additional attempts to resume a short read at a verified byte boundary. A playable short copy is always marked Incomplete and saved as .incomplete.mkv.</p>
          <p class="form-hint">If moving a finished album fails, RipStation retries only the move. If it still fails, the finished tracks are always kept. Find their folder in Details or History.</p>
          <h3>ISO files</h3>
          <div class="cols">
            ${select('iso_reader','ISO reader',['windows','dd'])}
            ${field('iso_min_percent','Size threshold (%)','type="number" min="1" max="99.99" step="0.01" required')}
          </div>
          <p class="form-hint">Windows Reader is the default. Both readers write directly to the destination and can resume after a network interruption. Changing readers applies to new jobs only.</p>
          ${toggle('accept_short_iso','Accept shorter ISOs above the threshold')}
          <p class="form-hint" id="iso-threshold-hint"></p>
          <p class="form-hint"><strong>Size mismatch</strong> means the file size differs from the disc size reported by Windows. The drive can signal the end one sector (2,048 bytes) early, even when progress rounds to 100%. A shorter image may still play, but missing data can affect playback. Check the ISO before discarding the disc.</p>
          ${toggle('keep_failed_iso','Keep failed ISO files')}
          <p class="form-hint">Keep failed copies as .partial files in the destination folder. History shows the file path. The general retention setting also keeps cancelled jobs and other media.</p>
          <p class="form-hint">Existing files and folders are preserved. A new copy gets the next available name, such as Movie (2).iso.</p>
        </section>
        <section class="form-box" id="network"><h3>Network &amp; power</h3>
          <p class="sub">Anyone with access can control the station. Limit access to a trusted LAN and protect external requests at your reverse proxy.</p>
          ${toggle('lan','Allow private IPv4 clients',restricted)}
          ${field('hosts','Additional hostnames (comma separated)',restricted+' placeholder="ripstation.home"')}
          ${field('port','HTTP port','type="number" min="1024" max="65535" required '+restricted)}
          ${toggle('power','Allow shutdown and reboot from the dashboard',restricted)}
          ${toggle('force_if_locked','Force shutdown or restart if Windows is locked',restricted)}
          <p class="form-hint">Only after Windows error 1271, RipStation retries once with /f. This also applies after jobs finish. Apps may lose unsaved work.</p>
          <p class="form-hint">Edit these options on localhost. Changes to network access, hostnames or the port require a restart. Simulation always stays local.</p>
          <div class="rowline"><h3>Sign-in protection</h3>
            <a class="btn btn-default btn-sm" href="#logins">${icon('history')}Login log</a></div>
          ${field('trusted_proxies','Trusted reverse proxies',restricted+' maxlength="4096" placeholder="192.168.1.10"')}
          <p class="form-hint">Edit trusted proxies on the station PC. Separate addresses with commas. Configure the proxy to overwrite X-Forwarded-For and X-Real-IP.</p>
          <label class="d-block"><span class="form-label">IP whitelist</span>
            <textarea class="form-control" rows="3" name="login_whitelist" maxlength="4096" placeholder="192.168.1.20, 2001:db8::42">${esc(c.login_whitelist.split(', ').join('\n'))}</textarea></label>
          <p class="form-hint">Signed-in admins can edit this list from anywhere. Enter one rule per line or separate rules with commas, then save. Whitelisted clients still need the password and are exempt from both locks.</p>
          <p class="form-hint">All four lists accept IPs, networks (10.0.0.1/24), inclusive ranges (10.0.0.1-10.0.0.12) and DNS names. DNS entries follow their TTL with a minimum of 60 seconds.</p>
          <div class="rowline"><b>Access rules</b><button type="button" class="btn btn-sm btn-default" id="refresh-blocked">Refresh</button></div>
          <p class="form-hint">Five consecutive failed sign-ins cause a soft lock. Rejected sign-ins take five seconds. A manual hard lock closes all connections from that client, including signed-in sessions. Both locks persist until removed.</p>
          <div class="actions mb-3 flex-wrap">
            <input class="form-control" id="lock-rule" aria-label="Client address rule" placeholder="IP, CIDR, range or DNS name" autocomplete="off" maxlength="253">
            <button type="button" class="btn btn-default" data-lock="soft">Soft lock</button>
            <button type="button" class="btn btn-default" data-lock="hard">Hard lock</button></div>
          <div id="blocked-ips" aria-live="polite"></div>
        </section>
        <section class="form-box" id="tools"><h3>Tools &amp; processes</h3>
          <p class="form-hint">RipStation checks its tools at startup. See Logs for download errors and installer locations.</p>
          <div id="tool-list" aria-live="polite"></div>
          <div class="rowline"><h3>Third-party processes</h3>
            <div class="actions">
              <button type="button" class="btn btn-default" id="pick-process">${icon('search')}Choose process</button>
              <button type="button" class="btn btn-default" id="add-process">${icon('plus')}Add path</button>
            </div></div>
          <p class="form-hint">Manage third-party tools required for ripping that cannot be distributed with RipStation. Choose a running program or enter its full EXE path on the station PC. Only add programs you trust.</p>
          <p class="form-hint">Enable adds a switch above every page. On starts the program if needed and checks it every five seconds. Off closes it and stays off after a restart. Disabling a program closes it and hides the switch. Windows gets five seconds to close it before a forced stop.</p>
          <div id="chosen-processes"></div>
        </section>
        ${backupPanel(local)}
        ${updatesPanel(c)}
        <div class="actions savebar"><button type="submit" class="btn btn-primary">${icon('device-floppy')}Save settings</button></div>
      </form>
      <div id="system-panel" hidden></div>
    </div>`
  renderTools({demo,local,tool_status:Object.fromEntries(Object.entries(tools).map(([k,v])=>[k,v?'installed':'missing']))})
  $('#tool-list').onclick=async e=>{
    const btn=e.target.closest('[data-repair]')
    if (!btn) return
    const panel=e.currentTarget
    btn.disabled=true
    try {
      await api('tools/repair',{tool:btn.dataset.repair})
      // Re-render even if a failed retry finished between two polls.
      delete panel.dataset.state
      notice('Checking the selected tool. See Logs for details.')
    } catch (err) { btn.disabled=false; notice(err.message,true) }
  }
  const watched=c.monitored_processes.map(p=>({...p}))
  const chosen=$('#chosen-processes')
  function showProcesses() {
    $('#add-process').disabled=watched.length>=32
    chosen.innerHTML=watched.map(({path,arguments:args,enabled},i)=>{
      const name=esc(path.split('\\').pop() || 'New program')
      return `<div class="program-row" data-index="${i}">
        <div class="rowline"><strong class="cut">${name}</strong><div class="actions">
          ${toggle('process_'+i,'Enable','data-key="enabled"',enabled)}
          <button type="button" class="btn btn-ghost-danger btn-sm" data-remove="${i}" aria-label="Remove ${name}">Remove</button>
        </div></div>
        <div><label class="form-label" for="exe-${i}">Executable path</label>
          <div class="path-control"><input id="exe-${i}" class="form-control" data-key="path" maxlength="1024" placeholder="C:\\Program Files\\Example\\Helper.exe" value="${esc(path)}" required>
          <button type="button" class="btn btn-default" data-browse>Browse</button></div></div>
        ${path && !path.includes('\\')?'<p class="form-hint">No unique path found. Enter the full path before enabling this program.</p>':''}
        <label><span class="form-label">Start arguments <span class="sub">· Optional</span></span>
          <input class="form-control" data-key="arguments" maxlength="2048" placeholder="e.g. --minimized" value="${esc(args)}"></label>
      </div>`
    }).join('')
    for (const row of chosen.querySelectorAll('.program-row')) bindPath(row.querySelector('[data-key="path"]'), row.querySelector('[data-browse]'),'exe')
  }
  chosen.oninput=e=>{
    const input=e.target, entry=watched[input.closest('.program-row').dataset.index]
    const key=input.dataset.key
    entry[key]=key==='enabled' ? input.checked : input.value
    if (key==='path') {
      entry.path=input.value.trim().replace(/^"(.*)"$/,'$1').replaceAll('/','\\')
      input.closest('.program-row').querySelector('strong').textContent=entry.path.split('\\').pop() || 'New program'
    }
  }
  $('#add-process').onclick=()=>{
    watched.push(program(''))
    showProcesses()
    chosen.lastElementChild.querySelector('[data-key="path"]').focus()
  }
  $('#pick-process').onclick=()=>chooseProcesses(watched,showProcesses,demo)
  chosen.onclick=e=>{
    const btn=e.target.closest('[data-remove]')
    if (btn) { watched.splice(Number(btn.dataset.remove),1); showProcesses() }
  }
  showProcesses()
  bindUpdates()
  const blocked=$('#blocked-ips')
  async function loadBlocked() {
    try {
      const {client,ips}=await api('admin/blocked')
      blocked.innerHTML=`<p class="sub">Your client IP · ${esc(client)}</p>` + (ips.map(({rule,lock})=>
        `<div class="rowline mb-2 flex-wrap"><code>${esc(rule)}</code><div class="actions">
          ${lock==='hard'?'<b class="danger">Hard lock</b>':`<b>Soft lock</b><button type="button" class="btn btn-default btn-sm" data-hard="${esc(rule)}">Hard lock</button>`}
          <button type="button" class="btn btn-default btn-sm" data-unblock="${esc(rule)}">Unblock</button></div></div>`
      ).join('') || '<p class="sub">No addresses are blocked.</p>')
    } catch (e) { blocked.textContent=e.message }
  }
  $('#refresh-blocked').onclick=loadBlocked
  async function addRule(rule,lock) {
    const action = lock==='hard' ? 'Close connections' : 'Reject sign-ins'
    if (!rule || !confirm(`${action} from ${rule} until this rule is removed? Whitelisted addresses stay exempt.`)) return
    try {
      await api('admin/block',{rule,lock,confirm:true})
      $('#lock-rule').value=''
      await loadBlocked()
    } catch (e) { notice(e.message,true) }
  }
  for (const btn of document.querySelectorAll('[data-lock]')) btn.onclick=()=>addRule($('#lock-rule').value.trim(),btn.dataset.lock)
  $('#lock-rule').onkeydown=e=>{ if (e.key==='Enter') e.preventDefault() }
  blocked.onclick=async e=>{
    if (e.target.dataset.hard) return addRule(e.target.dataset.hard,'hard')
    const btn=e.target.closest('[data-unblock]')
    if (!btn) return
    btn.disabled=true
    try {
      await api('admin/unblock',{rule:btn.dataset.unblock})
      await loadBlocked()
    } catch (err) { notice(err.message,true); btn.disabled=false }
  }
  function tab(key) {
    document.querySelectorAll('.tab').forEach(el=>el.classList.toggle('active',el.dataset.tab===key))
    document.querySelectorAll('.form-box').forEach(el=>el.hidden=el.id!==key)
    const system = $('#system-panel')
    $('#config').hidden = key==='system'
    system.hidden = key!=='system'
    if (system.hidden) system.replaceChildren()
    else if (!system.childElementCount) systemView(system)
    $('.savebar').hidden=key==='backup'
    if (key==='updates') $('#updates').refresh()
    if (key==='network') loadBlocked()
    if (key!=='general' || location.hash.includes('/')) history.replaceState(null,'','#settings/'+key)
  }
  $('#system-panel').onclick=e=>{
    const link=e.target.closest('a[href^="#settings/"]')
    if (link) { e.preventDefault(); tab(link.hash.split('/')[1]) }
  }
  const requested = activeTab || location.hash.split('/')[1]
  tab(Object.hasOwn(tabs, requested) ? requested : 'general')
  bindBackup(async()=>settings('backup'), demo)
  document.querySelectorAll('.tab').forEach(btn=>btn.onclick=()=>tab(btn.dataset.tab))
  for (const row of document.querySelectorAll('.destination')) bindPath(row.querySelector('input'),row.querySelector('[data-browse]'))
  document.querySelectorAll('[data-test]').forEach(btn=>btn.onclick=async()=>{
    btn.disabled = true
    try {
      const kind = btn.dataset.test
      notice(await writeTest($('#config').elements['path_'+kind].value.trim(),kind))
    } catch (e) { notice(e.message,true) } finally { btn.disabled=false }
  })
  const form=$('#config')
  const fields=form.elements
  function isoThreshold() {
    const threshold=fields.iso_min_percent
    if (!fields.accept_short_iso.checked && !threshold.validity.valid) threshold.value=c.iso_min_percent
    threshold.readOnly=!fields.accept_short_iso.checked
    $('#iso-threshold-hint').textContent=threshold.readOnly
      ? 'Exact size required. A shorter ISO fails even if the reader finished without errors.'
      : threshold.validity.valid
        ? `After a clean end of data, save a shorter ISO only if it exceeds ${threshold.value}% of the expected size. Exactly ${threshold.value}% fails. History and Logs show the missing bytes. Read or write errors always fail the attempt.`
        : 'Enter a percentage from 1 to 99.99. The default is 95%.'
  }
  fields.accept_short_iso.onchange=isoThreshold
  fields.iso_min_percent.oninput=isoThreshold
  isoThreshold()
  const audioOptions=bindEncoder(c.audio_options, audio_formats)
  fields.movie_naming.disabled = !local || demo
  bindToken(tmdb, demo)
  const selected=()=>letters.filter(d=>fields['drive_'+d].checked)
  const profiles={...c.audio_speeds}
  const methods={...c.audio_speed_methods}
  const defaults=[4,8,2,4,8,2]
  function showSpeeds(drives,models) {
    const box=$('#audio-speeds')
    const repeats=Number(fields.audio_passes.value)-1
    box.innerHTML=drives.map(d=>{
      const speeds=profiles[d] || defaults
      const fixed=speeds.length===1
      return `<section class="speed-profile" data-speed-drive="${d}">
        <div class="rowline"><b>Drive ${d}:</b><span class="sub">${esc(models?.[d])}</span></div>
        <div class="cols"><label><span class="form-label">Speed command</span>
          <select class="form-select" aria-label="Drive ${d} speed command" data-method>
            <option value="auto">Automatic</option>
            <option value="standard" ${methods[d]==='standard'?'selected':''}>SET CD SPEED</option>
            <option value="streaming" ${methods[d]==='streaming'?'selected':''}>SET STREAMING</option>
          </select></label>
          <label><span class="form-label">Repeat speeds</span>
          <select class="form-select" aria-label="Drive ${d} speed mode" data-mode>
            <option value="vary">Vary by pass</option><option value="fixed" ${fixed?'selected':''}>Fixed speed</option>
          </select></label></div>
        <div class="speed-grid">${speeds.slice(0,repeats).map((current,i)=>`<label>
          <span class="form-label">${fixed?'All repeats':'Pass '+(i+2)}</span>
          <select class="form-select" aria-label="Drive ${d} ${fixed?'repeat speed':'pass '+(i+2)}" data-index="${i}">
            ${[0,1,2,4,8,12,16,24].map(v=>`<option value="${v}" ${current===v?'selected':''}>${v?v+'×':'Auto'}</option>`).join('')}
          </select></label>`).join('')}</div>
      </section>`
    }).join('') || '<p class="sub">No physical drives detected. Refresh the list under Drives.</p>'
    fields.audio_passes.onchange=()=>showSpeeds(drives,models)
    box.onchange=e=>{
      const d=e.target.closest('[data-speed-drive]').dataset.speedDrive
      const speeds=[...(profiles[d] || defaults)]
      if (e.target.hasAttribute('data-method')) {
        if (e.target.value==='auto') delete methods[d]
        else methods[d]=e.target.value
      } else if (e.target.hasAttribute('data-mode')) {
        profiles[d]=speeds.length===1 ? [speeds[0],...defaults.slice(1)] : [speeds[0]]
        showSpeeds(drives,models)
      } else {
        speeds[Number(e.target.dataset.index)]=Number(e.target.value)
        profiles[d]=speeds
      }
    }
  }
  showDrives(available,mounted,c.drives,drive_models)
  $('#scan').onclick=async e=>{
    const btn=e.currentTarget
    btn.disabled=true
    try {
      const results=await api('settings')
      if (form.isConnected) showDrives(results.available,results.mounted,selected(),results.drive_models)
    } catch (err) { notice(err.message,true) } finally { btn.disabled=false }
  }
  const stereo=bindStereo(form,c,encoders,encoder_checks)
  const flat=bindStereo(form,c,encoders,encoder_checks,true)
  function flatProfile() {
    const active=Object.keys(c.video_formats).some(k=>fields['output_'+k].value==='ffmpeg_encode')
    $('#flat-profile').hidden=!active
    const minutes=fields.video2d_test_minutes
    minutes.closest('label').hidden=minutes.disabled=!active || !fields.video2d_test.checked
    flat.update(active)
  }
  $('#flat-profile').onchange=flatProfile
  function profile() {
    stereo.update(fields.output_bluray_3d.value==='mkv')
    const test=fields.bd3d_test.checked, minutes=fields.bd3d_test_minutes
    minutes.closest('label').hidden=minutes.disabled=!test
    $('#test-info').textContent=test
      ? `RipStation reads up to ${minutes.value || '–'} min of the longest supported 3D title. The clip includes all audio tracks, PGS subtitles and chapters in this excerpt. An unsafe cut stops the job.`
      : 'Automatically encode each qualifying 3D playlist with its audio, selectable PGS subtitles and chapters. Repeating loops are skipped. Use Playlists on the dashboard to deselect pending titles or skip the current one.'
  }
  fields.bd3d_test_minutes.oninput=profile
  for (const key of ['sbs','bd3d_encoder','bd3d_codec','bd3d_quality','bd3d_test','bd3d_memory_gb']) fields[key].onchange=profile
  for (const k of Object.keys(c.video_formats)) {
    const output=form.elements['output_'+k]
    output.onchange=()=>{
      const mkv=output.value==='mkv' || (k!=='bluray_3d' && output.value!=='iso')
      flatProfile()
      $(`[data-folder="${k}"]`).hidden=output.value!=='iso'
      $(`[data-folder="${k}_mkv"]`).hidden=!mkv
      if (k==='bluray_uhd') $('#uhd-staging').hidden=output.value!=='ffmpeg_copy'
      if (k==='bluray_3d') {
        const base=!mkv && output.value!=='iso'
        $('#base-info').hidden=!base
        // Both output modes edit the same saved Blu-ray MKV destination.
        const normal=$('[data-folder="bluray_video_mkv"]')
        normal.hidden=!base && fields.output_bluray_video.value==='iso'
        if (base && fields.output_bluray_video.value==='iso') $('#base-info').before(normal)
        else $('[data-folder="bluray_video"]').after(normal)
        $('#stereo').hidden=!mkv
        if (output.value!=='mkv') fields.bd3d_test.checked=false
        profile()
      } else if (k==='bluray_video') {
        fields.output_bluray_3d.onchange?.()
      }
    }
    output.onchange()
  }
  form.addEventListener('invalid',e=>tab(e.target.closest('section').id),true)
  let savedWhitelist=c.login_whitelist
  form.onsubmit=async e=>{
    e.preventDefault()
    if ($('.savebar').hidden) return
    const next={...c,paths:{},video_formats:{},drives:selected()}
    for (const [k,v] of Object.entries(c)) {
      const el=form.elements.namedItem(k)
      if (!el || el.disabled) continue
      next[k]=typeof v==='boolean' ? el.checked : typeof v==='number' ? Number(el.value) : el.value.trim()
    }
    const whitelist=next.login_whitelist.split(/[\n,]/).map(s=>s.trim()).filter(Boolean).join(', ')
    if (whitelist===savedWhitelist) delete next.login_whitelist
    else next.login_whitelist=whitelist
    Object.assign(next,stereo.values(),flat.values())
    if ($('#flat-profile').hidden) next.video2d_test=false
    next.audio_speeds=profiles
    next.monitored_processes=watched
    next.audio_options=audioOptions
    next.audio_speed_methods=methods
    for (const k of Object.keys(c.paths)) next.paths[k]=form.elements['path_'+k].value.trim()
    for (const k of Object.keys(c.video_formats)) next.video_formats[k]=form.elements['output_'+k].value
    try {
      const result=await api('settings',next)
      c.iso_min_percent=next.iso_min_percent
      savedWhitelist=whitelist
      if (!$('#network').hidden) loadBlocked()
      showProcesses()
      if (result.restart) dialog('Settings saved',`<p>Restart RipStation to apply network settings. Reconnect on port ${next.port}.</p>${button('restart','Restart RipStation','refresh','primary')}`)
      else notice('Settings saved')
    } catch(err) { notice(err.message,true) }
  }
}

const program=path=>({path,arguments:'',enabled:true,on:true})

function chooseProcesses(watched, onChange, demo) {
  dialog('Choose process',`<div id="process-picker">
    <p class="sub">${demo?'This simulation uses example paths.':'Choose programs from the RipStation Windows session. You can also add a path manually.'}</p>
    <div class="process-search">
      <input type="search" class="form-control" placeholder="Search…" aria-label="Search processes" autocomplete="off">
      <button type="button" class="btn btn-default" id="refresh-processes">${icon('refresh')}Refresh</button>
    </div>
    <div id="process-options" role="group" aria-label="Process names"></div>
    <div class="rowline sub" aria-live="polite"><span id="process-count"></span><span id="process-limit"></span></div>
    <div class="actions">${button('close','Cancel','x')}
      <button type="button" class="btn btn-primary" id="apply-processes" disabled>Apply selection</button></div>
  </div>`)
  const picker=$('#process-picker'), search=picker.querySelector('input')
  const options=$('#process-options'), refresh=$('#refresh-processes'), apply=$('#apply-processes')
  const selected=new Map(watched.map(item=>[item.path.toLowerCase(),item.path]))
  let running
  function updateCount() {
    $('#process-limit').textContent=selected.size+' of 32 selected'
    for (const box of options.querySelectorAll('input')) box.disabled=!box.checked && selected.size>=32
  }
  function render() {
    if (!running) return
    // Keep saved names available even if a process stops during selection.
    const entries=new Map([...running,...selected])
    const term=search.value.trim().toLowerCase()
    const results=[...entries].filter(([key])=>key.includes(term))
    options.innerHTML=results.map(([key,name])=>`<label>
      <input class="form-check-input" type="checkbox" value="${esc(name)}" ${selected.has(key)?'checked':''}>
      <span><b>${esc(name.split('\\').pop())}</b><br><span class="sub">${esc(name)}</span></span>${running.has(key)?'':'<span class="tag amber">Not running</span>'}
    </label>`).join('') || `<p class="sub">${term?'No matching processes.':'No running programs found.'}</p>`
    $('#process-count').textContent=results.length+' of '+entries.size+' shown'
    updateCount()
  }
  async function load() {
    refresh.disabled=apply.disabled=true
    running=null
    options.innerHTML='<p class="sub" role="status">Reading processes…</p>'
    $('#process-count').textContent=''
    updateCount()
    try {
      const names=await api('processes')
      if (!picker.isConnected) return
      running=new Map(names.map(name=>[name.toLowerCase(),name]))
      render()
      apply.disabled=false
    } catch (error) { options.innerHTML=`<p class="danger" role="alert">${esc(error.message)}</p>` }
    finally { refresh.disabled=false }
  }
  options.onchange=event=>{
    const box=event.target, key=box.value.toLowerCase()
    if (box.checked) selected.set(key,box.value)
    else selected.delete(key)
    updateCount()
  }
  search.oninput=render
  refresh.onclick=load
  apply.onclick=()=>{
    const existing=new Map(watched.map(entry=>[entry.path.toLowerCase(),entry]))
    watched.splice(0,watched.length,...[...selected].map(([key,path])=>existing.get(key) || program(path)))
    onChange()
    $('#modal').close()
  }
  search.focus()
  load()
}

export function renderTools(status) {
  toolList($('#tool-list'),status)
  toolList($('#system-tools'),{...status,local:false})
}

function toolList(panel,{tool_status,tool_versions={},local,demo}) {
  if (!panel || (!tool_status && (!demo || panel.dataset.state))) return
  const titles={dd:'dd · uutils',cue:'CUETools',ffmpeg:'FFmpeg',ffprobe:'FFprobe',mkvmerge:'MKVToolNix · Direct / Dolby Vision',makemkv:'MakeMKV',mvc:'MVCSource · 3D MKV',avisynth:'AviSynth+ x64'}
  const labels={installed:'Installed',repairing:'Preparing…',setup:'Setup ready',missing:'Missing'}
  const key=JSON.stringify([tool_status,tool_versions,local,demo])
  if (key===panel.dataset.state) return
  panel.dataset.state=key
  panel.innerHTML=Object.entries(titles).map(([id,title])=>{
    const state=tool_status?.[id] || 'missing'
    const retry=local && !demo && state==='missing'
    const version=tool_versions?.[id] || (Object.hasOwn(tool_versions || {},id) ? 'Version unavailable' : 'Checking version…')
    return `<div class="rowline" data-tool="${id}"><span>${title}</span><div class="actions">
      ${state==='installed' && !demo?`<span class="tool-version sub">${esc(version)}</span>`:''}
      ${retry?`<button type="button" class="btn btn-default btn-sm" data-repair="${id}" aria-label="Retry ${title}">Retry</button>`:''}
      <span class="tag ${state==='installed'?'green':demo?'':state==='missing'?'red':'amber'}">${demo && state!=='installed'?'Simulation':labels[state]}</span>
    </div></div>`
  }).join('')
}

function bindToken(configured, demo) {
  const status = $('#token-state')
  function update(present) {
    configured = present
    status.textContent = demo ? 'Simulation' : present ? 'TMDB token saved' : 'No TMDB token'
    status.classList.toggle('green',present)
  }
  update(configured)
  $('#manage-token').onclick = () => {
    dialog('TMDB access',`<form id="token-form">
      <label><span class="form-label">API Read Access Token</span>
      <input type="password" class="form-control" autocomplete="off" required maxlength="2048"></label>
      <p class="sub">Saved immediately in config/tmdb.token on this PC and excluded from exports. Choose a mode that includes TMDB and save settings to enable it.</p>
      <p class="danger" role="alert" hidden></p>
      <div class="actions">${configured?'<button type="button" class="btn btn-ghost-danger" id="remove-token">Remove token</button>':''}
      ${button('close','Cancel','x')}<button class="btn btn-primary" type="submit">${icon('check')}Save token</button></div></form>`)
    const form = $('#token-form'), field = form.querySelector('input'), error = form.querySelector('[role=alert]')
    async function save(token) {
      try {
        const reply = await api('tmdb',{token})
        update(reply.configured)
        field.value = ''
        if (form.isConnected) $('#modal').close()
        notice(reply.configured ? 'TMDB token saved' : 'TMDB token removed')
      } catch(err) { error.hidden = false; error.textContent = err.message }
    }
    form.onsubmit = e => { e.preventDefault(); save(field.value.trim()) }
    if (configured) $('#remove-token').onclick = e => {
      e.currentTarget.textContent = 'Confirm removal'
      e.currentTarget.onclick = () => save(null)
    }
  }
}
