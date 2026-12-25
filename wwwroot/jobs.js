import { $, api, button, dialog, esc, heading, icon, notice, rename, videoReportButton, textLogButton, driveRip, incompleteVideo, timeLeft, types, sourceLabel } from './app.js'
import { mountImage, bindPath } from './iso.js'
import { findMovie, movieTypes, syncMovie } from './movies.js'
import { stereoFields, bindStereo, stereoSummary } from './stereo.js'

const modes = {auto:'Saved by disc type', mkvmerge:'2D MKV · MKVToolNix Direct', iso:'ISO', mkv:'2D MKV · MakeMKV', ffmpeg_copy:'2D MKV · FFmpeg (Lossless)',
  ffmpeg_encode:'2D MKV · FFmpeg (Compressed)', sbs:'3D MKV · Automatic'}
const finished = ['failed','completed','cancelled','skipped']
const control = (action, label, glyph, style='default', disabled=false) =>
  `<button type="button" class="btn btn-${style}" data-queue="${action}" ${disabled?'disabled':''}>${icon(glyph)}${label}</button>`
const title = job => job.display_title || job.options.name || job.source.split('\\').pop()
let generation = 0

// Keep the queue ID when a job moves onto a drive. Only the source name
// belongs in the search box, even for an ISO on a network share.
function movieJob(job) {
  if (!job || job.cancel || job.error || !['waiting','mounting','queued','running'].includes(job.state)) return
  if (job.kind && !movieTypes.includes(job.kind)) return
  const label = job.source.split('\\').pop().replace(/\.iso$/i,'')
  return {...job, queue:true, job_id:job.id, label, media_title:job.display_title || job.options.name}
}

export function jobsView() {
  $('#main').innerHTML = '<div id="job-queue">Loading jobs…</div>'
}

export async function renderJobs() {
  const box = $('#job-queue')
  const id = ++generation
  const queue = await api('jobs')
  if (id !== generation || !box?.isConnected) return
  const {jobs, running, paused, blocked, delay, error, encode, copy} = queue
  const editor = $('#modal[open] #rename-form, #modal[open] #movie-picker')
  if (editor) {
    const movie = movieJob(jobs.find(j=>j.id===editor.dataset.id))
    if (editor.id==='movie-picker') syncMovie(movie?[movie]:[])
    else if (movie) editor.syncJob(movie)
    else {
      $('#modal').close()
      notice('Title editing closed. Check the job status.')
    }
  }
  const pending = jobs.filter(j=>j.state==='waiting')
  const ready = jobs.filter(j=>!finished.includes(j.state))
  const active = ready.length - pending.length
  const toolbar = `<div class="actions">
    ${running ? control('pause','Pause queue','player-pause') : control('start','Start queue','player-play','default',!ready.length || !!error)}
    ${control('series','Quality tests','adjustments','default',!!error)}
    ${control('add','Add jobs','plus','primary',!!error)}</div>`
  const status = paused ? 'Station paused. Resume it on the dashboard.' : blocked ? 'Waiting for station' :
    running ? (delay && pending.length ? `Next job in ${delay} s` : 'Queue running') :
    ready.length ? 'Queue paused' : 'Queue idle'
  const html = heading('Jobs',toolbar) + `<section class="card">
    <div class="rowline section-title queue-info"><div class="icon-label">${icon('disc')}<b>${esc(status)}</b></div>
      <a href="#settings/jobs" title="Change job limits in Automation">All sources · Encode ${encode.active}/${encode.limit} · Copy ${copy.active}/${copy.limit}</a>
      <span class="sub">${pending.length} waiting · ${active} active · ${jobs.length-ready.length} finished</span></div>
    ${error ? `<p class="danger p-3">${esc(error)}</p>` : jobs.length ?
      jobs.map(job=>jobRow(job,queue,pending)).join('') :
      `<div class="empty-state">${icon('folder-open')}<h3>Queue is empty</h3>
        <p>Add ISOs, Blu-ray or DVD folders. Compare 2D and 3D quality settings from a drive, ISO or folder.</p></div>`}
    </section>
    <p class="form-hint mt-3">RipStation waits five seconds after each job before starting another.
    Pause lets active rips finish. You can find a movie on IMDb or edit its title here until the job finishes.
    Removing a job leaves its source and output files in place.</p>
    ${queue.drive_rips?.length ? `<section class="card mt-3" id="drive-rips">
      <div class="rowline section-title"><h2>Recent drive rips</h2><a href="#history">View history</a></div>
      ${queue.drive_rips.map(job=>driveRip(job)).join('')}
    </section>` : ''}`
  if (box._html !== html) {
    box.innerHTML = html
    box._html = html
  }
  box.onclick = async e => {
    const btn = e.target.closest('[data-queue]')
    if (!btn || btn.disabled) return
    const action = btn.dataset.queue
    const job = jobs.find(j=>j.id===btn.closest('[data-row]')?.dataset.row)
    if (action==='add') return mountImage({},null,sources=>optionsDialog(queue,sources))
    if (action==='series') return mountImage({},null,null,(source,drive)=>optionsDialog(queue,[source],null,true,drive))
    if (action==='edit') return optionsDialog(queue,[job],job)
    if (action==='find-movie') return findMovie(movieJob(job),renderJobs)
    if (action==='edit-title') return rename(movieJob(job),true,renderJobs)
    if (action==='cancel') {
      dialog('Cancel job?',`<p class="iso-name">${esc(job.source)}</p><p>The active rip will stop. Other queued jobs will remain in the list.</p>
        <div class="actions">${button('close','Back','arrow-left')}${control('cancel','Cancel job','player-stop','danger')}</div>`)
      $('#modal [data-queue]').onclick = ev => submit(ev.currentTarget,{action,id:job.id,confirm:true})
      return
    }
    const change = action==='up' || action==='down' ? {action:'move',direction:action==='up'?-1:1} : {action}
    if (job) change.id = job.id
    await submit(btn,change)
  }
}

async function submit(btn,data) {
  btn.disabled = true
  try {
    await api('jobs',data)
    if (btn.isConnected && btn.closest('#modal')) $('#modal').close()
    await renderJobs()
  } catch (e) {
    const problem = $('#queue-error')
    if (problem) { problem.hidden = false; problem.textContent = e.message }
    else notice(e.message,true)
  } finally { btn.disabled = false }
}

function jobRow(job,queue,pending) {
  const {options:opts,state,letter,phase,percent,eta} = job
  const progress = Math.min(100, Math.max(0, Number(percent) || 0)).toFixed(1)
  const kind = job.folder_kind || job.kind
  const mode = opts.mode==='auto' && kind ? job.formats[kind] : opts.mode
  const stereo = mode==='sbs' || (opts.mode==='auto' && mode==='mkv' && kind==='bluray_3d')
  const flat = mode==='ffmpeg_encode'
  const prefix = flat?'video2d':'bd3d'
  const profile = stereo || flat ? stereoSummary(opts,queue.encoders,flat) +
    (opts[prefix+'_test']?' · Test up to '+opts[prefix+'_test_minutes']+' min':'') :
    mode==='mkv_2d' || (mode==='iso' && job.folder_kind) ? modes.mkv : modes[mode] || modes.auto
  const actions = state==='waiting' ?
    control('up','Up','chevron-down','ghost-secondary',job===pending[0]) +
    control('down','Down','chevron-down','ghost-secondary',job===pending.at(-1)) +
    control('edit','Edit','adjustments') : finished.includes(state) ? control('retry','Requeue','refresh') : ''
  const remove = state==='waiting' || finished.includes(state) ? control('remove','Remove','trash','ghost-danger') :
    control('cancel',job.cancel?'Stopping…':'Cancel','player-stop','ghost-danger',!!job.cancel || state==='ejecting')
  const status = state==='running' ? `${phase || 'Starting'} · ${progress}%${eta==null?'':' · '+timeLeft(job)}` : job.message
  const movie = movieJob(job)
  return `<article class="queue-row" data-row="${job.id}">
    <div class="queue-source"><h3 class="cut">${job.folder_kind?icon('folder-open')+' ':''}${esc(title(job))}</h3>
      ${job.folder_kind?`<div class="sub">${types[job.folder_kind]} folder</div>`:''}
      <div class="sub iso-name">${job.source_drive ? `Drive ${esc(job.source_drive)}: · ${esc(types[job.source_kind || 'bluray_3d'])}` : esc(job.source)}</div>
      <div class="sub">${esc(profile)}</div>
      ${job.path || opts.destination ? `<div class="iso-name sub">→ ${esc(job.path || opts.destination)}</div>` : ''}</div>
    <div><div class="actions"><span class="tag dot ${job.stereo_warning?'amber':esc(state)}">${incompleteVideo(job)?'Incomplete':job.video_errors?'Completed with errors':job.stereo_warning?'Completed with warnings':esc(state[0].toUpperCase()+state.slice(1))}</span>
      ${letter?`<a href="#dashboard">${esc(sourceLabel(letter))}</a>`:''}${textLogButton(job.log_id)}${videoReportButton(job)}</div>
      ${status ? `<div class="sub iso-name mt-1">${esc(status)}</div>` : ''}
      ${state==='running'?`<div class="progress" role="progressbar" aria-label="Job progress" aria-valuenow="${progress}"><div class="progress-bar" style="width:${progress}%"></div></div>`:''}
      ${movie?`<div class="actions mt-2">${control('find-movie',movie.media_title?'Change movie':'Find movie','search')}
        ${control('edit-title','Edit title','replace','ghost-secondary')}</div>`:''}</div>
    <div class="actions">${actions}${remove}</div></article>`
}

function optionsDialog(queue,sources,job,series=false,drive=null) {
  const paths = sources.map(item=>item.source)
  const folders = sources.filter(item=>item.folder_kind)
  const formats = series || job?.series ? {sbs:modes.sbs,ffmpeg_encode:modes.ffmpeg_encode} : {...modes}
  if (folders.length) delete formats.iso
  if ((drive && !drive.kind?.startsWith('bluray_')) || folders.some(item=>!item.folder_kind.startsWith('bluray_'))) delete formats.mkvmerge
  if ((drive && drive.kind!=='bluray_3d') || folders.some(item=>item.folder_kind!=='bluray_3d')) delete formats.sbs
  const summary = folders.length ? `${folders.length} disc folder${folders.length===1?'':'s'}` : ''
  const images = paths.length - folders.length
  const count = [summary, images ? `${images} ISO file${images===1?'':'s'}` : ''].filter(Boolean).join(' · ')
  const testOnly = series || job?.series
  const letter = drive?.letter || job?.source_drive
  const initial = {...(job?.options || queue.defaults)}
  if (!job && !images && folders.every(item=>queue.defaults.video_formats[item.folder_kind]==='iso')) initial.mode='mkv'
  if (series) initial.mode = formats.sbs ? 'sbs':'ffmpeg_encode'
  if (testOnly) Object.assign(initial,{bd3d_test:true,video2d_test:true})
  const stereoMode = job?.default_3d || queue.defaults.video_formats.bluray_3d
  const select = (name,label,values) => `<label><span class="form-label">${label}</span>
    <select name="${name}" class="form-select">${Object.entries(values).map(([v,text])=>
      `<option value="${v}" ${initial[name]===v?'selected':''}>${text}</option>`).join('')}</select></label>`
  dialog(series?'Quality tests':job?'Edit job':'Job settings',`<form id="job-settings">
    ${letter ? `<div class="icon-label iso-name">${icon('disc')}<b>Drive ${esc(letter)}:</b> ${esc(paths[0])}</div>` :
      `<details ${testOnly?'open':''}><summary>${count}</summary>
      ${sources.map(item=>`<div class="sub iso-name">${item.folder_kind?types[item.folder_kind]+' · ':''}${esc(item.source)}</div>`).join('')}</details>`}
    ${folders.length && !testOnly?'<p class="form-hint">Disc folders are read directly. If the saved format is ISO, folders use 2D MKV. ISO files keep their saved format.</p>':''}
    <div class="cols" ${job?.series?'hidden':''}>${select('mode','Output format',formats)}
      <label id="queue-length"><span class="form-label">Minimum title length (min)</span>
        <input type="number" class="form-control" min="0" max="240" name="min_minutes" value="${initial.min_minutes}" required></label></div>
    <div id="queue-stereo">
      ${stereoFields(initial,queue.encoders,series)}
      <label class="form-check form-switch mt-3 mb-0"><input type="checkbox" class="form-check-input" name="bd3d_test" ${initial.bd3d_test?'checked':''} ${testOnly?'disabled':''}>Test clip only</label>
      <label id="queue-test-length" class="mt-2"><span class="form-label">Test duration (minutes)</span>
        <input type="number" class="form-control" min="1" max="240" required name="bd3d_test_minutes" value="${initial.bd3d_test_minutes}"></label>
    </div>
    <div id="queue-flat">
      ${stereoFields(initial,queue.encoders,series,true)}
      <label class="form-check form-switch mt-3 mb-0"><input type="checkbox" class="form-check-input" name="video2d_test" ${initial.video2d_test?'checked':''} ${testOnly?'disabled':''}>2D test clip only</label>
      <label id="queue-flat-length" class="mt-2"><span class="form-label">2D test duration (minutes)</span>
        <input type="number" class="form-control" min="1" max="240" required name="video2d_test_minutes" value="${initial.video2d_test_minutes}"></label>
    </div>
      ${series?`<div class="mt-3">
        <div class="rowline"><label for="series-levels" class="form-label mb-0"></label>
          <button type="button" class="btn btn-sm btn-ghost-secondary" id="series-presets">Use presets</button></div>
        <input id="series-levels" class="form-control" maxlength="255" autocomplete="off" required aria-describedby="series-help">
        <p class="form-hint" id="series-help">Enter two or more different values from 1 to 51, separated by commas or spaces. Lower values generally give higher quality.</p>
        <div id="series-values" aria-live="polite"></div></div>`:''}
    <div><label class="form-label" for="job-destination">Destination folder</label>
      <div class="path-control"><input id="job-destination" name="destination" class="form-control" value="${esc(initial.destination)}" placeholder="Use saved destinations" maxlength="4096">
        <button type="button" class="btn btn-default" data-browse>Browse</button></div></div>
    ${paths.length===1?`<label><span class="form-label">Movie title</span><input name="name" class="form-control" value="${esc(initial.name)}" placeholder="Detect automatically" maxlength="1000"></label>`:''}
    <p class="form-hint">${testOnly?'Each job reads the start of the longest supported title. The filename includes layout, codec, encoder, quality and preset.':'Each job keeps its format and destination settings when added. Use 3D MKV for automatic side-by-side encoding.'}</p>
    <div class="danger" id="queue-error" role="alert" hidden></div>
    <div class="actions">${button('close','Cancel','x')}<button class="btn btn-primary" type="submit">${icon('check')}${job?'Save changes':'Add to queue'}</button></div>
  </form>`)
  const form = $('#job-settings'), fields = form.elements
  bindPath(fields.destination,form.querySelector('[data-browse]'))
  const stereo = bindStereo(form,initial,queue.encoders,queue.encoder_checks)
  const flat = bindStereo(form,initial,queue.encoders,queue.encoder_checks,true)
  const saved = job?.formats || queue.defaults.video_formats
  const levels = series && bindLevels(form,queue.encoders)
  const update = () => {
    const mode = fields.mode.value
    const show = mode==='sbs' || (mode==='auto' && stereoMode==='mkv' && (images || folders.some(item=>item.folder_kind==='bluray_3d')))
    const showFlat = mode==='ffmpeg_encode' || (mode==='auto' && (images ? Object.values(saved).includes('ffmpeg_encode') : folders.some(item=>saved[item.folder_kind]==='ffmpeg_encode')))
    $('#queue-flat').hidden = !showFlat
    $('#queue-flat-length').hidden = fields.video2d_test_minutes.disabled = !showFlat || !fields.video2d_test.checked
    flat.update(showFlat)
    $('#queue-stereo').hidden = !show
    $('#queue-length').hidden = fields.min_minutes.disabled = mode==='iso' || (mode==='sbs' && fields.bd3d_test.checked) || (mode==='ffmpeg_encode' && fields.video2d_test.checked)
    $('#queue-test-length').hidden = fields.bd3d_test_minutes.disabled = !show || !fields.bd3d_test.checked
    stereo.update(show)
    if (levels) levels.refresh()
  }
  form.onchange = update
  update()
  form.onsubmit = e => {
    e.preventDefault()
    const options = Object.fromEntries(new FormData(form))
    options.bd3d_test = !$('#queue-stereo').hidden && fields.bd3d_test.checked
    options.video2d_test = !$('#queue-flat').hidden && fields.video2d_test.checked
    options.video2d_test_minutes = Number(options.video2d_test_minutes ?? initial.video2d_test_minutes)
    Object.assign(options,stereo.values(),flat.values())
    options.min_minutes = Number(options.min_minutes ?? initial.min_minutes)
    options.bd3d_test_minutes = Number(options.bd3d_test_minutes ?? initial.bd3d_test_minutes)
    const source = drive ? {drive:drive.letter,disc_key:drive.disc_key} : {path:paths[0]}
    const data = series ? {action:'series',...source,levels:levels.read(),options} :
      job ? {action:'edit',id:job.id,options} : {action:'add',paths,options}
    submit(form.querySelector('[type=submit]'),data)
  }
}

function bindLevels(form,encoders) {
  const input = $('#series-levels'), preview = $('#series-values'), fields = form.elements
  const add = form.querySelector('[type=submit]')
  let automatic = true
  const read = () => input.value.trim().split(/[,\s]+/).map(x=>/^\d{1,2}$/.test(x)?Number(x):0)
  function refresh() {
    const prefix = fields.mode.value==='ffmpeg_encode'?'video2d':'bd3d'
    const spec = encoders[fields[prefix+'_encoder'].value]
    const presets = spec.levels[fields[prefix+'_codec'].value]
    if (automatic) input.value = Object.values(presets).join(', ')
    $('label[for=series-levels]').textContent = spec.unit+' values'
    const values = read()
    const valid = values.length>=2 && values.every(n=>n>=1 && n<=51) && new Set(values).size===values.length
    const warning = 'Choose at least two unique whole numbers from 1 to 51.'
    input.setCustomValidity(valid?'':warning)
    preview.innerHTML = valid ? values.map(n=>`<span class="tag blue">${spec.unit} ${n}</span>`).join('') :
      `<span class="danger">${warning}</span>`
    add.textContent = valid ? 'Add '+values.length+' tests to queue' : 'Add tests to queue'
  }
  input.oninput = () => { automatic=false; refresh() }
  $('#series-presets').onclick = () => { automatic=true; refresh() }
  return {read,refresh}
}
