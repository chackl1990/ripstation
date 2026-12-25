import { seal } from './secure.js'
import { loginLog } from './login-log.js'
import { jobsView, renderJobs } from './jobs.js'
import { pollSystem } from './system.js'
import { mountImage, ejectImage } from './iso.js'
import { findMovie, movieStatus, movieTypes, syncMovie } from './movies.js'
import { renderUpdates } from './updates.js'
import { settings, renderTools } from './settings.js'
import { reportButton, showReport, audioStatus, offerChoice, reviewAudio, findAlbum } from './audio.js'

export const $ = sel => document.querySelector(sel)
export const esc = value => String(value ?? '').replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;').replaceAll('"', '&quot;').replaceAll("'", '&#39;')
export const icon = name => `<svg class="icon" aria-hidden="true"><use href="/vendor/icons.svg#${name}"/></svg>`
export const button = (action, label, glyph, style = 'default', attrs = '') =>
  `<button type="button" class="btn btn-${style}" data-action="${action}" ${attrs}>${icon(glyph)}${label}</button>`
export const types = {vcd:'Video CD / SVCD', dvd_video:'DVD Video', bluray_video:'Blu-ray Video', bluray_3d:'3D Blu-ray', bluray_uhd:'UHD Blu-ray', cd:'Data CD', dvd:'Data DVD', bluray:'Data Blu-ray', audio:'Audio CD', mixed:'Mixed-mode CD'}
export const sourceLabel = key => /^Folder\d+$/.test(key) ? key.replace('Folder','Folder ') : 'Drive '+key
const pages = {dashboard:'layout-dashboard', jobs:'list-details', history:'history', settings:'settings'}
const titles = {dashboard:'Dashboard', jobs:'Jobs', history:'History & logs', logs:'History & logs', logins:'History & logs', settings:'Settings'}
const stateText = {checking:'Checking', empty:'Idle', ready:'Queued', running:'Ripping', external:'External', failed:'Failed', cancelled:'Cancelled', completed:'Completed', offline:'Offline', skipped:'Skipped'}
const main = $('#main')
const modal = $('#modal')
let page, status, rows = [], timer, polling = false, detailsDrive, pendingDrive

export async function api(endpoint, data) {
  if (['tmdb','smb/connect'].includes(endpoint)) data = await seal(endpoint, data)
  const options = data === undefined ? {} : {
    method:'POST', headers:{'Content-Type':'application/json','X-RipStation':'1'}, body:data instanceof File ? data : JSON.stringify(data)
  }
  const fileAccess = /^(backup\/|iso\/|files\/|smb\/|test$)/.test(endpoint) || (endpoint==='jobs' && data?.paths)
  const timeout = endpoint === 'usage' ? 2000 : endpoint === 'audio-test' ? 240000 : fileAccess ? 120000 : 25000
  const res = await fetch('/api/' + endpoint, {...options, signal:AbortSignal.timeout(timeout)})
  if (res.status === 401) {
    location.reload()
    throw Error('Sign in again')
  }
  if (!(res.headers.get('Content-Type') || '').includes('application/json')) throw Error('HTTP ' + res.status)
  if (res.ok && endpoint === 'backup/export') {
    const name = res.headers.get('Content-Disposition')?.match(/filename="([^"]+)"/)?.[1]
    return download(await res.blob(), name || 'RipStation-Settings.json')
  }
  const json = await res.json()
  if (!res.ok) throw Object.assign(Error(json.error), {smb:json.smb})
  return json
}

function download(blob, name) {
  const link = document.createElement('a')
  link.href = URL.createObjectURL(blob)
  link.download = name
  link.click()
  setTimeout(()=>URL.revokeObjectURL(link.href),1000)
}

export function notice(text, error = false) {
  const box = $('#notice')
  box.hidden = false
  box.className = error ? 'err' : ''
  box.textContent = text
  clearTimeout(timer)
  timer = setTimeout(() => box.hidden = true, error ? 8500 : 4000)
}

export function dialog(title, content) {
  detailsDrive = null
  modal.innerHTML = `<div class="rowline section-title"><h2 id="modal-heading">${esc(title)}</h2>
    ${button('close','','x','icon btn-ghost-secondary','aria-label="Close"')}</div>
    <div class="dialog-content">${content}</div>`
  if (!modal.open) modal.showModal()
}

const size = value => !value ? '—' : value < 2**30 ? (value/2**20).toFixed(0)+' MB' : (value/2**30).toFixed(1)+' GB'
const time = iso => new Date(iso).toLocaleTimeString('en-GB')
const date = iso => new Date(iso).toLocaleDateString('en-GB',{month:'short',day:'numeric',year:'numeric'})
const rate = speed => ((speed || 0)/2**20).toFixed(1)
export function duration(n) {
  if (n == null) return '—'
  return [Math.floor(n/3600), Math.floor(n%3600/60), Math.floor(n%60)].map(v=>String(v).padStart(2,'0')).slice(n < 3600 ? 1 : 0).join(':')
}
export function timeLeft({eta,eta_step}) {
  if (eta == null) return '—'
  return duration(eta) + (eta_step ? ' left in step' : ' left')
}
export const incompleteVideo = d => d.video_incomplete || (d.video_errors && d.message?.includes('.incomplete.mkv'))
const resultName = d => incompleteVideo(d) ? 'Incomplete' : d.video_errors ? 'Completed with errors' : d.stereo_warning ? 'Completed with warnings' : stateText[d.state]
const tag = d => `<span class="tag dot ${esc(d.state)}${d.size_warning||d.audio_warning||d.audio_choice||d.stereo_warning?' amber':''}">${d.audio_choice?'Decision needed':d.audio_warning?'Completed · Review':d.size_warning?'Completed · Size warning':resultName(d) || 'Unknown'}</span>`
const progressValue = d => (d.percent || 0).toFixed(d.percent_digits ?? (d.size_warning ? 4 : 1))
const progressText = d => progressValue(d)+'%'
function showProcesses({processes,drives,demo}) {
  const panel = $('[data-processes]')
  const ripping = drives.some(d=>d.state==='running')
  const state = JSON.stringify([processes,ripping,demo])
  if (panel.dataset.state === state) return
  panel.dataset.state = state
  const names = processes.map(p=>p.path.split('\\').pop())
  panel.innerHTML = processes.map(({path,on,running,message},i)=>{
    const name=names.indexOf(names[i])===names.lastIndexOf(names[i]) ? names[i] : path
    const color = !on ? '' : running ? 'green' : ripping ? 'red' : 'amber'
    const label = demo ? 'Simulation' : message || (running==null ? 'Checking' : running ? 'Running' : 'Not running')
    const warning = !demo && on && !running && (message || running===false)
    return `<div class="program-switch">
      <button type="button" class="tag ${color}" data-action="process" role="switch" aria-checked="${on}"
        aria-label="${esc(name)}" title="${esc(path)} · ${esc(label)}" data-path="${esc(path)}">
        <span class="cut">${esc(name)}</span><span class="switch-track"></span>${on?'On':'Off'}
      </button>
      ${warning ? `<small role="status" class="${ripping?'danger':'sub'}">${esc(label)}</small>` : ''}
    </div>`
  }).join('')
}
export const heading = (title, right = '', extra = '') => `<div class="section-head"><div class="heading"><h1>${title}</h1>${extra}</div>${right}</div>`

function metrics() {
  const running = status.drives.filter(d => d.state === 'running')
  const data = [
    ['disc','blue',status.drives.some(d=>d.folder)?'Active sources':'Active drives',running.length, ' / ' + status.drives.length],
    ['activity','purple','Total speed',rate(running.reduce((n,d)=>n+(d.speed || 0),0)), ' MB/s'],
    ['circle-check','green','Completed',status.counts.completed || 0,''],
    ['circle-x','red','Failed',status.counts.failed || 0,'']
  ]
  return data.map(([glyph,color,title,value,units]) => `<div class="card metric">
    <span class="tile ${color}">${icon(glyph)}</span><div><label>${title}</label><strong>${value}<small>${units}</small></strong></div></div>`).join('')
}

function progress(d) {
  if (d.tracks_retained) return `<div class="handoff"><span class="icon-label">${icon('folder')}Finished tracks</span>
    <div class="cut" title="${esc(d.path)}">${esc(d.path)}</div><span class="sub">See Details for the full folder path.</span></div>${audioStatus(d)}`
  const active = d.state === 'running'
  const percent = d.percent || 0
  let label = d.label ? esc(d.phase || resultName(d)) : 'No media'
  if (d.size_warning) label = `${(d.size - d.bytes).toLocaleString('en-GB')} bytes short`
  else if (!d.mkv && d.size && d.label && (!active || d.phase === 'Imaging')) label = `${size(d.bytes)} of ${size(d.size)}`
  const profile = active && d.stereo_profile ? `<div class="sub mb-2">${esc(d.stereo_profile)}</div>` : ''
  const speed = d.encoding_rate || (d.speed_request ? (d.read_speed ? 'Read '+d.read_speed : 'Measuring…') : rate(d.speed)+' MB/s')
  return `${profile}<div class="rowline progress-line"><span>${label}</span><b>${d.label ? progressText(d) : '—'}</b></div>
    <div class="progress" role="progressbar" aria-label="${sourceLabel(d.letter)} progress" aria-valuenow="${progressValue(d)}" aria-valuemin="0" aria-valuemax="100">
      <div class="progress-bar" style="width:${percent}%"></div></div>
    <div class="speeds"><span class="icon-label">${icon('activity')}${active ? esc(speed) : '—'}</span>
    <span class="icon-label">${icon('clock')}${active ? timeLeft(d) : '—'}</span></div>${audioStatus(d)}`
}

function renameButton(job) {
  if (!job.job_id || job.suffix == null) return ''
  const hint = job.suggestions?.length ? 'Choose a movie title or enter your own' : 'Rename output'
  return button('rename','Rename','replace','ghost-secondary',`data-job="${esc(job.job_id)}" title="${hint}"`)
}

function mediaHeading(job, name) {
  const album = ['audio','mixed'].includes(job.kind)
  if (job.state !== 'running' || !job.job_id || (!album && !movieTypes.includes(job.kind))) return esc(name)
  const label = job.tags_saved ? 'Rename album folder' : album ? 'Edit album title' : 'Edit movie title'
  return `<button type="button" class="edit-title" data-action="${job.tags_saved?'rename':'edit-title'}" data-job="${esc(job.job_id)}"
    title="${label}" aria-label="${label} on ${job.folder?sourceLabel(job.letter).toLowerCase():'drive '+job.letter}">
    <span class="cut">${esc(name)}</span><svg class="icon" aria-hidden="true" viewBox="0 0 24 24">
      <path d="M4 20h4L20 8a2.83 2.83 0 0 0-4-4L4 16z M14 6l4 4"/></svg></button>`
}

export function rename(job, editTitle = false, refresh = poll) {
  if (!job) throw Error('This job has changed. Check History.')
  const active = job.queue || job.state === 'running'
  const movie = job.queue || movieTypes.includes(job.kind)
  const album = ['audio','mixed'].includes(job.kind)
  const withoutSuffix = name => job.suffix && name.toLowerCase().endsWith(job.suffix.toLowerCase())
    ? name.slice(0,-job.suffix.length) : name
  const current = d => withoutSuffix((editTitle && d.media_title) || d.output_name || (active && d.display_title)
    || d.path?.split(/[/\\]/).pop() || d.display_title || d.label)
  const heading = editTitle ? (album ? 'Edit album title' : 'Edit movie title') :
    job.suffix?.endsWith('.mkv') ? 'Rename test clip' : job.suffix ? 'Rename ISO' : 'Rename folder'
  const hint = editTitle && album ? 'Updates the folder and the album tag in every track. If encoding has started, RipStation reuses the saved WAV.' :
    album ? 'Only the folder name changes. Track tags stay the same.' :
    job.queue ? 'The title is saved for this job. Automatic mode adds the appropriate file extension after disc detection.' :
    active ? 'The name is applied when the job finishes.' : 'The output stays in its current directory.'
  dialog(heading, `<form id="rename-form" data-id="${esc(job.job_id)}">
    <div class="rowline"><span class="sub iso-name">${job.queue?'Source':'Disc'} · ${esc(job.label)}</span>
      ${movie ? `<a id="imdb-search" class="icon-label" target="_blank" rel="noopener noreferrer">Search IMDb${icon('arrow-up-right')}</a>` : ''}</div>
    ${movie ? `<label hidden><span class="form-label">Movie suggestions</span>
      <select class="form-select" id="movie-titles"></select></label>` : ''}
    <label><span class="form-label">${editTitle ? (album ? 'Album title' : 'Movie title') : 'New name'}</span>
      <input id="output-name" class="form-control" required maxlength="1000"
      autocomplete="off" placeholder="${movie?'Paste a title from IMDb':'Enter a name'}"></label>
    <div><span class="form-label">Windows name</span><output id="name-preview" for="output-name" aria-live="polite"></output></div>
    <p class="sub">${hint} If the name is taken, RipStation adds (2), (3) and so on.</p>
    <div class="actions">${button('close','Cancel','x')}
      <button type="submit" class="btn btn-primary" disabled>${icon('check')}${editTitle?'Save title':'Save name'}</button></div></form>`)
  const form = $('#rename-form'), field = $('#output-name'), result = $('#name-preview')
  const save = form.querySelector('[type=submit]')
  const request = preview => api(editTitle?'title':'rename',{id:job.job_id,name:field.value,preview})
  const suggestions = $('#movie-titles')
  let delay, revision = 0, touched = false, choices
  function show(text, error=false) {
    result.textContent = text
    result.classList.toggle('danger',error)
  }
  function previewName() {
    clearTimeout(delay)
    if (movie) {
      const title = field.value.replace(/\s*[-–—|]\s*IMDb\s*$/i,'').replace(/\.iso$/i,'').replaceAll('_',' ').trim()
      $('#imdb-search').href = 'https://www.imdb.com/find/?s=tt&q='+encodeURIComponent(title || job.label)
    }
    const count = ++revision
    save.disabled = true
    show('Checking…')
    delay = setTimeout(async()=>{
      if (!form.isConnected || !modal.open) return
      try {
        const reply = await request(true)
        if (count !== revision) return
        show(reply.name)
        save.disabled = false
      } catch(err) { if (count === revision) show(err.message,true) }
    },180)
  }
  field.oninput = () => {
    touched = true
    previewName()
  }
  if (suggestions) suggestions.onchange = () => {
    touched = !!suggestions.value
    field.value = suggestions.value || current(job)
    previewName()
    field.focus()
  }
  // Keep the open editor tied to this job. A late lookup can supply the
  // initial value and suggestions, but must never replace a user's draft.
  form.syncJob = next => {
    if (next.job_id !== job.job_id || (!job.queue && next.state !== job.state)) return
    const formatChanged = next.suffix !== job.suffix || next.options?.mode !== job.options?.mode
    job = next
    const key = JSON.stringify(job.suggestions || [])
    if (suggestions && key !== choices) {
      choices = key
      suggestions.parentElement.hidden = !job.suggestions?.length
      suggestions.replaceChildren(new Option('Choose a title…',''),
        ...(job.suggestions || []).map(name=>new Option(withoutSuffix(name),withoutSuffix(name))))
    }
    if (!touched && field.value !== current(job)) {
      field.value = current(job)
      previewName()
    } else if (formatChanged) previewName()
  }
  form.onsubmit = async e => {
    e.preventDefault()
    if (save.disabled) return
    save.disabled = true
    try {
      const {pending,name} = await request(false)
      if (form.isConnected) modal.close()
      notice((pending?'Name saved for completion · ':'Renamed · ')+name)
      await refresh()
    } catch (err) { show(err.message,true); save.disabled=false }
  }
  form.syncJob(job)
  field.select()
}

export function driveRip(job, onCard=false) {
  const name = job.display_title || job.label || types[job.kind]
  const source = onCard ? 'Last rip' : sourceLabel(job.drive)
  const when = date(job.time)+' · '+time(job.time)
  const result = job.size_warning || job.audio_warning ? 'Completed with warnings' : resultName(job)
  return `<div class="drive-rip">
    <div class="rip-caption">
      <div class="cut" title="${esc(name)}"><b>${esc(source)}</b> · ${esc(name)}</div>
      <div class="sub">${when} · ${esc(result)}</div>
    </div>
    <div class="actions">${textLogButton(job.log_id) || '<span class="sub">Log unavailable</span>'}${reportButton(job)}${videoReportButton(job)}</div>
  </div>`
}

function drive(d) {
  const audio = ['audio','mixed'].includes(d.kind)
  const active = d.state === 'running'
  const offline = d.state === 'offline'
  const name = d.display_title || d.output_name || d.label || (offline ? 'Drive unavailable' : d.state === 'checking' ? 'Checking drive' : 'Waiting for disc')
  const info = d.message || (d.label ? types[d.kind] + (d.preview?` · ${d.test_minutes} min test`:d.base_view?' · 2D MKV':d.mkv?' · MKV':'') : 'Insert a disc to begin')
  const secondary = (d.preview || d.after_update || incompleteVideo(d)) && !active ? button('again','Run again','refresh','ghost-secondary')
    : !d.tracks_retained && (d.state === 'failed' || d.state === 'cancelled')
    ? button('retry','Retry','refresh','ghost-secondary')
    : status.demo && d.state === 'empty' ? button('insert','Insert','plus','ghost-secondary') : ''
  return `<div class="drive-body">
    <div class="drive-title">${icon(d.folder?'folder-open':'server')}<b>${d.folder?sourceLabel(d.letter):d.letter+':'}</b>
      <span class="sub cut" title="${esc(d.folder || d.model)}">${d.mounted?'Mounted ISO':esc(d.folder || d.model)}</span>${tag(d)}</div>
    <div class="media-row">${d.folder ? `<div class="empty-record">${icon('folder')}</div>` : d.label ? '<div class="record"></div>' : `<div class="empty-record">${icon('disc')}</div>`}
      <div class="media-info"><h3 class="cut" title="${esc(name)}">${mediaHeading(d,name)}</h3>
      <div class="sub ${d.video_errors ? 'video-errors' : 'cut'} ${offline || d.state === 'failed' ? 'danger' : ''}" title="${esc(info)}">${esc(info)}</div></div>
    </div><div class="stats">${progress(d)}</div>${movieStatus(d)}</div>
    ${d.last_rip && (!d.log_id || d.last_rip.log_id !== d.log_id) ? driveRip(d.last_rip,true) : ''}
    <div class="drive-controls">${button('details','Details','list-details','ghost-secondary')}
    ${active && d.playlists?.length ? button('playlists','Playlists · '+d.playlists.length,'list-details','ghost-secondary') : ''}
    ${videoReportButton(d)}${renameButton(d)}${secondary}${active ? button('cancel','Cancel','player-stop','ghost-danger') : d.batch_id ? '<a href="#jobs" class="btn btn-ghost-secondary">Jobs</a>' : d.mounted ? button('eject-iso','Eject ISO','eject','ghost-secondary') : button('eject','Eject','eject','ghost-secondary')}</div>`
}

function showPlaylists(drive) {
  const job = status.drives.find(d=>d.letter===drive)
  if (!job?.playlists) throw Error('Playlist selection is closed')
  dialog('Video titles · '+sourceLabel(drive), `
    <p class="sub">Uncheck pending titles to leave them out. Use Skip to stop the current title and continue with the next selected title.</p>
    <div id="playlist-list" data-job="${esc(job.job_id)}"></div>
    <div id="playlist-error" class="danger" role="alert" hidden></div>
    <div class="actions">${textLogButton(job.log_id)}${button('close','Done','check','primary')}</div>`)
  const list = $('#playlist-list')
  list.onclick = async event => {
    const btn = event.target.closest('button')
    if (!btn) return
    const row = btn.closest('.playlist-row')
    const prompt = row.querySelector('.playlist-confirm')
    const problem = $('#playlist-error')
    problem.hidden = true
    if (btn.hasAttribute('data-skip')) {
      prompt.hidden = false
      prompt.querySelector('[data-back]').focus()
      return
    }
    if (btn.hasAttribute('data-back')) {
      prompt.hidden = true
      row.querySelector('[data-skip]').focus()
      return
    }
    btn.disabled = true
    try {
      await api('playlist/skip',{id:list.dataset.job,name:btn.dataset.skipTitle})
    } catch (e) {
      btn.disabled = false
      problem.textContent = e.message
      problem.hidden = false
    } finally {
      await poll()
    }
  }
  list.onchange = async event => {
    const field = event.target
    const problem = $('#playlist-error')
    problem.hidden = true
    field.disabled = true
    try {
      await api('playlist',{id:list.dataset.job,name:field.value,selected:field.checked})
    } catch (e) {
      field.checked = !field.checked
      problem.textContent = e.message
      problem.hidden = false
    } finally {
      field.disabled = false
      await poll()
    }
  }
  syncPlaylists()
}

function syncPlaylists() {
  const list = $('#playlist-list')
  if (!modal.open || !list) return
  const titles = status.drives.find(d=>d.job_id===list.dataset.job)?.playlists
  if (!titles) {
    list.textContent = 'Playlist selection has ended. See the job log for details.'
    return
  }
  const key = JSON.stringify(titles)
  if (list.dataset.key === key || list.querySelector('[data-pending]:disabled')) return
  list.dataset.key = key
  list.innerHTML = titles.map(t=>{
    const pending = t.state==='pending'
    const running = t.state==='running'
    const row = pending ? 'label' : 'div'
    const label = pending ? (t.selected?'Pending':'Will skip') : t.state==='loop' ?
      (t.name.toLowerCase().endsWith('.mpls')?'Menu loop':'Loop')+' · '+t.repetitions+'×' :
      t.state==='short' ? 'Too short' : t.state==='duplicate' ? 'Duplicate' : running ? 'In progress' : t.state==='skipping' ? 'Skipping…' :
      t.incomplete ? 'Incomplete' : t.state==='damaged' ? 'Completed with errors' : stateText[t.state]
    return `<${row} class="playlist-row">
      <input type="checkbox" class="form-check-input" value="${esc(t.name)}" aria-label="Include ${esc(t.name)}"
        ${pending?'data-pending':'disabled'} ${t.selected || ['running','completed','failed','damaged'].includes(t.state)?'checked':''}>
      <span><b>${esc(t.name)}</b> · ${t.seconds==null?'Unavailable':duration(Math.round(t.seconds))}${t.state==='loop' && t.description?' per pass':''}
        ${t.segments==null?'':`<span class="sub">${t.chapters==null?'':`${t.chapters} chapter${t.chapters===1?'':'s'} · `}${t.segments} segment${t.segments===1?'':'s'}</span>`}
        ${t.main_feature?'<span class="sub"><span class="tag running">Main feature</span> · libbluray estimate</span>':''}
        ${t.review?'<span class="sub"><span class="tag amber">Review</span> · libbluray and RipStation disagree</span>':''}
        ${t.description?`<span class="sub">${esc(t.description)}</span>`:''}
        ${t.error?`<span class="danger">${esc(t.error)}</span>`:''}</span>
      <span class="actions"><span class="tag ${t.state==='damaged'?'amber':esc(t.state)}">${esc(label)}</span>
        ${running ? `<button type="button" class="btn btn-default btn-sm" data-skip aria-label="Skip ${esc(t.name)}">${icon('arrow-right')}Skip</button>` : ''}</span>
      ${running ? `<div class="playlist-confirm" hidden>
        <p>Skip <b>${esc(t.name)}</b>? Its unfinished MKV will be deleted. Completed titles will be kept.</p>
        <div class="actions"><button type="button" class="btn btn-default btn-sm" data-back>Keep ripping</button>
          <button type="button" class="btn btn-danger btn-sm" data-skip-title="${esc(t.name)}">Skip title</button></div>
      </div>` : ''}</${row}>`
  }).join('')
}

function eventRows(events, dates=false) {
  return events.map(e => `<div class="event"><time>${dates ? date(e.time)+' ' : ''}${time(e.time)}</time>
    <span class="tag">${e.drive ? esc(sourceLabel(e.drive)) : 'System'}</span>
    <span class="icon-label">${icon(({debug:'terminal-2',error:'circle-x',warning:'alert-triangle',success:'circle-check'})[e.level] || 'info-circle').replace('class="icon"',`class="icon ${esc(e.level)}"`)}<span>${esc(e.message)}</span></span></div>`).join('') || '<div class="empty-state">No events yet</div>'
}

function dashboard() {
  if (!$('#drives')) {
    main.innerHTML = heading('Dashboard', '<div id="actions" class="actions compact"></div>', status.demo ? '<span class="tag amber">Simulation</span>' : '') +
    `<div class="metrics"></div><div class="section-head"><div class="heading"><h2 id="sources-heading">Optical drives</h2><span class="number" id="count"></span></div>
    <div class="actions"><button type="button" class="btn btn-default" data-action="mount-iso">${icon('disc')}Mount ISO</button>
    <a class="icon-label" href="#settings/drives">${icon('settings')}Manage drives</a></div></div>
    <div class="drives" id="drives"></div>
    <section class="card activity"><div class="section-title rowline"><h2>Recent activity</h2>
    <a class="icon-label" href="#logs">View logs ${icon('arrow-right')}</a></div><div id="events"></div></section>`
  }
  const actionKey = [status.paused,status.drain].join()
  if ($('#actions').dataset.key !== actionKey) {
    $('#actions').dataset.key = actionKey
    $('#actions').innerHTML = status.drain ? button('drain','Cancel scheduled shutdown','power','primary') :
      (status.paused ? button('resume','Resume queue','player-play','primary') : button('pause','Pause queue','player-pause')) + button('eject_all','Eject idle drives','eject')
  }
  $('.metrics').innerHTML = metrics()
  $('#sources-heading').textContent = status.drives.some(d=>d.folder)?'Drives and folders':'Optical drives'
  $('#count').textContent = status.drives.length
  const list = $('#drives')
  if (list.dataset.keys !== status.drives.map(d=>d.letter).join()) {
    list.dataset.keys = status.drives.map(d=>d.letter).join()
    list.innerHTML = status.drives.map(d=>`<article class="card drive" data-drive="${d.letter}"></article>`).join('') ||
      `<div class="card empty-state">${icon('disc')}<h3>No drives configured</h3>Select the optical drives you want to monitor.<a class="btn btn-primary" href="#settings/drives">${icon('plus')}Add drives</a></div>`
  }
  for (const d of status.drives) {
    const card = $(`[data-drive="${d.letter}"]`)
    const key = JSON.stringify([d.state,d.model,d.label,d.display_title,d.kind,d.message,d.mounted,d.image_path,d.folder,d.base_view,d.preview,d.job_id,d.output_name,d.tags_saved,d.suggestions,d.imdb_matches,d.media_title,d.playlists?.length,d.stereo_warning,d.video_errors,d.video_incomplete,d.after_update,d.audio_choice,d.tracks_retained,d.video_report_id,d.last_rip,d.log_id])
    if (modal.open) $('#rename-form')?.syncJob(d)
    if (card.dataset.key !== key) {
      card.dataset.key = key
      card.classList.toggle('audio', ['audio','mixed'].includes(d.kind))
      card.innerHTML = drive(d)
    } else card.querySelector('.stats').innerHTML = progress(d)
  }
  $('#events').innerHTML = eventRows(status.events.slice(0,5))
  syncPlaylists()
  syncMovie(status.drives)
  offerChoice(status.drives)
  if (modal.open && detailsDrive) {
    const d = status.drives.find(d=>d.letter === detailsDrive)
    if (d) {
      $('#detail').innerHTML = details(d)
      const actions = $('#detail-actions'), html = detailActions(d)
      if (actions._html !== html) {
        actions.innerHTML = html
        actions._html = html
      }
    }
  }
}

function details(d) {
  const attributes = {...(d.folder?{'Source folder':d.folder}:{Model:d.model}), Media:d.display_title || d.label,
    ...(d.display_title && d.display_title !== d.label ? {'Disc label':d.label} : {}),
    ...(d.image_path ? {'Source ISO':d.image_path} : {}),
    Type:types[d.kind], Status:d.phase || resultName(d),
    ...(d.stereo_profile ? {'Video profile':d.stereo_profile} : {}),
    Progress:progressText(d),
    [d.tracks_retained ? 'Tracks folder' : 'Destination']:d.path, Message:d.message}
  return Object.entries(attributes).map(([k,v])=>`<span class="sub">${k}</span><span>${esc(v || '—')}</span>`).join('')
}

function detailActions(d) {
  const letter = `data-letter="${d.letter}"`
  return `${textLogButton(d.log_id || d.last_rip?.log_id)}${textLogButton(d.letter)}
    ${button('driveHistory',d.folder?'Folder history':'Drive history','history','default btn-sm',letter)}
    ${button('driveLogs',d.folder?'Folder events':'Drive events','list-details','default btn-sm',letter)}`
}

function recordsView() {
  const logs = page === 'logs'
  const tabs = `<div class="record-tabs" role="group" aria-label="Record type">
      <a href="#history" ${page==='history'?'aria-current="page"':''}>${icon('history')}History</a>
      <a href="#logs" ${logs?'aria-current="page"':''}>${icon('file-text')}Logs</a>
      <a href="#logins" ${page==='logins'?'aria-current="page"':''}>${icon('network')}Login log</a>
      <span id="drive-log"></span>
    </div>`
  if (page==='logins') return loginLog(main, heading(titles[page],''), tabs)
  const actions = `<div class="actions record-actions">
    ${button('download','Export','download')}
    ${button('purge',`Delete ${page} older than 24 hours`,'clock','default','data-scope="older_24h"')}
    ${button('purge',`Delete all ${page}`,'trash','ghost-danger','data-scope="all"')}
    </div>`
  main.innerHTML = heading(titles[page], actions) +
    `<section class="card">${tabs}<div class="filter"><input type="search" class="form-control" id="query" aria-label="Search" placeholder="Search ${page}…">
    <select id="letter" class="form-select" aria-label="Filter by drive"><option value="">All drives</option></select>
    <select id="result" class="form-select" aria-label="Filter by status"><option value="">All ${logs ? 'levels' : 'results'}</option>
    ${(logs ? ['info','debug','success','warning','error'] : ['completed','external','skipped','cancelled','failed','incomplete']).map(i=>`<option value="${i}">${i[0].toUpperCase()+i.slice(1)}</option>`).join('')}
    </select></div><div id="records"></div></section>`
  if (pendingDrive) {
    $('#letter').add(new Option(sourceLabel(pendingDrive),pendingDrive,true,true))
    pendingDrive = null
  }
  $('.filter').oninput = renderRows
  const select = $('#letter')
  api('job-logs').then(letters=>{
    for (const d of letters) if (![...select.options].some(o=>o.value===d)) select.add(new Option(sourceLabel(d),d))
  }).catch(e=>notice(e.message,true))
}

function filtered() {
  const q = $('#query').value.toLowerCase(), letter = $('#letter').value, result = $('#result').value
  return rows.filter(r=>(!letter || letter === r.drive) && (!result || result === (incompleteVideo(r) ? 'incomplete' : r.state || r.level)) && JSON.stringify(r).toLowerCase().includes(q))
}

export function videoReportButton(job) {
  return job.video_report_id ? button('video-report','Video report','file-text','ghost-secondary',`data-id="${esc(job.video_report_id)}"`) : ''
}

export function textLogButton(id) {
  if (!/^(?:[A-Z]|Folder[1-9]\d?)(-[a-f0-9]{24})?$/.test(id)) return ''
  return button('job-log',id.includes('-')?'Job log':id.length===1?'Drive text log':'Folder text log','file-text','default btn-sm',`data-log="${id}"`)
}

async function showTextLog(id) {
  const url = '/api/job-logs/'+id+'.txt'
  const source = id.split('-')[0]
  const label = source.length===1 ? source+':' : sourceLabel(source)
  dialog((id.includes('-')?'Job log':source.length===1?'Drive log':'Folder log')+' · '+label,`
    <textarea id="job-text" aria-label="Job log text" readonly spellcheck="false">Loading…</textarea>
    <div class="rowline"><span class="sub">${id.length===1?'All retained jobs on this drive. ':''}Showing the most recent 192 KiB.</span>
      <div class="actions">${button('job-log','Refresh','refresh','default',`data-log="${id}"`)}
        <a class="btn btn-primary" download href="${url}">${icon('download')}Download full log</a></div></div>`)
  const box = $('#job-text')
  try {
    const res = await fetch(url+'?tail=1',{signal:AbortSignal.timeout(15000)})
    if (!res.ok) throw Error(res.status===404 ? 'No saved text log is available.' : 'HTTP '+res.status)
    box.value = await res.text()
    box.scrollTop = box.scrollHeight
  } catch (e) {
    box.value = e.message
    box.parentElement.querySelector('[download]').hidden = true
  }
}

function renderRows() {
  const select = $('#letter')
  for (const r of rows) if (r.drive && ![...select.options].some(o=>o.value === r.drive)) select.add(new Option(sourceLabel(r.drive),r.drive))
  const driveLog = $('#drive-log')
  if (driveLog.dataset.letter !== select.value) {
    driveLog.innerHTML = textLogButton(select.value)
    driveLog.dataset.letter = select.value
  }
  const list = filtered()
  $('#records').innerHTML = list.length ? page === 'logs' ? eventRows(list,true) : list.map(r=>`<div class="job">
    <div class="rowline"><h3 title="${esc(r.label)}">${esc(r.display_title || r.label)}</h3>${tag(r)}</div>
    <div class="sub">${date(r.time)} · ${time(r.time)} · ${esc(sourceLabel(r.drive))} · ${types[r.kind]} · ${size(r.bytes)} · ${duration(r.duration)}</div>
    <div>${esc(r.message)}</div><div class="rowline output-path"><span class="sub">${esc(r.path)}</span><div class="actions">${textLogButton(r.log_id)}${reportButton(r)}${videoReportButton(r)}${renameButton(r)}</div></div></div>`).join('') : `<div class="empty-state">${rows.length ? 'No matching records' : 'No records yet'}</div>`
}

function showUsage({cpu_percent, ram_percent, ram_used, ram_total, gpus}) {
  const gib = bytes => (bytes / 2**30).toFixed(1)
  const memory = ram_total > 0 ? `${gib(ram_used)} of ${gib(ram_total)} GiB RAM in use` : 'RAM usage'
  function meter(el, percent, description) {
    const valid = Number.isFinite(percent) && percent >= 0 && percent <= 100
    el.querySelector('strong').textContent = valid ? percent+'%' : '—'
    el.querySelector('.progress-bar').style.width = valid ? percent+'%' : '0%'
    el.title = (status?.demo ? 'Simulation' : 'Station PC') + ' · ' + description + (valid ? '' : ' · Reading unavailable')
  }
  meter($('#cpu-usage'), cpu_percent, 'Total CPU usage')
  meter($('#ram-usage'), ram_percent, memory)
  const usage = $('#usage')
  const bars = [...usage.querySelectorAll('.gpu-usage')]
  // Keep the header stable if a poll fails, but never show stale percentages.
  if (!gpus) return bars.forEach(el=>meter(el,null,el.dataset.name))
  bars.slice(gpus.length).forEach(el=>el.remove())
  gpus.forEach(({name,percent},i)=>{
    const el = bars[i] || $('#cpu-usage').cloneNode(true)
    if (!bars[i]) {
      el.removeAttribute('id')
      el.classList.add('gpu-usage')
      usage.append(el)
    }
    el.querySelector('span').textContent = gpus.length===1 ? 'GPU' : 'GPU '+i
    el.dataset.name = name
    meter(el,percent,name+' · Busiest engine')
  })
}

// Keep the fast header updates independent of drive scans and log requests.
let readingUsage = false
async function pollUsage() {
  if (readingUsage || document.hidden) return
  readingUsage = true
  try { showUsage(await api('usage')) }
  catch { showUsage({}) }
  finally { readingUsage = false }
}

async function poll() {
  if (polling) return
  polling = true
  try {
    status = await api('status')
    $('#connection').className = ''
    $('#connection').textContent = 'Online'
    $('.brand span').textContent = status.name
    $('#release-stage').textContent = status.stage
    $('#release-stage').hidden = !status.stage
    $('#version').textContent = `${status.product} ${status.version} · ${status.stage}`
    $('#footnote').textContent = status.demo ? 'Simulation · No hardware access' : 'Live updates'
    if (page === 'dashboard') dashboard()
    if (page === 'settings') renderTools(status)
    if (page === 'settings' || page === 'jobs') {
      $('#config')?.syncEncoders?.(status.encoder_checks)
      $('#job-settings')?.syncEncoders?.(status.encoder_checks)
    }
    renderUpdates(status.update)
    showProcesses(status)
    if (page === 'jobs') await renderJobs()
    if (page === 'logins') $('#login-log')?.poll()
    if (page === 'history' || page === 'logs') {
      const current = page
      const next = await api(page)
      if (page === current && $('#records')) {
        rows = next
        renderRows()
      }
    }
  } catch (e) {
    $('#connection').className = 'off'
    $('#connection').textContent = 'Offline'
    if (!status) main.textContent = e.message
  } finally { polling = false }
}

async function route() {
  modal.close()
  if (location.hash==='#system') history.replaceState(null,'','#settings/system')
  const key = location.hash.slice(1).split('/')[0]
  page = Object.hasOwn(titles,key) ? key : 'dashboard'
  document.title = titles[page] + ' · RipStation'
  const active = ['logs','logins'].includes(page) ? 'history' : page
  $('nav').innerHTML = Object.entries(pages).map(([id,glyph])=>`<a href="#${id}" class="${active===id?'active':''}">${icon(glyph)}${titles[id]}</a>`).join('')
  main.innerHTML = ''
  rows = []
  if (page === 'settings') {
    try { await settings() } catch (e) { main.textContent = e.message }
  } else if (page === 'jobs') {
    jobsView()
  } else if (page !== 'dashboard') {
    recordsView()
  } else if (status) dashboard()
  await poll()
}

function systemControls() {
  const busy = status.drives.some(d=>d.state==='running')
  const disabled = status.power ? '' : 'disabled'
  dialog('System controls',`<p class="sub">Power actions and restarts require an idle station.</p>
    ${button('logout','Sign out','arrow-left','default wide')}
    ${button('cancel_all','Cancel all active jobs','player-stop','default wide',busy?'':'disabled')}
    ${button('restart','Restart RipStation','refresh','default wide',status.demo || busy?'disabled':'')}
    ${button('drain',status.drain?'Cancel scheduled shutdown':'Shut down after current jobs','clock','default wide',busy || status.drain ? disabled : 'disabled')}
    ${button('reboot','Restart computer','device-desktop','default wide',busy?'disabled':disabled)}
    ${button('shutdown','Shut down computer','power','default wide danger',busy?'disabled':disabled)}
    ${status.power ? '' : '<p class="sub">Power controls are disabled. They can be enabled locally in Settings on Windows.</p>'}`)
}

const confirmations = {
  cancel:'Cancel this job?', cancel_all:'Cancel all active jobs?', eject_all:'Open all idle drive trays?',
  shutdown:'Shut down the computer now?', reboot:'Restart the computer now?', restart:'Restart RipStation?',
  drain:'Shut down after all active jobs finish?'
}
async function handle(btn) {
  if (btn.disabled) return
  const action = btn.dataset.action
  if (action === 'process') {
    btn.disabled = true
    try {
      await api('process',{path:btn.dataset.path,on:btn.getAttribute('aria-checked')!=='true'})
      await poll()
    } finally { btn.disabled = false }
    return
  }
  if (action === 'logout') {
    await api('logout',{})
    return location.reload()
  }
  const drive = btn.closest('[data-drive]')?.dataset.drive || btn.dataset.letter
  if (action === 'mount-iso') return mountImage(status,poll)
  if (action === 'eject-iso') return ejectImage(drive,status.drives.find(d=>d.letter===drive),poll)
  if (action === 'video-report') {
    const data = await api('video-reports/'+btn.dataset.id)
    const parts = data.text.split(/^={64}\r?$/m)
    const intro = parts.shift().trim().split(/\r?\n/)
    const summary = intro[1] || intro[0]
    dialog('Video verification',`<div class="audio-review video-review">
      <div class="report-result">${icon('file-text')}<b>${esc(summary)}</b></div>
      <p class="form-hint">${esc(intro.slice(2).join(' '))}</p>
      ${parts.map((part,index)=>{
        const [file,,...rows] = part.trim().split(/\r?\n/)
        return `<details ${index===0?'open':''}><summary>${esc(file)}</summary><pre>${rows.map(line=>
          line.startsWith('REVIEW') ? `<b class="amber">${esc(line)}</b>` : esc(line)).join('\n')}</pre></details>`
      }).join('')}
      <div class="rowline"><span class="sub">VideoRipVerificationReport.txt</span>${button('close','Done','check','primary')}</div></div>`)
    return
  }
  if (action === 'audio-report') return showReport(btn.dataset.id)
  if (action === 'job-log') return showTextLog(btn.dataset.log)
  if (action === 'review-audio') return reviewAudio(status.drives.find(d=>d.letter===drive))
  if (action === 'find-movie') return findMovie(status.drives.find(d=>d.letter===drive),poll)
  if (action === 'find-album') return findAlbum(status.drives.find(d=>d.letter===drive))
  if (action === 'rename' || action === 'edit-title') {
    return rename((drive ? status.drives : rows).find(job=>job.job_id===btn.dataset.job),action==='edit-title')
  }
  if (action === 'again') {
    const note = incompleteVideo(status.drives.find(d=>d.letter===drive) || {}) ?
      'This starts a new rip from the beginning. Your saved incomplete MKV stays in place.' :
      'This uses the saved settings. If test mode is off, the full disc will be processed. Move or rename an existing test file before repeating a test.'
    return dialog('Run drive '+drive+': again?',`<p>${note}</p><div class="actions">${button('close','Back','arrow-left')}${button('confirm','Run again','refresh','primary',`data-confirm="retry" data-letter="${drive}"`)}</div>`)
  }
  if (action === 'close') return modal.close()
  if (action === 'download') {
    return download(new Blob([filtered().map(r=>JSON.stringify(r)).join('\n')], {type:'application/x-ndjson'}),page+'.jsonl')
  }
  if (action === 'purge' && ['history','logs'].includes(page)) {
    const scope = btn.dataset.scope
    const warning = page === 'history' ? 'Completed and Failed will be recalculated from the remaining history. Media files are safe.' :
      'This includes the login log, job and drive text logs, daily events, launcher, startup and console logs. History, login counters and access rules are preserved.'
    return dialog(scope==='all' ? `Delete all ${page}?` : `Delete ${page} older than 24 hours?`,
      `<p>${warning}</p><p class="sub">This affects all drives, including entries hidden by filters. You cannot undo this action.</p>
        <div class="actions">${button('close','Cancel','arrow-left')}
        ${button('purge-confirm','Delete','trash','danger',`data-section="${page}" data-scope="${scope}"`)}</div>`)
  }
  if (action === 'purge-confirm') {
    const {section,scope} = btn.dataset
    btn.disabled = true
    modal.close()
    await api('records/delete',{section,scope,confirm:true})
    if (page === section) {
      $('#query').value = ''
      $('#letter').length = 1
      $('#result').value = ''
      rows = await api(section)
      if (page === section) renderRows()
    }
    notice(scope==='all' ? `All ${section} deleted` : `Deleted ${section} older than 24 hours`)
    return poll()
  }
  if (action === 'playlists') return showPlaylists(drive)
  if (action === 'details') {
    const d = status.drives.find(d=>d.letter===drive)
    dialog(d.folder?sourceLabel(drive):'Drive '+drive+':', `<div class="detail" id="detail">${details(d)}</div>
      <div class="actions" id="detail-actions">${detailActions(d)}</div>`)
    detailsDrive = drive
    return
  }
  if (action === 'driveLogs' || action === 'driveHistory') {
    modal.close()
    pendingDrive = drive
    location.hash=action==='driveLogs'?'logs':'history'
    return
  }
  if (action === 'insert') {
    return dialog('Insert simulated disc', `<select id="discKind" class="form-select" aria-label="Media type">
      ${Object.entries(types).map(([k,v])=>`<option value="${k}">${v}</option>`).join('')}</select>
      ${button('simulate','Insert disc','disc','primary',`data-letter="${drive}"`)}`)
  }
  if (Object.hasOwn(confirmations,action) && !(action==='drain' && status.drain)) {
    const warning = status.force_if_locked && ['shutdown','reboot','drain'].includes(action)
      ? '<p class="amber">If Windows is locked, RipStation may force apps to close. Unsaved work may be lost.</p>' : ''
    return dialog('Confirm action',`<p>${confirmations[action]}</p>${warning}<div class="actions">${button('close','Back','arrow-left')}
      ${button('confirm','Confirm','check','primary',`data-confirm="${action}" data-letter="${drive || ''}"`)}</div>`)
  }
  const command = btn.dataset.confirm || (action === 'simulate' ? 'insert' : action)
  btn.disabled = true
  const kind = $('#discKind')?.value
  modal.close()
  try {
    await api('action', {action:command,drive,kind})
    notice(({pause:'New jobs paused. Active jobs will finish.',resume:'Monitoring resumed',restart:'Restarting RipStation…'})[command] || 'Request accepted')
    await poll()
  } finally { btn.disabled = false }
}

document.addEventListener('click', e=>{
  const btn = e.target.closest('[data-action]')
  if (btn) handle(btn).catch(err=>notice(err.message,true))
})
$('#fullscreen').innerHTML = icon('maximize')
$('#fullscreen').onclick = async () => {
  try { await (document.fullscreenElement ? document.exitFullscreen() : document.documentElement.requestFullscreen()) }
  catch { notice('Fullscreen is unavailable in this browser',true) }
}
document.onfullscreenchange = ()=>$('#fullscreen').innerHTML = icon(document.fullscreenElement ? 'minimize':'maximize')
$('#power').innerHTML = icon('power')
$('#power').onclick = ()=>{ if (status) systemControls() }
window.addEventListener('hashchange',route)
route()
setInterval(poll, 2000)
pollUsage()
setInterval(pollUsage, 2000)
document.addEventListener('visibilitychange', pollUsage)
setInterval(pollSystem, 2000)
document.addEventListener('visibilitychange', pollSystem)
